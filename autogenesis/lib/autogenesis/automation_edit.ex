defmodule Autogenesis.AutomationEdit do
  @moduledoc """
  AUTOMATIONS (owner, Sep 25 2026) — an automation that CHANGES THE PAGE.

  "When the event is full, change the header to We're full", "every Monday,
  put the header back". The host says it once; Mimi works the edit out once,
  at setup, with the same small edit lanes edit mode uses (copy and style on a
  block – `TargetedEdit`; the host's own words – `WordsEdit`; show, hide,
  move, add, delete – `StructuralEdit`);
  and when the automation fires the edit is applied with NO model call.

  ## The plan

  `plan/3` asks the lanes against the page as the host reads it (its words
  inlined) and keeps what they chose: `%{"intent", "lane", "edits" | "ops",
  "summary"}`. `save/3` files it under an id in the event's Store row
  `"automation_edits"`, and the automation carries only
  `%{"type" => "page_edit", "edit_id" => id}` – the one action a fire runs.

  ## When it fires

  The action is platform-owned (`CapabilityRegistry` @platform_only_actions),
  so only an automation context can run it, and it runs OFF the state write
  that fired it (`enqueue/2` → `Workers.AutomationEditRunner` → `run/2`): the
  tree write is not a state change and must not hold the event's state lock.

  It does not wait for a save – it is an automation, and the host set it up
  by tapping – so it goes onto the live page. Words that live in a content
  seed (`$state._cN`) are written the way an inline edit is, as state;
  everything else is a tree change, shipped the way a live theme write is.

  ## An open draft

  A draft is a copy of the page, and saving it replaces the live one, so an
  edit made only to the live page would be undone by the next save. The same
  plan is therefore replayed into the draft at the same moment. Where the
  host's draft has changed the very thing the edit touches, the draft keeps
  the host's version and the edit is PENDING: `after_publish/1` puts it back
  on top of the saved page.

  ## When the page has moved on

  Blocks keep their identity through edits, so a stored plan usually still
  lands. When it does not (the block was deleted or rebuilt as something
  else), the plan is RECONCILED: one edit call with the host's original words
  against the page as it is now, and the result is stored as the new plan so
  the next fire is model-free again. It is never skipped silently. When even
  that finds nothing to change, the edit is STUCK (`stuck/1`) and the desk
  says so, with the automation to open.
  """

  require Logger

  alias Autogenesis.{Sandbox, StructuralEdit, TargetedEdit}
  alias Autogenesis.Builds.Draft

  @store "automation_edits"

  @cant_plan "Mimi couldn't work out that change to the page. Say exactly what should change – “change the header to …”."

  @doc "The refusal when the edit lanes cannot express a page change (the funnel names it)."
  def cant_plan, do: @cant_plan

  # ── setup ──────────────────────────────────────────────────────────────────

  @doc """
  Work out the edit `intent` describes against the page as it is now.
  `{:ok, plan}` or `{:error, sentence}`. `opts[:planner]` replaces the two
  lanes in tests: `fn lowered_json, intent -> {:ok, plan} | :escalate end`.
  """
  def plan(build, intent, opts \\ [])

  def plan(%{id: build_id, raw_code: raw}, intent, opts) when is_binary(raw) and is_binary(intent) do
    intent = intent |> String.trim() |> String.slice(0, 500)
    lowered = Autogenesis.AI.maybe_lower_for_evolve(raw, build_id)

    planned =
      case String.split(intent, ~r/\n+/) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) do
        [one] -> plan_one(lowered, one, build_id, opts)
        parts -> plan_parts(lowered, parts, build_id, opts)
      end

    case planned do
      {:ok, %{"lane" => lane} = plan} when lane in ["targeted", "words", "structural", "parts"] ->
        {:ok, Map.put(plan, "intent", intent)}

      _ ->
        {:error, @cant_plan}
    end
  rescue
    e ->
      Logger.warning("AutomationEdit.plan failed for build #{build_id}: #{Exception.message(e)}")
      {:error, @cant_plan}
  end

  def plan(_build, _intent, _opts), do: {:error, @cant_plan}

  defp plan_one(lowered, intent, build_id, opts) do
    case Keyword.get(opts, :planner) do
      f when is_function(f, 2) -> f.(lowered, intent)
      _ -> lanes(lowered, intent, build_id)
    end
  end

  # SEVERAL CHANGES IN ONE SENTENCE (stress set 5, Sep 30 2026): "once 20 are
  # going, hide the countdown and change the big title to We're full!" kept
  # only the title – one lane can hold one kind of change, and the first lane
  # that landed won. The alert reader now puts each separate change on its own
  # line; each is planned in its own lane against the page as the host reads
  # it, and the fire applies them in order as one edit. A part no lane can
  # express refuses the whole sentence: half of what the host asked for is
  # never saved as if it were all of it.
  defp plan_parts(lowered, parts, build_id, opts) do
    planned = Enum.map(parts, &plan_one(lowered, &1, build_id, opts))

    if Enum.all?(planned, &match?({:ok, %{"lane" => l}} when l in ["targeted", "words", "structural"], &1)) do
      plans = Enum.zip_with(parts, planned, fn part, {:ok, p} -> Map.put(p, "intent", part) end)
      {:ok, %{"lane" => "parts", "parts" => plans, "summary" => Enum.map_join(plans, " ", & &1["summary"])}}
    else
      :escalate
    end
  end

  # Copy and style first – the cheaper, narrower lane – then the host's own
  # words, then the ops.
  defp lanes(lowered, intent, build_id) do
    case TargetedEdit.plan(lowered, intent) do
      {:ok, edits, summary} ->
        {:ok, %{"lane" => "targeted", "edits" => edits, "summary" => summary}}

      _ ->
        with :escalate <- words_lane(lowered, intent, build_id) do
          case StructuralEdit.plan(lowered, intent) do
            {:ok, ops, summary} -> with_new_words(lowered, %{"lane" => "structural", "ops" => ops, "summary" => summary}, intent)
            _ -> :escalate
          end
        end
    end
  end

  # THE WORDS OF A NEW BLOCK (stress pass, Sep 30 2026). An added block comes
  # from the insert palette with placeholder words ("Write something here.",
  # "New section"). A host adding one types over them; an automation fires
  # with nobody there, so "the day after, add a thank-you note at the top"
  # would have put "Write something here." on the guests' page while the
  # host's row promised a thank-you note. The words are written NOW, from the
  # host's sentence, kept in the plan by the placeholder each replaces
  # (`"fill"`), shown on the row, and put in at the fire with no model call.
  # A plan whose new block can't be given words is refused, never saved.
  defp with_new_words(lowered, plan, intent) do
    with {:ok, ast} <- Jason.decode(lowered),
         {:ok, edited} <- StructuralEdit.replay(ast, plan["ops"]) do
      case Autogenesis.ScopedEdit.new_placeholders(ast, edited) do
        [] ->
          {:ok, plan}

        placeholders ->
          case Autogenesis.WordsEdit.fill(Enum.map(placeholders, &elem(&1, 1)), intent) do
            {:ok, fill} ->
              said = fill |> Map.values() |> Enum.map_join(" / ", &"“#{&1}”")
              {:ok, plan |> Map.put("fill", fill) |> Map.put("summary", "#{plan["summary"]} It will read: #{said}")}

            _ ->
              :escalate
          end
      end
    else
      _ -> :escalate
    end
  end

  # THE HOST'S OWN WORDS (Sep 30 2026): the pitch, "what to wear", a lunch
  # line – text the host writes with an inline editor, which the style lane
  # cannot patch (it is a value, not a prop). "When rain goes over 60%, add
  # 'bring a rain jacket' to what to wear" was refused before this. The plan
  # keeps what each word read when it was made (`was`): the fire writes only
  # over that, and a word the host has changed since is planned again.
  defp words_lane(lowered, intent, build_id) do
    live = Sandbox.Store.get_raw(build_id, "app_state", %{}) || %{}

    with {:ok, ast} <- Jason.decode(lowered),
         hoisted = Autogenesis.AI.hoist_content(ast),
         {:ok, %{"host" => host}, summary} when map_size(host) > 0 <-
           Autogenesis.WordsEdit.plan(hoisted, intent, nil, live, only_host: true) do
      was = hoisted |> Autogenesis.WordsEdit.host_words(live) |> Map.new() |> Map.take(Map.keys(host))
      {:ok, %{"lane" => "words", "host" => host, "was" => was, "summary" => summary}}
    else
      _ -> :escalate
    end
  end

  @doc """
  File a plan under a new id. `label` is the automation's own sentence ("When
  20 people are going"), kept so a stuck edit can be named on the desk.
  Returns the id.
  """
  def save(build_id, plan, label \\ nil) when is_integer(build_id) and is_map(plan) do
    id = "ed_" <> (6 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false))
    plan = plan |> Map.put("label", label) |> Map.put("created_at", now())
    update(build_id, &put_in(&1, ["plans", id], plan))
    id
  end

  @doc "The action an automation carries for a saved plan."
  def action(edit_id, plan) when is_binary(edit_id) and is_map(plan),
    do: %{"type" => "page_edit", "edit_id" => edit_id, "summary" => plan["summary"]}

  @doc "A saved plan, or nil."
  def get(build_id, edit_id), do: get_in(read(build_id), ["plans", edit_id])

  # ── firing ─────────────────────────────────────────────────────────────────

  @doc """
  Queue one edit to run. Called by the executor's `page_edit` clause, inside
  the state write that fired it – hence a job, not a call.
  """
  def enqueue(build_id, edit_id) when is_integer(build_id) and is_binary(edit_id) do
    %{"build_id" => build_id, "edit_id" => edit_id}
    |> Autogenesis.Workers.AutomationEditRunner.new()
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.warning("AutomationEdit.enqueue failed for build #{build_id}: #{Exception.message(e)}")
      :ok
  end

  def enqueue(_, _), do: :ok

  @doc """
  Apply a saved edit to the live page, and to an open draft. Returns `:ok`,
  `{:reconciled, plan}` when the plan had to be worked out again, or
  `{:stuck, reason}`. `opts[:planner]` as for `plan/3`; `opts[:draft]`
  false skips the draft (the after-save replay, when there is none).
  """
  def run(build_id, edit_id, opts \\ []) when is_integer(build_id) and is_binary(edit_id) do
    with %{} = build <- Sandbox.get_build(build_id),
         %{} = plan <- get(build_id, edit_id) do
      result =
        case apply_live(build, plan) do
          :ok ->
            :ok

          :stale ->
            reconcile(build, edit_id, plan, opts)
        end

      if result != :stuck_now and Keyword.get(opts, :draft, true), do: apply_draft(build, edit_id, current_plan(build_id, edit_id, plan))

      outcome =
        case result do
          :ok -> unstick(build_id, edit_id) && :ok
          {:reconciled, p} -> unstick(build_id, edit_id) && {:reconciled, p}
          :stuck_now -> {:stuck, "gone"}
        end

      count(build, outcome)
      outcome
    else
      _ -> {:stuck, "missing"}
    end
  rescue
    e ->
      Logger.error("AutomationEdit.run failed for build #{build_id} edit #{edit_id}: #{Exception.message(e)}")
      {:stuck, "error"}
  end

  defp current_plan(build_id, edit_id, fallback), do: get(build_id, edit_id) || fallback

  # UX-AUDIT-12 M4: how a page change an automation carries went when it ran –
  # replayed as planned, worked out again, or stuck (the desk then says so).
  defp count(build, outcome) do
    how =
      case outcome do
        :ok -> "applied"
        {:reconciled, _} -> "reconciled"
        _ -> "stuck"
      end

    Autogenesis.Funnel.track("automation_page_edit", %{build_id: build.id, user_id: build.owner_id, props: %{"outcome" => how}})
  end

  # The page has moved on: one edit call with the host's own words, against
  # the page as it is now. The new plan is kept, so the next fire is plain.
  defp reconcile(build, edit_id, plan, opts) do
    with {:ok, fresh} <- plan(build, plan["intent"] || "", opts),
         fresh = Map.merge(fresh, Map.take(plan, ["label", "created_at"])),
         :ok <- apply_live(Sandbox.get_build(build.id), fresh) do
      update(build.id, &put_in(&1, ["plans", edit_id], Map.put(fresh, "reconciled_at", now())))
      Logger.info("AutomationEdit: reconciled #{edit_id} on build #{build.id}")
      {:reconciled, fresh}
    else
      _ ->
        stick(build.id, edit_id, plan)
        :stuck_now
    end
  end

  # ── the live page ──────────────────────────────────────────────────────────

  defp apply_live(build, plan) do
    with {:ok, ast} <- Jason.decode(build.raw_code || ""),
         :ok <- words_unchanged(build, ast, plan),
         {:ok, edited, content} <- replay(ast, plan) do
      if edited != ast, do: ship(build, edited)
      if content != %{}, do: write_content(build.id, content)
      :ok
    else
      _ -> :stale
    end
  end

  # A words plan writes only over the words it was made against: one the
  # host has rewritten since is planned again (reconcile), never overwritten.
  defp words_unchanged(build, ast, %{"lane" => "words", "was" => %{} = was}) do
    live = Sandbox.Store.get_raw(build.id, "app_state", %{}) || %{}
    seeds = Map.get(ast, "state") || %{}

    if Enum.all?(was, fn {k, text} -> Map.get(live, k, Map.get(seeds, k)) == text end), do: :ok, else: :stale
  end

  defp words_unchanged(build, ast, %{"lane" => "parts", "parts" => parts}) do
    if Enum.all?(parts, &(words_unchanged(build, ast, &1) == :ok)), do: :ok, else: :stale
  end

  defp words_unchanged(_build, _ast, _plan), do: :ok

  @doc false
  # One plan against one stored tree: `{:ok, new_ast, content_writes}` or :stale.
  def replay(ast, %{"lane" => "targeted", "edits" => edits}), do: TargetedEdit.replay(ast, edits)

  def replay(ast, %{"lane" => "structural", "ops" => ops} = plan) do
    case StructuralEdit.replay(ast, ops) do
      {:ok, edited} -> fill_new_words(ast, edited, plan["fill"])
      other -> other
    end
  end

  # Words are state, so the tree comes back as it was and every word is a
  # write (the draft path stages them as the platform's overrides).
  def replay(ast, %{"lane" => "words", "host" => %{} = host}) when map_size(host) > 0, do: {:ok, ast, host}

  # Several changes, in the order the host said them: each on the tree the
  # last one left; any part that no longer lands makes the whole edit stale.
  def replay(ast, %{"lane" => "parts", "parts" => [_ | _] = parts}) do
    Enum.reduce_while(parts, {:ok, ast, %{}}, fn part, {:ok, acc, content} ->
      case replay(acc, part) do
        {:ok, next, more} -> {:cont, {:ok, next, Map.merge(content, more)}}
        _ -> {:halt, :stale}
      end
    end)
  end

  def replay(_, _), do: :stale

  # The words written at setup go over the placeholders the insert just put
  # in (`with_new_words/3`). A new block still holding a placeholder is never
  # shipped: :stale, and the plan is worked out again (reconcile).
  defp fill_new_words(before, edited, fill) do
    case Autogenesis.ScopedEdit.fill_placeholders(before, edited, fill) do
      {:ok, filled} -> {:ok, filled, %{}}
      _ -> :stale
    end
  end

  # The same route a live theme write takes: the tree in place with no
  # version row (the history is the host's edits, not their automations'),
  # the schedules it declares kept in step, and every open page repainted
  # through its own audience egress – with no "The event was updated" toast.
  defp ship(build, ast) do
    json = Jason.encode!(ast)
    {:ok, _} = Sandbox.update_build(build, %{raw_code: json})
    Autogenesis.Builds.sync_schedules(build.id, json)
    AutogenesisWeb.BuildChannel.Editing.broadcast_live_theme(build.id)
    :ok
  end

  # Words in a content seed land the way an inline edit does: as state.
  defp write_content(build_id, content) do
    case Autogenesis.Builds.StateServer.update(build_id, fn stored ->
           ns = Map.merge(stored, content)
           {ns, ns}
         end) do
      {:ok, ns} -> AutogenesisWeb.BuildChannel.Components.broadcast_build(build_id, {:app_state_changed, "internal", ns})
      _ -> :ok
    end
  end

  # ── an open draft ──────────────────────────────────────────────────────────

  defp apply_draft(build, edit_id, plan) do
    case Draft.get(build.id) do
      nil -> :ok
      draft -> into_draft(build, draft, edit_id, plan)
    end
  rescue
    e ->
      Logger.warning("AutomationEdit: draft replay failed for build #{build.id}: #{Exception.message(e)}")
      pend(build.id, edit_id)
  end

  defp into_draft(build, draft, edit_id, plan) do
    overrides = Map.get(draft, "state_overrides") || %{}

    case Draft.ast_json(draft) do
      # No staged tree: the draft reads the live page, which already has the
      # edit. Only a word the host has retyped in this session can hide it.
      nil ->
        if Enum.any?(live_content_keys(build, plan), &Map.has_key?(overrides, &1)),
          do: pend(build.id, edit_id),
          else: :ok

      json ->
        with {:ok, ast} <- Jason.decode(json),
             {:ok, edited, content} <- replay(ast, plan),
             false <- Enum.any?(Map.keys(content), &Map.has_key?(overrides, &1)) do
          if edited != ast, do: Draft.reconcile_ast(build.id, Jason.encode!(edited))
          Enum.each(content, fn {k, v} -> Draft.put_platform_override(build.id, k, v) end)
          if edited != ast or content != %{}, do: tell_draft(build, edited)
          :ok
        else
          # The host changed that very thing in this session: theirs stays in
          # the draft, and the edit goes back on top when they save.
          _ -> pend(build.id, edit_id)
        end
    end
  end

  defp live_content_keys(build, plan) do
    with {:ok, ast} <- Jason.decode(build.raw_code || ""),
         {:ok, _edited, content} <- replay(ast, plan) do
      Map.keys(content)
    else
      _ -> []
    end
  end

  defp tell_draft(build, ast) do
    draft = Draft.get(build.id)

    AutogenesisWeb.BuildChannel.Components.broadcast_build(
      build.id,
      {:draft_changed, %{build: build, ast: ast, can_undo: Draft.can_undo?(draft), can_redo: Draft.can_redo?(draft)}}
    )
  end

  @doc """
  After a draft is saved: every edit the draft could not take goes back on
  top of the page that just went live. Best-effort; never raises.
  """
  def after_publish(build_id) when is_integer(build_id) do
    pending = read(build_id) |> Map.get("pending", []) |> List.wrap()

    if pending != [] do
      update(build_id, &Map.put(&1, "pending", []))
      Enum.each(Enum.uniq(pending), &run(build_id, &1, draft: false))
    end

    :ok
  rescue
    _ -> :ok
  end

  def after_publish(_), do: :ok

  # ── stuck ──────────────────────────────────────────────────────────────────

  @doc """
  The edits Mimi could not place, for the desk: `[%{id, label, summary, at}]`.
  """
  def stuck(build_id) when is_integer(build_id) do
    row = read(build_id)
    plans = Map.get(row, "plans", %{})

    case Map.get(row, "stuck", %{}) do
      stuck when map_size(stuck) == 0 ->
        []

      stuck ->
        live = referenced(build_id)

        Enum.flat_map(stuck, fn {id, s} ->
          case Map.get(plans, id) do
            %{} = p -> if MapSet.member?(live, id), do: [%{id: id, label: p["label"], summary: p["summary"], at: s["at"]}], else: []
            _ -> []
          end
        end)
    end
  rescue
    _ -> []
  end

  def stuck(_), do: []

  # The edit ids something on this event still carries – a host alert, or a
  # page automation – so an edit whose automation was deleted another way is
  # not named on the desk for ever. Only read when something is stuck.
  defp referenced(build_id) do
    from_rules =
      for r <- Autogenesis.Notifications.list_for_build(build_id),
          %{"type" => "page_edit", "edit_id" => id} <- List.wrap(r.on_fire_actions),
          do: id

    # The page's own triggers and schedules, and the one-offs it has queued.
    raw =
      ((Sandbox.get_build(build_id) || %{raw_code: ""}).raw_code || "") <>
        Jason.encode!(Sandbox.Store.get_raw(build_id, "deferred", %{}) || %{})

    from_page = ~r/"edit_id":"(ed_[A-Za-z0-9_-]+)"/ |> Regex.scan(raw) |> Enum.map(&List.last/1)

    MapSet.new(from_rules ++ from_page)
  end

  @doc "Drop a plan and anything the desk says about it (the automation is gone)."
  def forget(build_id, edit_id) when is_integer(build_id) and is_binary(edit_id) do
    update(build_id, fn s ->
      s
      |> Map.update("plans", %{}, &Map.delete(&1, edit_id))
      |> Map.update("stuck", %{}, &Map.delete(&1, edit_id))
      |> Map.update("pending", [], &List.delete(&1, edit_id))
    end)
  end

  def forget(_, _), do: :ok

  defp stick(build_id, edit_id, _plan) do
    update(build_id, &put_in(&1, ["stuck", edit_id], %{"at" => now()}))
  end

  defp unstick(build_id, edit_id) do
    if get_in(read(build_id), ["stuck", edit_id]), do: update(build_id, &Map.update(&1, "stuck", %{}, fn s -> Map.delete(s, edit_id) end))
    true
  end

  defp pend(build_id, edit_id) do
    update(build_id, &Map.update(&1, "pending", [edit_id], fn p -> Enum.uniq(List.wrap(p) ++ [edit_id]) end))
    :ok
  end

  # ── the Store row ──────────────────────────────────────────────────────────

  defp read(build_id) do
    case Sandbox.Store.get_raw(build_id, @store, %{}) do
      %{} = m -> m
      _ -> %{}
    end
  end

  defp update(build_id, fun) do
    row = read(build_id) |> Map.put_new("plans", %{}) |> Map.put_new("stuck", %{}) |> Map.put_new("pending", [])
    Sandbox.Store.put_quiet(build_id, @store, fun.(row))
    :ok
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
