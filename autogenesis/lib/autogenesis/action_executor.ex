defmodule Autogenesis.ActionExecutor do
  @moduledoc """
  Pure-ish executor for AST actions. Takes an action and current state,
  returns `{new_state, effects}` where `effects` is a list of side effects
  the caller is responsible for dispatching.

  Effect shapes:
    {:start_timer, action_id, interval_ms, ticks_remaining}
    {:stop_timer, action_id}
    {:haptic, pattern}
    :scroll_to_top
    {:toast, message, variant}
    {:copy, text}
    {:open_url, url}
    {:navigate, screen, params}
    {:share_sheet, text, url}
    {:celebrate, style}

  This module does NOT call `send(self(), ...)` directly. It collects
  intents as data so the same executor works equally well inside a
  LiveView, a Phoenix Controller, or a Channel.

  IMPORTANT: every `do_execute` clause has arity 4 — (action, state, effects, depth).
  `depth` guards against infinite recursion in nested sequence/conditional actions.
  Recursive clauses pass `depth + 1`; all others ignore it via `_depth`.
  """

  require Logger

  # SPLIT: lib/autogenesis/action_executor/*.ex
  # The action vocabulary (every do_execute/4 clause) lives here. Collection
  # plumbing, value resolution, triggers, derivations, dates and evaluation
  # helpers live in the Autogenesis.ActionExecutor.* modules.

  @max_depth 50
  @timer_max_ticks 3600
  # A tick arriving later than interval * 2 + this means the chain broke, and
  # the next start_timer begins a fresh run at full budget.
  @timer_chain_grace_ms 5_000

  # A step that REJECTED (a unique_by conflict or a failed `spend`) sets this
  # transient state key so the enclosing sequence / branch STOPS. Defined HERE,
  # above execute/3, because execute/3 strips it before returning — a module
  # attribute referenced before its definition evaluates to nil, so defining it
  # further down silently turned that strip into `Map.delete(state, nil)` and
  # left the halt flag stuck ON in persisted state (poisoning every later action).
  @halt_key "__halt_sequence__"

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  @doc """
  Execute an action against a state map.
  Returns `{new_state, effects}`.
  """
  # Bodyless function head to safely declare the default argument
  def execute(action, state, context \\ %{})

  def execute(action, state, context) when is_map(action) and is_map(state) do
    # PER-SURFACE STATE (Phase 2): collection ops in this run target the
    # dispatching surface. execute/3 is the single entry for state mutation and
    # runs SERIALLY inside the per-build StateServer process, so a process-local
    # surface set here reaches every load_collection / Collections call without
    # threading it through dozens of sites. Defaults to "internal" (every
    # unforked build, and any automation/on_mount that doesn't set it).
    Process.put({__MODULE__, :surface}, Map.get(context, "surface") || "internal")

    # CALLER-LOCAL DATES: pin the dispatching viewer's UTC offset (minutes,
    # client-reported at join, server-threaded through $context) for this run,
    # same process-local pattern as :surface and safe for the same reason —
    # execute/3 runs serially inside the per-build StateServer. Every "today"
    # anchor (array_date_filter, array_streak, where windows, $today) reads it,
    # so a workout logged at 8pm Chicago time counts for the CALLER's day, not
    # UTC's. Always re-put (never inherit a stale offset from a previous run);
    # absent/invalid offset degrades to 0 = the old UTC behavior.
    Autogenesis.ActionExecutor.Dates.put_tz_offset(context)

    state_with_context =
      state
      |> Map.put("$context", context)
      |> seed_local_state(context)

    ast = Map.get(context, "ast") || Map.get(context, :ast)

    # A DERIVED KEY COMPUTED FROM $local IS FRESH WHEN THE ACTION READS IT.
    # Derived keys recompute after each dispatch, so one built from the
    # viewer's draft held the draft of the dispatch BEFORE – an action copying
    # it into a record saved the previous pick, or nothing (WALK-LOG Journey
    # 31: every claim on the camping kit list lost its line's name; potluck's
    # course and the gathering shell's item copy the same way). Recomputed
    # against the $local this dispatch carries, only on a page that has such
    # a key. The triggers still compare against the state as it stood.
    exec_state =
      if local_derived?(ast),
        do: Autogenesis.ActionExecutor.Values.recompute_derived_keys(state_with_context, ast),
        else: state_with_context

    {new_state, effects} = do_execute(action, exec_state, [], 0)

    # derived_keys recompute. After every action, re-evaluate any declared derived state. The AST is optional context — if it's not there, we skip the recompute (matches old behavior).
    new_state = Autogenesis.ActionExecutor.Values.recompute_derived_keys(new_state, ast)

    # AUTOMATION: fire declarative "triggers" that react to the change this
    # action made (compare pre-action vs post-action state). Suppressed during
    # on_mount so initial load / seeded data doesn't spuriously fire.
    {new_state, effects} =
      if Map.get(context, "suppress_triggers") do
        {new_state, effects}
      else
        Autogenesis.ActionExecutor.Triggers.run_triggers(ast, state_with_context, new_state, effects)
      end

    new_state
    |> Map.delete("$context")
    |> Map.delete(@halt_key)
    # PER-VIEWER KEYS ARE NOT SHARED STATE. `mine` (and anything chained off
    # it) was computed above with the DISPATCHING caller's identity, which is
    # exactly right for the reply and exactly wrong for the store — the next
    # viewer would have received these rows. They come out here and are
    # recomputed per viewer at egress (StateProjection.personalize).
    |> Autogenesis.StateProjection.drop_viewer_derived(ast)
    |> then(&{&1, effects})
  end

  def execute(_invalid_action, state, _context), do: {state, []}

  @doc """
  Evaluate a conditional expression (same grammar as the "conditional"
  action's "condition") against a state map, OUTSIDE an action run — the
  entry point for schedule `only_if` gates. Derived keys are recomputed
  first when the context carries the AST, so date-windowed conditions
  ("$state.logged_today == 0") read TODAY's truth, not the value persisted
  at the last user action. Non-binary/blank expressions are vacuously true.
  """
  def condition_true?(expr, state, context \\ %{})

  def condition_true?(expr, state, context)
      when is_binary(expr) and expr != "" and is_map(state) do
    Autogenesis.ActionExecutor.Dates.put_tz_offset(context)

    state_with_context =
      state
      |> Map.put("$context", context)
      |> seed_local_state(context)

    ast = Map.get(context, "ast") || Map.get(context, :ast)
    state_with_context = Autogenesis.ActionExecutor.Values.recompute_derived_keys(state_with_context, ast)

    condition_matches?(expr, state_with_context)
  end

  def condition_true?(_expr, _state, _context), do: true

  @doc "Check a schedule condition against the same resolved state used for its message."
  def condition_matches?(expr, resolved_state) when is_binary(expr) and expr != "" do
    expr
    |> Autogenesis.ActionExecutor.Eval.inject_for_expression(resolved_state, nil)
    |> Autogenesis.ActionExecutor.Eval.evaluate_condition()
  end

  def condition_matches?(_expr, _state), do: true

  @doc """
  Split server-side `$local.*` writes out of a state map.

  `$local` is per-client and lives on the client — but actions executed
  SERVER-side (on_mount, sequence steps inside dispatched actions) can target
  "$local.key", which used to land as literal `"$local.key"` keys in the
  SHARED app_state: polluted storage, and the write never reached the client
  it was meant for. Callers strip them with this and route them properly:
  on_mount locals become the join reply's `initial_local` (client seeds
  unset keys); dispatch-time locals return as `local_updates` (client applies).

  Returns `{clean_state, locals}` where locals is %{"key" => value}.
  """
  def split_local_writes(state) when is_map(state) do
    {local_pairs, clean_pairs} =
      Enum.split_with(state, fn {k, _v} ->
        is_binary(k) and String.starts_with?(k, "$local.")
      end)

    locals =
      Map.new(local_pairs, fn {"$local." <> key, v} -> {key, v} end)

    {Map.new(clean_pairs), locals}
  end

  def split_local_writes(other), do: {other, %{}}

  # Seed the caller's per-client $local values into the execute state as
  # "$local.<key>" entries, so ARRAY / OBJECT mutations targeting a $local key
  # (array_push / array_remove / array_update / array_toggle_field / object_update
  # on "$local.cart", "$local.selected", …) read the CURRENT value instead of an
  # empty default. Without this a $local cart resets to one item on every add:
  # $local READS route through context.local_state (resolve_action_value), but the
  # mutation clauses read state[target] directly, which never held the client's
  # array. split_local_writes strips every "$local.*" back out before the state is
  # persisted (so nothing leaks into shared storage); the channel then diffs the
  # result against the incoming local_state so only CHANGED keys reach the client
  # (never reverting the client's in-flight edits).
  defp local_derived?(%{"derived_keys" => %{} = dk}) when map_size(dk) > 0 do
    Enum.any?(dk, fn {_k, spec} -> is_map(spec) and spec |> Jason.encode!() |> String.contains?("$local.") end)
  rescue
    _ -> false
  end

  defp local_derived?(_), do: false

  defp seed_local_state(state, context) do
    case Map.get(context, "local_state") || Map.get(context, :local_state) do
      ls when is_map(ls) and map_size(ls) > 0 ->
        Enum.reduce(ls, state, fn {k, v}, acc -> Map.put(acc, "$local.#{k}", v) end)

      _ ->
        state
    end
  end

  # ====================================================================
  # RECURSION SAFETY VALVE
  # ====================================================================

  # @halt_key (the "__halt_sequence__" transient) is defined at the top of the
  # module, above execute/3 — see the note there for why the placement matters.
  # Steps after a failed claim (the "you're booked!" confirmation, the reminder)
  # must not run; the flag is stripped from the final state in execute/3 so it
  # never reaches clients.

  # CLAIM-IF-FREE — does any existing row already hold this record's value for
  # `field`? Scalar-compared so int/string ids still match; a blank value never
  # conflicts (records without the field are not claims).
  defp unique_conflict?(rows, field, record) when is_binary(field) and is_map(record) do
    val = Autogenesis.ActionExecutor.Derivations.scalar(Map.get(record, field))

    val != "" and
      Enum.any?(List.wrap(rows), fn r ->
        is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, field)) == val
      end)
  end

  defp unique_conflict?(_rows, _field, _record), do: false

  # QUOTA CLAIM FULL (NAV-PLAN §7.6) — the sibling of unique_conflict?/3, and the
  # only new thing about it is WHERE the number comes from: `unique_by` is
  # declared on the action, while a quota is declared ONCE on the `claims`
  # pointer (via.source / via.key / needed), so the write path reads the
  # pointer rather than the step. Every insert into the declared fills list goes
  # through this, which is why a page that already shipped gets the guard.
  #
  # `fills` is the list the caller just loaded — inside the per-build
  # single-writer closure, exactly like unique_by's check-then-insert, so of two
  # simultaneous claimers for the last slot one wins and one is told.
  # ATTRIBUTION FOR $state ROWS (DATA-PLAN §3).
  #
  # `collection_insert` has always auto-stamped the author, and its own comment
  # says why: it "makes per-user views in shared apps structural instead of
  # depending on the LLM remembering to add it". The $state twins did not. The
  # vocabulary existed — array_add took "attribute": true — and it was used
  # THREE times in the whole 84-template corpus, against 131 insert sites. An
  # opt-in stamp is a stamp that is not there.
  #
  # So the three insert-capable $state steps now stamp on the same terms as
  # collection_insert: FORCE the true caller when there is one, so a client
  # cannot forge authorship in its value_source, and put_new for an automation
  # run so a scheduled insert is not stamped with a nil author. This is what
  # lets the machinery that already defaults to "created_by" — StateProjection's
  # row_scope rules, own_only/own_field, the seal's own-rows filter — work on a
  # list somebody kept in $state.
  #
  # DELIBERATELY NOT TAUGHT TO SeedStrip, which reads the DECLARATION to decide
  # whether a seeded list is participation a clone must empty. The two answer
  # different questions: SeedStrip asks what the author meant this list to be,
  # this asks who wrote a row. Teaching it that every array_push now stamps
  # would make it strip the seeded SKELETON — the jobs, the kit, the stops — out
  # of every page that lets a host add one.
  defp stamp_author(record, state) when is_map(record) do
    stamped =
      case get_in(state, ["$context", "caller_id"]) do
        # An automation run has no caller. put_new so a scheduled insert is not
        # overwritten with a nil author — collection_insert's own rule.
        nil -> Map.put_new(record, "created_by", nil)
        caller -> Map.put(record, "created_by", caller)
      end

    Map.put_new(stamped, "created_at", DateTime.utc_now() |> DateTime.to_iso8601())
  end

  defp stamp_author(record, _state), do: record

  # A default fills a key the payload OMITS or left blank (nil / ""), so an
  # untouched optional field falls back instead of writing null. A real user
  # value always wins. Shared by array_add and collection_insert so the two
  # adds cannot mean different things by the same word (DATA-PLAN §5).
  defp merge_row_defaults(record, defaults) when is_map(record) and is_map(defaults) do
    Map.merge(defaults, record, fn _key, default, supplied ->
      if supplied in [nil, ""], do: default, else: supplied
    end)
  end

  defp merge_row_defaults(record, _defaults), do: record

  defp quota_full?(state, source, fills, record) do
    ast = get_in(state, ["$context", "ast"]) || get_in(state, ["$context", :ast])

    case Autogenesis.Claims.quota_spec(ast, source) do
      %{at: at} = spec when is_map(record) and is_binary(at) and at != "" ->
        closed_item_message(state, source, record) != nil or quota_reached_now?(state, ast, spec, fills, record)

      nil ->
        false

      spec ->
        quota_reached_now?(state, ast, spec, fills, record)
    end
  rescue
    _ -> false
  end

  defp quota_reached_now?(state, ast, spec, fills, record) do
    # This list's own items – a page with several lists counts each apart.
    items = Autogenesis.Claims.item_rows(ast, Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state), state, spec)
    Autogenesis.Claims.quota_reached?(spec, items, fills, record)
  end

  # A CALLED-OFF DAY TAKES NO NEW NAMES (MANUAL-LIFECYCLE-AUDIT F91, Journey
  # 69). A weekly kitchen called off one Sunday; Next up moved on, and a
  # volunteer still signed up for that Sunday's allergen lead and was
  # thanked. The pointer's `at` says when each item happens, so a fill for
  # an item on a day the host called off – or on an event called off
  # altogether – is refused here, at the one guard every claim write passes,
  # with words that say why. nil when the item is on.
  defp closed_item_message(state, source, record) do
    ast = get_in(state, ["$context", "ast"]) || get_in(state, ["$context", :ast])
    build_id = Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state)

    with %{at: at, via: %{key: key, match: match}} = spec when is_binary(at) and at != "" <-
           Autogenesis.Claims.quota_spec(ast, source),
         %{} = build <- build_id && Autogenesis.Sandbox.get_build(build_id),
         id when id != "" <- to_string(Map.get(record, key) || ""),
         %{} = row <-
           Enum.find(Autogenesis.Claims.item_rows(ast, build_id, state, spec), &(is_map(&1) and to_string(Map.get(&1, match) || "") == id)) do
      day = row |> Map.get(at) |> to_string() |> String.slice(0, 10)
      name = Autogenesis.Claims.label_text(Map.get(row, spec.item))
      name = if name == "", do: "That one", else: name

      cond do
        Map.get(build, :cancelled_at) != nil ->
          "#{name} isn't taking sign-ups – the event is called off."

        day in (Map.get(build, :skipped_dates) || []) ->
          "#{name} is on #{Autogenesis.Announce.long_date(day)}, and that day is called off – pick another."

        true ->
          nil
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # A MATCHED upsert that moves a fill to a DIFFERENT item is a fill arriving
  # there, so it is counted against that item with the mover's own old rows
  # left out (doctrine test, Sep 30 2026: switching to a full shift used to
  # overfill it, because only the insert branch was checked). An update that
  # keeps its item, or carries no item key at all, is never refused here.
  defp quota_full_on_move?(state, source, fills, matched, record) when is_map(record) do
    matched = Enum.filter(matched, &is_map/1)
    ast = get_in(state, ["$context", "ast"]) || get_in(state, ["$context", :ast])

    with [_ | _] <- matched,
         %{via: %{key: key}} <- Autogenesis.Claims.quota_spec(ast, source),
         new when new != "" <- to_string(Map.get(record, key) || ""),
         true <- Enum.all?(matched, &(to_string(Map.get(&1, key) || "") != new)) do
      quota_full?(state, source, Enum.reject(fills, &(&1 in matched)), record)
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  defp quota_full_on_move?(_state, _source, _fills, _matched, _record), do: false

  # The refusal. An author-supplied "conflict_message" still wins (a host who
  # wrote one meant it for exactly this moment); the default NAMES the thing,
  # because "that one was just taken" reads as a bug when the row is simply
  # full.
  # A called-off day says so in the platform's words: the page's
  # conflict_message is about a full item, not a day that is off.
  defp quota_effects(action, state, effects, source, record) do
    msg =
      case closed_item_message(state, source, record) do
        nil ->
          default =
            case quota_label(state, source, record) do
              "" -> "That one is fully covered – pick another."
              name -> "#{name} is fully covered – pick another."
            end

          inject_state_into_string(action["conflict_message"] || default, state, action["payload"])

        closed ->
          closed
      end

    [{:toast, msg, "warning"} | effects]
  end

  defp quota_label(state, source, record) do
    ast = get_in(state, ["$context", "ast"]) || get_in(state, ["$context", :ast])

    case Autogenesis.Claims.quota_spec(ast, source) do
      nil -> ""
      spec -> Autogenesis.Claims.item_label(spec, Autogenesis.Claims.item_rows(ast, Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state), state), record)
    end
  rescue
    _ -> ""
  end

  defp conflict_effects(action, state, effects) do
    msg =
      inject_state_into_string(
        action["conflict_message"] || "That one was just taken – pick another.",
        state,
        action["payload"]
      )

    [{:toast, msg, "warning"} | effects]
  end

  defp do_execute(_action, state, effects, depth) when depth > @max_depth do
    Logger.error(
      "ActionExecutor hit maximum recursion depth (#{@max_depth}). Stopping to prevent infinite loop."
    )

    {Map.put(state, "system_error", "Infinite loop detected in actions."), effects}
  end

  # ====================================================================
  # COMPOSITE (recursive — pass depth + 1)
  # ====================================================================

  defp do_execute(%{"type" => "sequence", "steps" => steps} = action, state, effects, depth) do
    Enum.reduce_while(steps || [], {state, effects}, fn step, {acc_state, acc_effects} ->
      if Map.get(acc_state, @halt_key) do
        # A prior step rejected (unique_by conflict) — skip the rest.
        {:halt, {acc_state, acc_effects}}
      else
        # A step is normally an inline action MAP, but may also be a bare STRING
        # naming another action to run (like a dispatch case / on_mount entry).
        # run_step resolves both — and skips anything else — so a named-ref step
        # runs the referenced action instead of crashing Map.put_new/2 with
        # "expected a map, got: ...".
        {:cont, run_step(step, acc_state, acc_effects, depth, action["payload"])}
      end
    end)
  end

  # Either branch may be left out (the shape validator requires only the
  # condition): a missing branch does nothing. Requiring both here made a
  # valid "if paid, also …" step with no on_false a silent no-op – found
  # writing the auction's paid fix (MANUAL-LIFECYCLE-AUDIT F41).
  defp do_execute(
         %{
           "type" => "conditional",
           "condition" => cond_expr
         } = action,
         state,
         effects,
         depth
       ) do
    true_acts = action["on_true"]
    false_acts = action["on_false"]
    resolved = Autogenesis.ActionExecutor.Eval.inject_for_expression(cond_expr, state, action["payload"])
    branch = if Autogenesis.ActionExecutor.Eval.evaluate_condition(resolved), do: true_acts, else: false_acts

    Enum.reduce_while(branch || [], {state, effects}, fn step, {acc_state, acc_effects} ->
      if Map.get(acc_state, @halt_key) do
        {:halt, {acc_state, acc_effects}}
      else
        # A step is normally an inline action MAP, but may also be a bare STRING
        # naming another action to run (like a dispatch case / on_mount entry).
        # run_step resolves both — and skips anything else — so a named-ref step
        # runs the referenced action instead of crashing Map.put_new/2 with
        # "expected a map, got: ...".
        {:cont, run_step(step, acc_state, acc_effects, depth, action["payload"])}
      end
    end)
  end

  # dispatch — N-way value routing (the generalization of `conditional`). Resolve
  # "on" to a key, run the matching entry in "cases" (else "default"). A case may
  # be a NAMED action_id (looked up in the AST's actions) OR an inline list of
  # steps. This is how value-driven logic works without a chain of conditionals —
  # e.g. a calculator's "=" routing on $state.operator to per-op actions:
  #   {"type":"dispatch","on":"$state.operator","cases":{
  #     "+":"equals_add","−":"equals_sub","×":"equals_mul","÷":"equals_div"}}
  defp do_execute(
         %{"type" => "dispatch", "on" => on, "cases" => cases} = action,
         state,
         effects,
         depth
       )
       when is_map(cases) do
    key = on |> Autogenesis.ActionExecutor.Values.resolve_action_value(state, action["payload"]) |> dispatch_key()
    chosen = Map.get(cases, key, action["default"])
    run_dispatch_branch(chosen, state, effects, depth, action["payload"])
  end

  # Branch = a named action_id (resolve from the AST and run it)…
  defp run_dispatch_branch(action_id, state, effects, depth, payload) when is_binary(action_id) do
    case Map.get(dispatch_actions(state), action_id) do
      def_map when is_map(def_map) ->
        do_execute(Map.put(def_map, "payload", payload), state, effects, depth + 1)

      _ ->
        {state, effects}
    end
  end

  # …or an inline list of steps (like a conditional branch).
  defp run_dispatch_branch(steps, state, effects, depth, payload) when is_list(steps) do
    Enum.reduce_while(steps, {state, effects}, fn step, {acc_state, acc_effects} ->
      if Map.get(acc_state, @halt_key) do
        {:halt, {acc_state, acc_effects}}
      else
        {:cont, do_execute(Map.put(step, "payload", payload), acc_state, acc_effects, depth + 1)}
      end
    end)
  end

  defp run_dispatch_branch(_none, state, effects, _depth, _payload), do: {state, effects}

  defp dispatch_actions(state) do
    ctx = Map.get(state, "$context", %{})
    ast = Map.get(ctx, "ast") || Map.get(ctx, :ast)
    if is_map(ast), do: Map.get(ast, "actions") || %{}, else: %{}
  end

  # A step of a `sequence` or a `conditional` branch is normally an inline action
  # MAP, but — exactly like a `dispatch` case and an `on_mount` entry — it may
  # also be a bare STRING naming another action to run (resolved from the AST's
  # actions). Handling both here is what lets "run these named actions in order,
  # then toast" work, and it stops a string step from reaching Map.put_new/2 and
  # crashing the StateServer updater with `expected a map, got: "<action_id>"`.
  # An unresolvable name — or any value that is neither map nor string — is
  # skipped, never fatal. @max_depth bounds any accidental reference cycle.
  defp run_step(step, state, effects, depth, payload) when is_map(step) do
    # put_new (not put): a step that already carries its OWN payload keeps it.
    guarded_step(Map.put_new(step, "payload", payload), state, effects, depth)
  end

  defp run_step(step, state, effects, depth, payload) when is_binary(step) do
    case Map.get(dispatch_actions(state), step) do
      def_map when is_map(def_map) ->
        guarded_step(Map.put(def_map, "payload", payload), state, effects, depth)

      _ ->
        {state, effects}
    end
  end

  # A raising step HALTS the sequence and keeps everything earlier steps did,
  # instead of throwing the whole run away.
  #
  # This is the one place the executor's "pure function" story breaks: the
  # collection_* clauses write to Postgres the moment they run, but app state is
  # persisted by StateServer only AFTER execute/3 returns — and that handler
  # rescues, logs, and skips Store.put entirely. So a raise anywhere later in a
  # sequence discarded state that a COMMITTED row depended on:
  #
  #   [ collection_insert "orders",          <- row is in the DB, permanently
  #     update_state "stock" (decrement),    <- in memory only
  #     …something that raises… ]            <- Store.put never runs
  #
  # leaving the order recorded and the stock never decremented, with nothing to
  # recompute it. The collection CACHE half self-heals (every later mutation
  # re-reads via load_collection), but the plain-state half is simply gone.
  #
  # Rescuing here restores the invariant that matters — if a durable write
  # happened, the state that went with it persists — and halting means the
  # sequence stops at the failure rather than running its remaining steps over
  # state the raiser may have half-updated. Same posture as the rest of the
  # module: unknown action → no-op, derivation error → keep the old value,
  # provider error → keep the previous data. Degrade, never lose.
  #
  # @halt_key is set, so the enclosing sequence/conditional/dispatch stops on the
  # next iteration through the checks that already exist.
  defp guarded_step(action, state, effects, depth) do
    do_execute(action, state, effects, depth + 1)
  rescue
    e ->
      Logger.error(
        "Action step #{inspect(action["type"])} raised: #{Exception.message(e)}\n" <>
          Exception.format_stacktrace(__STACKTRACE__)
      )

      {Map.put(state, @halt_key, true),
       effects ++ [{:toast, "Something went wrong partway through that.", "danger"}]}
  end

  defp run_step(_step, state, effects, _depth, _payload), do: {state, effects}

  # Normalize a resolved "on" value to a string key matching the JSON cases map.
  defp dispatch_key(v) when is_binary(v), do: v
  defp dispatch_key(nil), do: ""
  defp dispatch_key(v) when is_integer(v), do: Integer.to_string(v)

  defp dispatch_key(v) when is_float(v),
    do: if(v == trunc(v), do: Integer.to_string(trunc(v)), else: to_string(v))

  defp dispatch_key(v), do: to_string(v)

  # ====================================================================
  # STATE MUTATIONS
  # ====================================================================

  defp do_execute(
         %{"type" => "update_state", "target" => t, "value_source" => s} = action,
         state,
         effects,
         _depth
       ) do
    {put_target(state, t, Autogenesis.ActionExecutor.Values.resolve_action_value(s, state, action["payload"])), effects}
  end

  defp do_execute(
         %{"type" => "update_state", "target" => t, "value" => v} = action,
         state,
         effects,
         _depth
       ) do
    {put_target(state, t, Autogenesis.ActionExecutor.Values.resolve_action_value(v, state, action["payload"])), effects}
  end

  defp do_execute(%{"type" => "toggle_boolean", "target" => t}, state, effects, _depth) do
    {put_target(state, t, !Autogenesis.ActionExecutor.Eval.truthy(get_target(state, t))), effects}
  end

  # DOTTED TARGETS write the NESTED field. Models write target
  # "active_q.revealed" expecting a nested update; a flat Map.put created a
  # junk top-level key named "active_q.revealed" that no read ever saw (reads
  # go through deep_get) — the silent dead-write class. "$local."-prefixed
  # targets keep the flat key: split_local_writes depends on it. A "$state."
  # prefix is stripped first (see the clause below) — it was the same silent
  # dead-write class wearing the one prefix that looks most correct.
  def put_target(state, t, val) when is_binary(t) do
    cond do
      # A "$state."-PREFIXED TARGET IS THE BARE PATH. The doctrine says a bare
      # target writes $state, so "$state.x" is the wrong-but-obvious spelling —
      # and until this clause it fell to the `$` branch below and wrote a FLAT
      # junk key named "$state.x". Nothing ever reads that: every reader
      # resolves "$state.x" by stripping the prefix and deep_get-ing ["x"], so
      # the write was total and silent. AstRepair's own synthesize_editinline_
      # saves emitted exactly this target, which is how an EditInline using the
      # documented `bind` self-save form got a working pencil, a working editor,
      # and a value that snapped back on every submit.
      String.starts_with?(t, "$state.") ->
        put_target(state, String.replace_prefix(t, "$state.", ""), val)

      # Other "$" roots stay FLAT on purpose: "$local.x" must survive as a flat
      # key so split_local_writes/1 can peel it off for the client.
      String.starts_with?(t, "$") ->
        Map.put(state, t, val)

      String.contains?(t, ".") ->
        [root | rest] = String.split(t, ".")
        Map.put(state, root, deep_put(Map.get(state, root), rest, val))

      true ->
        Map.put(state, t, val)
    end
  end

  def put_target(state, t, val), do: Map.put(state, t, val)

  defp deep_put(_curr, [], val), do: val

  defp deep_put(curr, [k | rest], val) do
    base = if is_map(curr), do: curr, else: %{}
    Map.put(base, k, deep_put(Map.get(base, k), rest, val))
  end

  # READS MOVE WITH WRITES. put_target/3 now resolves a "$state." prefix to the
  # bare path; if these did not, an increment_number on "$state.count" would
  # write nested and read flat, resetting to the default on every tap — worse
  # than being consistently broken, which is the trap the note below already
  # calls out.
  defp get_target(state, "$state." <> path), do: get_target(state, path)

  defp get_target(state, t) when is_binary(t) do
    if not String.starts_with?(t, "$") and String.contains?(t, ".") do
      Autogenesis.ActionExecutor.Eval.deep_get(state, String.split(t, "."))
    else
      Map.get(state, t, false)
    end
  end

  defp get_target(state, t), do: Map.get(state, t, false)

  # Same dotted/`$` awareness, honouring the CALLER'S default. The 2-arity
  # clause above defaults to `false` for toggle_boolean's benefit, which is the
  # wrong empty for an array read ([]) or a string read ("").
  #
  # WHY EVERY MUTATOR NOW ROUTES THROUGH THIS PAIR: put_target/3 exists to fix
  # the silent dead-write class its own comment describes — a dotted target
  # written flat, so `Map.put(state, "stats.count", 1)` makes a junk top-level
  # key and every read (which goes through deep_get) sees nothing. But only
  # four of the ~40 mutating actions used it, so the exact bug it was written
  # to kill still applied to increment_number, clear_state, set_timestamp,
  # date_add, set_random, cast_number, object_update and every array op. A
  # target that works on update_state and silently does nothing on
  # increment_number is not a contract any model can learn.
  #
  # Reads had to move with writes: fixing one alone would write nested and read
  # flat, which is worse than being consistently broken.
  defp get_target(state, "$state." <> path, default), do: get_target(state, path, default)

  defp get_target(state, t, default) when is_binary(t) do
    if not String.starts_with?(t, "$") and String.contains?(t, ".") do
      case Autogenesis.ActionExecutor.Eval.deep_get(state, String.split(t, ".")) do
        nil -> default
        "" -> default
        found -> found
      end
    else
      Map.get(state, t, default)
    end
  end

  defp get_target(state, t, default), do: Map.get(state, t, default)

  # The step ("amount", with "by" as an alias) defaults to 1 and is RESOLVED —
  # a literal number, "$local.elapsed", "$state.step_size" or an
  # "$action_payload" read all work. Optional min/max clamp the result (bounded
  # cursors — e.g. lesson_num between 1 and $state.total_lessons), so next/prev
  # can't run off the ends. min/max may be literals or state bindings.
  #
  # "by" + resolution exist for CONSISTENCY: array_increment_field,
  # collection_increment_field and array_apply_field all read a RESOLVED "by",
  # and spend reads a resolved "cost"/"amount" — so the model reasonably wrote
  # {"type":"increment_number","by":"$local.elapsed"} to bank a stopwatch
  # segment. This clause read only a RAW "amount": the "by" was silently
  # ignored, the default 1 applied, and every banked segment came out as one
  # second — wrong numbers with no error anywhere, on a real build. A binding
  # in "amount" was equally broken (numeric("$local.elapsed") -> 0). One delta
  # vocabulary, resolved everywhere, is the contract a model can actually learn.
  defp do_execute(%{"type" => "increment_number", "target" => t} = action, state, effects, _depth) do
    step =
      Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["amount"] || action["by"] || 1, state, action["payload"]))

    v = Autogenesis.ActionExecutor.Eval.numeric(get_target(state, t, 0)) + step
    v = wrap_cursor(v, action, state)
    {put_target(state, t, clamp_cursor(v, action, state)), effects}
  end

  defp do_execute(%{"type" => "decrement_number", "target" => t} = action, state, effects, _depth) do
    step =
      Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["amount"] || action["by"] || 1, state, action["payload"]))

    v = Autogenesis.ActionExecutor.Eval.numeric(get_target(state, t, 0)) - step
    v = wrap_cursor(v, action, state)
    {put_target(state, t, clamp_cursor(v, action, state)), effects}
  end

  # spend — GUARDED decrement for point economies (reward stores, allowances,
  # credits, in-app currency). If the `target` balance can cover `cost`, subtract
  # it; otherwise leave the balance untouched (never goes negative), toast the
  # shortfall, and set the halt flag so the ENCLOSING SEQUENCE stops — the steps
  # after the spend (record the claim, celebrate, notify) run ONLY when the
  # purchase actually went through. This mirrors the unique_by claim-halt pattern
  # and is the safe, atomic way to model "buy / redeem / claim". `cost` may be a
  # literal or a state/payload binding (also accepts "amount"); defaults to 1.
  # spend — PER-MEMBER mode: when a "match_key" (+ "field") is given, the guarded
  # balance is a numeric field on the MATCHED item of the target ARRAY (e.g. one
  # kid's points in a members[] bank), not a scalar pool. Same guarantee: refuse
  # + toast + halt the sequence when that member can't afford it, never go
  # negative. This clause must precede the scalar one (it also matches "target").
  defp do_execute(
         %{"type" => "spend", "target" => t, "match_key" => key, "field" => field} = action,
         state,
         effects,
         _depth
       ) do
    cost =
      Autogenesis.ActionExecutor.Eval.numeric(
        Autogenesis.ActionExecutor.Values.resolve_action_value(action["cost"] || action["amount"] || 1, state, action["payload"])
      )

    match_val = Autogenesis.ActionExecutor.Values.resolve_action_value(action["match_value"], state, action["payload"])
    list = get_target(state, t, [])

    current =
      case Enum.find(list, fn i -> is_map(i) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(i, key)) == Autogenesis.ActionExecutor.Derivations.scalar(match_val) end) do
        nil -> 0
        i -> Autogenesis.ActionExecutor.Eval.numeric(Map.get(i, field, 0))
      end

    if current >= cost do
      new_list =
        Enum.map(list, fn item ->
          if is_map(item) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(item, key)) == Autogenesis.ActionExecutor.Derivations.scalar(match_val) do
            Map.put(item, field, Autogenesis.ActionExecutor.Eval.numeric(Map.get(item, field, 0)) - cost)
          else
            item
          end
        end)

      {put_target(state, t, new_list), effects}
    else
      short = cost - current

      msg =
        case action["insufficient_message"] do
          m when is_binary(m) -> inject_state_into_string(m, state, action["payload"])
          _ -> "Not enough – need #{format_field_value(short)} more."
        end

      {Map.put(state, @halt_key, true), [{:toast, msg, "warning"} | effects]}
    end
  end

  defp do_execute(%{"type" => "spend", "target" => t} = action, state, effects, _depth) do
    cost =
      Autogenesis.ActionExecutor.Eval.numeric(
        Autogenesis.ActionExecutor.Values.resolve_action_value(action["cost"] || action["amount"] || 1, state, action["payload"])
      )

    balance = Autogenesis.ActionExecutor.Eval.numeric(get_target(state, t, 0))

    if balance >= cost do
      {put_target(state, t, balance - cost), effects}
    else
      short = cost - balance

      msg =
        case action["insufficient_message"] do
          m when is_binary(m) -> inject_state_into_string(m, state, action["payload"])
          _ -> "Need #{format_field_value(short)} more."
        end

      {Map.put(state, @halt_key, true), [{:toast, msg, "warning"} | effects]}
    end
  end

  defp clamp_cursor(v, action, state) do
    v =
      case action["min"] do
        nil -> v
        m -> max(v, Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(m, state, action["payload"])))
      end

    case action["max"] do
      nil -> v
      m -> min(v, Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(m, state, action["payload"])))
    end
  end

  # "wrap_at" — MODULAR wrap for rotating cursors (turn order, round-robin
  # assignment, carousel index): the result is folded into [0, wrap_at) with a
  # FLOORED modulo, so a decrement past 0 wraps to the TOP (wrap_at - 1), not
  # to a negative. This is the ergonomic spelling of "whose turn is it" —
  # {"type":"increment_number","target":"turn","wrap_at":"$state.player_count"}
  # — which previously needed a modulo compute nothing could evaluate.
  # wrap_at may be a literal or a state/payload binding; a wrap of 0 or less
  # (empty roster, unresolved binding) leaves the value untouched rather than
  # zeroing a real counter. Applied BEFORE min/max clamping, so combining the
  # two keeps clamp as the outer authority (same "the AST may narrow, never
  # widen" posture as the timer caps).
  defp wrap_cursor(v, action, state) do
    case action["wrap_at"] do
      nil ->
        v

      w ->
        wrap = Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(w, state, action["payload"]))

        cond do
          not is_number(wrap) or wrap <= 0 -> v
          is_integer(v) and wrap == trunc(wrap) -> Integer.mod(v, trunc(wrap))
          true -> v - Float.floor(v / wrap) * wrap
        end
    end
  end

  defp do_execute(%{"type" => "clear_state", "target" => t}, state, effects, _depth) do
    {put_target(state, t, nil), effects}
  end

  defp do_execute(
         %{"type" => "cast_number", "target" => t, "value_source" => s} = action,
         state,
         effects,
         _depth
       ) do
    raw_val = Autogenesis.ActionExecutor.Values.resolve_action_value(s, state, action["payload"])

    parsed_val =
      case Float.parse(Autogenesis.ActionExecutor.Derivations.scalar(raw_val)) do
        {num, _} -> if trunc(num) == num, do: trunc(num), else: num
        :error -> 0
      end

    {put_target(state, t, parsed_val), effects}
  end

  defp do_execute(%{"type" => "set_timestamp", "target" => t}, state, effects, _depth) do
    # Human-readable stamp → caller wall clock (a "checked in at 8:02pm" that
    # reads 01:02 was a bug report waiting to happen).
    timestamp = DateTime.utc_now() |> Autogenesis.ActionExecutor.Dates.shift_local() |> Calendar.strftime("%Y-%m-%d %H:%M")
    {put_target(state, t, timestamp), effects}
  end

  # date_add — WRITE-time date arithmetic: target = "from" (an ISO datetime or
  # date, default: now) shifted by weeks/days/hours/minutes (each optional,
  # resolved, may be negative). Emits ISO-8601, so relative_time, Countdown,
  # date_diff and Calendar all read the result directly. The write-side
  # complement of the read-side date tools — "due next week", "snooze to
  # tomorrow", "3 days before the event".
  defp do_execute(%{"type" => "date_add", "target" => t} = action, state, effects, _depth) do
    from =
      case Autogenesis.ActionExecutor.Values.resolve_action_value(action["from"], state, action["payload"]) do
        v when is_binary(v) and v != "" -> Autogenesis.ActionExecutor.Derivations.parse_datetime(v) || DateTime.utc_now()
        _ -> DateTime.utc_now()
      end

    amount = fn key ->
      case action[key] do
        nil -> 0
        v -> v |> then(&Autogenesis.ActionExecutor.Values.resolve_action_value(&1, state, action["payload"])) |> Autogenesis.ActionExecutor.Eval.numeric()
      end
    end

    shift_seconds =
      trunc(
        amount.("weeks") * 604_800 +
          amount.("days") * 86_400 +
          amount.("hours") * 3_600 +
          amount.("minutes") * 60
      )

    result = from |> DateTime.add(shift_seconds, :second) |> DateTime.to_iso8601()
    {put_target(state, t, result), effects}
  end

  # date_diff — WRITE-time distance between two datetimes: target = whole units
  # from "from_date" to "to" (each a resolved path or ISO literal; "to" defaults
  # to now). unit: seconds | minutes | hours | days (default) | weeks. Negative
  # when "to" is before "from_date"; an unparseable side yields 0 so a missing
  # stamp degrades to zero rather than corrupting a record.
  #
  # This is the ACTION twin of the date_diff DERIVATION, and the distinction is
  # load-bearing: the derivation recomputes AFTER each dispatch, so an action
  # that reads a date_diff derived key mid-sequence sees the PREVIOUS dispatch's
  # value — the exact bug behind every stopwatch that logged 0. Durable
  # duration math ("the walk just ended — how long was it?") must happen HERE,
  # at dispatch time, inside the sequence that records it. The canonical timed-
  # session pattern (see TIMING THINGS in the doctrine): start stamps $now into
  # a $local key; end runs date_diff → array_push/collection_insert → clear.
  defp do_execute(%{"type" => "date_diff", "target" => t} = action, state, effects, _depth) do
    payload = action["payload"]

    from =
      Autogenesis.ActionExecutor.Derivations.parse_datetime(Autogenesis.ActionExecutor.Values.resolve_action_value(action["from_date"] || action["from"], state, payload))

    to =
      case action["to"] do
        nil -> DateTime.utc_now()
        v -> Autogenesis.ActionExecutor.Derivations.parse_datetime(Autogenesis.ActionExecutor.Values.resolve_action_value(v, state, payload))
      end

    value =
      if is_nil(from) or is_nil(to) do
        0
      else
        secs = DateTime.diff(to, from, :second)

        case action["unit"] do
          "seconds" -> secs
          "minutes" -> div(secs, 60)
          "hours" -> div(secs, 3600)
          "weeks" -> div(secs, 604_800)
          _ -> div(secs, 86_400)
        end
      end

    {put_target(state, t, value), effects}
  end

  defp do_execute(%{"type" => "set_random", "target" => t} = action, state, effects, _depth) do
    min = action["min"] |> Autogenesis.ActionExecutor.Eval.numeric() |> trunc()
    max = action["max"] |> Autogenesis.ActionExecutor.Eval.numeric() |> trunc()
    {lo, hi} = if min <= max, do: {min, max}, else: {max, min}
    {put_target(state, t, Enum.random(lo..hi)), effects}
  end

  # ====================================================================
  # STRING OPERATIONS
  # ====================================================================

  defp do_execute(
         %{"type" => "append_string", "target" => t, "value_source" => s} = action,
         state,
         effects,
         _depth
       ) do
    current = get_target(state, t, "")
    val = Autogenesis.ActionExecutor.Values.resolve_action_value(s, state, action["payload"])
    {put_target(state, t, "#{current}#{val}"), effects}
  end

  defp do_execute(
         %{"type" => "format_string", "target" => t, "template" => template} = action,
         state,
         effects,
         _depth
       ) do
    {put_target(state, t, interpolate(template, action, state)), effects}
  end

  # ====================================================================
  # STRING INTERPOLATION — shared by EVERY action that takes a template.
  #
  # Two styles, both supported everywhere:
  #   • "$state.x" / "$local.x" / "$action_payload.x" tokens
  #   • "{key}" placeholders filled from a "fields" map
  #       {"template":"{expr} = {r}","fields":{"expr":"$state.expression",…}}
  #
  # The {field} form is what the generator naturally emits. format_string
  # learned that the hard way and grew the fields branch; llm_prompt and
  # ai_extract sat one clause away and never did — so an allergy checker built
  # exactly as the model intended sent the LLM the literal text
  #   "Check if the ingredients {ingredients} contain any of {allergies}"
  # with the user's actual allergies silently dropped, and printed a confident
  # verdict about nothing. It passed every validator: prompt_template and
  # target were both present, and "fields" is simply an unrecognized key.
  #
  # One helper, used by all three, so the convention can no longer be right in
  # one action and inert in its neighbour.
  # ====================================================================
  defp interpolate(template, action, state) when is_binary(template) do
    base = inject_state_into_string(template, state, action["payload"])

    case action["fields"] do
      fields when is_map(fields) ->
        Enum.reduce(fields, base, fn {k, vsrc}, acc ->
          val = Autogenesis.ActionExecutor.Values.resolve_action_value(vsrc, state, action["payload"])
          String.replace(acc, "{#{k}}", format_field_value(val))
        end)

      _ ->
        base
    end
  end

  defp interpolate(template, _action, _state), do: template

  # Stringify a {field} value for format_string: drop the ".0" on whole floats
  # (so a computed 16.0 shows "16"), nil → "".
  defp format_field_value(nil), do: ""

  defp format_field_value(n) when is_float(n) do
    if n == trunc(n), do: Integer.to_string(trunc(n)), else: to_string(n)
  end

  defp format_field_value(v) when is_binary(v), do: v

  # Lists and maps go through the prose stringifier. to_string/1 on a list of
  # binaries RAISES (String.Chars treats it as a charlist), so a {field} bound
  # to any array used to crash the whole action rather than render — the same
  # blind spot text_scalar/1 fixes on the $-path side, one clause over.
  defp format_field_value(v) when is_list(v) or is_map(v), do: Autogenesis.ActionExecutor.Values.text_scalar(v)
  defp format_field_value(v), do: to_string(v)

  # ====================================================================
  # ARITHMETIC
  # ====================================================================

  defp do_execute(
         %{"type" => "compute", "target" => t, "expression" => expr} = action,
         state,
         effects,
         _depth
       ) do
    resolved_expr = Autogenesis.ActionExecutor.Eval.inject_for_expression(expr, state, action["payload"])

    new_state =
      case Autogenesis.ActionExecutor.Eval.eval_arithmetic(resolved_expr) do
        {:ok, result} -> put_target(state, t, sanitize_compute_number(result))
        {:error, _} -> put_target(state, t, "Error")
      end

    {new_state, effects}
  end

  # Divide-by-zero guard: "done / total * 100" on an EMPTY app makes total 0, and
  # float division yields NaN / ±Infinity, which render as literal "NaN"/"Infinity"
  # in a StatCard or ProgressBar (project-tracker, momentum). Collapse any
  # non-finite float to 0 — the honest "nothing yet" value for a percentage/ratio.
  def sanitize_compute_number(n) when is_float(n) do
    cond do
      # NaN is the only value not equal to itself.
      n != n -> 0
      n > 1.7976931348623157e308 -> 0
      n < -1.7976931348623157e308 -> 0
      true -> n
    end
  end

  def sanitize_compute_number(n), do: n

  # ====================================================================
  # ARRAY OPERATIONS
  # ====================================================================

  defp do_execute(
         %{"type" => "array_push", "target" => t, "value_source" => s} = action,
         state,
         effects,
         _depth
       ) do
    val = Autogenesis.ActionExecutor.Values.resolve_action_value(s, state, action["payload"])
    existing = get_target(state, t, [])

    # CLAIM-IF-FREE (same contract as collection_insert's unique_by): reject
    # when an existing row already holds this record's value for the field,
    # toast the loser, keep their draft, and skip the rest of the sequence.
    conflict_field = action["unique_by"]

    cond do
      is_binary(conflict_field) and conflict_field != "" and
          unique_conflict?(existing, conflict_field, val) ->
        {Map.put(state, @halt_key, true), conflict_effects(action, state, effects)}

      # The pointer's quota, for a fills list kept in $state rather than a
      # collection (the same guard, the same halt).
      quota_full?(state, to_string(t), existing, val) ->
        {Map.put(state, @halt_key, true),
         quota_effects(action, state, effects, to_string(t), val)}

      true ->
        list = merge_or_append(existing, stamp_author(val, state), action)

        # Optional RING BUFFER: "max_length" keeps only the newest N entries, so
        # history/log arrays appended by schedules or triggers can't grow the
        # synced state blob without bound.
        list =
          case action["max_length"] do
            n when is_integer(n) and n > 0 and length(list) > n -> Enum.take(list, -n)
            _ -> list
          end

        state = put_target(state, t, list)
        new_state = Autogenesis.ActionExecutor.Derivations.clear_binds(state, action["clear_bind"])

        # "toast" means here what it means on array_add and collection_insert.
        # Twenty-three exemplar actions (every shell's add among them) carried
        # one on an array_push, and the reply went back with no effect at all –
        # the host added a course and nothing said so. Found by the contract
        # fixtures (Oct 1 2026), the first test to hold a real reply to what
        # the app shows.
        {new_state, Autogenesis.ActionExecutor.Derivations.add_toast_effect(effects, action["toast"], new_state, action["payload"])}
    end
  end

  # "merge_on": "<field>" – A BAG, NOT A RECEIPT. A row whose field already
  # holds this value takes the new row's count ("merge_add", default "qty")
  # instead of a second line: three taps on Cider donuts are "3 ×", not three
  # "1 ×" lines carried into the order and the host's list (WALK-LOG
  # Journey 40, Found broken 4). Without it, a push appends as always.
  defp merge_or_append(existing, val, action) do
    on = action["merge_on"]
    add = to_string(action["merge_add"] || "qty")
    key = is_map(val) && is_binary(on) && Map.get(val, on)

    idx =
      if key not in [nil, false, ""],
        do: Enum.find_index(existing, &(is_map(&1) and Map.get(&1, on) == key))

    case idx do
      i when is_integer(i) ->
        List.update_at(existing, i, fn row ->
          Map.put(row, add, number_or(Map.get(row, add), 1) + number_or(Map.get(val, add), 1))
        end)

      _ ->
        existing ++ [val]
    end
  end

  defp number_or(n, _d) when is_number(n), do: n

  defp number_or(s, d) when is_binary(s) do
    case Float.parse(s) do
      {f, ""} -> if f == trunc(f), do: trunc(f), else: f
      _ -> d
    end
  end

  defp number_or(_, d), do: d

  # array_add: the batteries-included "add a row". Pushes value_source into a
  # $state array with an auto-generated id (so a FormCard can fire its whole field
  # map as $action_payload and it just becomes the row), optionally stamps
  # created_by/created_at ("attribute": true), clears the form's $local binds
  # ("clear_bind" accepts a string OR a list), toasts, and navigates ("then").
  # Collapses the add-item TRIAD (inputs + push + per-field manual clears + toast
  # + navigate) — pair it with the FormCard component.
  #
  #   {"type":"array_add","target":"expenses","value_source":"$action_payload",
  #    "attribute":true,"toast":"Added 💸","then":"overview"}
  #
  # DEFAULTS: fields the FORM doesn't collect but every new row needs — status
  # flags, counters, timestamps ("done":false, "streak":0, "at":"$now"). Declared
  # once here (resolved against state, so "$now"/bindings work) and merged UNDER
  # the payload, so a user-entered value always wins. This is what lets a FormCard
  # (which only carries input fields) still produce a complete row.
  #   {"type":"array_add","target":"chores","value_source":"$action_payload",
  #    "defaults":{"done":false,"at":"$now"},"toast":"Added","then":"chores"}
  defp do_execute(%{"type" => "array_add", "target" => t, "value_source" => s} = action, state, effects, _depth) do
    payload =
      case Autogenesis.ActionExecutor.Values.resolve_action_value(s, state, action["payload"]) do
        m when is_map(m) -> m
        _ -> %{}
      end

    defaults =
      case Autogenesis.ActionExecutor.Values.resolve_action_value(action["defaults"], state, action["payload"]) do
        m when is_map(m) -> m
        _ -> %{}
      end

    record = merge_row_defaults(payload, defaults)

    id_field = to_string(action["id_field"] || "id")

    record =
      if Map.has_key?(record, id_field),
        do: record,
        else: Map.put(record, id_field, Ecto.UUID.generate())

    # Unconditional now — see stamp_author/2. "attribute": true stays legal and
    # is simply redundant; a prop in 3 corpus sites is not worth breaking.
    record = stamp_author(record, state)

    list = if is_list(get_target(state, t, nil)), do: get_target(state, t, nil), else: []

    if quota_full?(state, to_string(t), list, record) do
      # The pointer's quota again. array_add is the batteries-included add, so a
      # bring list built with it gets the guard without declaring anything.
      {Map.put(state, @halt_key, true),
       quota_effects(action, state, effects, to_string(t), record)}
    else
      state = put_target(state, t, list ++ [record])
      state = Autogenesis.ActionExecutor.Derivations.clear_binds(state, action["clear_bind"] || action["clear_binds"])

      effects =
        effects
        |> Autogenesis.ActionExecutor.Derivations.add_toast_effect(action["toast"], state, action["payload"])
        |> Autogenesis.ActionExecutor.Derivations.add_navigate_effect(action["then"])

      {state, effects}
    end
  end

  # array_upsert: insert a row, OR replace (merge into) the existing $state-array
  # row the match addresses. The one-action one-per-person primitive for baked
  # $state arrays — picks, votes, a user's profile row.
  #
  # TWO WAYS TO ADDRESS THE ROW, exactly as collection_upsert has them:
  #   match_key + match_value — one field against one resolved value;
  #   "match" — a MAP of field => value, ALL of which must hold. This is the
  #   one-per-person-per-thing shape, and the only one that is safe when the
  #   row carries identity: {"slot":"$action_payload.slot",
  #                          "member":"$context.caller_id"}. The caller half is
  #   resolved SERVER-side, so a client cannot address someone else's row.
  #   seed_match_fields/3 backfills the matched fields into an inserted record,
  #   so the next upsert finds what this one wrote.
  #
  # There is NO string composition in a value slot — "$context.caller_id-$x" is
  # not a composite, it is one unresolvable path (it resolves to nil, which
  # matches whatever holds nil). The compound match is what that spelling was
  # reaching for; three places in this codebase recommended the string form
  # before anyone ran it. On replace the existing row's id is kept; on insert
  # an id is generated.
  defp do_execute(
         %{
           "type" => "array_upsert",
           "target" => t,
           "match" => m,
           "value_source" => s
         } = action,
         state,
         effects,
         _depth
       )
       when is_map(m),
       do: do_array_upsert(action, t, s, state, effects)

  defp do_execute(
         %{
           "type" => "array_upsert",
           "target" => t,
           "match_value" => _mv,
           "value_source" => s
         } = action,
         state,
         effects,
         _depth
       ),
       do: do_array_upsert(action, t, s, state, effects)

  defp do_array_upsert(action, t, s, state, effects) do
    list = get_target(state, t, []) |> List.wrap()
    matches = Autogenesis.ActionExecutor.Eval.row_matcher(action, state)
    record = Autogenesis.ActionExecutor.Values.resolve_action_value(s, state, action["payload"])

    exists = Enum.any?(list, matches)

    # THE QUOTA, for the $state twin of collection_upsert. The INSERT branch
    # adds a fill; a matched upsert that MOVES a fill to another item (a
    # volunteer switching shifts) adds one there too.
    if (not exists and quota_full?(state, to_string(t), list, record)) or
         quota_full_on_move?(state, to_string(t), list, Enum.filter(list, matches), record) do
      {Map.put(state, @halt_key, true),
       quota_effects(action, state, effects, to_string(t), record)}
    else
      do_array_upsert_write(action, t, list, matches, record, exists, state, effects)
    end
  end

  defp do_array_upsert_write(action, t, list, matches, record, exists, state, effects) do
    new_list =
      if exists do
        # An UPDATE keeps the original author. Dropping the stamps off the
        # incoming record also closes the forge: without this, a client that
        # put "created_by" in its own value_source could rewrite whose row it
        # is, which is the exact thing collection_insert's Map.put guards
        # against on the way in.
        record = Map.drop(record, ["created_by", "created_at"])

        Enum.map(list, fn item ->
          if matches.(item), do: Map.merge(item, record), else: item
        end)
      else
        rec = Autogenesis.ActionExecutor.Eval.seed_match_fields(record, action, state)

        rec =
          if is_map(rec) and Map.has_key?(rec, "id"),
            do: rec,
            else: Map.put(rec, "id", Ecto.UUID.generate())

        list ++ [stamp_author(rec, state)]
      end

    state = Autogenesis.ActionExecutor.CollectionOps.maybe_clear_bind(state, action["clear_bind"])
    {put_target(state, t, new_list), effects}
  end

  # Remove rows the match addresses. Honors $context.caller_id / $local /
  # $action_payload, scalar-compared so int vs string ids still match. WITHOUT
  # this, array_remove fell through to comparing against the raw injected
  # action_payload — so a sequence whose button payload was (say) an option id
  # could never dedup by voter_id/caller_id, and one-per-person silently broke
  # (votes/picks piled up). match_value="$action_payload" still works (it
  # resolves to the payload), so existing remove-by-id usages are unchanged.
  #
  # THE MATCH IS THE ENFORCEMENT POINT, and until Sep 2026 that sentence was
  # unsayable about a $state array: the only address was ONE client-supplied
  # value, and "own_only" — which the model does emit here — was read by
  # nothing. So a page whose rows named their owner still let any member remove
  # any row, and the declaration that said otherwise was inert. Both halves the
  # collection ops have are now here too:
  #   "match" — a MAP of field => value, ALL of which must hold, so a row can be
  #   addressed by (thing, caller) with the caller half resolved server-side;
  #   "own_only" — the guard, which drops rows the caller does not own
  #   ("own_field" names the field when it is not the stamped "created_by").
  # Use either; a row that is addressed by its owner cannot be reached by
  # anyone else, and a row that is guarded cannot be removed by anyone else.
  defp do_execute(
         %{"type" => "array_remove", "target" => t, "match" => m} = action,
         state,
         effects,
         _depth
       )
       when is_map(m),
       do: do_array_remove(action, t, state, effects)

  defp do_execute(
         %{"type" => "array_remove", "target" => t, "match_value" => _mv} = action,
         state,
         effects,
         _depth
       ),
       do: do_array_remove(action, t, state, effects)

  # Legacy shape: match a field against the RAW injected payload rather than a
  # resolved value. Shipped builds emit it, so it stays — and it takes the same
  # guard, because "own_only" must mean one thing wherever it is written.
  #
  # match_key is READ, not destructured, and defaults to "id" like everywhere
  # else. Requiring it in the head made it a fourth discriminator between these
  # clauses while ActionShapeValidator's either-or group named three — which
  # capability_parity_test catches, correctly: an author supplying only
  # match_key satisfied nothing and got the logged no-op. Reading it here means
  # the clause set and the declared group are the same three keys, and an
  # array_remove that names a payload and no key removes by id, which is what
  # it was always trying to say.
  defp do_execute(
         %{"type" => "array_remove", "target" => t, "payload" => payload} = action,
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])
    key = action["match_key"] || "id"

    hit? = fn item ->
      if is_map(item), do: Map.get(item, key) == payload, else: item == payload
    end

    drop_rows(action, t, list, hit?, state, effects)
  end

  defp do_array_remove(action, t, state, effects) do
    list = get_target(state, t, [])
    matches = Autogenesis.ActionExecutor.Eval.row_matcher(action, state)
    compound? = is_map(Map.get(action, "match"))

    # SCALAR items match on THEMSELVES (match_key doesn't apply — there is no
    # field to read). Without this, an array of bare ids ("roster": ["u1",
    # "u2"]) was un-removable: the map clause matched nothing, the button
    # tapped, toasted, and removed nobody (shipped: build 434's roommate
    # Remove). Rows-of-maps stay the sanctioned shape, but a working removal
    # beats a silent no-op on the shape the model actually emitted. A COMPOUND
    # match never falls here: a map of fields cannot address a value with none.
    scalar_match = Autogenesis.ActionExecutor.Values.resolve_action_value(action["match_value"], state, action["payload"])

    hit? = fn item ->
      cond do
        is_map(item) -> matches.(item)
        compound? -> false
        true -> Autogenesis.ActionExecutor.Derivations.scalar(item) == Autogenesis.ActionExecutor.Derivations.scalar(scalar_match)
      end
    end

    drop_rows(action, t, list, hit?, state, effects)
  end

  # Shared tail: drop the rows this action both ADDRESSES and OWNS, and say so
  # when it addressed rows it does not own — silence there reads as a broken
  # button, which is why the collection ops have carried this since own_only
  # existed.
  defp drop_rows(action, t, list, hit?, state, effects) do
    guard = Autogenesis.ActionExecutor.Dates.own_guard(action, state)
    kept = Enum.reject(list, fn item -> hit?.(item) and guard.(item) end)
    blocked? = length(kept) == length(list) and Enum.any?(list, hit?)

    {put_target(state, t, kept), Autogenesis.ActionExecutor.Dates.own_blocked_effects(action, effects, blocked?)}
  end

  # Update rows the match addresses. Same two addressing shapes and the same
  # own_only guard as array_remove — an update that rewrites someone else's row
  # is the same hole as a delete that removes it.
  defp do_execute(
         %{
           "type" => "array_update",
           "target" => t,
           "match" => m,
           "update_payload" => updates
         } = action,
         state,
         effects,
         _depth
       )
       when is_map(m),
       do: do_array_update(action, t, updates, state, effects)

  defp do_execute(
         %{
           "type" => "array_update",
           "target" => t,
           "match_value" => _mv,
           "update_payload" => updates
         } = action,
         state,
         effects,
         _depth
       ),
       do: do_array_update(action, t, updates, state, effects)

  defp do_array_update(action, t, updates, state, effects) do
    list = get_target(state, t, [])
    matches = Autogenesis.ActionExecutor.Eval.row_matcher(action, state)
    guard = Autogenesis.ActionExecutor.Dates.own_guard(action, state)

    cond do
      Autogenesis.ActionExecutor.Dates.cas_miss?(action, list, matches) ->
        {Map.put(state, @halt_key, true), conflict_effects(action, state, effects)}

      (refusal = board_refusal(action, t, updates, state, list, matches)) != nil ->
        {Map.put(state, @halt_key, true), [{:toast, board_refusal_message(refusal), "warning"} | effects]}

      true ->
        do_array_update_matched(action, t, updates, state, effects, list, matches, guard)
    end
  end

  # MANUAL-LIFECYCLE-AUDIT F31 — ONE PERSON, HOW MANY SLOTS. A SlotBoard the
  # host gave a `per_person` limit (with a `who_key` identity) refuses a take
  # that would put the caller over it: an update writing the caller into the
  # board's who field on a row they don't already hold. Read off the page at
  # write time, like a claim list's quota (`quota_full?/4`). The hosting team
  # passes, as on every own_only op.
  #
  # And `going_only` (the host's option, Oct 10 2026 – off by default): a
  # take by someone whose answer is not Going is refused, so a full salon's
  # waiting list cannot book the consultations. Returns {:limit, n},
  # :not_going, or nil.
  defp board_refusal(action, t, updates, state, list, matches) do
    ctx = Map.get(state, "$context", %{})
    ast = Map.get(ctx, "ast") || Map.get(ctx, :ast)
    source = t |> to_string() |> String.replace_prefix("$state.", "")
    caller = Autogenesis.ActionExecutor.Derivations.scalar(Map.get(ctx, "caller_id"))

    with false <- Map.get(ctx, "is_owner") == true or Map.get(ctx, "is_host") == true,
         true <- caller != "",
         %{holder_key: who} = spec when is_binary(who) <-
           Enum.find(Autogenesis.Claims.board_specs(ast), &(&1.source == source)),
         resolved when is_map(resolved) <- Autogenesis.ActionExecutor.Values.resolve_action_value(updates, state, action["payload"]),
         true <- Autogenesis.ActionExecutor.Derivations.scalar(Map.get(resolved, who)) == caller do
      mine? = fn r -> is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, who)) == caller end
      held = Enum.count(list, mine?)
      taking = Enum.count(list, &(matches.(&1) and not mine?.(&1)))
      n = spec[:per_person]

      cond do
        taking == 0 -> nil
        spec[:going_only] == true and not going?(ctx, caller) -> :not_going
        is_integer(n) and held + taking > n -> {:limit, n}
        true -> nil
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp going?(ctx, caller) do
    case Map.get(ctx, "build_id") do
      id when is_integer(id) -> match?(%{status: "going"}, Autogenesis.Rsvps.get(id, caller))
      _ -> false
    end
  end

  defp board_refusal_message({:limit, 1}), do: "You already have one booked – cancel it to pick another."
  defp board_refusal_message({:limit, n}), do: "You already have #{n} booked – cancel one to pick another."
  defp board_refusal_message(:not_going), do: "Booking is for people who are going – answer Going first."

  defp do_array_update_matched(action, t, updates, state, effects, list, matches, guard) do
    # Resolve the update payload so it can carry $now / $local / $action_payload
    # (e.g. stamp an item's last_updated with $now). Compare as strings so a
    # string id payload matches a string id field.
    resolved_updates = Autogenesis.ActionExecutor.Values.resolve_action_value(updates, state, action["payload"])

    new_list =
      Enum.map(list, fn item ->
        if matches.(item) and guard.(item),
          do: Map.merge(item, resolved_updates),
          else: item
      end)

    blocked? =
      new_list == list and Enum.any?(list, fn item -> matches.(item) and not guard.(item) end)

    {put_target(state, t, new_list), Autogenesis.ActionExecutor.Dates.own_blocked_effects(action, effects, blocked?)}
  end

  defp do_execute(
         %{"type" => "array_toggle_item", "target" => t, "value_source" => s} = action,
         state,
         effects,
         _depth
       ) do
    val = Autogenesis.ActionExecutor.Values.resolve_action_value(s, state, action["payload"])
    field = action["field"] || "completed"
    list = get_target(state, t, [])

    is_object_list =
      Enum.any?(list, fn
        %{"id" => _} -> true
        _ -> false
      end)

    new_list =
      if is_object_list do
        Enum.map(list, fn
          %{"id" => id} = item when id == val ->
            Map.put(item, field, !Map.get(item, field, false))

          item ->
            item
        end)
      else
        if val in list, do: List.delete(list, val), else: list ++ [val]
      end

    {put_target(state, t, new_list), effects}
  end

  defp do_execute(
         %{"type" => "array_sort", "target" => t, "sort_by" => key, "order" => order},
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])
    sorted = Enum.sort_by(list, fn item -> Map.get(item, key) end)
    final_list = if order == "desc", do: Enum.reverse(sorted), else: sorted
    {put_target(state, t, final_list), effects}
  end

  defp do_execute(%{"type" => "array_clear", "target" => t}, state, effects, _depth) do
    {put_target(state, t, []), effects}
  end

  defp do_execute(
         %{
           "type" => "array_filter_to",
           "source" => s,
           "target" => t,
           "match_key" => key,
           "match_value" => match_val
         } = action,
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)
    resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(match_val, state, action["payload"])

    filtered =
      case Autogenesis.ActionExecutor.Eval.normalize_filter_value(resolved_match) do
        :all ->
          list

        :filter ->
          Enum.filter(list, fn item -> Autogenesis.ActionExecutor.Eval.filter_eq?(Autogenesis.ActionExecutor.Eval.get_field(item, key), resolved_match) end)
      end

    {put_target(state, t, filtered), effects}
  end

  defp do_execute(
         %{"type" => "array_map_to", "target" => t, "set_field" => field, "to_value" => val} =
           action,
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])
    resolved_val = Autogenesis.ActionExecutor.Values.resolve_action_value(val, state, action["payload"])

    new_list =
      Enum.map(list, fn item ->
        if is_map(item), do: Map.put(item, field, resolved_val), else: item
      end)

    {put_target(state, t, new_list), effects}
  end

  # ====================================================================
  # ARRAY AGGREGATIONS
  # ====================================================================

  defp do_execute(
         %{"type" => "array_sum", "target" => t, "source" => s, "field" => field},
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)
    total = Enum.reduce(list, 0, fn item, acc -> acc + Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Eval.get_field(item, field)) end)
    {put_target(state, t, total), effects}
  end

  # array_sum_product: Σ(field_a × field_b) over a line-item array — THE order
  # total (unit price × qty), which no other verb could compute. Source
  # resolves like every aggregation ($state key, "$local.cart", or a literal
  # list — carts live in $local and the executor seeds them). Target may be
  # shared ("revenue") or per-client ("$local.order_total") — the canonical
  # checkout-lite pattern stages the total in $local one step before the
  # array_push that records the order row:
  #   {"type":"array_sum_product","source":"$local.cart","target":"$local.order_total"},
  #   {"type":"array_push","target":"orders","value_source":{...,"total":"$local.order_total"}}
  defp do_execute(
         %{"type" => "array_sum_product", "target" => t, "source" => s} = action,
         state,
         effects,
         _depth
       ) do
    field_a = action["field_a"] || "price"
    field_b = action["field_b"] || "qty"
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)

    total =
      Enum.reduce(list, 0, fn item, acc ->
        acc + Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Eval.get_field(item, field_a)) * Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Eval.get_field(item, field_b))
      end)

    {put_target(state, t, total), effects}
  end

  defp do_execute(
         %{"type" => "array_count", "target" => t, "source" => s},
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)
    {put_target(state, t, length(list)), effects}
  end

  defp do_execute(
         %{"type" => "array_avg", "target" => t, "source" => s, "field" => field},
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)

    avg =
      case list do
        [] ->
          0

        _ ->
          total = Enum.reduce(list, 0, fn item, acc -> acc + Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Eval.get_field(item, field)) end)
          total / length(list)
      end

    {put_target(state, t, avg), effects}
  end

  defp do_execute(
         %{"type" => "array_max", "target" => t, "source" => s, "field" => field},
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)

    result =
      case list do
        [] -> 0
        _ -> list |> Enum.map(fn item -> Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Eval.get_field(item, field)) end) |> Enum.max()
      end

    {put_target(state, t, result), effects}
  end

  defp do_execute(
         %{"type" => "array_min", "target" => t, "source" => s, "field" => field},
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)

    result =
      case list do
        [] -> 0
        _ -> list |> Enum.map(fn item -> Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Eval.get_field(item, field)) end) |> Enum.min()
      end

    {put_target(state, t, result), effects}
  end

  defp do_execute(
         %{
           "type" => "array_count_where",
           "target" => t,
           "source" => s,
           "match_key" => key,
           "match_value" => match_val
         } = action,
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)
    resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(match_val, state, action["payload"])
    count = Enum.count(list, fn item -> Autogenesis.ActionExecutor.Eval.get_field(item, key) == resolved_match end)
    {put_target(state, t, count), effects}
  end

  # array_last / array_first / array_nth — pull ONE element out of a list into a
  # scalar target (optionally narrowed to a single "field" of that element). The
  # read-side complement of array_push: for a history/log array, "last logged"
  # is the last row and "starting" is the first. array_nth takes an "index"
  # (negative counts from the end: -1 = last). Empty/out-of-range → the optional
  # "default" (else nil), so a fresh app shows a placeholder instead of crashing.
  defp do_execute(
         %{"type" => "array_last", "source" => s, "target" => t} = action,
         state,
         effects,
         _depth
       ) do
    {put_target(state, t, Autogenesis.ActionExecutor.Eval.pick_element(Autogenesis.ActionExecutor.Eval.resolve_array(s, state), -1, action, state)), effects}
  end

  defp do_execute(
         %{"type" => "array_first", "source" => s, "target" => t} = action,
         state,
         effects,
         _depth
       ) do
    {put_target(state, t, Autogenesis.ActionExecutor.Eval.pick_element(Autogenesis.ActionExecutor.Eval.resolve_array(s, state), 0, action, state)), effects}
  end

  defp do_execute(
         %{"type" => "array_nth", "source" => s, "target" => t} = action,
         state,
         effects,
         _depth
       ) do
    idx = trunc(Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["index"] || 0, state, action["payload"])))
    {put_target(state, t, Autogenesis.ActionExecutor.Eval.pick_element(Autogenesis.ActionExecutor.Eval.resolve_array(s, state), idx, action, state)), effects}
  end

  # array_delta — signed change of "field" across the last two elements of a list
  # (last minus previous). The one-action "progress" primitive: feed a history/log
  # array and get "+0.8" / "-1.2" for a StatCard trend, a Δ badge, or a message.
  # Writes the numeric delta to "target"; with "direction_target" it also writes
  # "up" | "down" | "flat" there (pairs with StatCard trend_tone / conditional
  # coloring). "abs":true stores the magnitude only. Fewer than two rows → 0 /
  # "flat" (no change yet).
  defp do_execute(
         %{"type" => "array_delta", "source" => s, "target" => t, "field" => field} = action,
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(s, state)

    delta =
      if length(list) >= 2 do
        Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Eval.get_field(Enum.at(list, -1), field)) -
          Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Eval.get_field(Enum.at(list, -2), field))
      else
        0
      end

    dir =
      cond do
        delta > 0 -> "up"
        delta < 0 -> "down"
        true -> "flat"
      end

    stored = if action["abs"] == true, do: abs(delta), else: delta
    state = put_target(state, t, stored)

    state =
      case action["direction_target"] do
        dt when is_binary(dt) and dt != "" -> Map.put(state, dt, dir)
        _ -> state
      end

    {state, effects}
  end

  # array_toggle_field: flip a boolean field on the item matched by key==value.
  # The clean way to express a per-row toggle (e.g. mark done / undone) without
  # needing two separate actions.
  defp do_execute(
         %{
           "type" => "array_toggle_field",
           "target" => t,
           "match_key" => key,
           "match_value" => match_val,
           "field" => field
         } = action,
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])
    resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(match_val, state, action["payload"])

    new_list =
      Enum.map(list, fn item ->
        if is_map(item) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(item, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match) do
          Map.put(item, field, !Autogenesis.ActionExecutor.Eval.truthy(Map.get(item, field)))
        else
          item
        end
      end)

    {put_target(state, t, new_list), effects}
  end

  # array_increment_field: add `by` (default 1) to a numeric field on the matched
  # item — counters, quantities, vote tallies, etc.
  defp do_execute(
         %{
           "type" => "array_increment_field",
           "target" => t,
           "match_key" => key,
           "match_value" => match_val,
           "field" => field
         } = action,
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])
    resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(match_val, state, action["payload"])
    by = Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["by"] || 1, state, action["payload"]))

    new_list =
      Enum.map(list, fn item ->
        if is_map(item) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(item, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match) do
          Map.put(item, field, Autogenesis.ActionExecutor.Eval.numeric(Map.get(item, field, 0)) + by)
        else
          item
        end
      end)

    {put_target(state, t, new_list), effects}
  end

  # array_decrement_field: subtract `by` (default 1) from a numeric field on the
  # matched item — the mirror of array_increment_field for spending points off a
  # balance, drawing down a count, redeeming, etc. `by` may be a literal or binding.
  defp do_execute(
         %{
           "type" => "array_decrement_field",
           "target" => t,
           "match_key" => key,
           "match_value" => match_val,
           "field" => field
         } = action,
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])
    resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(match_val, state, action["payload"])
    by = Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["by"] || 1, state, action["payload"]))

    new_list =
      Enum.map(list, fn item ->
        if is_map(item) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(item, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match) do
          Map.put(item, field, Autogenesis.ActionExecutor.Eval.numeric(Map.get(item, field, 0)) - by)
        else
          item
        end
      end)

    {put_target(state, t, new_list), effects}
  end

  # array_set_all_field: set field=value on EVERY item (optionally only those
  # matching an array_filter-style "where"). The weekly-reset / mark-all primitive:
  # reset all chores to done=false, clear all flags, archive everything, etc.
  defp do_execute(
         %{"type" => "array_set_all_field", "target" => t} = action,
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])
    field = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(action["field"], state, action["payload"]))
    value = Autogenesis.ActionExecutor.Values.resolve_action_value(action["value"], state, action["payload"])

    new_list =
      if field == "" do
        list
      else
        Enum.map(list, fn item ->
          if is_map(item) and Autogenesis.ActionExecutor.Derivations.where_match?(item, action["where"], state),
            do: Map.put(item, field, value),
            else: item
        end)
      end

    {put_target(state, t, new_list), effects}
  end

  # cooldown_gate: SERVER-ENFORCED per-caller rate limit — the "once per period"
  # guard. Put it FIRST in a sequence (like spend): if this caller already fired
  # the same `key` within the `window`, it HALTS the sequence with a toast and
  # the steps after it never run; otherwise it stamps "now" and lets the sequence
  # proceed. The check + stamp are DURABLE (build Store, survive restarts), so
  # "one check-in per day", "vote once per round", "one entry per hour" actually
  # hold — not just as a hidden button. Keyed on (build, key, caller); with no
  # identity/build/window it fails OPEN (never blocks a legit action).
  #
  #   {"type":"cooldown_gate","key":"check_in","window":"1d",
  #    "message":"You already checked in today — see you tomorrow!"}
  defp do_execute(%{"type" => "cooldown_gate"} = action, state, effects, _depth) do
    build_id = Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state)
    caller = get_in(state, ["$context", "caller_id"])
    key = to_string(action["key"] || "action")
    window = Autogenesis.ActionExecutor.Derivations.cooldown_seconds(action["window"])

    cond do
      is_nil(build_id) or is_nil(caller) or window <= 0 ->
        {state, effects}

      true ->
        now = DateTime.utc_now() |> DateTime.to_unix()
        map = Autogenesis.Sandbox.Store.get_raw(build_id, "cooldowns", %{})
        entry_key = "#{key}:#{caller}"

        last =
          case Map.get(map, entry_key) do
            v when is_integer(v) ->
              v

            v when is_binary(v) ->
              case Integer.parse(v) do
                {n, _} -> n
                _ -> nil
              end

            _ ->
              nil
          end

        if is_integer(last) and now - last < window do
          msg =
            case action["message"] do
              m when is_binary(m) and m != "" ->
                inject_state_into_string(m, state, action["payload"])

              _ ->
                "You've already done that – check back later."
            end

          {Map.put(state, @halt_key, true), [{:toast, msg, "warning"} | effects]}
        else
          Autogenesis.Sandbox.Store.put(build_id, "cooldowns", Map.put(map, entry_key, now))
          {state, effects}
        end
    end
  end

  # array_apply_field: write a COMPUTED value into a field on each row —
  # target_field = a (op) b, where a and b are row-field names, $-bindings, or
  # numbers and op is mul (default) | add | sub | div. The MUTATING twin of the
  # array_compute_field DERIVATION (which is read-only into a separate key):
  # apply a % discount to every price, add a late fee to each unpaid balance,
  # recompute a subtotal in place. Optional "where" limits the rows touched.
  # Stays inside the closed math grammar — no expression interpreter enters the
  # action layer.
  #
  #   {"type":"array_apply_field","target":"items","field":"price_num",
  #    "a":"price_num","op":"mul","b":0.8}
  #   (with filter: add "where":[{"field":"on_sale","op":"eq","value":true}])
  defp do_execute(
         %{"type" => "array_apply_field", "target" => t, "field" => field} = action,
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])
    field = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(field, state, action["payload"]))
    a = action["a"]
    b = Map.get(action, "b", 0)
    op = action["op"] || "mul"

    new_list =
      if is_list(list) and field != "" do
        Enum.map(list, fn item ->
          if is_map(item) and Autogenesis.ActionExecutor.Derivations.where_match?(item, action["where"], state) do
            val = Autogenesis.ActionExecutor.Eval.row_op(op, Autogenesis.ActionExecutor.Eval.field_or_num(a, item, state), Autogenesis.ActionExecutor.Eval.field_or_num(b, item, state))
            Map.put(item, field, val)
          else
            item
          end
        end)
      else
        list
      end

    {put_target(state, t, new_list), effects}
  end

  # checkout: ATOMIC MULTI-LINE ORDER SETTLEMENT — the primitive whose absence
  # forced carts to stay hand-rolled. Reads a line-item cart and, in ONE
  # all-or-nothing step:
  #   1. validates every line against available stock,
  #   2. decrements each matched stock row by its line quantity (the multi-line,
  #      per-row-VARIABLE-delta set operation that array_decrement_field's uniform
  #      `where` cannot express — this is the missing capability, not a loop),
  #   3. recomputes the order total SERVER-SIDE from the stock price (never trusts
  #      a client-supplied total),
  #   4. records the completed order (server-authoritative created_by),
  #   5. clears the cart.
  # It is the multi-line generalization of `spend`: if ANY line exceeds stock the
  # whole settlement HALTS with a warning toast and NOTHING changes — no partial
  # sale, no leaked stock. With no `stock` configured it degrades to "record the
  # order + clear the cart" (the food-truck / on-off-availability case), so one
  # primitive covers both shapes.
  #
  #   {"type":"checkout","cart":"$local.cart",
  #    "line_match_field":"id","line_qty_field":"qty","line_price_field":"price_num",
  #    "stock":"items","stock_match_key":"id","stock_field":"qty_left","stock_price_field":"price_num",
  #    "record_to":"orders","order_payload":{"buyer":"$local.buyer_name","paid":false},
  #    "total_field":"total","clear_cart":true,
  #    "insufficient_message":"Some items just sold out — adjust your cart."}
  # With no limited stock, "price_list":"menu" names the $state list the prices
  # come from instead ("price_match_key" / "price_field" default to "id" and the
  # line's price field). One of the two is required (ActionShapeValidator).
  defp do_execute(%{"type" => "checkout", "cart" => cart_path} = action, state, effects, _depth) do
    payload = action["payload"]

    # resolve_array/2, not a bare Map.get: every aggregation action accepts a
    # "$state.cart" path OR a bare key, so a model that writes the $-path here —
    # the spelling the whole catalog teaches — silently checked out an EMPTY
    # cart and halted with "your cart is empty". Same fix at random_pick.
    lines = cart_path |> Autogenesis.ActionExecutor.Eval.resolve_array(state) |> Enum.filter(&is_map/1)

    qty_field = to_string(action["line_qty_field"] || "qty")
    id_field = to_string(action["line_match_field"] || "id")
    line_price_field = to_string(action["line_price_field"] || "price")
    stock_path = action["stock"]
    stock_key = to_string(action["stock_match_key"] || "id")
    stock_field = to_string(action["stock_field"] || "stock")

    stock_list =
      case stock_path do
        p when is_binary(p) and p != "" ->
          case Map.get(state, p, []) do
            l when is_list(l) -> l
            _ -> []
          end

        _ ->
          nil
      end

    # Aggregate requested quantity per stock id (an item may span multiple cart
    # lines) so the shortfall check sees true demand.
    demand =
      Enum.reduce(lines, %{}, fn line, acc ->
        id = Autogenesis.ActionExecutor.Derivations.scalar(Map.get(line, id_field))
        q = max(Autogenesis.ActionExecutor.Eval.numeric(Map.get(line, qty_field, 1)), 0)
        Map.update(acc, id, q, &(&1 + q))
      end)

    shortfall? =
      is_list(stock_list) and
        Enum.any?(demand, fn {id, want} ->
          row = Enum.find(stock_list, fn r -> is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, stock_key)) == id end)
          have = if is_map(row), do: Autogenesis.ActionExecutor.Eval.numeric(Map.get(row, stock_field, 0)), else: 0
          want > have
        end)

    # The page's prices, never the device's (Derivations.checkout_unit_prices/4).
    units = Autogenesis.ActionExecutor.Derivations.checkout_unit_prices(lines, action, state, stock_list)

    # ON HOLD FOR SOMEONE (the host's option, Oct 10 2026): a stock row an
    # accepted offer holds (`held_for`, the buyer's identity) sells to that
    # buyer only. Everyone else is refused by name, and nothing is recorded.
    caller_key = Autogenesis.ActionExecutor.Derivations.scalar(get_in(state, ["$context", "caller_id"]))

    held =
      if is_list(stock_list) do
        Enum.filter(stock_list, fn r ->
          is_map(r) and Map.has_key?(demand, Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, stock_key))) and
            Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, "held_for")) not in ["", caller_key]
        end)
      else
        []
      end

    cond do
      lines == [] ->
        # Nothing to settle — halt so a following pay step in a sequence can't
        # fire on an empty order.
        msg = Autogenesis.ActionExecutor.Derivations.checkout_msg(action["empty_message"], "Your cart is empty.", state, payload)
        {Map.put(state, @halt_key, true), [{:toast, msg, "info"} | effects]}

      # Walk Oct 10 2026, F17: something in the cart was 86'd after it went
      # in. Those lines come out of the cart, the rest stay, nothing is
      # recorded, and the buyer is told which dish went.
      match?({:unavailable, _}, units) ->
        {:unavailable, gone} = units
        gone_ids = MapSet.new(gone, &Autogenesis.ActionExecutor.Derivations.scalar(Map.get(&1, id_field)))
        kept = Enum.reject(lines, &MapSet.member?(gone_ids, Autogenesis.ActionExecutor.Derivations.scalar(Map.get(&1, id_field))))
        track_checkout(state, "checkout_refused", %{"reason" => "sold_out", "lines" => length(lines), "gone" => length(gone)})

        {state |> put_target(cart_path, kept) |> Map.put(@halt_key, true),
         [{:toast, sold_out_line(gone), "warning"} | effects]}

      match?({:unpriced, _}, units) and not shortfall? ->
        # A line the page holds no row for: an item removed since it went in the
        # cart, or a line the device made up. Nothing is recorded.
        {:unpriced, source} = units
        Logger.warning("checkout halted: a cart line has no priced row on the page (#{source})")
        track_checkout(state, "checkout_refused", %{"reason" => "unpriced", "price_source" => source, "lines" => length(lines)})
        {Map.put(state, @halt_key, true), [{:toast, "Something in your cart isn't available anymore – check it and try again.", "warning"} | effects]}

      held != [] ->
        names = held |> Enum.map(&(Map.get(&1, "name") || Map.get(&1, "title") || "That piece")) |> Enum.join(" and ")
        track_checkout(state, "checkout_refused", %{"reason" => "held", "lines" => length(lines)})

        {Map.put(state, @halt_key, true),
         [{:toast, "#{names} is on hold for someone whose offer was accepted – take it out of your cart to check out.", "warning"} | effects]}

      shortfall? ->
        msg =
          Autogenesis.ActionExecutor.Derivations.checkout_msg(
            action["insufficient_message"],
            "Sorry – some items just sold out. Adjust your cart and try again.",
            state,
            payload
          )

        {Map.put(state, @halt_key, true), [{:toast, msg, "warning"} | effects]}

      # LIMITED STOCK IS HELD FOR SOMEBODY (owner, Oct 12 2026): a shop holds
      # its last journal only for a buyer who gave a real name and an email –
      # never for "Guest" with no way to reach them (MANUAL-LIFECYCLE-AUDIT,
      # Journey 55). Pages with no limited stock (a food truck's menu) are
      # untouched. Asked after every "you can't have it": nobody types their
      # details for a piece that is gone or held for someone else.
      is_list(stock_list) and not buyer_reachable?(state, payload) ->
        track_checkout(state, "checkout_refused", %{"reason" => "no_contact", "lines" => length(lines)})

        {Map.put(state, @halt_key, true),
         [{:toast, "Add your name and email first – the host holds it for you by name.", "warning"} | effects]}

      true ->
        # 1. Decrement stock per aggregated line quantity (shortfall already ruled
        #    out, so every subtraction lands >= 0).
        state =
          if is_list(stock_list) do
            new_stock =
              Enum.map(stock_list, fn row ->
                with true <- is_map(row),
                     want when is_number(want) <- Map.get(demand, Autogenesis.ActionExecutor.Derivations.scalar(Map.get(row, stock_key))) do
                  row
                  |> Map.put(stock_field, Autogenesis.ActionExecutor.Eval.numeric(Map.get(row, stock_field, 0)) - want)
                  # The buyer it was held for took it: the hold is done.
                  |> then(&if(Map.has_key?(&1, "held_for"), do: Map.put(&1, "held_for", ""), else: &1))
                else
                  _ -> row
                end
              end)

            # DAYS-AND-SLOTS-PLAN §E: something this order finished off.
            gone = Enum.count(Enum.zip(stock_list, new_stock), fn {a, z} ->
              is_map(a) and is_map(z) and Autogenesis.ActionExecutor.Eval.numeric(Map.get(a, stock_field, 0)) > 0 and
                Autogenesis.ActionExecutor.Eval.numeric(Map.get(z, stock_field, 0)) <= 0
            end)

            if gone > 0 do
              Autogenesis.Funnel.track("stock_sold_out", %{
                build_id: Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state),
                props: %{"items" => gone}
              })
            end

            Map.put(state, stock_path, new_stock)
          else
            state
          end

        # 2. Server-authoritative total from the page's own prices. Each recorded
        #    line carries that price too, so the order history cannot show the
        #    device's number beside a total that ignored it.
        {:ok, unit_prices, price_source} = units
        # How many lines the device priced differently from the page – a stale
        # cart after a price change, or a tampered one.
        repriced = Enum.count(Enum.zip(lines, unit_prices), fn {l, u} -> Autogenesis.ActionExecutor.Derivations.price_value(Map.get(l, line_price_field)) != u end)
        lines = Enum.zip_with(lines, unit_prices, &Map.put(&1, line_price_field, &2))

        total =
          Enum.reduce(lines, 0, fn line, sum ->
            q = max(Autogenesis.ActionExecutor.Eval.numeric(Map.get(line, qty_field, 1)), 0)
            sum + Map.get(line, line_price_field) * q
          end)

        total = Float.round(total / 1, 2)

        # 3. Build the completed-order record. created_by is server-authoritative
        #    (same rule as collection_insert): a client can't forge authorship.
        caller_id = get_in(state, ["$context", "caller_id"])
        total_key = to_string(action["total_field"] || "total")
        lines_key = to_string(action["lines_field"] || "lines")

        extra =
          case Autogenesis.ActionExecutor.Values.resolve_action_value(action["order_payload"], state, payload) do
            m when is_map(m) -> m
            _ -> %{}
          end

        order =
          extra
          |> Map.put("id", Ecto.UUID.generate())
          |> Map.put(lines_key, lines)
          |> Map.put(total_key, total)
          |> then(fn o -> if caller_id, do: Map.put(o, "created_by", caller_id), else: o end)
          |> Map.put_new("created_at", DateTime.utc_now() |> DateTime.to_iso8601())

        # 4a. Record into a $state array (the simple, synced path used by the
        #     exemplars).
        state =
          case action["record_to"] do
            key when is_binary(key) and key != "" ->
              existing = if is_list(Map.get(state, key)), do: Map.get(state, key), else: []
              Map.put(state, key, existing ++ [order])

            _ ->
              state
          end

        # 4b. Optionally ALSO record into a durable collection (accumulating
        #     order history that outlives the app_state blob).
        state =
          case action["record_collection"] do
            cname when is_binary(cname) and cname != "" ->
              case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
                nil ->
                  state

                build_id ->
                  Autogenesis.ActionExecutor.CollectionOps.coll_insert(build_id, cname, order)
                  records = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, cname)
                  apply_auto_refresh(build_id, cname, Map.put(state, cname, records))
              end

            _ ->
              state
          end

        # 5. Clear the cart (unless explicitly told to keep it).
        state =
          if action["clear_cart"] == false do
            state
          else
            put_target(state, cart_path, [])
          end

        track_checkout(state, "checkout_settled", %{"price_source" => price_source, "lines" => length(lines), "repriced" => repriced})
        # WALKS-37-40-PLAN §4: the buyer is told what they ordered – off the
        # writer, under the email rule (`Orders.placed/5`).
        Autogenesis.Orders.placed(Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state), caller_id, action, order, state)

        # A price that changed since it went in the cart is the price paid,
        # and the buyer is told before they read a different number on the
        # receipt (MANUAL-LIFECYCLE-AUDIT, Journey 46: a cart showed $80 for a
        # chair that checked out at the accepted $65).
        effects =
          if repriced > 0,
            do: [{:toast, "Prices changed since you added them – your order came to #{money(total, state)}.", "info"} | effects],
            else: effects

        {state, effects}
    end
  end

  # The buyer's name and email for a stock checkout: the page's own
  # ContactCapture fields (`Orders.contact_fields/1` – the fields filled from
  # caller_name / caller_email), else the caller's platform identity. "Guest"
  # is the platform's word for somebody who gave no name, so it is no name.
  defp buyer_reachable?(state, payload) do
    ctx = Map.get(state, "$context", %{})
    ast = if is_map(ctx["ast"]), do: ctx["ast"], else: %{}
    %{name: name_key, email: email_key} = Autogenesis.Orders.contact_fields(ast)

    read = fn
      nil, fallback -> to_string(ctx[fallback] || "")
      key, _ -> to_string(Autogenesis.ActionExecutor.Values.resolve_action_value("$local." <> key, state, payload) || "")
    end

    name = name_key |> read.("caller_name") |> String.trim()
    email = email_key |> read.("caller_email") |> String.trim()

    name != "" and String.downcase(name) != "guest" and Regex.match?(~r/^[^@\s]+@[^@\s]+\.[^@\s]+$/, email)
  end

  # void_order: the REVERSE of checkout — atomic multi-line RESTOCK. Given a
  # recorded order's `lines`, it ADDS each line's quantity back to the matching
  # stock row (the mirror of checkout's decrement; restocking can never fail, so
  # there is no shortfall guard), then optionally REMOVES the order from a $state
  # array OR MARKS a field on it (an audit-friendly "cancelled" flag). The
  # cancellation / refund / return primitive that closes the checkout lifecycle.
  #
  #   {"type":"void_order","lines":"$action_payload.lines",
  #    "line_match_field":"item_id","line_qty_field":"qty",
  #    "stock":"items","stock_match_key":"id","stock_field":"qty_left",
  #    "order_array":"orders","order_match_value":"$action_payload.id"}   (removes it)
  #   ...add "mark_field":"cancelled","mark_value":true to KEEP + flag it instead.
  defp do_execute(%{"type" => "void_order"} = action, state, effects, _depth) do
    payload = action["payload"]

    # OWN-ONLY (events pivot hardening): void_order restocks inventory and
    # deletes/marks an order matched by a CLIENT-SUPPLIED id — without a
    # guard, any caller who could fire the action could void anyone's order
    # by crafting the payload (which is why guest whitelisting had to skip
    # cancel_order). With "own_only": true the matched order must belong to
    # the caller (identity fields below, server-resolved at insert); the
    # hosting team (owner AND co-hosts) bypasses, like every own_only op
    # (Dates.own_guard/2) – a co-host was held to their own orders here alone
    # until Sep 16 2026. Blocked = honest toast, no restock, no removal.
    if void_order_blocked?(action, state, payload) do
      {state, Autogenesis.ActionExecutor.Dates.own_blocked_effects(%{"own_only" => true}, effects, true)}
    else
      case void_order_live(action, state, payload) do
        :gone ->
          track_checkout(state, "order_void_repeat", %{})
          {state, [{:toast, "That order was already cancelled.", "info"} | effects]}

        {:ok, payload} ->
          do_void_order(action, state, effects, payload)
      end
    end
  end

  # F27 (MANUAL-LIFECYCLE-AUDIT, Journey 44): a void runs against the order AS
  # IT IS NOW, never the copy the button was drawn with. The host's Cancel &
  # restock and the buyer's still-open Cancel dialog both carry the same stale
  # row; the second confirm used to restock the batch a second time (2 left of
  # 1). So: an order already gone from its list, or already carrying the
  # cancel mark, is a no-op with an honest toast; and the lines to restock are
  # read off the live row (its fields win over the payload's), so a stale or
  # crafted payload can't restock more than the order holds.
  defp void_order_live(action, state, payload) do
    case action["order_array"] do
      arr when is_binary(arr) and arr != "" ->
        case void_order_row(action, state, payload) do
          row when is_map(row) ->
            if void_order_marked?(action, row, state, payload),
              do: :gone,
              else: {:ok, Map.merge(if(is_map(payload), do: payload, else: %{}), row)}

          _ ->
            :gone
        end

      _ ->
        {:ok, payload}
    end
  end

  defp void_order_marked?(action, row, state, payload) do
    case action["mark_field"] do
      mf when is_binary(mf) and mf != "" ->
        mval = Autogenesis.ActionExecutor.Values.resolve_action_value(Map.get(action, "mark_value", true), state, payload)
        Map.has_key?(row, mf) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(row, mf)) == Autogenesis.ActionExecutor.Derivations.scalar(mval)

      _ ->
        false
    end
  end

  defp void_order_blocked?(%{"own_only" => true} = action, state, payload) do
    ctx = Map.get(state, "$context", %{})

    if Map.get(ctx, "is_owner") == true or Map.get(ctx, "is_host") == true do
      false
    else
      caller = Autogenesis.ActionExecutor.Derivations.scalar(Map.get(ctx, "caller_id"))

      case void_order_row(action, state, payload) do
        row when is_map(row) ->
          owner_of_row =
            Enum.find_value(
              ["created_by", "customer_token", "user_id", "caller_id"],
              "",
              fn f ->
                case Autogenesis.ActionExecutor.Derivations.scalar(Map.get(row, f)) do
                  "" -> nil
                  v -> v
                end
              end
            )

          caller == "" or owner_of_row != caller

        _ ->
          # No matching order — nothing to void; treat as blocked so the
          # restock half can't run against a forged id either.
          true
      end
    end
  end

  defp void_order_blocked?(_action, _state, _payload), do: false

  defp void_order_row(action, state, payload) do
    with arr when is_binary(arr) and arr != "" <- action["order_array"],
         list when is_list(list) <- Map.get(state, arr) do
      okey = to_string(action["order_match_key"] || "id")
      oval = Autogenesis.ActionExecutor.Values.resolve_action_value(action["order_match_value"], state, payload)
      Enum.find(list, fn r -> is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, okey)) == Autogenesis.ActionExecutor.Derivations.scalar(oval) end)
    else
      _ -> nil
    end
  end

  defp do_void_order(action, state, effects, payload) do
    lines =
      case Autogenesis.ActionExecutor.Values.resolve_action_value(action["lines"], state, payload) do
        l when is_list(l) -> Enum.filter(l, &is_map/1)
        _ -> []
      end

    qty_field = to_string(action["line_qty_field"] || "qty")
    id_field = to_string(action["line_match_field"] || "id")
    stock_key = to_string(action["stock_match_key"] || "id")
    stock_field = to_string(action["stock_field"] || "stock")

    # Aggregate quantity per stock id (an item may span multiple order lines).
    demand =
      Enum.reduce(lines, %{}, fn line, acc ->
        id = Autogenesis.ActionExecutor.Derivations.scalar(Map.get(line, id_field))
        q = max(Autogenesis.ActionExecutor.Eval.numeric(Map.get(line, qty_field, 1)), 0)
        Map.update(acc, id, q, &(&1 + q))
      end)

    # 1. Restock: ADD each line's quantity back to its stock row.
    state =
      case action["stock"] do
        p when is_binary(p) and p != "" ->
          stock_list = if is_list(Map.get(state, p)), do: Map.get(state, p), else: []

          new_stock =
            Enum.map(stock_list, fn row ->
              with true <- is_map(row),
                   want when is_number(want) <- Map.get(demand, Autogenesis.ActionExecutor.Derivations.scalar(Map.get(row, stock_key))) do
                Map.put(row, stock_field, Autogenesis.ActionExecutor.Eval.numeric(Map.get(row, stock_field, 0)) + want)
              else
                _ -> row
              end
            end)

          Map.put(state, p, new_stock)

        _ ->
          state
      end

    # 2. Dispose of the order: MARK it (keep an audit trail) or REMOVE it.
    state =
      case action["order_array"] do
        arr when is_binary(arr) and arr != "" ->
          okey = to_string(action["order_match_key"] || "id")
          oval = Autogenesis.ActionExecutor.Values.resolve_action_value(action["order_match_value"], state, payload)
          list = if is_list(Map.get(state, arr)), do: Map.get(state, arr), else: []

          new_list =
            case action["mark_field"] do
              mf when is_binary(mf) and mf != "" ->
                mval = Autogenesis.ActionExecutor.Values.resolve_action_value(Map.get(action, "mark_value", true), state, payload)

                Enum.map(list, fn r ->
                  if is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, okey)) == Autogenesis.ActionExecutor.Derivations.scalar(oval),
                    do: Map.put(r, mf, mval),
                    else: r
                end)

              _ ->
                Enum.reject(list, fn r -> is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, okey)) == Autogenesis.ActionExecutor.Derivations.scalar(oval) end)
            end

          Map.put(state, arr, new_list)

        _ ->
          state
      end

    {state, effects}
  end

  # collection_increment_field / collection_toggle_field — the durable-collection
  # twins of array_increment_field / array_toggle_field (likes, counters, and
  # checklists on COLLECTIONS). Persist via Collections + refresh the in-state copy.
  defp do_execute(
         %{
           "type" => "collection_increment_field",
           "collection" => name,
           "match_value" => mv,
           "field" => field
         } = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        key = action["match_key"] || "id"
        resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(mv, state, action["payload"])
        field_name = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(field, state, action["payload"]))
        by = Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["by"] || 1, state, action["payload"]))

        {records, changed} =
          Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
          |> Enum.map_reduce([], fn r, acc ->
            if is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match) do
              merged = Map.put(r, field_name, Autogenesis.ActionExecutor.Eval.numeric(Map.get(r, field_name, 0)) + by)
              {merged, [merged | acc]}
            else
              {r, acc}
            end
          end)

        Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, changed)
        state = Map.put(state, name, records)
        {apply_auto_refresh(build_id, name, state), effects}
    end
  end

  defp do_execute(
         %{
           "type" => "collection_decrement_field",
           "collection" => name,
           "match_value" => mv,
           "field" => field
         } = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        key = action["match_key"] || "id"
        resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(mv, state, action["payload"])
        field_name = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(field, state, action["payload"]))
        by = Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["by"] || 1, state, action["payload"]))

        {records, changed} =
          Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
          |> Enum.map_reduce([], fn r, acc ->
            if is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match) do
              merged = Map.put(r, field_name, Autogenesis.ActionExecutor.Eval.numeric(Map.get(r, field_name, 0)) - by)
              {merged, [merged | acc]}
            else
              {r, acc}
            end
          end)

        Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, changed)
        state = Map.put(state, name, records)
        {apply_auto_refresh(build_id, name, state), effects}
    end
  end

  defp do_execute(
         %{
           "type" => "collection_toggle_field",
           "collection" => name,
           "match_value" => mv,
           "field" => field
         } = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        key = action["match_key"] || "id"
        resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(mv, state, action["payload"])
        field_name = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(field, state, action["payload"]))

        {records, changed} =
          Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
          |> Enum.map_reduce([], fn r, acc ->
            if is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match) do
              merged = Map.put(r, field_name, Map.get(r, field_name) != true)
              {merged, [merged | acc]}
            else
              {r, acc}
            end
          end)

        Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, changed)
        state = Map.put(state, name, records)
        {apply_auto_refresh(build_id, name, state), effects}
    end
  end

  # array_shuffle — randomize a $state list order (flashcards, playlists, quizzes).
  defp do_execute(%{"type" => "array_shuffle", "target" => t}, state, effects, _depth) do
    list = get_target(state, t, [])
    {put_target(state, t, if(is_list(list), do: Enum.shuffle(list), else: list)), effects}
  end

  # array_move_item — move the matched item one slot up/down (manual reorder).
  defp do_execute(
         %{"type" => "array_move_item", "target" => t, "match_value" => mv} = action,
         state,
         effects,
         _depth
       ) do
    list = get_target(state, t, [])

    if is_list(list) do
      key = action["match_key"] || "id"
      resolved = Autogenesis.ActionExecutor.Values.resolve_action_value(mv, state, action["payload"])
      dir = action["direction"] || "up"

      idx =
        Enum.find_index(list, fn item ->
          is_map(item) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(item, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved)
        end)

      new_list =
        cond do
          idx == nil -> list
          dir == "up" and idx > 0 -> swap_at(list, idx, idx - 1)
          dir == "down" and idx < length(list) - 1 -> swap_at(list, idx, idx + 1)
          true -> list
        end

      {put_target(state, t, new_list), effects}
    else
      {state, effects}
    end
  end

  # array_rotate — advance a rotation: move `by` items from the front to the back
  # (direction:"forward", default) or back to front ("backward"). The turn-taking
  # primitive for carpools, chore/on-call rotations, "who's up next" — order the
  # roster by turn and rotate it after each round; the head is always "current".
  defp do_execute(%{"type" => "array_rotate", "target" => t} = action, state, effects, _depth) do
    list = get_target(state, t, []) |> List.wrap()
    by = trunc(Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["by"] || 1, state, action["payload"])))
    dir = action["direction"] || "forward"
    {put_target(state, t, rotate_list(list, by, dir)), effects}
  end

  # array_reorder — move the item at index `from` to index `to` (arbitrary drag
  # reorder, unlike array_move_item's single-step nudge). Wired from a List with
  # "reorder_action"; the renderer fires {from, to} as the payload.
  defp do_execute(%{"type" => "array_reorder", "target" => t} = action, state, effects, _depth) do
    list = get_target(state, t, []) |> List.wrap()

    from =
      trunc(
        Autogenesis.ActionExecutor.Eval.numeric(
          Autogenesis.ActionExecutor.Values.resolve_action_value(
            action["from"] || action["payload"]["from"],
            state,
            action["payload"]
          )
        )
      )

    to =
      trunc(
        Autogenesis.ActionExecutor.Eval.numeric(
          Autogenesis.ActionExecutor.Values.resolve_action_value(action["to"] || action["payload"]["to"], state, action["payload"])
        )
      )

    {put_target(state, t, move_index(list, from, to)), effects}
  end

  # random_pick — copy a random element of source into target (decision apps).
  defp do_execute(
         %{"type" => "random_pick", "source" => src, "target" => t},
         state,
         effects,
         _depth
       ) do
    list = Autogenesis.ActionExecutor.Eval.resolve_array(src, state)
    picked = if list != [], do: Enum.random(list), else: nil
    {put_target(state, t, picked), effects}
  end

  defp swap_at(list, i, j) do
    a = Enum.at(list, i)
    b = Enum.at(list, j)
    list |> List.replace_at(i, b) |> List.replace_at(j, a)
  end

  # rotate_list — cyclically shift a list. Forward moves the head to the tail
  # ([A,B,C,D] by 1 -> [B,C,D,A]); backward is the inverse. Empty/singleton lists
  # and by=0 are returned untouched.
  defp rotate_list([], _by, _dir), do: []

  defp rotate_list(list, by, dir) do
    len = length(list)
    shift = rem(rem(by, len) + len, len)
    shift = if dir == "backward", do: rem(len - shift, len), else: shift
    {head, tail} = Enum.split(list, shift)
    tail ++ head
  end

  # move_index — relocate the element at `from` to `to`, clamping both into range.
  defp move_index(list, from, to) do
    len = length(list)

    if len == 0 or from < 0 or from >= len do
      list
    else
      to = to |> max(0) |> min(len - 1)
      {item, rest} = List.pop_at(list, from)
      List.insert_at(rest, to, item)
    end
  end

  # date_now: stamp the target with the current time. `format` is one of
  # iso (default) | date | datetime, so apps record real timestamps instead of
  # placeholder strings like "Just now".
  defp do_execute(%{"type" => "date_now", "target" => t} = action, state, effects, _depth) do
    now = DateTime.utc_now()

    value =
      case action["format"] do
        # Human-facing formats stamp the CALLER's wall clock/day; the machine
        # ISO stamp stays a UTC instant (windows/streaks localize on read).
        "date" -> Calendar.strftime(Autogenesis.ActionExecutor.Dates.shift_local(now), "%Y-%m-%d")
        "datetime" -> Calendar.strftime(Autogenesis.ActionExecutor.Dates.shift_local(now), "%Y-%m-%d %H:%M")
        _ -> DateTime.to_iso8601(now)
      end

    {put_target(state, t, value), effects}
  end

  # ====================================================================
  # OBJECT OPERATIONS
  # ====================================================================

  defp do_execute(
         %{"type" => "object_update", "target" => t, "merge_payload" => updates} = action,
         state,
         effects,
         _depth
       ) do
    current_obj = get_target(state, t, %{})
    resolved_updates = Autogenesis.ActionExecutor.Values.resolve_action_value(updates, state, action["payload"])
    {put_target(state, t, Map.merge(current_obj, resolved_updates)), effects}
  end

  # ====================================================================
  # LIVE DATA
  # ====================================================================

  defp do_execute(
         %{"type" => "fetch_data", "target" => t, "topic" => topic, "params" => params} = action,
         state,
         effects,
         _depth
       ) do
    # Resolve any $local / $state / $action_payload references inside params
    # BEFORE fetching, so a control can drive the fetch (e.g. a city dropdown
    # writing $local.city, then this fetch using params: {"query": "$local.city"}).
    # The dispatched payload MUST thread through: a Form submitting
    # {"city": "Athens"} to a geocode fetch with params
    # {"query": "$action_payload.city"} resolves against it — passing nil here
    # silently nils every $action_payload param ("geocode requires a query").
    params = Autogenesis.ActionExecutor.Values.resolve_action_value(params, state, action["payload"])

    # owner_events derives its owner identity from the calling build. The
    # caller id comes from $context (server-injected) and always OVERWRITES
    # anything in the AST's params, so it can't be forged.
    params =
      if topic == "owner_events" do
        Map.put(params, "__caller_build_id", get_in(state, ["$context", "build_id"]))
      else
        params
      end

    # DESK-PLAN §0: the world topics read the EVENT's pin, and that pin is
    # gated. Without this the resolver cannot tell "this viewer has no
    # location" from "this viewer is not being told the location", and answers
    # both with a spinner that never resolves. Injected from $context exactly
    # like `__caller_build_id` above — server-owned, never forgeable from the
    # AST — and dropped by `topic_key_params/2`, so no poller key moves.
    params = with_locked_flag(params, topic, state)

    # LIVE-DATA-PLAN §1: a read about the event is about the event's DAY.
    # Decided on the RAW params (only they say whether the pin came from
    # `$context.event`), injected like the two flags above, never from the AST.
    params = with_event_anchor(params, action["params"], topic, state)

    prev = get_target(state, t, nil)

    # LIVE-DATA-PLAN §3: on a past event a SETTLED value is kept and no vendor
    # is called. See Autogenesis.DataWindow.
    if frozen_and_settled?(state, topic, params, prev) do
      {state, effects}
    else
      # Resolve the topic. Bad params are a build-time bug (the validators own
      # that class); at runtime an error just becomes an error blob, and the
      # graceful-degradation logic below keeps any previously-good data.
      data =
        case Autogenesis.DataResolver.fetch(topic, params) do
          {:ok, result} ->
            result

          {:error, msg} ->
            Logger.warning("Data resolve failed for topic #{topic}: #{inspect(msg)}")
            %{"error" => true, "message" => to_string(msg)}
        end

      # GRACEFUL DEGRADATION — never clobber good data with a worse value.
      # A failed fetch (error blob) or a cold-start loading placeholder
      # ("stale" => true map) must NOT overwrite previously-fetched data: since
      # on_mount results persist to the store, one bad refetch at app-open used
      # to permanently wipe the rows the user saw last session ("No launches
      # match" instead of yesterday's launches). Old data beats no data.
      final = if degrades?(data) and usable_prev?(prev), do: prev, else: data

      {put_target(state, t, final), effects}
    end
  end

  # fetch_bundle: fan out several fetch_data reads in ONE action — a dashboard's
  # weather + news + sports, declared once and re-invokable (on_mount, a refresh
  # button, a "change city" that overrides shared params). Each "sources" item is
  # a {topic, target, params?} that runs the SAME resolve + same-owner + graceful-
  # degradation path as fetch_data; a per-item failure only degrades that target,
  # never the others. Collapses the identical fan-out re-typed across on_mount,
  # set_city, and refresh.
  defp do_execute(%{"type" => "fetch_bundle", "sources" => sources} = action, state, effects, _depth)
       when is_list(sources) do
    new_state =
      Enum.reduce(sources, state, fn
        %{"topic" => topic, "target" => t} = item, acc when is_binary(topic) and is_binary(t) ->
          params =
            case Autogenesis.ActionExecutor.Values.resolve_action_value(Map.get(item, "params", %{}), acc, action["payload"]) do
              m when is_map(m) -> m
              _ -> %{}
            end

          params =
            if topic == "owner_events" do
              Map.put(params, "__caller_build_id", get_in(acc, ["$context", "build_id"]))
            else
              params
            end

          # DESK-PLAN §0, same reason as fetch_data's: a bundle is the other
          # door into the same resolver and a page that fetches its weather in
          # one is not a different page.
          params = with_locked_flag(params, topic, acc)
          params = with_event_anchor(params, Map.get(item, "params"), topic, acc)
          prev = Map.get(acc, t)

          if frozen_and_settled?(acc, topic, params, prev) do
            acc
          else
            data =
              case Autogenesis.DataResolver.fetch(topic, params) do
                {:ok, result} ->
                  result

                {:error, msg} ->
                  Logger.warning("Data resolve failed for topic #{topic}: #{inspect(msg)}")
                  %{"error" => true, "message" => to_string(msg)}
              end

            final = if degrades?(data) and usable_prev?(prev), do: prev, else: data
            Map.put(acc, t, final)
          end

        _, acc ->
          acc
      end)

    {new_state, effects}
  end

  # A fetch result that is WORSE than having kept the old value.
  # DESK-PLAN §0 — the ONE place the gate's level is put on a topic's params.
  # Only the two topics that read the event's pin, and only when the gate is
  # actually holding something back: `$context.event.locked` is "" for an
  # admitted viewer and the privacy level for everyone else (EventContext).
  defp with_locked_flag(params, topic, state) when is_map(params) do
    case topic do
      t when t in ["weather", "air_quality"] ->
        case get_in(state, ["$context", "event", "locked"]) do
          level when is_binary(level) and level != "" -> Map.put(params, "__locked", level)
          _ -> params
        end

      _ ->
        params
    end
  end

  defp with_locked_flag(params, _topic, _state), do: params

  # LIVE-DATA-PLAN §1 — THE WORLD, POINTED AT THE EVENT. Puts `__on` (the
  # event's next date, `$context.event.date`) on a read that is about the
  # event, and on nothing else:
  #
  #   weather  only when the RAW lat binds the event's pin. A page reading the
  #            viewer's own location (`$local.my_geo`) is not about the day.
  #   sports   a matchup or a league slate on an event that has a date. Not
  #            standings (a table has no day) and not local mode.
  #
  # Only a dated or recurring event anchors. A goal's date is a deadline,
  # not a day anyone stands outside; ongoing and tbd have no day at all, and
  # every read on them stays "now", exactly as before.
  #
  # MULTIDAY-PLAN §2 — AN EVENT THAT RUNS SEVERAL DAYS (`$context.event.end_date`
  # set, dated only). Weather also carries `__to`, the last day, and the
  # resolver reads the span from the pair: live on every event day, "how it
  # was" only after the last. A fixture is about ONE day, so sports anchors to
  # TODAY while the event is on (the Saturday game of a tournament weekend)
  # and to the first day otherwise. A one-day event is untouched.
  defp with_event_anchor(params, raw, topic, state) when is_map(params) do
    event = get_in(state, ["$context", "event"]) || %{}
    date = event["date"]

    anchored? =
      event["lifecycle"] in ["dated", "recurring"] and is_binary(date) and date != "" and
        anchored_read?(topic, params, raw)

    last =
      case {event["lifecycle"], event["end_date"]} do
        {"dated", e} when is_binary(e) and e != "" and is_binary(date) and e > date -> e
        _ -> nil
      end

    cond do
      not anchored? -> params
      is_nil(last) -> Map.put(params, "__on", date)
      topic == "weather" -> params |> Map.put("__on", date) |> Map.put("__to", last)
      true -> Map.put(params, "__on", span_today(date, last))
    end
  end

  defp with_event_anchor(params, _raw, _topic, _state), do: params

  # Today (ISO) when it falls inside first..last, else the first day. ISO day
  # strings compare in date order, which is all this needs.
  defp span_today(first, last) do
    today = Date.to_iso8601(Date.utc_today())
    if today >= String.slice(first, 0, 10) and today <= String.slice(last, 0, 10), do: today, else: first
  end

  defp anchored_read?("weather", _params, %{"lat" => "$context.event." <> _}), do: true

  defp anchored_read?("sports", %{"league" => l} = params, _raw) when is_binary(l),
    do: params["scope"] != "local" and params["mode"] != "standings"

  defp anchored_read?(_topic, _params, _raw), do: false

  @doc false
  def __event_anchor__(params, raw, topic, state), do: with_event_anchor(params, raw, topic, state)

  @doc """
  LIVE-DATA-PLAN §2 — the params a `fetch_data` with these RAW params would
  hand the resolver, against `state` carrying `$context`: references resolved,
  the privacy gate's flag and the event's day put on. The live bridge asks
  this so a page kept fresh while open reads EXACTLY what its open read — one
  definition, not a second resolver in the channel.
  """
  def live_fetch_params(topic, raw, state) when is_map(raw) do
    raw
    |> Autogenesis.ActionExecutor.Values.resolve_action_value(state, nil)
    |> case do
      m when is_map(m) -> m
      _ -> %{}
    end
    |> with_locked_flag(topic, state)
    |> with_event_anchor(raw, topic, state)
  end

  def live_fetch_params(_topic, _raw, _state), do: %{}

  @doc "Is a fetched value WORSE than keeping what the page holds? (see degrades?/1)"
  def degraded_fetch?(value), do: degrades?(value)

  # LIVE-DATA-PLAN §3. `data_frozen` is put on $context by whoever builds it
  # (on_mount, a dispatch, the schedule runner) from `DataWindow.frozen?/2` —
  # never readable from the AST, which cannot write $context.
  defp frozen_and_settled?(%{"$context" => %{"page_preview" => true}}, "web_extract", _, _), do: true
  defp frozen_and_settled?(state, topic, params, prev) do
    get_in(state, ["$context", "data_frozen"]) == true and usable_prev?(prev) and
      Autogenesis.DataWindow.settled?(topic, params, prev)
  end

  # LIVE-DATA-PLAN §0: the privacy gate's sentence ("Opens with the address")
  # is one viewer's answer, and the page's state is everybody's. A viewer the
  # gate holds back must not overwrite the forecast an admitted viewer's open
  # already put there — so it degrades exactly like a loading placeholder.
  def degrades?(%{"locked" => true}), do: true
  def degrades?(%{"error" => true}), do: true
  def degrades?(%{"stale" => true}), do: true
  def degrades?([%{"stale" => true} | _]), do: true
  def degrades?(_), do: false

  # Previous data worth keeping: anything real that isn't itself an error blob.
  defp usable_prev?(nil), do: false
  defp usable_prev?(%{"error" => true}), do: false
  defp usable_prev?(%{"stale" => true}), do: false
  defp usable_prev?(m) when is_map(m), do: map_size(m) > 0
  defp usable_prev?(l) when is_list(l), do: l != []
  defp usable_prev?(_), do: false

  # ====================================================================
  # SIDE EFFECTS (collected as data)
  # ====================================================================

  # A host looking through a guest preview sees the published result without
  # triggering a paid action or writing a guest's pending state.
  defp do_execute(%{"type" => type}, %{"$context" => %{"page_preview" => true}} = state, effects, _depth)
       when type in ["llm_prompt", "ai_extract"], do: {state, effects}

  defp do_execute(
         %{"type" => "llm_prompt", "prompt_template" => pt, "target" => t} = action,
         state,
         effects,
         _depth
       ) do
    # Both interpolation styles — see interpolate/3. A "fields" map used to be
    # ignored here, which sent the placeholders to the model verbatim.
    base = interpolate(pt, action, state)

    # "schema" pins the exact JSON shape (far more reliable than prose) and
    # implies format:json. "format":"json" alone parses free-form JSON.
    schema = action["schema"]
    format = if schema, do: "json", else: action["format"] || "text"

    resolved_prompt =
      if schema do
        schema_str = if is_binary(schema), do: schema, else: Jason.encode!(schema)

        base <>
          "\n\nReturn ONLY valid JSON matching this shape — no prose, no code fences:\n" <>
          schema_str
      else
        base
      end

    # "append_to" accumulates the (list) result into a $state array instead of
    # replacing the target — for growing decks/logs of generated items.
    append = action["append_to"]
    write_target = append || t

    # Mark a pending flag the UI can bind a Skeleton/Spinner to
    # (show: "$state.<target>_pending"); cleared when the result lands.
    pending_state = Map.put(state, "#{write_target}_pending", true)

    {pending_state,
     [{:llm_prompt, resolved_prompt, write_target, format, append != nil} | effects]}
  end

  # ai_extract — AI-on-content: read an uploaded IMAGE at "source" (a hosted url,
  # e.g. from FileInput) and return structured fields into "target". "schema"
  # pins the JSON shape; "prompt" adds instructions ("this is a receipt"). The
  # magic behind "snap a receipt → the expense fills itself". Sets
  # "<target>_pending" for a Skeleton while it runs.
  defp do_execute(
         %{"type" => "ai_extract", "source" => src, "target" => t} = action,
         state,
         effects,
         _depth
       ) do
    image_url = Autogenesis.ActionExecutor.Values.resolve_action_value(src, state, action["payload"]) |> to_string()

    instruction =
      interpolate(
        action["prompt"] || "Extract the relevant fields from this image.",
        action,
        state
      )

    pending_state = Map.put(state, "#{t}_pending", true)
    {pending_state, [{:ai_extract, image_url, instruction, action["schema"], t} | effects]}
  end

  # start_timer — the ONLY iteration construct in the vocabulary, and therefore
  # the one that has to be bounded by the platform rather than by the AST.
  #
  # The recursion isn't here: this clause emits ONE effect and the client
  # schedules ONE dispatch. The loop exists because the action the timer names
  # usually contains another start_timer, so each tick arrives as a fresh
  # execute/3 at depth 0 — which means @max_depth never applies and a
  # start_timer + conditional + increment_number trio is an unbounded `while`
  # spanning the client/server boundary. A generated AST cannot be trusted to
  # terminate its own loop, and a client cannot be trusted to stop dispatching,
  # so the budget is durable and server-side: refusing to emit the effect is
  # what ends the chain.
  #
  # A TICK CHAIN is a contiguous run. Ticks arriving inside the expected cadence
  # (interval + grace) draw down one shared budget; a gap longer than that means
  # the chain broke — the user stopped the stopwatch, closed the app, the action
  # stopped re-arming — so the next start_timer begins a fresh run at full
  # budget. That is what makes a restart work while a runaway loop still dies.
  #
  #   {"type":"start_timer","action_id":"tick","interval_ms":1000,"max_ticks":120}
  #
  # "max_ticks" may only NARROW the platform cap, never widen it.
  defp do_execute(
         %{"type" => "start_timer", "action_id" => action_id, "interval_ms" => ms} = action,
         state,
         effects,
         _depth
       ) do
    interval = Autogenesis.ActionExecutor.CollectionOps.clamp_timer_interval(ms)
    build_id = Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state)

    if is_nil(build_id) do
      # No build to hang a durable budget on (preview/scratch execution). The
      # interval floor is still enforced, so a chain can't become a hot loop.
      {state, [{:start_timer, action_id, interval, @timer_max_ticks} | effects]}
    else
      caller = get_in(state, ["$context", "caller_id"]) || "anon"
      entry_key = "#{action_id}:#{caller}"
      budget = Autogenesis.ActionExecutor.CollectionOps.timer_budget(action)
      now = System.system_time(:millisecond)
      map = Autogenesis.Sandbox.Store.get_raw(build_id, "timers", %{})

      used =
        case Map.get(map, entry_key) do
          # is_number, not is_integer: a store round-trip that widened these to
          # floats must not silently read as "no prior run" — that would reset
          # the budget on every tick and un-bound the loop again.
          %{"ticks" => n, "at" => at} when is_number(n) and is_number(at) ->
            # Gap longer than the expected cadence => the chain broke; new run.
            if now - at > interval * 2 + @timer_chain_grace_ms, do: 0, else: trunc(n)

          _ ->
            0
        end

      if used >= budget do
        # Budget spent: emit nothing, which is what breaks the chain. KEEP the
        # entry and refresh its timestamp rather than deleting it — deleting
        # would reset `used` to 0 on the very next attempt, so a client that
        # kept dispatching anyway would be handed a fresh effect every other
        # call. Only the chain-gap rule clears a spent budget, which is also
        # what lets the user legitimately start the timer again later.
        Autogenesis.Sandbox.Store.put(
          build_id,
          "timers",
          Map.put(map, entry_key, %{"ticks" => used, "at" => now})
        )

        {state, effects}
      else
        Autogenesis.Sandbox.Store.put(
          build_id,
          "timers",
          Map.put(map, entry_key, %{"ticks" => used + 1, "at" => now})
        )

        {state, [{:start_timer, action_id, interval, budget - used - 1} | effects]}
      end
    end
  end

  # stop_timer — the explicit OFF switch for a tick chain, paired with
  # start_timer above. The sanctioned way a chain ends ON ITS OWN is the gated
  # re-arm: the tick action re-arms itself behind a conditional, so flipping the
  # gate state stops the loop at the NEXT tick. stop_timer exists for the moment
  # BETWEEN ticks — pause/finish UX where the already-scheduled dispatch should
  # not fire at all. The client cancels the pending timer immediately; the
  # durable budget entry is CLEARED (not left to the chain-gap rule) so a
  # legitimate restart begins a fresh run without waiting out interval*2+grace.
  #
  # WHY THIS EXISTS: without it, generated apps expressed "stop the stopwatch"
  # as start_timer with "interval_ms": 0 — which clamp_timer_interval/1 floors
  # to 250ms, arming a fast tick: the exact opposite of the intent, shipped
  # silently. ActionShapeValidator now flags that spelling and points here.
  #
  # Stopping a chain that is not running is a NO-OP by design (the effect is
  # still emitted; the client's cancel of a non-existent timer does nothing),
  # so a Finish button is safe to press twice.
  defp do_execute(%{"type" => "stop_timer", "action_id" => action_id}, state, effects, _depth) do
    build_id = Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state)

    if not is_nil(build_id) do
      caller = get_in(state, ["$context", "caller_id"]) || "anon"
      entry_key = "#{action_id}:#{caller}"
      map = Autogenesis.Sandbox.Store.get_raw(build_id, "timers", %{})

      if Map.has_key?(map, entry_key) do
        Autogenesis.Sandbox.Store.put(build_id, "timers", Map.delete(map, entry_key))
      end
    end

    {state, [{:stop_timer, action_id} | effects]}
  end

  defp do_execute(%{"type" => "trigger_haptic", "pattern" => pattern}, state, effects, _depth) do
    {state, [{:haptic, pattern} | effects]}
  end

  defp do_execute(%{"type" => "scroll_to_top"}, state, effects, _depth) do
    {state, [:scroll_to_top | effects]}
  end

  # scroll_to: bring a named section into view. The target node declares
  # "anchor":"<name>"; this scrolls the page so that anchor is visible. Lets a
  # button that reveals/jumps to content elsewhere on the page (a form lower
  # down, a results section) actually move the viewport there. "anchor" may be a
  # literal or a resolved value.
  defp do_execute(%{"type" => "scroll_to"} = action, state, effects, _depth) do
    anchor =
      (action["anchor"] || action["target"])
      |> Autogenesis.ActionExecutor.Values.resolve_action_value(state, action["payload"])
      |> to_string()

    if anchor == "" do
      {state, effects}
    else
      {state, [{:scroll_to, anchor} | effects]}
    end
  end

  # notify: deliver a PERSISTENT in-app notification to a specific user — the
  # keystone that lets triggers/scheduled/reminder automations actually reach a
  # person (a toast only reaches someone currently in the app, and server-run
  # automations drop client effects entirely). "to" is a USER ID (defaults to
  # the caller for self-reminders); "message" is the text; "data" is an optional
  # payload the launcher can deep-link with. SECURITY: a build can only notify
  # its own members (owner/collaborators) — never arbitrary users.
  # Initial page load must never notify: on_mount runs on every client join, so
  # a notify listed there would nag on every visit. (notify_all/notify_contact
  # are already blocked at load by privileged_notify_allowed?/1.)
  defp do_execute(
         %{"type" => "notify"},
         %{"$context" => %{"on_mount" => true}} = state,
         effects,
         _depth
       ) do
    {state, effects}
  end

  defp do_execute(%{"type" => "notify"} = action, state, effects, _depth) do
    ctx = Map.get(state, "$context", %{})
    build_id = Autogenesis.ActionExecutor.Eval.deep_get(ctx, ["build_id"])
    caller = Autogenesis.ActionExecutor.Eval.deep_get(ctx, ["caller_id"])

    to =
      case action["to"] do
        # "$owner" — notify the build's OWNER regardless of who acted. THE way
        # a guest/customer action reaches the business/organizer ("new
        # booking!", "new order!") — the owner's id can't be known when the
        # AST is authored, and the caller default points at the guest.
        "$owner" ->
          case Autogenesis.Sandbox.get_build(build_id) do
            %{owner_id: oid} when is_integer(oid) -> oid
            _ -> nil
          end

        nil ->
          caller

        "" ->
          caller

        other ->
          other
          |> then(&Autogenesis.ActionExecutor.Values.resolve_action_value(&1, state, action["payload"]))
          |> to_user_id()
      end

    message = render_message(action["message"], state, action["payload"])

    data =
      case Autogenesis.ActionExecutor.Values.resolve_action_value(action["data"], state, action["payload"]) do
        m when is_map(m) -> m
        _ -> %{}
      end

    cond do
      is_nil(build_id) or is_nil(to) or message == "" ->
        Logger.warning("notify ignored: missing build_id/to/message")
        {state, effects}

      to != caller and not Autogenesis.Sandbox.member?(build_id, to) ->
        Logger.warning("notify rejected: #{inspect(to)} is not a member of build #{build_id}")
        {state, effects}

      duplicate_notify?(build_id, to, message) ->
        # Identical (build, recipient, message) within a few seconds is a
        # double-dispatch/retry race, not two real events — skip the duplicate.
        {state, effects}

      true ->
        Autogenesis.Notifications.deliver(
          %{
            id: nil,
            user_id: to,
            build_id: build_id,
            # Honor the delivery channels chosen when the automation was set up
            # (reminders/scheduled actions carry them here). Absent ⇒ in-app only.
            channels: notify_channels(action),
            display_text: message
          },
          %{
            rule_id: nil,
            origin: if(to == caller, do: :mine, else: :others),
            user_id: to,
            build_id: build_id,
            topic: "app",
            message: message,
            data: data,
            # PERSON-MUTE: from whoever acted ("new booking!" from Sam).
            from_user_ids: [to_user_id(caller)]
          }
        )

        {state, effects}
    end
  end

  # Extract a sanitized channel list stamped on a notify/notify_all action.
  # Returns nil when none/only in_app, so `rule_channels` keeps its in-app
  # default and the AST stays clean for plain in-app notifies.
  defp notify_channels(%{"channels" => list}) when is_list(list) do
    extra =
      list
      |> Enum.map(&to_string/1)
      |> Enum.filter(&(&1 in ["email", "push"]))

    case extra do
      [] -> nil
      _ -> Enum.uniq(["in_app" | extra])
    end
  end

  defp notify_channels(_), do: nil

  # Short-window de-dup for app notifies. Dispatch-level idempotency
  # (dispatch_id) already covers user-initiated retries; this also guards the
  # server-fired paths. Counts the hit, so the FIRST call returns false (deliver)
  # and an immediate identical repeat returns true (skip).
  defp duplicate_notify?(build_id, to, message) do
    not Autogenesis.SpamGuard.allow?(
      {:notify_dedup, build_id, to, :erlang.phash2(message)},
      [{1, 5}]
    )
  end

  defp to_user_id(v) when is_integer(v), do: v

  defp to_user_id(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      _ -> nil
    end
  end

  defp to_user_id(_), do: nil

  # Checkout's funnel rows. Only for a real event (a context with a build id),
  # and never allowed to fail the sale it describes.
  defp track_checkout(state, event, props) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        :ok

      build_id ->
        Autogenesis.Funnel.track(event, %{build_id: build_id, user_id: to_user_id(get_in(state, ["$context", "caller_id"])), props: props})
    end
  rescue
    _ -> :ok
  end

  # "The squash ramen just sold out, so it's out of your order – check it and
  # place it again." Named from the cart's own lines.
  # The event's own currency (`Money.format/2`), read off the build the
  # order belongs to.
  # The event's currency, else the caller's – the same rule the app's
  # `| currency` follows, so this line says "$70" beside a receipt that does
  # (MANUAL-LIFECYCLE-AUDIT Journey 48: "your order came to 70").
  defp money(n, state) do
    event =
      case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
        id when is_integer(id) -> (Autogenesis.Sandbox.get_build(id) || %{}) |> Map.get(:cost_currency)
        _ -> nil
      end

    caller = state |> Map.get("$context", %{}) |> Map.get("caller_currency")
    currency = Enum.find([event, caller], &(is_binary(&1) and String.trim(&1) != ""))

    Autogenesis.Money.format(n, currency)
  rescue
    _ -> Autogenesis.Money.format(n, nil)
  end

  defp sold_out_line(gone) do
    names =
      gone
      |> Enum.map(&(&1 |> Map.get("name") |> to_string() |> String.trim()))
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    what =
      case names do
        [] -> "Something in your order"
        [one] -> one
        [a, b] -> "#{a} and #{b}"
        many -> Enum.join(Enum.drop(many, -1), ", ") <> " and " <> List.last(many)
      end

    out = if length(names) > 1, do: "they're", else: "it's"
    "#{what} just sold out, so #{out} out of your order – check it and place it again."
  end

  defp do_execute(%{"type" => "show_toast", "message" => msg} = action, state, effects, _depth) do
    resolved_msg = inject_text(msg, state, action["payload"])
    # The AST emits `tone` (e.g. "success"); older shapes used `variant`. Accept
    # either, defaulting to "info" when neither is present.
    tone = action["tone"] || action["variant"] || "info"

    # Optional action button on the toast (e.g. delete -> "Undo"). When present,
    # carry the label + the action to fire (with a resolved payload).
    case action["action_label"] do
      label when is_binary(label) and label != "" ->
        opts = %{
          "action_label" => label,
          "action_id" => action["action_id"],
          "action_payload" =>
            Autogenesis.ActionExecutor.Values.resolve_action_value(action["action_payload"], state, action["payload"])
        }

        {state, [{:toast, resolved_msg, tone, opts} | effects]}

      _ ->
        {state, [{:toast, resolved_msg, tone} | effects]}
    end
  end

  defp do_execute(
         %{"type" => "copy_to_clipboard", "value_source" => s} = action,
         state,
         effects,
         _depth
       ) do
    val = Autogenesis.ActionExecutor.Values.resolve_action_value(s, state, action["payload"])
    {state, [{:copy, Autogenesis.ActionExecutor.Derivations.scalar(val)} | effects]}
  end

  # share_sheet: the device's NATIVE share dialog (WhatsApp/iMessage/etc.) —
  # the phone-to-phone growth gesture copy_to_clipboard can't provide. Text
  # interpolates like a toast; url (optional) resolves like copy's value.
  defp do_execute(%{"type" => "share_sheet"} = action, state, effects, _depth) do
    text =
      inject_text(
        to_string(action["text"] || action["message"] || ""),
        state,
        action["payload"]
      )

    url =
      case action["url"] do
        u when is_binary(u) and u != "" ->
          action["url"] |> then(&Autogenesis.ActionExecutor.Values.resolve_action_value(&1, state, action["payload"])) |> Autogenesis.ActionExecutor.Derivations.scalar()

        _ ->
          nil
      end

    {state, [{:share_sheet, text, url} | effects]}
  end

  # celebrate: a brief confetti burst on the client. Pure delight effect for
  # achievement moments (streak hit, quiz won, order placed).
  defp do_execute(%{"type" => "celebrate"} = action, state, effects, _depth) do
    {state, [{:celebrate, action["style"] || "confetti"} | effects]}
  end

  # ====================================================================
  # MEDIATED CAPABILITY ACTIONS (Phase 5 — payments + contact)
  # ====================================================================
  # These carry ONLY a member_id + non-sensitive args. The action NEVER reads or
  # embeds a payment handle / email / phone — the HOST (build_channel) authorizes
  # (shared-build membership = consent) and resolves the effect into a deep link
  # at dispatch. Deep-link only — the platform NEVER executes a transfer.
  defp do_execute(%{"type" => "pay_member"} = action, state, effects, _depth) do
    {state, [{:pay_member, member_ref(action, state), pay_amount(action, state), memo(action, state)} | effects]}
  end

  defp do_execute(%{"type" => "request_from_member"} = action, state, effects, _depth) do
    {state, [{:request_from_member, member_ref(action, state), pay_amount(action, state), memo(action, state)} | effects]}
  end

  defp do_execute(%{"type" => "show_payment_methods"} = action, state, effects, _depth) do
    {state, [{:show_payment_methods, member_ref(action, state)} | effects]}
  end

  defp do_execute(%{"type" => "contact_member"} = action, state, effects, _depth) do
    hint = action["channel"] || action["channel_hint"]
    {state, [{:contact_member, member_ref(action, state), hint} | effects]}
  end

  defp do_execute(%{"type" => "book_member"} = action, state, effects, _depth) do
    {state, [{:book_member, member_ref(action, state)} | effects]}
  end

  defp do_execute(%{"type" => "share_to_member"} = action, state, effects, _depth) do
    payload = Autogenesis.ActionExecutor.Values.resolve_action_value(action["share_payload"] || action["payload_data"], state, action["payload"])
    {state, [{:share_to_member, member_ref(action, state), payload} | effects]}
  end

  # The member_id an action targets: "member" / "member_id" (a binding to a
  # stored id — created_by, assigned_to, $context.caller_id, …). Type preserved.
  defp member_ref(action, state) do
    Autogenesis.ActionExecutor.Values.resolve_action_value(action["member"] || action["member_id"], state, action["payload"])
  end

  defp pay_amount(action, state) do
    case action["amount"] do
      nil -> nil
      v -> Autogenesis.ActionExecutor.Values.resolve_action_value(v, state, action["payload"])
    end
  end

  defp memo(action, state) do
    case action["memo"] || action["note"] do
      nil -> nil
      v -> inject_state_into_string(to_string(v), state, action["payload"])
    end
  end

  # export_data: build a CSV (server-side) and hand it to the client to download.
  #   "collection": <name>  → export the WHOLE durable collection, or
  #   "source": <state key> → export an in-state array (the loaded view).
  #   "columns": [..] of keys or {key,header}; omitted → inferred from the rows.
  # EXPORT RESPECTS READ SCOPES. The CSV is composed HERE, from the executor's
  # full state, and leaves as an {:export, ...} effect — and effects are never
  # run through project_for_socket. Without the projection below, an export
  # button was a side door past the entire read-scoping layer: a member could
  # CSV-download sealed ballots, hide_fields-redacted PII, and other authors'
  # row_scope rows that their live $state payload correctly omits. Exports must
  # see exactly what the viewer's own screen sees — never more.
  defp do_execute(%{"type" => "export_data"} = action, state, effects, _depth) do
    rows =
      case action do
        # A WHOLE COLLECTION is read from the store, not from state, so the
        # projection below never saw it: a guest's CSV of the questions or a
        # sign-up sheet carried every row and every name their screen does
        # not. The rows stand in for their own key and take the same cut; the
        # `mine` flag that cut adds is screen plumbing, not a column.
        %{"collection" => coll} when is_binary(coll) ->
          raw = Autogenesis.ActionExecutor.CollectionOps.export_rows(state, action)
          flagged? = Enum.any?(raw, &(is_map(&1) and Map.has_key?(&1, "mine")))

          state
          |> Map.put(coll, raw)
          |> project_for_export()
          |> Map.get(coll)
          |> List.wrap()
          |> Enum.map(fn r -> if is_map(r) and not flagged?, do: Map.delete(r, "mine"), else: r end)

        _ ->
          Autogenesis.ActionExecutor.CollectionOps.export_rows(project_for_export(state), action)
      end

    cols = Autogenesis.ActionExecutor.CollectionOps.export_columns(action, rows)
    csv = Autogenesis.ActionExecutor.CollectionOps.build_csv(rows, cols)
    filename = "#{action["filename"] || "export"}.csv"
    {state, [{:export, filename, csv} | effects]}
  end

  # Project state through the app's declared scopes as THIS caller before an
  # export reads it. Viewer facts come from the server-assembled $context
  # (roles here are already the effective set the channel computed); scopes
  # come from the AST riding the same context, with seals expanded across the
  # derivation graph exactly as the channel's egress path does. No scopes
  # declared → pass-through (plus StateProjection's default PII redaction for
  # untrusted viewers, matching every other egress).
  defp project_for_export(state) do
    ctx = Map.get(state, "$context", %{})
    ast = if is_map(ctx["ast"]), do: ctx["ast"], else: %{}
    scopes = if is_map(ast["scopes"]), do: ast["scopes"], else: %{}

    build = export_build(ctx)
    host? = ctx["is_owner"] == true or ctx["is_host"] == true

    # THE SAME VIEWER `BuildChannel.Writes.scope_viewer/3` builds, from the
    # context the channel assembled: the hosting team as the "host" scope
    # role, the primary role, and the guest-list gate the voter-name cut reads.
    # Without them an export was trusted where the screen was not.
    viewer = %{
      owner?: ctx["is_owner"] == true,
      roles: List.wrap(ctx["roles"] || ctx["role"]) ++ if(host?, do: ["host"], else: []),
      caller_id: ctx["caller_id"],
      role: if(is_binary(ctx["role"]), do: ctx["role"]),
      list_allowed?: host? or (not is_nil(build) and Autogenesis.GuestPrivacy.list_allowed?(build, ctx["caller_id"])),
      # The same per-event key the channel's stand-ins are made with, so a
      # CSV and the screen name the same nobody.
      build_id: ctx["build_id"]
    }

    state
    |> Autogenesis.StateProjection.project(
      scopes
      # The export path has no build struct in hand, only the context's id.
      # A lookup that comes back empty means no gate — the same answer this
      # path gives an app that declares no scopes at all, and the rescue below
      # still fails closed on anything that actually raises.
      |> Autogenesis.Memories.expand_gate(ast, build)
      |> Autogenesis.StateProjection.expand_seals(ast)
      |> Autogenesis.StateProjection.expand_row_scopes(ast)
      |> Autogenesis.StateProjection.expand_viewer_derived(ast),
      viewer
    )
    # WHO SEES WHO DID IT, and who voted for which day: the channel's last
    # egress cut, so a CSV of the questions or the date votes carries exactly
    # what the viewer's screen does.
    |> Autogenesis.GuestNames.scrub_state(Autogenesis.GuestNames.egress(ast), viewer)
    # MODERATION: a held page upload leaves in no export but a host's.
    |> Autogenesis.Screening.scrub_for(if(build, do: Autogenesis.Screening.held_needles(build.id), else: []), viewer)
  rescue
    # Projection must never take the export down with it — but failing OPEN
    # here would quietly reopen the side door, so fail CLOSED to no rows.
    _ -> %{}
  end

  # The build behind an export, from the context id the mount stamps. Nil when
  # there is none, which leaves the media gate uninjected — see the note at
  # the call site.
  defp export_build(ctx) when is_map(ctx) do
    case ctx["build_id"] do
      id when is_integer(id) ->
        Autogenesis.Sandbox.get_build(id)

      id when is_binary(id) ->
        case Integer.parse(id) do
          {n, _} -> Autogenesis.Sandbox.get_build(n)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp export_build(_ctx), do: nil

  # navigate: the active screen is per-device $local, but when a navigate is
  # nested in a server-executed SEQUENCE (the classic "select row → update_state
  # → navigate to detail" pattern), the client can't see it. So emit a
  # {:navigate, screen, params} effect the client applies — mirroring open_url.
  # (A TOP-LEVEL navigate is still short-circuited client-side and never reaches
  # the server, so there's no double-navigation.)
  defp do_execute(%{"type" => "navigate"} = action, state, effects, _depth) do
    case action["screen"] do
      s when is_binary(s) and s != "" ->
        params = Autogenesis.ActionExecutor.Values.resolve_action_value(action["params"] || %{}, state, action["payload"])
        {state, [{:navigate, s, params} | effects]}

      _ ->
        {state, effects}
    end
  end

  # set_local_fields writes several $local keys at once and optionally navigates.
  # A TOP-LEVEL one is short-circuited client-side, but it's a common, valid
  # pattern to NEST it in a sequence (e.g. a Table row_action that opens a
  # prefilled form: set_local_fields + then_navigate). When it reaches the server
  # that way we must execute it, not no-op — otherwise the tap does nothing. We
  # write each field under the "$local." convention (split out to the client as
  # local_updates) and emit a {:navigate, ...} effect for then_navigate, exactly
  # like the client path, so it works in either position.
  defp do_execute(%{"type" => "set_local_fields"} = action, state, effects, _depth) do
    state =
      case action["fields"] do
        fields when is_map(fields) ->
          Enum.reduce(fields, state, fn {k, v}, acc ->
            Map.put(acc, "$local.#{k}", Autogenesis.ActionExecutor.Values.resolve_action_value(v, acc, action["payload"]))
          end)

        _ ->
          state
      end

    effects =
      case action["then_navigate"] do
        s when is_binary(s) and s != "" -> [{:navigate, s, %{}} | effects]
        _ -> effects
      end

    {state, effects}
  end

  # open_url: launch an external http(s) link in the client's in-app browser.
  # The executor can't open a browser, so it resolves the URL and emits an
  # {:open_url, url} effect the client applies — exactly like {:copy, _}. The URL
  # is in "url" (e.g. "$local.story.url") or, for the news-link repair convention,
  # the action payload itself ("$item.url" resolved in row context client-side).
  #
  # SCHEME GATE (Phase 0 hardening): the resolved URL routinely comes from
  # STATE — a news item's link, a guest-submitted field — so it is attacker-
  # influenced on any shared build. Only http(s) may reach the client; a
  # javascript:/data:/intent:/file: value is dropped, never "fixed". A
  # schemeless host ("example.com", what people actually type into a link
  # field) is normalized to https. The doctrine already bans mailto:/tel:
  # (contact flows go through contact_member), so nothing legit is lost.
  defp do_execute(%{"type" => "open_url"} = action, state, effects, _depth) do
    raw = action["url"] || action["payload"]

    case Autogenesis.ActionExecutor.Derivations.scalar(Autogenesis.ActionExecutor.Values.resolve_action_value(raw, state, action["payload"])) do
      url when is_binary(url) and url != "" ->
        case sanitize_open_url(url) do
          {:ok, safe} ->
            {state, [{:open_url, safe} | effects]}

          :error ->
            Logger.warning("open_url dropped unsafe URL scheme: #{inspect(String.slice(url, 0, 80))}")
            {state, effects}
        end

      _ ->
        {state, effects}
    end
  end

  # {:ok, url} for http/https; {:ok, "https://" <> url} for a bare host with no
  # scheme; :error for every other scheme. Leading/trailing whitespace is
  # trimmed first so " javascript:..." can't sneak past URI.parse.
  defp sanitize_open_url(url) do
    trimmed = String.trim(url)

    case URI.parse(trimmed) do
      %URI{scheme: s} when s in ["http", "https"] ->
        {:ok, trimmed}

      %URI{scheme: nil} ->
        # No scheme at all. Accept only things that look like a host — an
        # authority-less path with a dot and no whitespace/colon — and pin
        # https. Everything else (empty, "foo bar", ":evil") is dropped.
        if trimmed =~ ~r/^[^\s:\/@]+\.[^\s:@]+/ do
          {:ok, "https://" <> trimmed}
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp do_execute(%{"type" => "subscribe_notification"} = action, state, effects, _depth) do
    resolved_params = Autogenesis.ActionExecutor.Values.resolve_action_value(action["params"] || %{}, state, action["payload"])

    caller_id = get_in(state, ["$context", "caller_id"])
    build_id = get_in(state, ["$context", "build_id"])
    topic = action["topic"]

    cond do
      is_nil(caller_id) or is_nil(build_id) ->
        require Logger
        Logger.warning("subscribe_notification ignored: missing $context")
        {state, effects}

      is_nil(topic) or is_nil(action["trigger_clauses"]) ->
        require Logger
        Logger.warning("subscribe_notification ignored: missing topic or trigger_clauses")
        {state, effects}

      # Gate user_activity to SHARED builds (link/public, or private with
      # members — see Visibility.shared?). This runs from on_mount, so a toast
      # would fire on EVERY open — skip SILENTLY (log only). The owner enables
      # activity alerts by sharing the app (inviting people or raising the
      # rung); until then the subscription simply isn't created.
      topic == "user_activity" and not user_activity_allowed?(build_id) ->
        require Logger

        Logger.warning(
          "subscribe_notification skipped: user_activity requires a shared build (build=#{build_id})"
        )

        {state, effects}

      true ->
        # "replace" semantics: when an input drives a re-subscribe (e.g. a city
        # dropdown), the user is SWITCHING, not accumulating. Drop this user's
        # prior rules for the same (topic, build) first. This only removes the
        # USER's rule rows — the shared TopicServer is never killed; it keeps
        # running for other users and idle-terminates on its own when its rule
        # list empties.
        if action["replace"] == true do
          Autogenesis.Notifications.replace_user_rules(caller_id, build_id, topic)
        end

        # user_activity is a server-side concept: the AST is told NOT to set
        # build_id/exclude_user_id, so the runtime must inject them here (the
        # menu-translation path already does). Without build_id in the PARAMS,
        # Providers.topic_config reads the topic as unmanaged → no RuleEvaluator
        # ever starts, and the sweeper skips managed topics — the rule would
        # exist in the DB but never fire.
        resolved_params =
          if topic == "user_activity" do
            resolved_params
            |> Map.put("build_id", build_id)
            |> Map.put_new("exclude_user_id", caller_id)
          else
            resolved_params
          end

        attrs = %{
          "user_id" => caller_id,
          "build_id" => build_id,
          "topic" => topic,
          "params" => resolved_params,
          "trigger_clauses" => action["trigger_clauses"],
          "trigger_combinator" => action["trigger_combinator"] || "and",
          "target_state_key" => action["target_state_key"] || "live_data",
          "poll_interval_minutes" => action["poll_interval_minutes"] || 5,
          # Human-readable labels: shown in the user's alert-management list
          # and used as the fired-alert message. AST-authored rules were
          # previously saved without these, so they rendered as generic
          # "Alert"s next to nicely-labeled menu-created rules.
          # display_text resolves NOW ($local.ticker → "AAPL": the rule list
          # names what was subscribed); message_template keeps its ${field}
          # placeholders — those interpolate from topic data at FIRE time.
          "display_text" =>
            case action["display_text"] do
              t when is_binary(t) -> inject_state_into_string(t, state, action["payload"])
              other -> other
            end,
          "message_template" => action["message_template"],
          # Optional: actions to run server-side when this monitor fires.
          "on_fire_actions" => action["on_fire"] || action["on_fire_actions"] || []
        }

        case Autogenesis.Notifications.find_or_create_rule(attrs) do
          {:ok, _rule, :created} ->
            require Logger

            Logger.info(
              "subscribe_notification created rule for user=#{caller_id} build=#{build_id} topic=#{topic}"
            )

            {state, [{:toast, "Notification subscribed!", "success"} | effects]}

          {:ok, _rule, :existing} ->
            {state, effects}

          {:error, cs} ->
            require Logger
            Logger.warning("subscribe_notification: changeset failed: #{inspect(cs)}")
            {state, effects}
        end
    end
  end

  # Helper: does this build have multi-user activity to monitor? Under the
  # ladder that's the shared? predicate: link/public, or private with members.
  defp user_activity_allowed?(build_id) do
    try do
      build = Autogenesis.Sandbox.get_build!(build_id)
      Autogenesis.Visibility.shared?(build)
    rescue
      _ -> false
    end
  end

  # ====================================================================
  # DURABLE COLLECTIONS
  # ====================================================================
  # A collection is a durable, per-build list of records persisted OUTSIDE the
  # app_state blob — ONE DB ROW PER RECORD in collection_records, with the
  # filtering, sorting and paging pushed into SQL (see Autogenesis.Collections).
  # This comment used to describe the blob-per-collection model that module
  # REPLACED ("build_stores under collection:<name>"), which had the three scale
  # problems its moduledoc lists: every mutation rewrote the whole array, every
  # query loaded all of it to filter in Elixir, and it forced a hard record cap.
  # The legacy blobs are lifted into rows on first touch. Records are plain
  # string-keyed maps with an "id".
  #
  # These actions side-effect (read/write the store) like fetch_data does, using
  # build_id from $context. Each mutating action refreshes the in-state copy
  # (state[<name>]) so the UI rebinds and the change syncs via the normal
  # app_state broadcast. Reads/queries write into a target state key.

  # collection_query: load a (optionally filtered/sorted/paged) view into target.
  # spec: collection, target, where?[{field,op,value}], order_by?, order?, limit?, offset?
  defp do_execute(
         %{"type" => "collection_query", "collection" => name, "target" => target} = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        # Resolve the query spec against state ONCE (so a control can drive the
        # query — e.g. a search box bound to $local.q feeding a `contains`).
        spec = %{
          "where" =>
            (action["where"] || [])
            |> Enum.map(fn c ->
              Map.put(c, "value", Autogenesis.ActionExecutor.Values.resolve_action_value(c["value"], state, action["payload"]))
            end),
          "order_by" => action["order_by"],
          "order" => action["order"],
          "limit" =>
            case action["limit"] do
              nil -> nil
              lim -> Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(lim, state, action["payload"])) |> trunc()
            end,
          "offset" =>
            Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["offset"] || 0, state, action["payload"]))
            |> trunc()
        }

        # Try to push the query into SQL (loads only the requested page); fall
        # back to in-app filter/sort for ops/orderings we don't push.
        rows =
          case Autogenesis.ActionExecutor.CollectionOps.coll_query(build_id, name, spec) do
            {:rows, r} -> r
            :fallback -> Autogenesis.ActionExecutor.CollectionOps.query_fallback(build_id, name, spec)
          end

        # Relations: embed related records into the page (batched, indexed).
        result = Autogenesis.ActionExecutor.CollectionOps.apply_joins(build_id, action["joins"], rows)

        unless action["__skip_cache__"] do
          Autogenesis.CollectionViews.remember(build_id, Autogenesis.ActionExecutor.CollectionOps.collection_surface(), action)
        end

        {Map.put(state, target, result), effects}
    end
  end

  # collection_count: total rows in a collection (indexed COUNT). Pair it with a
  # paginated collection_query so a list can show the TRUE total ("1,240 items")
  # while only loading the visible page into state.
  defp do_execute(
         %{"type" => "collection_count", "collection" => name, "target" => target},
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil -> {state, effects}
      build_id -> {Map.put(state, target, Autogenesis.ActionExecutor.CollectionOps.coll_count(build_id, name)), effects}
    end
  end

  # collection_insert: append a resolved record (auto-id) and persist.
  defp do_execute(
         %{"type" => "collection_insert", "collection" => name, "value_source" => s} = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        # PARITY WITH array_add (DATA-PLAN §5). The $state add carried
        # "defaults", "id_field", "toast" and "then" and the durable one carried
        # none of them, so a builder wanting a one-tap add with a form reset and
        # a confirmation reached for the step that only writes $state. The
        # storage choice was being made by the ergonomics of the vocabulary
        # rather than by anything about the data.
        defaults =
          case Autogenesis.ActionExecutor.Values.resolve_action_value(action["defaults"], state, action["payload"]) do
            m when is_map(m) -> m
            _ -> %{}
          end

        record =
          s
          |> Autogenesis.ActionExecutor.Values.resolve_action_value(state, action["payload"])
          |> merge_row_defaults(defaults)

        id_field = to_string(action["id_field"] || "id")

        record =
          if is_map(record) and Map.has_key?(record, id_field),
            do: record,
            else: Map.put(record, id_field, Ecto.UUID.generate())

        # ATTRIBUTION: auto-stamp who created the record and when. This makes
        # per-user views in shared apps structural ("created_by" is always there
        # to filter on) instead of depending on the LLM remembering to add it.
        caller_id = get_in(state, ["$context", "caller_id"])

        record =
          if is_map(record) do
            record
            # created_by is SERVER-AUTHORITATIVE when a real caller is present:
            # FORCE the true caller (Map.put, not put_new) so a client can't forge
            # authorship by supplying its own created_by in value_source (L1).
            # Automation runs (no caller_id) keep the put_new default so a
            # scheduled insert isn't overwritten with a nil author.
            |> then(fn r ->
              if caller_id,
                do: Map.put(r, "created_by", caller_id),
                else: Map.put_new(r, "created_by", caller_id)
            end)
            |> Map.put_new("created_at", DateTime.utc_now() |> DateTime.to_iso8601())
          else
            record
          end

        # CLAIM-IF-FREE: "unique_by" rejects the insert when an existing row
        # already holds this record's value for that field (one booking per
        # slot, one claim per prize). Check-then-insert runs inside the
        # per-build single-writer closure, so of two simultaneous claimers
        # exactly one wins; the loser gets a warning toast, keeps their draft
        # (no clear_bind), and the REST OF THE SEQUENCE IS SKIPPED — no false
        # "you're booked!" confirmation or reminder.
        conflict_field = action["unique_by"]

        existing_rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)

        cond do
          is_binary(conflict_field) and conflict_field != "" and
              unique_conflict?(existing_rows, conflict_field, record) ->
            {Map.put(state, @halt_key, true), conflict_effects(action, state, effects)}

          # THE QUOTA IS THE POINTER'S, NOT THE STEP'S: no prop to remember, and
          # the same halt-and-tell shape as unique_by so the loser keeps their
          # draft and the rest of the sequence is skipped.
          quota_full?(state, name, existing_rows, record) ->
            {Map.put(state, @halt_key, true),
             quota_effects(action, state, effects, name, record)}

          true ->
            # O(1) row insert (no whole-array rewrite), then refresh the in-state
            # copy from the table so the UI rebinds.
            Autogenesis.ActionExecutor.CollectionOps.coll_insert(build_id, name, record)
            records = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
            state = Autogenesis.ActionExecutor.CollectionOps.maybe_clear_bind(state, action["clear_bind"] || action["clear_binds"])
            state = Map.put(state, name, records)
            state = apply_auto_refresh(build_id, name, state)

            effects =
              effects
              |> Autogenesis.ActionExecutor.Derivations.add_toast_effect(action["toast"], state, action["payload"])
              |> Autogenesis.ActionExecutor.Derivations.add_navigate_effect(action["then"])

            {state, effects}
        end
    end
  end

  # collection_update: merge update_payload into the matched records. Row
  # identity is either match_key/match_value or a compound "match" map — see
  # row_matcher/2. Two heads, one body, so the two spellings can never drift.
  defp do_execute(
         %{
           "type" => "collection_update",
           "collection" => name,
           "match" => m,
           "update_payload" => updates
         } = action,
         state,
         effects,
         _depth
       )
       when is_map(m),
       do: do_collection_update(action, name, updates, state, effects)

  # match_key is NOT destructured: row_matcher/2 defaults it to "id", the same
  # default collection_upsert has always had. Before, {collection, match_value,
  # update_payload} with no match_key matched no clause at all and no-op'd
  # silently — the validator could not reject it either, since a sibling clause
  # legitimately omits match_key.
  defp do_execute(
         %{
           "type" => "collection_update",
           "collection" => name,
           "match_value" => _mv,
           "update_payload" => updates
         } = action,
         state,
         effects,
         _depth
       ),
       do: do_collection_update(action, name, updates, state, effects)

  defp do_collection_update(action, name, updates, state, effects) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        matches = Autogenesis.ActionExecutor.Eval.row_matcher(action, state)

        resolved_updates =
          updates
          |> Autogenesis.ActionExecutor.Values.resolve_action_value(state, action["payload"])
          |> drop_unresolved_writes(updates)

        guard = Autogenesis.ActionExecutor.Dates.own_guard(action, state)
        rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)

        if Autogenesis.ActionExecutor.Dates.cas_miss?(action, rows, matches) do
          {Map.put(state, @halt_key, true), conflict_effects(action, state, effects)}
        else
          write_collection_update(action, name, build_id, rows, matches, guard, resolved_updates, state, effects)
        end
    end
  end

  defp write_collection_update(action, name, build_id, rows, matches, guard, resolved_updates, state, effects) do
    {changed, records} =
      rows
      |> Enum.map_reduce([], fn r, acc ->
        if matches.(r) and guard.(r) do
          # Never re-author a row: created_by stays the server's stamp.
          merged = Map.merge(r, Map.drop(resolved_updates, ["created_by"]))
          {merged, [merged | acc]}
        else
          {r, acc}
        end
      end)
      |> then(fn {records, changed} -> {changed, records} end)

    effects =
      Autogenesis.ActionExecutor.Dates.own_blocked_effects(
        Autogenesis.ActionExecutor.Dates.guarded_action(action, state),
        effects,
        changed == [] and Enum.any?(rows, fn r -> matches.(r) and not guard.(r) end)
      )

    # Write ONLY the matched rows (targeted updates, no array rewrite).
    Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, changed)
    state = Map.put(state, name, records)
    {apply_auto_refresh(build_id, name, state), effects}
  end

  # A field whose source was a $path that resolved to NOTHING means
  # "unresolvable", not "set this column to null" — and Map.merge/2 cannot tell
  # the difference, so an unseeded draft silently destroys real data. The case
  # that surfaced it: an edit screen navigated with set_local_fields but never
  # seeded $local.group_members_draft, so an update_payload of
  # {"member_ids":"$local.group_members_draft"} resolved to nil and saving wiped
  # every member of the group.
  #
  # An explicit literal null in the payload still nulls the field — only a
  # $path that pointed at nothing is dropped. A non-map payload (e.g. the whole
  # "$action_payload") has no per-key sources to check and passes through.
  defp drop_unresolved_writes(resolved, raw) when is_map(resolved) and is_map(raw) do
    Enum.reduce(raw, resolved, fn {k, src}, acc ->
      if is_binary(src) and String.starts_with?(src, "$") and is_nil(Map.get(acc, k)) do
        Map.delete(acc, k)
      else
        acc
      end
    end)
  end

  defp drop_unresolved_writes(resolved, _raw), do: resolved

  # collection_upsert — insert a row, OR update the one already matched.
  # THE one-per-person primitive (votes, picks, RSVPs, goals). Identity is
  # either match_key/match_value or a compound "match" map:
  #   one row per person          -> "match_key":"user_id",
  #                                  "match_value":"$context.caller_id"
  #   one row per person PER THING-> "match":{"run_id":"$action_payload.id",
  #                                           "user_id":"$context.caller_id"}
  # value_source is the full record; on update its fields merge into the match.
  defp do_execute(
         %{
           "type" => "collection_upsert",
           "collection" => name,
           "match" => m,
           "value_source" => s
         } = action,
         state,
         effects,
         _depth
       )
       when is_map(m),
       do: do_collection_upsert(action, name, s, state, effects)

  defp do_execute(
         %{
           "type" => "collection_upsert",
           "collection" => name,
           "match_value" => _mv,
           "value_source" => s
         } = action,
         state,
         effects,
         _depth
       ),
       do: do_collection_upsert(action, name, s, state, effects)

  defp do_collection_upsert(action, name, s, state, effects) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        matches = Autogenesis.ActionExecutor.Eval.row_matcher(action, state)

        record =
          s
          |> Autogenesis.ActionExecutor.Values.resolve_action_value(state, action["payload"])
          # An insert must carry the fields it matched on, or the NEXT upsert
          # can't find the row and every write duplicates.
          |> Autogenesis.ActionExecutor.Eval.seed_match_fields(action, state)

        existing = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)

        match = Enum.find(existing, matches)

        if (not is_map(match) and quota_full?(state, name, existing, record)) or
             quota_full_on_move?(state, name, existing, [match], record) do
          # A MATCHED upsert is a change to a fill that already counted; only the
          # INSERT branch adds one, so only the insert branch can overfill. Halt
          # and tell, the same shape as unique_by — the tail of this function
          # refreshes state unconditionally, so the refusal cannot fall through it.
          {Map.put(state, @halt_key, true),
           quota_effects(action, state, effects, name, record)}
        else
          effects =
            if is_map(match) do
              # THE UPDATE HALF honours the same row guard as collection_update:
              # an authored own_only, or the guest default (CRUD-PLAN §4A).
              guard = Autogenesis.ActionExecutor.Dates.own_guard(action, state)

              if guard.(match) do
                # created_by is SERVER-AUTHORITATIVE on an update as on an
                # insert: a matched upsert never re-authors somebody's row.
                merged = Map.merge(match, Map.drop(record, ["created_by"]))
                Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, [merged])
              end

              Autogenesis.ActionExecutor.Dates.own_blocked_effects(Autogenesis.ActionExecutor.Dates.guarded_action(action, state), effects, not guard.(match))
            else
            record =
              record
              |> then(fn rec ->
                if is_map(rec) and Map.has_key?(rec, "id"),
                  do: rec,
                  else: Map.put(rec, "id", Ecto.UUID.generate())
              end)
              |> then(fn rec ->
                if is_map(rec) do
                  rec
                  # Forced when a real caller is present, as in collection_insert
                  # (L1): a client cannot forge authorship through the payload.
                  |> then(fn r ->
                    caller = get_in(state, ["$context", "caller_id"])
                    if caller, do: Map.put(r, "created_by", caller), else: Map.put_new(r, "created_by", caller)
                  end)
                  |> Map.put_new("created_at", DateTime.utc_now() |> DateTime.to_iso8601())
                else
                  rec
                end
              end)

            Autogenesis.ActionExecutor.CollectionOps.coll_insert(build_id, name, record)
            effects
          end

          records = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
          state = Autogenesis.ActionExecutor.CollectionOps.maybe_clear_bind(state, action["clear_bind"])
          state = Map.put(state, name, records)
          {apply_auto_refresh(build_id, name, state), effects}
        end
    end
  end

  # collection_delete: drop the matched records. Identity is match_key/
  # match_value or a compound "match" map — the un-claim half of a per-(person,
  # thing) toggle ("match":{"run_id":…,"user_id":"$context.caller_id"}).
  defp do_execute(
         %{"type" => "collection_delete", "collection" => name, "match" => m} = action,
         state,
         effects,
         _depth
       )
       when is_map(m),
       do: do_collection_delete(action, name, state, effects)

  # As with collection_update: match_key is defaulted to "id" by row_matcher/2
  # rather than destructured, so {collection, match_value} is a real shape
  # instead of a silent no-op.
  defp do_execute(
         %{"type" => "collection_delete", "collection" => name, "match_value" => _mv} = action,
         state,
         effects,
         _depth
       ),
       do: do_collection_delete(action, name, state, effects)

  defp do_collection_delete(action, name, state, effects) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        matches = Autogenesis.ActionExecutor.Eval.row_matcher(action, state)
        guard = Autogenesis.ActionExecutor.Dates.own_guard(action, state)
        rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)

        # A DELETE WITH A PRECONDITION (MANUAL-LIFECYCLE-AUDIT F84, Journey
        # 66): a donor's withdraw matches {"id": …, "paid": false}, so a
        # pledge the organizer marked received is never erased by its donor.
        # When the page says what to tell them (`conflict_message`), a miss
        # halts the sequence with it – the "Pledge withdrawn." after it would
        # be a lie. Without one a miss stays the silent no-op it always was:
        # an un-claim tapped twice has nothing left to say.
        if is_binary(action["conflict_message"]) and
             Autogenesis.ActionExecutor.Dates.cas_miss?(action, rows, matches) do
          {Map.put(state, @halt_key, true), conflict_effects(action, state, effects)}
        else
          delete_matched(action, name, build_id, rows, matches, guard, state, effects)
        end
    end
  end

  defp delete_matched(action, name, build_id, rows, matches, guard, state, effects) do
    {dropped, records} =
      Enum.split_with(rows, fn r -> matches.(r) and guard.(r) end)

    effects =
      Autogenesis.ActionExecutor.Dates.own_blocked_effects(Autogenesis.ActionExecutor.Dates.guarded_action(action, state), effects, dropped == [] and
        Enum.any?(rows, fn r -> matches.(r) and not guard.(r) end))

    # Delete ONLY the matched rows by id (no array rewrite).
    Autogenesis.ActionExecutor.CollectionOps.coll_delete(
      build_id,
      name,
      Enum.map(dropped, &Map.get(&1, "id"))
    )

    # UNDO support: hand the dropped rows to the channel as an effect. The
    # channel stashes them SERVER-side (never round-tripped through the
    # client) and offers a one-tap restore; the serializer drops this
    # effect so it never reaches the wire.
    effects =
      if dropped == [], do: effects, else: [{:deleted_records, name, dropped} | effects]

    state = Map.put(state, name, records)
    {apply_auto_refresh(build_id, name, state), effects}
  end

  # collection_move: atomically MOVE matched rows from one collection to another
  # — insert into `to` (carrying id / created_by / created_at, plus an optional
  # `set` merge), then delete from `from`. Archive / restore / convert as ONE
  # verb instead of a fragile collection_insert + collection_delete pair. Honors
  # own_only (a member can only move their own rows).
  #
  #   {"type":"collection_move","from":"active","to":"archived",
  #    "match_key":"id","match_value":"$action_payload.id","set":{"archived_at":"$now"}}
  defp do_execute(
         %{
           "type" => "collection_move",
           "from" => from_name,
           "to" => to_name,
           "match_key" => key,
           "match_value" => mv
         } = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(mv, state, action["payload"])
        guard = Autogenesis.ActionExecutor.Dates.own_guard(action, state)
        rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, from_name)

        {moved, _remaining} =
          Enum.split_with(rows, fn r ->
            is_map(r) and Autogenesis.ActionExecutor.Dates.match_value?(Map.get(r, key), resolved_match) and guard.(r)
          end)

        effects =
          Autogenesis.ActionExecutor.Dates.own_blocked_effects(
            Autogenesis.ActionExecutor.Dates.guarded_action(action, state),
            effects,
            moved == [] and
              Enum.any?(rows, fn r ->
                is_map(r) and Autogenesis.ActionExecutor.Dates.match_value?(Map.get(r, key), resolved_match) and not guard.(r)
              end)
          )

        merge =
          case Autogenesis.ActionExecutor.Values.resolve_action_value(action["set"], state, action["payload"]) do
            m when is_map(m) -> m
            _ -> %{}
          end

        # Insert each moved row into the destination (preserving id / created_by /
        # created_at so authorship survives the move), then delete ONLY the ones
        # that actually landed.
        #
        # This used to Enum.each the inserts and then delete every moved id
        # unconditionally. coll_insert can genuinely fail — Collections.insert
        # returns {:error, :collection_full} at the @max_records cap, or an
        # {:error, changeset} — and its result was discarded, so a full
        # destination turned a move into a DELETE. Unrecoverable: collection_move
        # emits no {:deleted_records, …} effect, so the 30s undo stash has
        # nothing to restore from. This is the one collection clause where a
        # failed write destroys data rather than just leaving the cache stale,
        # and it needs no crash or timeout to happen.
        {landed, lost} =
          Enum.split_with(moved, fn r ->
            Autogenesis.ActionExecutor.CollectionOps.coll_insert(build_id, to_name, Map.merge(r, merge)) == :ok
          end)

        Autogenesis.ActionExecutor.CollectionOps.coll_delete(build_id, from_name, Enum.map(landed, &Map.get(&1, "id")))

        effects =
          if lost == [] do
            effects
          else
            Logger.error(
              "collection_move: #{length(lost)} row(s) failed to insert into " <>
                "#{to_name}; left in #{from_name}"
            )

            effects ++
              [
                {:toast,
                 "Moved #{length(landed)} of #{length(moved)} – the rest stayed put.",
                 "warning"}
              ]
          end

        state =
          state
          |> Map.put(from_name, Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, from_name))
          |> Map.put(to_name, Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, to_name))

        state = apply_auto_refresh(build_id, from_name, state)
        state = apply_auto_refresh(build_id, to_name, state)

        {state, effects}
    end
  end

  # react: ONE emoji reaction per person per post — the toggle/replace primitive
  # behind ReactionBar. Keyed on (post, caller): first tap INSERTS, tapping the
  # SAME emoji again REMOVES it (toggle off), a DIFFERENT emoji REPLACES it.
  # created_by is server-authoritative (a client can't forge whose reaction it
  # is), so per-emoji counts and each viewer's own highlight fall straight out of
  # the synced reactions collection with no client identity logic. Inherently
  # own-only — a caller can only ever touch their OWN reaction. Works on any
  # data-sourced post: the ReactionBar passes the row id + the tapped emoji.
  #
  #   {"type":"react","collection":"reactions","post_id":"$action_payload.post_id",
  #    "emoji":"$action_payload.emoji"}
  defp do_execute(%{"type" => "react", "collection" => name} = action, state, effects, _depth) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        caller = get_in(state, ["$context", "caller_id"])
        post_field = to_string(action["post_field"] || "post_id")
        emoji_field = to_string(action["emoji_field"] || "emoji")
        post_id = Autogenesis.ActionExecutor.Derivations.scalar(Autogenesis.ActionExecutor.Values.resolve_action_value(action["post_id"], state, action["payload"]))
        emoji = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(action["emoji"], state, action["payload"]))

        cond do
          is_nil(caller) or post_id == "" or emoji == "" ->
            {state, effects}

          true ->
            rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)

            mine =
              Enum.find(rows, fn r ->
                is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, post_field)) == post_id and
                  Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, "created_by")) == Autogenesis.ActionExecutor.Derivations.scalar(caller)
              end)

            cond do
              is_nil(mine) ->
                Autogenesis.ActionExecutor.CollectionOps.coll_insert(build_id, name, %{
                  "id" => Ecto.UUID.generate(),
                  post_field => post_id,
                  emoji_field => emoji,
                  "created_by" => caller,
                  "created_at" => DateTime.utc_now() |> DateTime.to_iso8601()
                })

              to_string(Map.get(mine, emoji_field)) == emoji ->
                # Same emoji tapped again → remove (toggle off).
                Autogenesis.ActionExecutor.CollectionOps.coll_delete(build_id, name, [Map.get(mine, "id")])

              true ->
                # Different emoji → replace the caller's single reaction.
                Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, [Map.put(mine, emoji_field, emoji)])
            end

            records = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
            {apply_auto_refresh(build_id, name, Map.put(state, name, records)), effects}
        end
    end
  end

  # vote: ONE vote per person per poll — react's twin, for the question rather
  # than the reaction. Keyed on (poll, caller): first tap RECORDS a vote, the
  # SAME option again WITHDRAWS it, a DIFFERENT option REPLACES it. created_by
  # is server-authoritative, so one-vote-per-person is the PLATFORM's guarantee
  # rather than something each page has to get right — and nine corpus
  # templates were each getting it right, or in game-night's case wrong,
  # separately.
  #
  # WHY THIS EXISTS. The Poll doctrine said "your action bumps that option's
  # votes (array_increment_field)", and a counter has no idea who tapped it:
  # one person taps twice and the bar says two. That is the claim-steal shape
  # one component over — a write addressed by WHAT rather than by WHO — and it
  # is closed the same way, by making the match the enforcement point.
  #
  # TWO HOMES, because the corpus has two: a durable `collection` (where a
  # vote belongs, and what react uses) or a `target` $state array (what four
  # templates already bake). The DECISION is identical for both and lives in
  # vote_outcome/6; only the write differs.
  #
  # `poll_id` is OPTIONAL — a page with one question needs no id, and omitting
  # it scopes the vote to the caller alone. The tally is an array_group_count
  # over the rows, whose {label, value} shape is exactly what Poll reads.
  #
  #   {"type":"vote","collection":"votes","choice":"$action_payload.option"}
  #
  # NOT "poll_id":"$action_payload.id" off a Poll: a Poll tap's id is the
  # tapped OPTION's, so every option became its own poll and one person could
  # vote for all of them (doctrine test, Sep 30 2026).
  defp do_execute(%{"type" => "vote", "collection" => name} = action, state, effects, _depth) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)

        case vote_outcome(action, state, rows) do
          :noop ->
            {state, effects}

          {:record, row} ->
            Autogenesis.ActionExecutor.CollectionOps.coll_insert(build_id, name, row)
            reload_voted(build_id, name, state, effects)

          {:withdraw, row} ->
            Autogenesis.ActionExecutor.CollectionOps.coll_delete(build_id, name, [Map.get(row, "id")])
            reload_voted(build_id, name, state, effects)

          {:replace, row} ->
            Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, [row])
            reload_voted(build_id, name, state, effects)
        end
    end
  end

  defp do_execute(%{"type" => "vote", "target" => t} = action, state, effects, _depth) do
    rows = get_target(state, t, []) |> List.wrap()

    case vote_outcome(action, state, rows) do
      :noop ->
        {state, effects}

      {:record, row} ->
        {put_target(state, t, rows ++ [row]), effects}

      {:withdraw, row} ->
        {put_target(state, t, Enum.reject(rows, &same_row?(&1, row))), effects}

      {:replace, row} ->
        {put_target(state, t, Enum.map(rows, fn r -> if same_row?(r, row), do: row, else: r end)),
         effects}
    end
  end

  defp reload_voted(build_id, name, state, effects) do
    records = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
    {apply_auto_refresh(build_id, name, Map.put(state, name, records)), effects}
  end

  # A vote row is identified by its id when it has one (a collection row always
  # does; an array row gets one on insert), and otherwise by the pair that
  # makes it unique anyway.
  defp same_row?(a, b) when is_map(a) and is_map(b) do
    case {Map.get(a, "id"), Map.get(b, "id")} do
      {x, y} when not is_nil(x) and not is_nil(y) -> Autogenesis.ActionExecutor.Derivations.scalar(x) == Autogenesis.ActionExecutor.Derivations.scalar(y)
      _ -> false
    end
  end

  defp same_row?(_, _), do: false

  # THE DECISION, shared by both homes and pure over the rows it is given:
  # :noop | {:record, row} | {:withdraw, row} | {:replace, row}.
  defp vote_outcome(action, state, rows) do
    caller = get_in(state, ["$context", "caller_id"])
    poll_field = to_string(action["poll_field"] || "poll_id")
    choice_field = to_string(action["choice_field"] || "choice")
    poll_id = to_string(Autogenesis.ActionExecutor.Derivations.scalar(Autogenesis.ActionExecutor.Values.resolve_action_value(action["poll_id"], state, action["payload"])))
    choice = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(action["choice"], state, action["payload"]))

    if is_nil(caller) or choice == "" do
      :noop
    else
      mine =
        Enum.find(rows, fn r ->
          is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, "created_by")) == Autogenesis.ActionExecutor.Derivations.scalar(caller) and
            (poll_id == "" or to_string(Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, poll_field))) == poll_id)
        end)

      cond do
        is_nil(mine) ->
          {:record,
           %{
             "id" => Ecto.UUID.generate(),
             poll_field => poll_id,
             choice_field => choice,
             "created_by" => caller,
             "created_at" => DateTime.utc_now() |> DateTime.to_iso8601()
           }}

        to_string(Map.get(mine, choice_field)) == choice ->
          # The same option tapped again → withdraw. The platform's two other
          # voting affordances (react and DatePoll) both toggle, so a third
          # that could not take a vote back would be the odd one out.
          {:withdraw, mine}

        true ->
          {:replace, Map.put(mine, choice_field, choice)}
      end
    end
  end

  # collection_clear: delete EVERY row in a durable collection (the bulk twin of
  # collection_delete). Powers "delete all / reset / wipe" automations.
  defp do_execute(%{"type" => "collection_clear", "collection" => name}, state, effects, _depth) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
        ids = rows |> Enum.map(&Map.get(&1, "id")) |> Enum.reject(&is_nil/1)

        Autogenesis.ActionExecutor.CollectionOps.coll_delete(build_id, name, ids)

        # UNDO support (capped): a wipe of a huge collection isn't stashed —
        # 500 rows covers real apps.
        effects =
          if rows != [] and length(rows) <= 500,
            do: [{:deleted_records, name, rows} | effects],
            else: effects

        state = Map.put(state, name, [])
        {apply_auto_refresh(build_id, name, state), effects}
    end
  end

  # notify_all: message EVERY member of the build (owner + collaborators) — the
  # fan-out twin of `notify`. Group announcements, "starting soon", "results are
  # in". Optional exclude_caller skips whoever triggered it.
  # notify_all / notify_contact are PRIVILEGED — a fan-out to every member, or an
  # email to a customer. Allowed only when the caller is the OWNER (a co-host too,
  # for notify_contact only – see contact_notify_allowed?/1) (direct
  # dispatch) or the run is an AUTOMATION: a trigger's do-actions (marked below in
  # run_do) or a scheduled/reminder/notification worker (which stamp
  # "suppress_triggers"). A guest or plain participant dispatching one DIRECTLY is
  # a silent no-op — so a shared app can't be used to spam members or phish
  # customers (the payload is interpolated into the body) — while owner actions,
  # triggers, and scheduled sends keep working. Enforced here (not at the channel)
  # so an inline notify inside an otherwise-legit action is skipped, not the whole
  # action rejected.
  defp privileged_notify_allowed?(state) do
    ctx = Map.get(state, "$context", %{})

    # Broadcast/email fan-out is owner- or automation-only. `suppress_triggers`
    # is deliberately NOT accepted here: on_mount also sets it and runs on every
    # client join, so trusting it would authorize a notify_all on every load.
    # Automation workers set "automation" => true explicitly.
    Autogenesis.ActionExecutor.Eval.deep_get(ctx, ["is_owner"]) == true or
      Autogenesis.ActionExecutor.Eval.deep_get(ctx, ["automation"]) == true
  end

  # notify_contact is one email to one person who gave their address, not a
  # fan-out, so the hosting team may send it directly: a co-host tapping the
  # waitlist's "your spot opened" was a silent no-op (owner ruling, Sep 16
  # 2026). `is_host` is stamped server-side (Writes.host?/2) and absent from
  # on_mount's context, so a page load still cannot send one.
  @doc false
  def contact_notify_allowed?(state) do
    privileged_notify_allowed?(state) or
      Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["is_host"]) == true
  end

  # TRIGGER-DRIVEN FAN-OUT BUDGET (Phase 0 hardening). A trigger's do-actions
  # are owner-authored AST, so the TEMPLATE is trusted — but the trip is not:
  # any member (and, come guest-by-possession links, any anonymous guest) can
  # fire the state change that trips it, as fast as the dispatch limit allows.
  # Without a budget, one "announce on RSVP" trigger is a spam amplifier: every
  # trip is a full member+participant fan-out. So a NON-OWNER trip spends from
  # a per-build budget; the owner tripping their own trigger, and true server
  # workers (schedulers/reminders, which pace themselves and never carry a
  # caller), stay unmetered. Over budget = the notify is skipped, the rest of
  # the trigger's actions run — same silent-no-op contract as the permission
  # gate above.
  @trigger_notify_limits [{10, 3_600}, {40, 86_400}]

  @doc false
  def privileged_notify_budget_ok?(state, build_id) do
    ctx = Map.get(state, "$context", %{})

    cond do
      Autogenesis.ActionExecutor.Eval.deep_get(ctx, ["is_owner"]) == true -> true
      Autogenesis.ActionExecutor.Eval.deep_get(ctx, ["automation_source"]) != "trigger" -> true
      true -> Autogenesis.SpamGuard.allow?({:trigger_notify, build_id}, @trigger_notify_limits)
    end
  end

  # Privileged notify bodies interpolate STATE — which on a shared build is
  # attacker-influenced (a guest-written field lands verbatim in everyone's
  # push/email). The template stays the owner's; this only bounds what
  # interpolation can smuggle in: control characters stripped, length capped.
  @notify_message_max_len 500

  @doc false
  def sanitize_notify_message(msg) when is_binary(msg) do
    msg
    |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "")
    |> String.slice(0, @notify_message_max_len)
  end

  def sanitize_notify_message(_), do: ""

  # AN UNKNOWN AUDIENCE NEVER WIDENS. The list is Rsvps.blast_audiences/0, the
  # one the composer and the Manager check too; an absent audience still means
  # everyone (the clause below). This used to fall through to "everyone", which
  # is how the roundup's "coming" reached people who had never answered.
  @blast_audiences Autogenesis.Rsvps.blast_audiences()

  # AUTOMATIONS: an automation's change to the page. Platform-owned, so the
  # gate is notify_all's – the owner, or an automation run (a trigger, a
  # schedule, a fired alert) – and it is QUEUED rather than done here: this
  # clause runs inside the event's state write, and a tree write must not hold
  # that lock. Nothing else in the action vocabulary can reach the tree.
  defp do_execute(%{"type" => "page_edit", "edit_id" => edit_id}, state, effects, _depth) when is_binary(edit_id) do
    case privileged_notify_allowed?(state) && Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      build_id when is_integer(build_id) -> Autogenesis.AutomationEdit.enqueue(build_id, edit_id)
      _ -> :ok
    end

    {state, effects}
  end

  defp do_execute(%{"type" => "page_edit"}, state, effects, _depth), do: {state, effects}

  defp do_execute(%{"type" => "notify_all", "audience" => a}, state, effects, _depth)
       when a not in [nil, ""] and a not in @blast_audiences do
    Logger.warning("notify_all refused an unknown audience #{inspect(a)}; nothing sent")
    {state, effects}
  end

  defp do_execute(%{"type" => "notify_all"} = action, state, effects, _depth) do
    case privileged_notify_allowed?(state) && Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      false ->
        {state, effects}

      nil ->
        {state, effects}

      build_id ->
        message =
          case action["literal_message"] do
            text when is_binary(text) -> sanitize_notify_message(text)
            _ -> sanitize_notify_message(render_message(action["message"], state, action["payload"]))
          end

        if message == "" or not privileged_notify_budget_ok?(state, build_id) do
          {state, effects}
        else
          # ATTRIBUTION: the guest is told when the words are Mimi's — in-app
          # and on push, not only in an email subject line. Stamped HERE, once
          # and after the empty guard above (stamping before it would turn a
          # blank message into a tagged blank one, which is a message), because
          # this is the single point both fan-outs leave from: the member path
          # (`deliver_to`) and the participant path (`notify_participants`).
          # Stamping in either would tag half an audience.
          #
          # `written_by` is PLATFORM-ONLY and safe by construction — notify_all
          # is in @platform_only_actions, so no generated AST can set it — and
          # it defaults to silence, so a path nobody has taught reads exactly
          # as it does today.
          message = Autogenesis.Attribution.stamp(message, action["written_by"], build_id)

          # WHO IS MIMI (Autogenesis.MimiIntro): the first Mimi-authored
          # delivery each guest gets on this event carries one introduction
          # line in its body. Planned once here, dressed per recipient in both
          # fan-outs below, recorded after each. nil unless the words are Mimi's.
          intro = Autogenesis.MimiIntro.plan(build_id, action["written_by"])

          caller_id = get_in(state, ["$context", "caller_id"])
          caller = to_user_id(caller_id)
          exclude = action["exclude_caller"] == true
          channels = notify_channels(action)
          # GAP-PLAN B1 (the Blast): a platform-only audience filter —
          # "everyone" (default) | "members" (account holders) | "guests"
          # (account-less participants). notify_all is not generatable, so
          # this never widens the AST vocabulary.
          # HOST-PLAN §1d adds the RSVP audiences: "going" | "maybe" |
          # "not_responded" — server-owned facts (Autogenesis.Rsvps), so the
          # filter never reads generated state.
          # GOOD-CASE §1 adds "coming" (going ∪ maybe). Anything named and off
          # the list was refused by the clause above; what is left is absent.
          audience =
            case action["audience"] do
              a when a in @blast_audiences -> a
              _ -> "everyone"
            end

          # ALERTS-PLAN §3.2: `only_keys` narrows the audience to named members.
          # PLATFORM-ONLY and safe by construction for `critical`'s reason —
          # notify_all is in @platform_only_actions, so no generated AST can
          # set it. It is what lets the day-before line reach everybody exactly
          # once: the people with a commitment get their own sentence through
          # `only_keys`, and are taken out of the general one through
          # `except_keys` below.
          rsvp_keys = build_id |> rsvp_audience_keys(audience) |> narrow_keys(action["only_keys"])

          critical? = action["critical"] == true

          # PERSON-MUTE: an event's broadcast is from the host who sent it, or
          # – Mimi's own words, a countdown, a cancellation – from the event's
          # owner. `critical` lets a change of plan through to somebody who
          # muted them but is going (`PersonMutes.silence?/3`).
          from = broadcast_sender(build_id, caller)

          # ONE EXCLUSION SET, TWO REASONS: whoever this send is deliberately
          # routing around, plus whoever has turned the event down. Folding the
          # mute in here rather than into `Notifications.deliver/2` is what
          # keeps a cancellation exempt from it — deliver/2 cannot see that it
          # is carrying one, and this can.
          except =
            action["except_keys"]
            |> List.wrap()
            |> Enum.map(&to_string/1)
            |> MapSet.new()
            |> then(fn set ->
              if critical?, do: set, else: MapSet.union(set, Autogenesis.EventMutes.keys(build_id))
            end)

          if audience != "guests" do
            Autogenesis.Sandbox.list_collaborator_users(build_id)
            |> Enum.map(& &1.id)
            |> Enum.reject(fn uid -> exclude and uid == caller end)
            |> Enum.filter(fn uid -> rsvp_keys == :all or MapSet.member?(rsvp_keys, to_string(uid)) end)
            |> Enum.reject(fn uid -> MapSet.member?(except, to_string(uid)) end)
            |> Enum.flat_map(fn uid ->
              # The body and the display text stay the same string, so the
              # push is still titled with the event's name and the line rides
              # the body (Notifications.dispatch(:push, …)).
              {text, introduced?} = Autogenesis.MimiIntro.dress(message, intro, uid)
              data = Autogenesis.MimiIntro.data(broadcast_data(action), action["written_by"], introduced?)
              deliver_to(build_id, uid, text, "app", channels, data,
                from: from, critical: critical?,
                image: notify_image(action),
                # The subject the participants' email has (walk, Journey 14).
                email_subject: account_subject(build_id, action["subject"])
              )
              if introduced?, do: [uid], else: []
            end)
            |> then(&Autogenesis.MimiIntro.record(intro, &1, "app"))
          end

          # Reach account-less PARTICIPANTS too, via the email/phone they left at
          # onboarding — this is what makes "notify everyone" actually reach the
          # long-tail audience (an HOA's residents), not just account holders.
          if audience != "members" do
            notify_participants(
              build_id,
              message,
              if(exclude, do: caller_id, else: nil),
              action["subject"],
              rsvp_keys,
              # PLATFORM-ONLY, and safe by construction: notify_all is in
              # @platform_only_actions, so no generated AST can set this. Only
              # Announce passes it — a change of plan, a cancellation or a
              # restoration reaches a guest who muted the ordinary chatter,
              # because an unsubscribe was never consent to be left standing
              # outside a cancelled event.
              critical?,
              except,
              intro,
              # UX-AUDIT-4 M3: a send to the people who haven't answered –
              # the chase, or the host's "nudge them" – carries the answer
              # buttons the invitation does.
              # UX-AUDIT-5 M2: so does a nudge to the people whose yes came
              # before the day moved, and the change notice that moved it
              # (`answer_buttons`, platform-only like everything here).
              audience in ["not_responded", "unconfirmed"] or action["answer_buttons"] == true
            )
          end

          {state, effects}
        end
    end
  end

  # notify_contact: email ONE specific customer/guest of this build — the
  # targeted twin of notify_all's participant fan-out. THE way a business app
  # reaches a customer ("your order is ready", "your quote is in", "reminder:
  # tomorrow 4pm").
  #
  #   {"type":"notify_contact","to_token":"$action_payload.customer_token",
  #    "message":"...", "subject":"..."?}
  #   or {"email":"$action_payload.email"} instead of to_token.
  #
  # SPAM SAFETY — both addressing modes resolve to a PARTICIPANT of this build:
  # to_token looks up the participant row for that caller token; email must
  # match an email a participant gave at onboarding. So the app can only mail
  # people who joined it and shared their address themselves; every mail
  # carries the signed one-click unsubscribe; email_opt_out is honored; and a
  # per-build daily cap bounds the blast radius. No participant match → silent
  # no-op (never an error the user sees).
  @contact_emails_per_day 200

  defp do_execute(%{"type" => "notify_contact"} = action, state, effects, _depth) do
    case contact_notify_allowed?(state) && Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      false ->
        {state, effects}

      nil ->
        {state, effects}

      build_id ->
        message =
          sanitize_notify_message(render_message(action["message"], state, action["payload"]))

        participant =
          cond do
            message == "" or not privileged_notify_budget_ok?(state, build_id) ->
              nil

            is_binary(action["to_token"]) or is_map(action["to_token"]) ->
              token = Autogenesis.ActionExecutor.Values.resolve_action_value(action["to_token"], state, action["payload"])

              if is_binary(token) and token != "",
                do: Autogenesis.Participants.get(build_id, token)

            true ->
              email = Autogenesis.ActionExecutor.Values.resolve_action_value(action["email"], state, action["payload"])

              if is_binary(email) and email != "" do
                Autogenesis.Participants.by_email(build_id, String.downcase(String.trim(email)))
              end
          end

        with %{email: email, email_opt_out: opt_out} = p <- participant,
             true <- is_binary(email) and email != "" and opt_out != true,
             # WHO MIMI MAY EMAIL (EmailConsent, owner Sep 29 2026).
             true <- Autogenesis.EmailConsent.mailable?(p, Autogenesis.EmailConsent.host_domains(safe_build(build_id))),
             true <- under_contact_email_cap?(build_id),
             true <- under_owner_email_cap?(build_id) do
          subject =
            case action["subject"] do
              s when is_binary(s) and s != "" -> render_message(s, state, action["payload"])
              _ ->
                "#{event_prefix(safe_build(build_id))}#{String.slice(message, 0, 80)}"
            end

          try do
            Autogenesis.Accounts.UserNotifier.deliver_participant_notification(
              email,
              subject,
              message,
              unsubscribe_url(p),
              rejoin: rejoin_link(safe_build(build_id), p),
              # VISUAL-PLAN §2: mail about an event wears the event.
              header_image: Autogenesis.ShareCard.email_image_url(build_id),
              # UX-AUDIT M2: their Reply reaches the host.
              reply_to: Autogenesis.EmailReplies.reply_to(build_id, p.token)
            )

            bump_contact_email_count(build_id)
          rescue
            e -> Logger.warning("notify_contact email failed: #{inspect(e)}")
          end
        else
          _ -> :ok
        end

        {state, effects}
    end
  end

  # Per-build, per-day email cap (approximate — a rare race sends one extra,
  # which is fine; this is a blast-radius bound, not accounting). Stored as a
  # map because the Store's value column casts maps.
  defp under_contact_email_cap?(build_id) do
    contact_email_count(build_id) < @contact_emails_per_day
  rescue
    _ -> true
  end

  defp bump_contact_email_count(build_id) do
    n = contact_email_count(build_id)
    Autogenesis.Sandbox.Store.put(build_id, contact_email_key(), %{"n" => n + 1})
  rescue
    _ -> :ok
  end

  defp contact_email_count(build_id) do
    case Autogenesis.Sandbox.Store.get_raw(build_id, contact_email_key(), %{}) do
      %{"n" => n} when is_integer(n) -> n
      _ -> 0
    end
  end

  defp contact_email_key, do: "contact_emails:#{Date.utc_today() |> Date.to_iso8601()}"

  # Per-OWNER daily cap across ALL their builds. The per-build cap above bounds one
  # app; without this an owner could multiply the blast radius by fanning the same
  # recipient through many builds (M2). ETS fixed-window (blast-radius bound, not
  # accounting — a restart resetting it is fine). Counts the hit as a side effect,
  # so call it LAST in the `with` (after the per-build cap and opt-out pass), only
  # when an email is actually about to send.
  @owner_contact_emails_per_day 500
  defp under_owner_email_cap?(build_id) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{owner_id: owner_id} when is_integer(owner_id) ->
        Autogenesis.SpamGuard.allow?(
          {:owner_contact_email, owner_id},
          [{@owner_contact_emails_per_day, 86_400}]
        )

      _ ->
        true
    end
  rescue
    _ -> true
  end

  # Email every participant who supplied contact. Best-effort and isolated: a mail
  # failure never affects in-app delivery. `skip_token` omits the triggering
  # participant when exclude_caller is set.
  # `subject` is what the owner typed in Notify others; without one the email
  # falls back to the message itself, which is the only thing we know is
  # meaningful to the person receiving it.
  # The member keys an RSVP audience names, or :all for the roster-wide
  # audiences. "not_responded" = everyone on the roster minus who answered.
  defp rsvp_audience_keys(build_id, audience) when audience in ["going", "maybe"] do
    MapSet.new(Autogenesis.Rsvps.member_keys(build_id, audience))
  rescue
    _ -> MapSet.new()
  end

  # GOOD-CASE §1: the people who will be there. Deliberately a UNION of the two
  # statuses rather than a third status — nobody answers "coming", they answer
  # going or maybe, and this is the question a message about the plan asks.
  defp rsvp_audience_keys(build_id, "coming") do
    ["going", "maybe"]
    |> Enum.flat_map(&Autogenesis.Rsvps.member_keys(build_id, &1))
    |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  # UX-AUDIT-2 H3: `Rsvps.chase_keys/1` – the guest list minus who answered,
  # plus the email invitees who never opened their invitation, minus the
  # hosts. It used to be the roster alone, so on an imported list "Nudge
  # them" reached nobody and the host was chased on their own event.
  defp rsvp_audience_keys(build_id, "not_responded") do
    build_id |> Autogenesis.Rsvps.chase_keys() |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  # UX-AUDIT-3 M7: going, admitted, and not ticked paid by a host.
  defp rsvp_audience_keys(build_id, "unpaid") do
    build_id |> Autogenesis.Rsvps.unpaid_keys() |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  # UX-AUDIT-5 M2: going or maybe, said before the day moved and not since.
  # One query for the whole event.
  defp rsvp_audience_keys(build_id, "unconfirmed") do
    build_id |> Autogenesis.DayMove.unconfirmed_keys() |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  # UX-AUDIT-5 M3: on a date-to-be-picked event, the guest list minus who
  # has already picked days (`Rsvps.not_voted_keys/1`).
  defp rsvp_audience_keys(build_id, "not_voted") do
    build_id |> Autogenesis.Rsvps.not_voted_keys() |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  # The place vote's own non-voters (owner, Sep 25 2026) – a desk row's and
  # Mimi's audience, never on the host's own list.
  defp rsvp_audience_keys(build_id, "not_voted_place") do
    build_id |> Autogenesis.Rsvps.not_voted_place_keys() |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  # UX-AUDIT-6 M7: the Can'ts, the people still in line, and who came.
  defp rsvp_audience_keys(build_id, "no") do
    MapSet.new(Autogenesis.Rsvps.member_keys(build_id, "no"), &to_string/1)
  rescue
    _ -> MapSet.new()
  end

  defp rsvp_audience_keys(build_id, "waitlist") do
    build_id |> Autogenesis.Sandbox.get_build!() |> Autogenesis.Attendance.standing() |> Map.get(:waitlist, %{}) |> Map.keys() |> MapSet.new()
  rescue
    _ -> MapSet.new()
  end

  defp rsvp_audience_keys(build_id, "came") do
    build_id |> Autogenesis.Sandbox.get_build!() |> Autogenesis.Attendance.keys() |> MapSet.new(&to_string/1)
  rescue
    _ -> MapSet.new()
  end

  defp rsvp_audience_keys(_build_id, _audience), do: :all

  @doc """
  The member keys a blast `audience` narrows to, or `:all` – the filter
  `notify_all` sends through, for a reader that says who a send WOULD reach
  (`EmailConsent.reach/3`).
  """
  def audience_keys(build_id, audience), do: rsvp_audience_keys(build_id, audience)

  @doc """
  THE GUESTS A SEND EMAILS – one list for the Blast composer's count
  (`EmailConsent.reach/3`) and the send itself (`notify_participants`), so the
  number the host reads before Send is the number that goes. Walk, Journey 33
  (Oct 3 2026): the composer said 4 and the blast reached 6, the two reading
  the roster two different ways.

  `only_keys` is `:all` or a MapSet of member keys; `except` a MapSet (or nil)
  of keys routed around; `skip_token` the sender's own guest token.
  """
  def emailed_participants(build_id, only_keys, except, skip_token, critical?, domains) do
    # The surprise row is read once for the whole fan-out (`mailable?/2` asks
    # it per guest).
    Autogenesis.ReadScope.run(fn -> do_emailed_participants(build_id, only_keys, except, skip_token, critical?, domains) end, only: [:store])
  end

  defp do_emailed_participants(build_id, only_keys, except, skip_token, critical?, domains) do
    build_id
    |> Autogenesis.Participants.with_contact(critical: critical?)
    |> Enum.reject(fn p -> is_binary(skip_token) and p.token == skip_token end)
    |> Enum.filter(fn p -> only_keys == :all or MapSet.member?(only_keys, p.token) end)
    # ALERTS-PLAN §3.1: a guest who turned this event down. `critical` already
    # emptied this set upstream, so a change of plan still reaches them — the
    # same rule the opt-out above follows, and for the same reason.
    |> Enum.reject(fn p -> is_struct(except, MapSet) and MapSet.member?(except, p.token) end)
    # WHO MIMI MAY EMAIL (owner, Sep 29 2026): an address the guest gave
    # themselves, or one at the hosts' own school or workplace – never one a
    # host typed or imported otherwise (EmailConsent). EXCEPT A CHANGE OF
    # PLAN (owner, the same day): a change, a call-off and a back-on reach
    # every address on the event – rare, about the guest's own plans, and
    # nobody reads "it's cancelled" as spam.
    |> Enum.filter(&(critical? or Autogenesis.EmailConsent.mailable?(&1, domains)))
    # WALKS-37-40-PLAN §5: and never the address the event is a surprise for –
    # not even a change of plan.
    |> Enum.reject(&Autogenesis.Surprise.address?(build_id, &1.email))
  end

  defp notify_participants(
         build_id,
         message,
         skip_token,
         subject,
         only_keys \\ :all,
         critical? \\ false,
         except \\ nil,
         intro \\ nil,
         answers? \\ false
       ) do
    line =
      case subject do
        s when is_binary(s) -> String.trim(s)
        _ -> ""
      end

    build = safe_build(build_id)

    # VISUAL-PLAN §2: when the host wrote no subject, the fallback is signed by
    # the EVENT. "Mimi: bring a dish" tells a guest which product sent it;
    # "Friendsgiving: bring a dish" tells them which of their plans it is about,
    # which is the only question anyone asks of a subject line.
    subject_line = if line == "", do: "#{event_prefix(build)}#{message}", else: line

    # The Reply-To's event-level facts, read ONCE for the whole send rather
    # than twice per recipient (audit review, Sep 19 2026).
    reply_to = Autogenesis.EmailReplies.reply_to_for(build || build_id)
    domains = Autogenesis.EmailConsent.host_domains(build)

    recipients = emailed_participants(build_id, only_keys, except, skip_token, critical?, domains)

    # What's new in the chat, one count for the whole send (the chat no longer
    # emails – ChatDelivery.unseen_counts/2).
    chat = Autogenesis.ChatDelivery.unseen_counts(build_id, Enum.map(recipients, &{&1.token, &1.inserted_at}), except_body: message)

    recipients
    |> Enum.flat_map(fn p ->
      if is_binary(p.email) and p.email != "" do
        # WHO IS MIMI: the line rides the email BODY only – the subject above
        # was built from the undressed message.
        {body, introduced?} = Autogenesis.MimiIntro.dress(message, intro, p.token)

        try do
          # GAP-PLAN B3: every delivery to an account-less guest carries
          # their claim-code rejoin link — each blast is also a re-entry
          # point, on any device, no account.
          Autogenesis.Accounts.UserNotifier.deliver_participant_notification(
            p.email,
            subject_line,
            body,
            unsubscribe_url(p),
            rejoin: rejoin_link(build, p),
            chat_line: Autogenesis.ChatDelivery.chat_line(Map.get(chat, p.token, 0)),
            # UX-AUDIT-4 M3: Going · Maybe · Can't make it, each this guest's
            # own link with the answer picked – saved only on their tap.
            answers: if(answers? and build, do: Autogenesis.Invites.answer_links(build, p.claim_code)),
            build: build,
            # Mimi's words (a plan exists only for those) wear her star.
            from_mimi: intro != nil,
            # VISUAL-PLAN §2: the Blast wears the event, not Mimi.
            header_image: Autogenesis.ShareCard.email_image_url(build),
            # UX-AUDIT M2: their Reply reaches the host.
            reply_to: reply_to.(p),
            # Say why it arrived, when it arrived despite an opt-out. Silence
            # would read as the unsubscribe having failed.
            note:
              if(critical? and p.email_opt_out,
                do:
                  "You unsubscribed from this event's emails, so this is the only kind you'll get – a change to the plan itself.",
                else: nil
              )
          )
        rescue
          e -> Logger.warning("participant email failed: #{inspect(e)}")
        end

        if introduced?, do: [p.token], else: []
      else
        []
      end
    end)
    |> then(&Autogenesis.MimiIntro.record(intro, &1, "email"))

    :ok
  rescue
    e ->
      Logger.warning("notify_participants failed: #{inspect(e)}")
      :ok
  end

  # ALERTS-PLAN §3.2 — narrow an audience to named members. `:all` plus a list
  # becomes the list; an existing key set plus a list becomes the overlap, so a
  # named send can never widen the audience filter it was handed.
  defp narrow_keys(keys, only) when is_list(only) and only != [] do
    named = only |> Enum.map(&to_string/1) |> MapSet.new()

    if keys == :all, do: named, else: MapSet.intersection(keys, named)
  end

  defp narrow_keys(keys, _), do: keys

  # "<Event>: " for a subject line, falling back to "Mimi: " when the event has
  # no usable title — a subject that opens with a bare colon reads as broken.
  defp event_prefix(%{title: t}) when is_binary(t) do
    case String.trim(t) do
      "" -> "Mimi: "
      name -> String.slice(name, 0, 60) <> ": "
    end
  end

  defp event_prefix(_), do: "Mimi: "

  # `{title, url}` for the participant's rejoin button, or nil when the build
  # can't be loaded (the email still goes out, just with the generic footer).
  defp rejoin_link(nil, _p), do: nil

  defp rejoin_link(build, p) do
    {build.title, Autogenesis.Invites.rejoin_url(build, p.claim_code)}
  rescue
    _ -> nil
  end

  defp safe_build(build_id) do
    Autogenesis.Sandbox.get_build!(build_id)
  rescue
    _ -> nil
  end

  # The signed, one-click unsubscribe URL for a participant (served by the
  # Phoenix endpoint's /u/:token route).
  defp unsubscribe_url(p) do
    AutogenesisWeb.Endpoint.url() <> "/u/" <> Autogenesis.Participants.unsubscribe_token(p)
  end

  # transfer: atomically move `amount` of a numeric field from one row to another
  # within a collection — the ledger primitive (allowance, points, IOUs).
  # Negative balances allowed (no guardrail).
  defp do_execute(
         %{"type" => "transfer", "collection" => name, "field" => field} = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        from_key = action["from_key"] || "id"
        to_key = action["to_key"] || "id"
        from_val = Autogenesis.ActionExecutor.Values.resolve_action_value(action["from_value"], state, action["payload"])
        to_val = Autogenesis.ActionExecutor.Values.resolve_action_value(action["to_value"], state, action["payload"])
        amount = Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(action["amount"] || 0, state, action["payload"]))
        fname = to_string(field)

        {records, changed} =
          Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
          |> Enum.map_reduce([], fn r, acc ->
            cond do
              is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, from_key)) == Autogenesis.ActionExecutor.Derivations.scalar(from_val) ->
                m = Map.put(r, fname, Autogenesis.ActionExecutor.Eval.numeric(Map.get(r, fname, 0)) - amount)
                {m, [m | acc]}

              is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, to_key)) == Autogenesis.ActionExecutor.Derivations.scalar(to_val) ->
                m = Map.put(r, fname, Autogenesis.ActionExecutor.Eval.numeric(Map.get(r, fname, 0)) + amount)
                {m, [m | acc]}

              true ->
                {r, acc}
            end
          end)

        Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, changed)
        state = Map.put(state, name, records)
        {apply_auto_refresh(build_id, name, state), effects}
    end
  end

  # schedule_once: run an action ONCE at a future time (delay_minutes from now,
  # or an absolute ISO `at`). Powers snooze, "remind me in 2h", auto-close, and
  # delayed follow-ups. The ScheduleRunner sweep fires due entries then drops
  # them. `action_id` names an AST action; or `do` is an inline step list.
  defp do_execute(%{"type" => "schedule_once"} = action, state, effects, _depth) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        fire_at =
          case action["at"] do
            s when is_binary(s) and s != "" ->
              s

            _ ->
              mins =
                Autogenesis.ActionExecutor.Eval.numeric(
                  Autogenesis.ActionExecutor.Values.resolve_action_value(action["delay_minutes"] || 0, state, action["payload"])
                )

              DateTime.utc_now()
              |> DateTime.add(trunc(mins) * 60, :second)
              |> DateTime.to_iso8601()
          end

        entry = %{
          "id" => Ecto.UUID.generate(),
          "fire_at" => fire_at,
          # PER-SURFACE (Phase 3b): stamp the surface this action is running on
          # so the deferred sweep fires it back into the SAME state row.
          # collection_surface/0 reads the process-local surface set by
          # execute/3 (defaults to "internal").
          "surface" => Autogenesis.ActionExecutor.CollectionOps.collection_surface(),
          "action_id" => action["action_id"],
          "do" => action["do"]
        }

        existing =
          case Autogenesis.Sandbox.Store.get_raw(build_id, "deferred", %{"entries" => []}) do
            %{"entries" => l} when is_list(l) -> l
            _ -> []
          end

        Autogenesis.Sandbox.Store.put(build_id, "deferred", %{"entries" => existing ++ [entry]})
        {state, effects}
    end
  end

  # pick_winner: randomly select `count` rows from a collection, optionally mark
  # them (mark_field/mark_value), privately notify each winner (notify_message),
  # and set a shared state_flag. Raffles, giveaways, daily spotlight, turn-picker.
  defp do_execute(
         %{"type" => "pick_winner", "collection" => name} = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        count = max(1, trunc(Autogenesis.ActionExecutor.Eval.numeric(action["count"] || 1)))
        mark_field = action["mark_field"]

        mark_value =
          if Map.has_key?(action, "mark_value"),
            do: Autogenesis.ActionExecutor.Values.resolve_action_value(action["mark_value"], state, action["payload"]),
            else: true

        notify_msg = action["notify_message"]
        flag = action["state_flag"]
        user_field = action["user_field"] || "created_by"

        rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name) |> Enum.filter(&is_map/1)
        winners = rows |> Enum.shuffle() |> Enum.take(count)
        winner_ids = MapSet.new(winners, &Map.get(&1, "id"))

        if is_binary(mark_field) and mark_field != "" do
          updated =
            rows
            |> Enum.filter(fn r -> MapSet.member?(winner_ids, Map.get(r, "id")) end)
            |> Enum.map(fn r -> Map.put(r, mark_field, mark_value) end)

          Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, updated)
        end

        if is_binary(notify_msg) and notify_msg != "" do
          Enum.each(winners, fn w ->
            deliver_to(build_id, to_user_id(Map.get(w, user_field)), notify_msg, "app")
          end)
        end

        records = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
        state = Map.put(state, name, records)
        state = if is_binary(flag) and flag != "", do: Map.put(state, flag, true), else: state
        {apply_auto_refresh(build_id, name, state), effects}
    end
  end

  # ====================================================================
  # SECRET ASSIGNMENT — the "secret santa / gift exchange" draw. Participants
  # are rows in a collection (each carries the joiner's user_id via the
  # auto-stamped "created_by"). We shuffle them into a single ring so each gives
  # to the next (a derangement — nobody draws themselves), then PRIVATELY notify
  # each giver their giftee. The pairings are NEVER written to shared state, so
  # the secret holds: they live only in per-user notifications + a server-side
  # Store record (for re-reveal). Sets a shared `state_flag` so the UI can show
  # "drawn" without exposing who-gives-to-whom.
  # ====================================================================
  defp do_execute(
         %{"type" => "secret_assign", "collection" => coll} = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        name_field = action["name_field"] || "name"
        user_field = action["user_field"] || "created_by"
        wishlist_field = action["wishlist_field"] || "wishlist"
        template = action["message"] || "🎁 You're giving a gift to {receiver}!"
        flag = action["state_flag"] || "drawn"

        people =
          Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, coll)
          |> Enum.filter(fn r -> is_map(r) and is_integer(to_user_id(Map.get(r, user_field))) end)

        if length(people) < 2 do
          # Not enough to draw — leave state untouched (the UI gates the button).
          {state, effects}
        else
          ring = Enum.shuffle(people)
          n = length(ring)

          assignments =
            ring
            |> Enum.with_index()
            |> Enum.map(fn {giver, i} -> {giver, Enum.at(ring, rem(i + 1, n))} end)

          # Server-side record (NOT broadcast) so a participant can re-reveal.
          store =
            Enum.reduce(assignments, %{}, fn {giver, receiver}, acc ->
              Map.put(acc, to_string(to_user_id(Map.get(giver, user_field))), %{
                "receiver" => to_string(Map.get(receiver, name_field)),
                "wishlist" => to_string(Map.get(receiver, wishlist_field) || "")
              })
            end)

          Autogenesis.Sandbox.Store.put(build_id, "swap_assignments", store)

          Enum.each(assignments, fn {giver, receiver} ->
            deliver_private(
              build_id,
              to_user_id(Map.get(giver, user_field)),
              render_secret_msg(template, receiver, name_field, wishlist_field)
            )
          end)

          {Map.put(state, flag, true), effects}
        end
    end
  end

  # secret_reveal: re-send the CALLER their own assignment privately (for "I
  # forgot who I got"). Reads the server-side Store record; never exposes others.
  defp do_execute(%{"type" => "secret_reveal"} = action, state, effects, _depth) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        caller = to_user_id(get_in(state, ["$context", "caller_id"]))
        template = action["message"] || "🎁 You're giving a gift to {receiver}!"
        store = Autogenesis.Sandbox.Store.get_raw(build_id, "swap_assignments", %{})

        mine = is_map(store) && is_integer(caller) && Map.get(store, to_string(caller))

        case mine do
          %{"receiver" => r} = a ->
            msg =
              template
              |> String.replace("{receiver}", to_string(r))
              |> String.replace("{wishlist}", to_string(a["wishlist"] || ""))

            deliver_private(build_id, caller, msg)

          _ ->
            deliver_private(
              build_id,
              caller,
              "No assignment yet – ask the organizer to draw names."
            )
        end

        {state, effects}
    end
  end

  defp render_secret_msg(template, receiver, name_field, wishlist_field) do
    name = to_string(Map.get(receiver, name_field) || "someone")
    wl = to_string(Map.get(receiver, wishlist_field) || "")

    template
    |> String.replace("{receiver}", name)
    |> String.replace("{wishlist}", wl)
  end

  defp deliver_private(build_id, user_id, message),
    do: deliver_to(build_id, user_id, message, "swap")

  # Deliver a one-off notification to a single user (used by the secret draw,
  # notify_all fan-out, and pick_winner). Non-integer user ids no-op. [channels]
  # is an optional delivery-channel list (nil ⇒ in-app only); notify_all passes
  # the automation's chosen channels so group announcements can email/push too.
  defp deliver_to(build_id, user_id, message, topic, channels \\ nil, data \\ %{}, opts \\ [])

  defp deliver_to(build_id, user_id, message, topic, channels, data, opts)
       when is_integer(build_id) and is_integer(user_id) and is_binary(message) do
    Autogenesis.Notifications.deliver(
      %{
        id: nil,
        user_id: user_id,
        build_id: build_id,
        channels: channels,
        display_text: message,
        email_subject: Keyword.get(opts, :email_subject)
      },
      %{
        rule_id: nil,
        user_id: user_id,
        build_id: build_id,
        topic: topic,
        message: message,
        data: data,
        from_user_ids: List.wrap(Keyword.get(opts, :from)),
        critical: Keyword.get(opts, :critical) == true,
        image: Keyword.get(opts, :image)
      }
    )
  end

  defp deliver_to(_, _, _, _, _, _, _), do: :ok

  # The participants' subject as an account holder's email says it: the
  # sender's own, else the event's name and "an update" – never the body.
  defp account_subject(build_id, subject) when is_binary(subject) and subject != "" do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{title: t} when is_binary(t) and t != "" ->
        if String.contains?(subject, t), do: subject, else: "#{t} – #{subject}"

      _ ->
        subject
    end
  rescue
    _ -> subject
  end

  defp account_subject(_build_id, _subject), do: nil

  # MEDIA-AUDIT U8: a picture for the push. PLATFORM-ONLY and safe by
  # construction – notify_all is in @platform_only_actions, so no generated
  # AST can set it – and only ever one of our own https addresses.
  defp notify_image(%{"image" => "https://" <> _ = url}), do: url
  defp notify_image(_), do: nil

  # PERSON-MUTE: whose broadcast this is. The host who sent it when a host
  # sent it; otherwise (Mimi, a countdown, a cancellation) the event's owner.
  defp broadcast_sender(build_id, caller) do
    case Autogenesis.Sandbox.get_build(build_id) do
      %{owner_id: owner} = build ->
        if is_integer(caller) and Autogenesis.Sandbox.host?(build, caller), do: caller, else: owner

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  # A host send's id on each in-app copy, so the host can correct it later
  # (Autogenesis.SentMessages). Platform-only: notify_all is never generatable.
  defp broadcast_data(%{"broadcast_id" => id}) when is_binary(id) and id != "",
    do: %{"broadcast_id" => id}

  defp broadcast_data(_), do: %{}

  # Resolve a notification message. A string is interpolated (embedded
  # $action_payload.x / $state.x are filled in-place); anything else falls back
  # to whole-value resolution.
  defp render_message(msg, state, payload) when is_binary(msg),
    do: inject_text(msg, state, payload)

  defp render_message(msg, state, payload),
    do: to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(msg, state, payload))

  # ====================================================================
  # DYNAMIC FIELD WRITE — set a record field whose NAME comes from the
  # payload. This is the primitive behind Table inline-edit and custom
  # (user-defined) fields: the UI tree stays declarative (it only emits
  # {id, field, value}); the authoritative write lives here, server-side.
  # Custom-field values are stored as flat top-level record keys, so a plain
  # Map.put preserves sibling fields (no deep-merge needed).
  # ====================================================================
  defp do_execute(
         %{"type" => "array_set_field", "target" => t, "match_value" => mv} = action,
         state,
         effects,
         _depth
       ) do
    key = action["match_key"] || "id"
    list = get_target(state, t, [])
    resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(mv, state, action["payload"])
    field = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(action["field"], state, action["payload"]))
    value = Autogenesis.ActionExecutor.Values.resolve_action_value(action["value"], state, action["payload"])
    # own_only/own_field, like every other row write. It was missing here and
    # nowhere else in the family (array_remove, array_update, collection_update,
    # collection_delete, collection_move and collection_set_field twenty lines
    # below all take it), so a declared own_only was ACCEPTED by the integrity
    # validator as a guard and then ignored at execution — a gate with nothing
    # behind it, on the one write the doctrine's own rename recipe uses.
    # Authorization is per ACTION, not per row: once a caller is admitted,
    # nothing else constrained WHICH row their payload named.
    guard = Autogenesis.ActionExecutor.Dates.own_guard(action, state)

    new_list =
      if field == "" do
        list
      else
        Enum.map(list, fn item ->
          if is_map(item) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(item, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match) and guard.(item),
            do: Map.put(item, field, value),
            else: item
        end)
      end

    {put_target(state, t, new_list), effects}
  end

  defp do_execute(
         %{"type" => "collection_set_field", "collection" => name, "match_value" => mv} = action,
         state,
         effects,
         _depth
       ) do
    case Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state) do
      nil ->
        {state, effects}

      build_id ->
        key = action["match_key"] || "id"
        resolved_match = Autogenesis.ActionExecutor.Values.resolve_action_value(mv, state, action["payload"])
        field = to_string(Autogenesis.ActionExecutor.Values.resolve_action_value(action["field"], state, action["payload"]))
        value = Autogenesis.ActionExecutor.Values.resolve_action_value(action["value"], state, action["payload"])

        if field == "" do
          {state, effects}
        else
          guard = Autogenesis.ActionExecutor.Dates.own_guard(action, state)

          {changed, records} =
            Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name)
            |> Enum.map_reduce([], fn r, acc ->
              if is_map(r) and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, key)) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match) and
                   guard.(r) do
                merged = Map.put(r, field, value)
                {merged, [merged | acc]}
              else
                {r, acc}
              end
            end)
            |> then(fn {records, changed} -> {changed, records} end)

          Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, changed)
          state = Map.put(state, name, records)

          # Addressed a row but did not own it: say so, like update and delete.
          effects =
            Autogenesis.ActionExecutor.Dates.own_blocked_effects(
              Autogenesis.ActionExecutor.Dates.guarded_action(action, state),
              effects,
              changed == [] and
                Enum.any?(records, fn r ->
                  is_map(r) and
                    Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, key)) ==
                      Autogenesis.ActionExecutor.Derivations.scalar(resolved_match)
                end)
            )

          {apply_auto_refresh(build_id, name, state), effects}
        end
    end
  end

  # ====================================================================
  # COLLECTION FETCH — per-row live data over a durable collection
  # ====================================================================
  # "For each row of <collection> (bounded, concurrent), fetch <topic> with
  # params drawn from the row's fields, and write selected result fields
  # back onto the row." The iteration lives HERE — platform-owned, capped,
  # fail-soft per row — because the AST's action vocabulary is deliberately
  # loop-free: without this primitive every multi-source tracker degraded
  # to hand-authored fixed slots (watch1/watch2/watch3), capping capacity
  # at authoring time. Same philosophy as `checkout` owning its per-line
  # loop: the bound and the concurrency are the platform's, never the AST's.
  #
  #   {"type": "collection_fetch", "collection": "watches",
  #    "topic": "web_extract",
  #    "params": {"url": "$row.url", "fields": [...]},
  #    "into": {"price": "price", "found_title": "title"},
  #    "where": [{"field": "id", "op": "eq", "value": "$action_payload"}],
  #    "stamp": "checked_at"}
  #
  # * params — "$row.<field>" tokens read the CURRENT row (whole-value or
  #   inline); everything else resolves like any action value. A row whose
  #   $row-sourced whole-value param resolves BLANK is skipped: a watch
  #   without a URL is an empty slot, not an error.
  # * into — row_field => result_field. List-shaped topics (web_extract)
  #   read from the FIRST record; map-shaped topics read the field
  #   directly. A missing/nil result field never overwrites the row's
  #   prior value — stale truth beats confident blanks.
  # * where — optional row filter (field/op/value, value resolved), which
  #   is also how "re-check just this row" works: match on id against
  #   $action_payload.
  # * stamp — optional row field set to $now (ISO) on each successful fetch.
  # * Bounds: at most @collection_fetch_max_rows rows per run — truncation
  #   is LOGGED, never silent — and @collection_fetch_concurrency fetches
  #   in flight. A slow/cold topic returns its warming error per row and
  #   that row simply keeps its prior fields; DataResolver's fail-soft
  #   layer means no row can crash or stall the state server.
  #
  #   THE BUDGET MUST FIT INSIDE StateServer's CALL TIMEOUT (30s). This whole
  #   clause runs inside StateServer.update_on, and the caller's GenServer.call
  #   gives up at @default_timeout — but the server does NOT: it runs the updater
  #   to completion and persists the result. Past that line every second of work
  #   is not just wasted, it is harmful: the channel has already replied "Action
  #   failed" and skipped dedup_mark, so the client's retry re-runs an action
  #   whose state is about to land anyway.
  #
  #   Worst case is ceil(max_rows / concurrency) waves x row_timeout. At 20/6/15s
  #   that was 4 x 15s = 60s — DOUBLE the caller's patience, reachable with no bug
  #   at all, just a cold provider. 18/6/6s is 3 x 6s = 18s, comfortably inside 30s
  #   with room for the surrounding load/refresh round-trips. A row that needs more
  #   than 6s keeps its prior fields, which is what a slow row does already.
  @collection_fetch_max_rows 18
  @collection_fetch_concurrency 6
  @collection_fetch_row_timeout_ms 6_000

  defp do_execute(
         %{
           "type" => "collection_fetch",
           "collection" => name,
           "topic" => topic,
           "params" => raw_params
         } = action,
         state,
         effects,
         _depth
       )
       when is_binary(topic) and is_map(raw_params) do
    # LIVE-DATA-PLAN §3: a frozen event leaves its rows exactly as they are
    # (a row-driven fetch has no single value to settle; the rows ARE it).
    frozen? = get_in(state, ["$context", "data_frozen"]) == true

    case if(frozen?, do: nil, else: Autogenesis.ActionExecutor.CollectionOps.ctx_build_id(state)) do
      nil ->
        {state, effects}

      build_id ->
        all_rows = Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, name) |> Enum.filter(&is_map/1)

        candidates =
          case action["where"] do
            clauses when is_list(clauses) and clauses != [] ->
              Enum.filter(all_rows, fn r ->
                Enum.all?(clauses, &Autogenesis.ActionExecutor.CollectionOps.collection_fetch_where_ok?(r, &1, state, action["payload"]))
              end)

            _ ->
              all_rows
          end

        if length(candidates) > @collection_fetch_max_rows do
          Logger.warning(
            "collection_fetch #{name}: #{length(candidates)} rows match, fetching the first " <>
              "#{@collection_fetch_max_rows} (platform cap)"
          )
        end

        taken = Enum.take(candidates, @collection_fetch_max_rows)

        outcomes =
          taken
          |> Task.async_stream(
            fn row -> Autogenesis.ActionExecutor.CollectionOps.collection_fetch_row(topic, raw_params, row, state, action["payload"]) end,
            max_concurrency: @collection_fetch_concurrency,
            timeout: @collection_fetch_row_timeout_ms,
            on_timeout: :kill_task,
            ordered: true
          )
          |> Enum.map(fn
            {:ok, outcome} -> outcome
            {:exit, _reason} -> {:error, :row_fetch_timeout}
          end)

        into = Autogenesis.ActionExecutor.CollectionOps.collection_fetch_into_spec(action["into"])
        now_iso = DateTime.utc_now() |> DateTime.to_iso8601()

        changed =
          taken
          |> Enum.zip(outcomes)
          |> Enum.flat_map(fn
            {row, {:ok, result}} ->
              updates = Autogenesis.ActionExecutor.CollectionOps.collection_fetch_updates(result, into)

              updates =
                case action["stamp"] do
                  s when is_binary(s) and s != "" -> Map.put(updates, s, now_iso)
                  _ -> updates
                end

              merged = Map.merge(row, updates)
              if merged == row, do: [], else: [merged]

            {_row, _skip_or_error} ->
              []
          end)

        if changed == [] do
          {state, effects}
        else
          Autogenesis.ActionExecutor.CollectionOps.coll_update(build_id, name, changed)
          updated_by_id = Map.new(changed, fn r -> {Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, "id")), r} end)

          new_records =
            Enum.map(all_rows, fn r ->
              Map.get(updated_by_id, Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, "id")), r)
            end)

          state = Map.put(state, name, new_records)
          {apply_auto_refresh(build_id, name, state), effects}
        end
    end
  end

  # ====================================================================
  # FALLBACK
  # ====================================================================

  defp do_execute(unknown_action, state, effects, _depth) do
    Logger.warning(
      "ActionExecutor: unrecognized action shape: #{inspect(unknown_action["type"])}"
    )

    {state, effects}
  end

  # AUTO-REFRESH: after a collection mutation, replay the collection's remembered
  # collection_query (joins + order_by + where, re-resolved against current
  # state) into the target the app actually binds. If the collection was never
  # queried (no cached spec), the mutation's own state[name] write already holds
  # the fresh raw rows, so we leave it as-is. Purely additive: an explicit
  # trailing collection_query the LLM still writes remains valid (idempotent).
  defp apply_auto_refresh(build_id, name, state) do
    surface = Autogenesis.ActionExecutor.CollectionOps.collection_surface()
    ast = get_in(state, ["$context", "ast"])
    Autogenesis.CollectionViews.for_write(build_id, surface, name, ast)
    |> Enum.reduce(state, fn query, acc ->
      {refreshed, _} = do_execute(Map.put(query, "__skip_cache__", true), acc, [], 0)
      refreshed
    end)
  end

  @doc false
  def inject_state_into_string(expression, state, payload \\ nil),
    do: inject(expression, state, payload, "0")

  @doc """
  The same fill-in for a sentence a PERSON reads – a notify, a message to
  everyone, a toast, share text. A blank is blank there, not "0": the "0"
  convention keeps conditions evaluable, and in a sentence it told a host
  "Bo is bringing 0" (WALK-LOG journey 4).
  """
  def inject_text(expression, state, payload \\ nil), do: inject(expression, state, payload, "")

  defp inject(expression, state, payload, blank) do
    expression
    # CAPABILITY LAYER (Phase 4): $member.<ref>.<facet> FIRST, before the
    # $action_payload / $state passes — a $member path may itself embed one of
    # those as its <ref> (e.g. "$member.$action_payload.uid.name"), so it must
    # resolve as a whole before the inner tokens are rewritten. Empty convention
    # "0" like the other passes, so conditions stay evaluable.
    # PATH REGEXES (all passes): a path is dot-JOINED segments and can never
    # END with a dot — the old greedy class ([a-zA-Z0-9_\.]+) swallowed the
    # sentence period in "about the topic: $local.topic_input. Return JSON",
    # splitting to ["topic_input", ""], deep-getting into the STRING value →
    # nil → the "0" empty convention. Every llm_prompt whose binding sat at a
    # sentence boundary asked the model about the topic "0".
    |> then(fn s ->
      Regex.replace(~r/\$member\.([a-zA-Z0-9_$]+(?:\.[a-zA-Z0-9_$]+)*)/, s, fn _full, path ->
        case String.split(path, ".") |> Enum.split(-1) do
          {ref_parts, [facet]} when ref_parts != [] ->
            member_id = Autogenesis.ActionExecutor.Values.resolve_member_ref(ref_parts, state, payload)
            viewer = Map.get(state, "$context", %{})
            val = Autogenesis.Accounts.MemberProfile.project(viewer, member_id, facet)
            if val == nil || val == "", do: blank, else: Autogenesis.ActionExecutor.Derivations.scalar(val)

          _ ->
            blank
        end
      end)
    end)
    # First pass: handle dotted action_payload references like $action_payload.field.
    # These get resolved as deep lookups into the payload map.
    |> then(fn s ->
      Regex.replace(~r/\$action_payload\.([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)*)/, s, fn _full, path ->
        parts = String.split(path, ".")

        val =
          case payload do
            map when is_map(map) -> Autogenesis.ActionExecutor.Eval.deep_get(map, parts)
            _ -> nil
          end

        if val == nil || val == "", do: blank, else: Autogenesis.ActionExecutor.Derivations.scalar(val)
      end)
    end)
    # Second pass: bare $action_payload (the whole payload as a single value).
    # Stays as-is from the original logic — replaces the entire token with the stringified payload.
    |> String.replace("$action_payload", Autogenesis.ActionExecutor.Derivations.scalar(payload || ""))
    # Owner-fill profile primitive (Phase 3): $profile.owner.<field> → the
    # build owner's handle from the context snapshot. Same empty convention
    # as the state/context passes below ("0"), so conditions stay evaluable.
    |> then(fn s ->
      Regex.replace(~r/\$profile\.owner\.([a-zA-Z0-9_]+)/, s, fn _full, field ->
        val = Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["owner_socials", field])
        if val == nil || val == "", do: blank, else: Autogenesis.ActionExecutor.Derivations.scalar(val)
      end)
    end)
    # Third pass: state/context/local lookups. $local reads must see a write made
    # EARLIER in this same execution (pending "$local.x" keys) before falling back
    # to the join-time local_state snapshot — mirrors resolve_action_value. Without
    # this, "fetch_data → conditional on the result" sequences (geocode →
    # "$local.my_geo.formatted") always read the STALE pre-fetch value and take
    # the failure branch even when the fetch succeeded.
    |> then(fn s ->
      Regex.replace(~r/\$(state|context|local)\.([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)*)/, s, fn _full, prefix, path ->
        parts = String.split(path, ".")

        val =
          case prefix do
            "context" -> Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), parts)
            "local" -> Autogenesis.ActionExecutor.Values.resolve_local_read(state, parts)
            "state" -> Autogenesis.ActionExecutor.Eval.deep_get(state, parts)
          end

        if val == nil || val == "", do: blank, else: Autogenesis.ActionExecutor.Values.text_scalar(val)
      end)
    end)
  end

  @doc """
  Same path resolution as inject_state_into_string, but auto-quotes
  non-numeric substitutions so Abacus can evaluate string comparisons.

  Examples:
    Input:  "$state.live_data.latest_event.username == \\"sarah\\""
    State:  %{"$state" => %{"live_data" => %{"latest_event" => %{"username" => "sarah"}}}}
    Output: "\\"sarah\\" == \\"sarah\\""

    Input:  "$state.weather.humidity_raw < 40"
    State:  %{"$state" => %{"weather" => %{"humidity_raw" => 35}}}
    Output: "35 < 40"

  Numeric values are left bare; non-numeric strings are wrapped in double quotes.
  """
  def inject_state_into_string_for_trigger(expression, state, payload \\ nil) do
    expression
    # EMPTINESS, decided before any token is replaced.
    #
    # Every other substitution here renders nil and "" as "0" so that numeric
    # comparisons don't fail on a missing value — load-bearing, and not being
    # changed. The cost is that `$item.run_by == ""` compared "0" against "" and
    # was constant FALSE server-side while the Dart engine (which collapses an
    # absent field to "" and string-compares) answered it correctly per row. Six
    # is_open / is_claimed fields in four shipped exemplars sat on that split.
    # The operator is invisible to a token pass, so the comparison is settled
    # HERE, where the raw value is still in hand, and only for the one shape the
    # doctrine calls unanswerable: a reference tested against an empty literal.
    # Emptiness is nil-or-"" exactly, matching the client — a 0 or an empty list
    # is a value, not a blank.
    |> then(fn s ->
      Regex.replace(
        ~r/\$(item|state|context|local)\.([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)*)\s*(==|!=)\s*(?:''|"")/,
        s,
        fn _full, prefix, path, op ->
          parts = String.split(path, ".")

          val =
            case prefix do
              "item" -> if is_map(Map.get(state, "$item")), do: Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$item"), parts)
              "context" -> Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), parts)
              "local" -> Autogenesis.ActionExecutor.Values.resolve_local_read(state, parts)
              "state" -> Autogenesis.ActionExecutor.Eval.deep_get(state, parts)
            end

          blank? = val == nil or val == ""
          if (op == "==") == blank?, do: "1 == 1", else: "1 == 0"
        end
      )
    end)
    # CAPABILITY LAYER: $member.<ref>.<facet> FIRST, mirroring
    # inject_state_into_string — a $member path may embed an $action_payload or
    # $state token as its <ref>, so it must resolve as a whole before the inner
    # tokens are rewritten. Abacus-quoted like every other substitution here, so
    # a facet can be compared in a trigger `when` or a conditional without the
    # value's own characters reaching the parser as syntax.
    |> then(fn s ->
      Regex.replace(~r/\$member\.([a-zA-Z0-9_$]+(?:\.[a-zA-Z0-9_$]+)*)/, s, fn _full, path ->
        case String.split(path, ".") |> Enum.split(-1) do
          {ref_parts, [facet]} when ref_parts != [] ->
            member_id = Autogenesis.ActionExecutor.Values.resolve_member_ref(ref_parts, state, payload)
            viewer = Map.get(state, "$context", %{})
            Autogenesis.ActionExecutor.Values.format_for_abacus(Autogenesis.Accounts.MemberProfile.project(viewer, member_id, facet))

          _ ->
            "0"
        end
      end)
    end)
    # First pass: action_payload.field references (rare in triggers but possible).
    |> then(fn s ->
      Regex.replace(~r/\$action_payload\.([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)*)/, s, fn _full, path ->
        parts = String.split(path, ".")
        val = if is_map(payload), do: Autogenesis.ActionExecutor.Eval.deep_get(payload, parts), else: nil
        Autogenesis.ActionExecutor.Values.format_for_abacus(val)
      end)
    end)
    # Second pass: bare $action_payload.
    |> then(fn s ->
      if String.contains?(s, "$action_payload") do
        String.replace(s, "$action_payload", Autogenesis.ActionExecutor.Values.format_for_abacus(payload))
      else
        s
      end
    end)
    # Owner-fill profile primitive (Phase 3), Abacus-quoted like every other
    # substitution here so string comparisons work in trigger conditions.
    |> then(fn s ->
      Regex.replace(~r/\$profile\.owner\.([a-zA-Z0-9_]+)/, s, fn _full, field ->
        Autogenesis.ActionExecutor.Values.format_for_abacus(Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["owner_socials", field]))
      end)
    end)
    # ROW SCOPE — "$item.<field>", the row a row_compute is enriching.
    #
    # enrich_row/3 binds the row as state["$item"], but until this pass existed
    # nothing resolved the token: the passes below cover $state/$context/$local
    # only, so every row_compute field expression was evaluated against the
    # LITERAL string "$item.foo". The failure was silent and total — "==" fast
    # -pathed to comparing the literal against the RHS (constant false), "<"/">"
    # failed Abacus and fell through to truthy_literal? on the unparsed string
    # (constant true), and arithmetic errored so the field stayed absent. The
    # doctrine's own three worked examples all produced constants. It looked
    # right on screen only because the Dart engine resolves $item correctly and
    # the client merges _derived over _state; what read the constant was
    # everything server-side — a chained array_sum/array_filter, an action gate,
    # a trigger, and pulse. Resolving it here (rather than in eval_row_field)
    # keeps ONE function answerable for "what does a reference resolve to", and
    # a stray $item outside a row context now reads as nothing, which is the
    # same answer the client gives an undefined path.
    |> then(fn s ->
      Regex.replace(~r/\$item\.([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)*)/, s, fn _full, path ->
        row = Map.get(state, "$item")
        val = if is_map(row), do: Autogenesis.ActionExecutor.Eval.deep_get(row, String.split(path, ".")), else: nil
        Autogenesis.ActionExecutor.Values.format_for_abacus(val)
      end)
    end)
    # Third pass: $state / $context / $local references.
    |> then(fn s ->
      Regex.replace(~r/\$(state|context|local)\.([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)*)/, s, fn _full, prefix, path ->
        parts = String.split(path, ".")

        val =
          case prefix do
            "context" -> Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), parts)
            "local" -> Autogenesis.ActionExecutor.Values.resolve_local_read(state, parts)
            "state" -> Autogenesis.ActionExecutor.Eval.deep_get(state, parts)
          end

        Autogenesis.ActionExecutor.Values.format_for_abacus(val)
      end)
    end)
  end

  @doc """
  Public entry to compute derived_keys against a state map. Call this when state
  is first established (initial load / on_mount), so derived values exist before
  the first render — otherwise derived-only UIs (lists/stats bound to derived
  keys) render blank until the first action fires.
  """
  def recompute_derived(state, ast) do
    # Mount/standalone recomputes carry $context IN the state map (builds.ex
    # puts it there temporarily); pin the caller offset from it so date-window
    # derivations anchor on the joining viewer's day. Absent context → 0 (UTC).
    Autogenesis.ActionExecutor.Dates.put_tz_offset(Map.get(state, "$context") || %{})
    Autogenesis.ActionExecutor.Values.recompute_derived_keys(state, ast)
  end

  @doc """
  Recompute a set of PER-VIEWER derived keys against `state` as one viewer.

  `entries` is an ORDERED list of `%{key:, spec:, sources:}` — built by
  `StateProjection.viewer_derived/1`, sorted by its rank so a chain's source is
  computed before its consumer. `viewer_context` carries that viewer's
  `caller_id` (what `mine` matches on) and `caller_tz_offset` (what a date
  window chained off it anchors to).

  This exists so the projection layer never grows a second derivation engine:
  the same `compute_derivation/2` clauses answer here as in a dispatch. The
  caller's `$context` is restored afterwards, and the process-local tz offset
  is put back, because the egress path runs inside the channel process rather
  than inside a serialized action run.
  """
  def derive_for_viewer(state, entries, viewer_context)
      when is_map(state) and is_list(entries) and is_map(viewer_context) do
    prev = Autogenesis.ActionExecutor.Dates.peek_tz_offset()
    Autogenesis.ActionExecutor.Dates.put_tz_offset(viewer_context)

    try do
      Autogenesis.ActionExecutor.Values.do_derive_for_viewer(state, entries, viewer_context)
    after
      Autogenesis.ActionExecutor.Dates.restore_tz_offset(prev)
    end
  end

  def derive_for_viewer(state, _entries, _viewer_context), do: state

  @doc """
  UNDO for collection deletes: re-insert previously-deleted rows (original
  ids and created_by/created_at stamps intact) and refresh the in-state copy
  through the remembered view. Called by the channel's undo_last_delete with
  rows the SERVER stashed — never with client-supplied payloads (a client
  payload here would be an arbitrary-insert hole).
  """
  def restore_records(build_id, collection, records, state)
      when is_integer(build_id) and is_binary(collection) and is_list(records) do
    Enum.each(records, fn r ->
      if is_map(r), do: Autogenesis.ActionExecutor.CollectionOps.coll_insert(build_id, collection, r)
    end)

    state = Map.put(state, collection, Autogenesis.ActionExecutor.CollectionOps.load_collection(build_id, collection))
    apply_auto_refresh(build_id, collection, state)
  end

  # Run a trigger's inline action list with the given payload. depth starts at 1
  # so nested sequences stay under @max_depth; triggers aren't re-evaluated from
  # these changes (no loops).
  def run_do(do_actions, payload, state, effects) when is_list(do_actions) do
    # A trigger's do-actions are owner-configured AUTOMATION: mark the context so
    # a privileged notify (notify_all/notify_contact) fired reactively is allowed
    # even when the user whose action tripped the trigger is a guest. The flag
    # lives in $context, which execute/3 strips before persisting, so it never
    # leaks into stored state. "automation_source" records that THIS automation
    # was tripped by a caller's action (unlike a scheduler's), so the privileged
    # notify budget (privileged_notify_budget_ok?/2) can meter non-owner trips.
    state =
      Map.put(
        state,
        "$context",
        Map.get(state, "$context", %{})
        |> Map.put("automation", true)
        |> Map.put("automation_source", "trigger")
      )

    Enum.reduce(do_actions, {state, effects}, fn step, {s, e} ->
      if is_map(step),
        do: do_execute(Map.put_new(step, "payload", payload), s, e, 1),
        else: {s, e}
    end)
  end

  def run_do(_other, _payload, state, effects), do: {state, effects}
end
