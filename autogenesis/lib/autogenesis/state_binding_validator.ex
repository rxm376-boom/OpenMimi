defmodule Autogenesis.StateBindingValidator do
  @moduledoc """
  Validates and optionally auto-repairs state-key bindings.

  Validate: every key referenced in the UI (via `bind` or $state.x
            interpolation) must be initialized in the `state` map or
            written by some action.
  Repair:   for any uninitialized key, add it to the state map with a
            default value inferred from how it's used:
              - bound by a TextInput/TextArea/Select/Search -> ""
              - bound by a NumberInput/Slider -> 0
              - bound by a Toggle/Checkbox -> false
              - data_source of a List/Table -> []
              - all other unbound references -> nil
  """

  # State keys named after AST STRUCTURE words are junk, never intentional app
  # data. The historical source of `"state": false` was THIS MODULE: the bind
  # extraction stripped only "$" (not "$state."), derived root "state" from
  # every $state-bound input, and repair/1 "seeded" it — every such app shipped
  # with the junk key, and validate/1's twin bug accepted it (builds 115–416).
  # The extraction is fixed; the drop below remains as the backstop for
  # genuine model-emitted junk and self-heals existing polluted apps on their
  # next evolve. Consumed by BOTH the mechanical drop in repair/1 and the
  # special-cased orphan message in validate/1 — defined HERE, above every
  # use: a module attribute referenced before its definition silently compiles
  # as nil, and `key in nil` raised Enumerable at runtime, crashing the whole
  # validator (shipped: build 415).
  @reserved_junk_keys ~w(state local actions screens ui nav theme triggers
                         derived_keys scheduled_actions on_mount collections
                         initial_screen vibe roles scopes audiences)

  # ====================================================================
  # VALIDATE (unchanged from original)
  # ====================================================================

  def validate(ast) do
    state_map = Map.get(ast, "state", %{})
    actions = Map.get(ast, "actions", %{})
    ui = %{"children" => Autogenesis.AstRoots.roots(ast)}

    initial_keys = Map.keys(state_map) |> MapSet.new()
    action_keys = extract_action_targets(actions)
    iterator_keys = extract_iterators(ui) |> MapSet.new()

    derived_keys = ast |> Map.get("derived_keys", %{}) |> Map.keys() |> MapSet.new()

    valid_roots =
      initial_keys
      |> MapSet.union(action_keys)
      |> MapSet.union(iterator_keys)
      |> MapSet.union(derived_keys)

    ui_references = extract_ui_references(ui)

    errors =
      ui_references
      |> Enum.reject(fn ref ->
        root = String.split(ref, ".") |> List.first()
        MapSet.member?(valid_roots, root) or runtime_owned?(root)
      end)
      |> Enum.uniq()
      |> Enum.map(fn bad_ref ->
        "UI binding refers to state key '#{bad_ref}', but it is neither initialized in the 'state' map nor targeted by any action."
      end)

    # DEAD GATE check: a show/visible_when bound to a $state key that is a static
    # FALSY value, is not a derived_key, and is written by NO action can never be
    # truthy — the gated content is permanently hidden, so the control that was
    # supposed to reveal it looks broken. (The classic "filter buttons do
    # nothing" bug: the button writes $local.filter, but visibility is gated on a
    # static state flag nothing updates.) Not auto-repairable — needs intent — so
    # it routes to fix_code with a precise message.
    # Roots written anywhere actions run — including trigger "do" steps — so a
    # gate key driven by a trigger isn't mistaken for dead.
    written =
      MapSet.union(
        all_written_roots(actions),
        MapSet.new(written_in(Map.get(ast, "triggers", [])))
      )
      # PLATFORM-WRITTEN keys: a DatePoll's "date_target" is written by the
      # owner's lock-in through the platform (build_channel date_poll_lock),
      # not by any authored action — that is the whole point of the prop, so a
      # tbd page can gate its countdown on a key the AST itself never writes.
      |> MapSet.union(date_poll_targets(ast))
      # …an AvailabilityGrid's "slot_target", written by the host's settle-it
      # through build_channel slot_lock. Same argument as the date: the page
      # gates on a key only the platform can fill.
      |> MapSet.union(slot_targets(ast))
      # …and an Rsvp's "headcount_target" (HOST-PLAN §1c) — the platform
      # mirrors the going headcount into it on every RSVP write.
      |> MapSet.union(rsvp_targets(ast))
      # …and the top-level "goal_target" (STATS-PLAN §2.1), which the platform
      # fills with the HOST's declared finish line at mount and on every detail
      # edit. The page seeds it and never writes it — that is the point.
      |> MapSet.union(goal_targets(ast))

    dead_gates = collect_dead_gates(ui, state_map, written, derived_keys)

    orphans = orphan_state_keys(ast, state_map)

    decorative = collect_decorative_toggles(ast, ui, state_map)

    poster = poster_gate(ast, ui)

    dead_local = collect_dead_local_reads(ast)

    stale_macros = collect_seed_only_macros(ast)

    open_identity = collect_open_identity_filters(ast)

    roster_identity = collect_roster_identity_matches(ast)

    action_refs = collect_action_state_refs(ast, valid_roots)

    write_only = collect_write_only_state(ast, state_map, written)

    rsvp_reads = collect_rsvp_reads(ast)

    all_errors =
      Enum.uniq(
        errors ++
          dead_gates ++
          orphans ++
          decorative ++
          poster ++
          dead_local ++
          stale_macros ++
          open_identity ++ roster_identity ++ action_refs ++ write_only ++ rsvp_reads
      )

    if all_errors == [], do: :ok, else: {:error, all_errors}
  end

  # --------------------------------------------------------------------------
  # THE PLATFORM ROSTER, READ IN EXACTLY ONE PLACE.
  #
  # `$rsvp` is the gated RSVP payload the renderer mounts for the Rsvp block.
  # It resolves like any other present namespace, so `$rsvp.going` has always
  # been readable — which is what makes `Settlement` buildable on a page whose
  # people are GUESTS rather than account members: `members_source` needs a
  # list of people, `$members` is not a list, and the RSVP doctrine forbids the
  # page keeping a roster of its own. That intersection was empty, and two
  # route-test agents in two different rounds found it independently.
  #
  # It is opened for `members_source` and a picker's `options_source` (who
  # shares an expense – "we split the bill but Sam doesn't pay", doctrine
  # test Sep 30 2026: both resolve through the same client resolver, and a
  # pick submits the chosen KEYS, never the binding) AND NOTHING ELSE:
  #
  #   * A List over `$rsvp.going` would be the guest list drawn by hand — worse
  #     than the block's own `show_list`, which already draws it gated, with
  #     plus-ones and notes, and stays right when the host changes who may see
  #     who. Nothing should redraw it.
  #   * In an ACTION value slot it does not resolve at all. The executor has no
  #     `$rsvp` clause, so the string falls through to the literal branch and a
  #     record is written holding the text "$rsvp.going". That is the silent
  #     failure this codebase keeps paying for, so it is an error here instead.
  #   * A derived key cannot source it either — a derivation's `source` is a
  #     bare state key — and it must not: the list is gated PER VIEWER, and a
  #     derivation is computed once and shared.
  #
  # The gate travels with it. A viewer the guest-list gate does not admit
  # receives `going: []` and `lists_locked: true` (GuestPrivacy.gate_rsvp), so
  # the component shows its empty state rather than someone else's roster.
  # --------------------------------------------------------------------------

  @rsvp_read_props ~w(members_source options_source)

  defp collect_rsvp_reads(ast) when is_map(ast) do
    ui = Autogenesis.AstRoots.roots(ast)

    ui_misuse =
      ui
      |> Enum.flat_map(&rsvp_read_walk(&1, @rsvp_read_props))
      |> Enum.map(fn {prop, ref} ->
        ~s|"#{prop}" reads "#{ref}". The platform's RSVP roster may only be read | <>
          ~s|by a component's "members_source" (Settlement's list of people to | <>
          ~s|split between) or a picker's "options_source" (who shares an | <>
          ~s|expense). To SHOW who is coming, put "show_list": true on the | <>
          ~s|Rsvp block — it draws the same list behind the guest-list gate, with | <>
          ~s|plus-ones and notes; a hand-drawn copy is the same list done worse.|
      end)

    action_misuse =
      [Map.get(ast, "actions"), Map.get(ast, "triggers"), Map.get(ast, "derived_keys")]
      |> Enum.flat_map(&rsvp_read_walk(&1, []))
      |> Enum.map(fn {prop, ref} ->
        ~s|"#{prop}" reads "#{ref}", and nothing resolves it there. "$rsvp" is a | <>
          ~s|read-only display fact resolved on the client for the viewer in front | <>
          ~s|of it; an action value slot resolves it to the LITERAL text and writes | <>
          ~s|that into a record, and a derived key would compute one viewer's gated | <>
          ~s|list once and share it with everybody. Read the RSVP's numbers through | <>
          ~s|"headcount_target" instead, and its people only in "members_source" | <>
          ~s|or a picker's "options_source".|
      end)

    Enum.uniq(ui_misuse ++ action_misuse)
  end

  defp collect_rsvp_reads(_), do: []

  # Every {prop, "$rsvp.x"} pair in a subtree whose prop is not allowed here.
  defp rsvp_read_walk(node, allowed) when is_map(node) do
    Enum.flat_map(node, fn {k, v} ->
      cond do
        is_binary(v) and String.contains?(v, "$rsvp.") and to_string(k) not in allowed ->
          [{to_string(k), v}]

        is_binary(v) ->
          []

        true ->
          rsvp_read_walk(v, allowed)
      end
    end)
  end

  defp rsvp_read_walk(list, allowed) when is_list(list),
    do: Enum.flat_map(list, &rsvp_read_walk(&1, allowed))

  defp rsvp_read_walk(_other, _allowed), do: []

  # --------------------------------------------------------------------------
  # AN IDENTITY FILTER THAT FAILS OPEN.
  #
  # array_filter treats an empty match_value as "match everything"
  # (normalize_filter_value/1 maps nil / "" / "all" / "any" to :all). That is
  # right for a picker — an unset filter shows everything — and catastrophic for
  # identity: with
  #
  #   {"from":"array_filter","source":"submissions",
  #    "match_key":"user_id","match_value":"$context.caller_id"}
  #
  # a viewer whose caller_id is blank — a preview socket, a guest before claim —
  # gets EVERY row back. "My submissions" silently becomes everyone's; chain an
  # array_first onto it and the app hands one member's private record to
  # another. Nothing logs it, nothing renders wrong, and the app looks correct
  # to whoever built it.
  #
  # `mine` is the safe spelling: it compares strictly, so no caller means no
  # rows. It defaults to the server-stamped `created_by` and takes `field` for
  # any other ownership column, plus `invert: true` for "everyone but me".
  # There is no repair — swapping the derivation changes what an empty caller
  # sees, and that is the author's call to confirm, not a mechanical rewrite.
  # --------------------------------------------------------------------------

  @identity_values ~w($context.caller_id $context.user_id $context.guest_id)

  defp collect_open_identity_filters(ast) when is_map(ast) do
    ast
    |> Map.get("derived_keys", %{})
    |> case do
      m when is_map(m) -> m
      _ -> %{}
    end
    |> Enum.filter(fn {_k, spec} ->
      is_map(spec) and spec["from"] == "array_filter" and
        is_binary(spec["match_key"]) and spec["match_value"] in @identity_values
    end)
    |> Enum.map(fn {key, spec} ->
      invert? = spec["op"] == "neq"
      field = spec["match_key"]

      replacement =
        "{\"from\":\"mine\",\"source\":\"#{spec["source"]}\"" <>
          if(field == "created_by", do: "", else: ",\"field\":\"#{field}\"") <>
          if(invert?, do: ",\"invert\":true", else: "") <> "}"

      "derived key '#{key}' filters on the VIEWER'S IDENTITY with array_filter, which " <>
        "fails OPEN: array_filter reads an empty match_value as \"match everything\", so " <>
        "any viewer whose $context.caller_id is blank (a preview, a guest before they " <>
        "claim) sees EVERY row instead of none — \"#{key}\" silently becomes everyone's. " <>
        "Use the \"mine\" derivation, which compares strictly and returns nothing when " <>
        "there is no caller: #{replacement}"
    end)
  end

  defp collect_open_identity_filters(_ast), do: []

  # --------------------------------------------------------------------------
  # A $state REFERENCE INSIDE AN ACTION THAT POINTS AT NOTHING.
  #
  # The UI half of this has always been checked — extract_ui_references/1 walks
  # binds and interpolations and rejects any root that is neither seeded nor
  # written. ACTION bodies were never walked, and they are where the damage is
  # worse: a UI binding to a missing key renders blank and someone notices,
  # while an action reading one WRITES the miss into a durable record.
  #
  # Observed: {"balance":{"from":"compute","expression":
  # "$state.current_student_balance + $local.points_amount"}} — no such key
  # anywhere in the app. resolve_action_value/3 deep-gets the path, misses, and
  # the arithmetic proceeds from nothing. Nothing logged; validation clean.
  #
  # Same root set as the UI check, so the two halves cannot disagree. The
  # server-owned "<target>_pending" / "<target>_error" flags are exempt: they
  # are written by build_channel, never declared in the AST.
  # --------------------------------------------------------------------------

  @state_ref ~r/\$state\.([a-zA-Z_]\w*)/u

  # The server writes "<target>_pending" and "<target>_error" beside every async
  # target; the doctrine's rule is "read them, never declare or write them", and
  # ReservedKeyValidator enforces the write half.
  #
  # Both halves of THIS validator have to honour the read half, and only the
  # action half did. So the single most-taught async pattern — bind an Alert to
  # "$state.forecast_error", show a retry — was rejected on sight: the key is
  # correctly absent from "state" (declaring it is the error) and correctly
  # written by nobody (the server writes it), which is exactly the shape the UI
  # check flags. Twelve shipped templates trip it, and every generated app that
  # follows the doctrine here burns a fix_code round on advice it must not take:
  # the only way to satisfy the message is to declare the key, which
  # ReservedKeyValidator then rejects.
  # (The page sticker layer's "_deco" key was exempt here too; that layer is
  # gone – DECORATE-PLAN, Sep 29 2026: decorations live on the page's blocks.)
  defp runtime_owned?(root) when is_binary(root) do
    String.ends_with?(root, "_pending") or String.ends_with?(root, "_error")
  end

  defp runtime_owned?(_), do: false

  defp collect_action_state_refs(ast, valid_roots) do
    [Map.get(ast, "actions"), Map.get(ast, "triggers")]
    |> Enum.flat_map(&state_ref_walk(&1, []))
    |> Enum.uniq()
    |> Enum.reject(fn root ->
      MapSet.member?(valid_roots, root) or runtime_owned?(root)
    end)
    |> Enum.map(fn root ->
      "an action reads \"$state.#{root}\", but #{root} is neither initialized in the " <>
        "\"state\" map, declared in \"derived_keys\", nor written by any action. The " <>
        "path resolves to NOTHING at runtime — and because this is an action, the miss " <>
        "gets written into a record rather than just rendering blank. Either declare " <>
        "#{root} (seed it in state, or add it to derived_keys if it is computed), or " <>
        "read the value where it actually lives. If you meant \"the value this record " <>
        "already has\", do not read it at all — use the field action " <>
        "(collection_increment_field / array_increment_field and their decrement " <>
        "twins), which operates on the MATCHED ROW's own value."
    end)
  end

  defp state_ref_walk(node, acc) when is_map(node),
    do: Enum.reduce(Map.values(node), acc, &state_ref_walk/2)

  defp state_ref_walk(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &state_ref_walk/2)

  defp state_ref_walk(s, acc) when is_binary(s) do
    @state_ref |> Regex.scan(s) |> Enum.map(fn [_, r] -> r end) |> Kernel.++(acc)
  end

  defp state_ref_walk(_other, acc), do: acc

  # --------------------------------------------------------------------------
  # A LIST THE APP MAINTAINS AND NEVER SHOWS.
  #
  # orphan_state_keys/2 catches a key nothing mentions. It cannot catch the more
  # common shape: a key an action diligently WRITES that no screen and no
  # derived key ever reads. The substring scan sees "bids" in
  # {"collection":"bids"} and calls it used.
  #
  # Observed twice in a row on the same prompt: a "bids" collection queried on
  # mount, inserted into on every bid, and displayed nowhere — so every bid is
  # recorded and invisible, and the history the user obviously wanted does not
  # exist. It is nearly always a flow the model half-built, which makes it a
  # better signal than it looks: the fix is usually to ADD the list that was
  # meant to be there, not to delete the writes.
  # --------------------------------------------------------------------------
  defp collect_write_only_state(ast, state_map, written) when map_size(state_map) > 0 do
    readable =
      Jason.encode!(%{
        "ui" => Autogenesis.AstRoots.roots(ast),
        "derived" => Map.get(ast, "derived_keys") || %{},
        "nav" => Map.get(ast, "nav") || %{}
      })

    state_map
    |> Enum.filter(fn {key, value} ->
      is_binary(key) and String.length(key) >= 3 and is_list(value) and
        MapSet.member?(written, key) and
        not Regex.match?(Regex.compile!("\\b#{Regex.escape(key)}\\b"), readable)
    end)
    |> Enum.map(fn {key, _} ->
      "state.#{key} is a list that actions WRITE but nothing ever reads — no screen " <>
        "binds it, no derived_key sources it. Every row written to it is invisible, so " <>
        "the work of maintaining it is thrown away. This is almost always a flow that " <>
        "was half-built: if #{key} is the history/log it looks like, SHOW it (a List or " <>
        "Table with \"data_source\":\"$state.#{key}\", or a derived_key that aggregates " <>
        "it into a stat). If nothing should display it, delete the key and the steps " <>
        "that write it — but do not leave a write with no reader."
    end)
  end

  defp collect_write_only_state(_ast, _state_map, _written), do: []

  # --------------------------------------------------------------------------
  # A LIST MATCHED AGAINST THE VIEWER'S IDENTITY  (id provenance).
  #
  # The app compares a record's "id" to $context.caller_id, and nothing that
  # ever writes that id writes it from the caller. The comparison is then not
  # "sometimes wrong" — it can NEVER be true, for anyone, including the owner.
  #
  # Both shapes of it have shipped, from the same prompt, one build apart:
  #
  #   BAKED     "students":[{"id":"s1","name":"Ava","points":50}, ...]
  #             array_find(students, id == $context.caller_id)
  #             caller_id is not "s1".
  #
  #   RUNTIME   "students":[]  +  array_push {"id":"$generate_id", ...}
  #             array_find(students, id == $context.caller_id)
  #             $generate_id is Ecto.UUID.generate(). caller_id is not a UUID.
  #
  # Which is why this keys on PROVENANCE, not on seeding: collect everything
  # that ever sets an id on the list — baked rows, action payloads, set_field
  # writes, and the collections macro (whose ids are server-generated) — and if
  # not one of them derives that id from the caller, the list's ids are not
  # identities. A claim/join app, where an action stamps
  # {"id":"$context.caller_id"}, has a caller-derived writer and is exempt.
  #
  # The app validates, renders, and does not work: the balance card is blank,
  # every spend says "not enough", every refund misses, the leaderboard never
  # highlights. Nothing logs. Reported, never repaired — which of the two
  # correct shapes applies is a question about the app, not about the AST.
  # --------------------------------------------------------------------------

  defp collect_roster_identity_matches(ast) when is_map(ast) do
    opaque = opaque_id_roots(ast)

    if MapSet.size(opaque) == 0 do
      []
    else
      hits = ast |> roster_hits(opaque, []) |> Enum.uniq()

      Enum.map(hits, fn {root, label} -> roster_identity_error(root, label, ast) end) ++
        foreign_key_errors(ast, opaque)
    end
  end

  defp collect_roster_identity_matches(_ast), do: []

  # ---- id provenance --------------------------------------------------------

  # Roots whose rows carry ids that are NOT viewer identities: at least one
  # writer of the id is known, and none of them derives it from the caller.
  defp opaque_id_roots(ast) do
    ast
    |> id_writers()
    |> Enum.filter(fn {_root, sources} ->
      MapSet.size(sources) > 0 and not MapSet.member?(sources, :caller)
    end)
    |> Enum.map(fn {root, _} -> root end)
    |> MapSet.new()
  end

  # %{root => MapSet.t(:caller | :opaque)} over every id-setting site.
  defp id_writers(ast) do
    seeds =
      case Map.get(ast, "state") do
        m when is_map(m) -> Enum.flat_map(m, fn {k, v} -> seed_id_sources(k, v) end)
        _ -> []
      end

    # The collections macro generates row ids server-side; a caller id is never
    # one of them. Declared as an opaque writer so a collection compared to
    # $context on "id" is caught even with no explicit insert in the AST.
    collections =
      case Map.get(ast, "collections") do
        m when is_map(m) ->
          Enum.map(Map.keys(m), &{&1, :opaque})

        l when is_list(l) ->
          l
          |> Enum.map(&collection_name/1)
          |> Enum.filter(&is_binary/1)
          |> Enum.map(&{&1, :opaque})

        _ ->
          []
      end

    written =
      [Map.get(ast, "actions"), Map.get(ast, "triggers")]
      |> Enum.flat_map(&id_write_walk/1)

    Enum.reduce(seeds ++ collections ++ written, %{}, fn {root, source}, acc ->
      Map.update(acc, root, MapSet.new([source]), &MapSet.put(&1, source))
    end)
  end

  defp collection_name(%{"name" => n}) when is_binary(n), do: n
  defp collection_name(n) when is_binary(n), do: n
  defp collection_name(_), do: nil

  defp seed_id_sources(key, rows) when is_list(rows) do
    for %{"id" => id} <- rows,
        is_binary(id),
        do: {key, if(caller_value?(id), do: :caller, else: :opaque)}
  end

  defp seed_id_sources(_key, _rows), do: []

  defp id_write_walk(node) when is_map(node) do
    here =
      case {root_of(node["target"] || node["collection"]), written_id(node)} do
        {root, source} when is_binary(root) and not is_nil(source) -> [{root, source}]
        _ -> []
      end

    here ++ Enum.flat_map(Map.values(node), &id_write_walk/1)
  end

  defp id_write_walk(list) when is_list(list), do: Enum.flat_map(list, &id_write_walk/1)
  defp id_write_walk(_other), do: []

  @id_payload_keys ~w(value_source update_payload merge_payload set payload)

  # :caller | :opaque | nil — how (and whether) this action sets an "id".
  defp written_id(node) do
    payload =
      Enum.find_value(@id_payload_keys, fn key ->
        case Map.get(node, key) do
          m when is_map(m) -> Map.get(m, "id")
          _ -> nil
        end
      end)

    field = if node["field"] == "id", do: node["value"], else: nil

    case payload || field do
      nil -> nil
      v -> if caller_value?(v), do: :caller, else: :opaque
    end
  end

  # ---- the comparison itself ------------------------------------------------

  # One walker covers all three places it shows up: a derived_keys spec
  # (source), an executor action (target), and a node-level `where`
  # (data_source). Each names its list and compares "id" to the caller.
  defp roster_hits(node, opaque, acc) when is_map(node) do
    acc =
      case roster_root(node, opaque) do
        nil ->
          acc

        root ->
          if id_vs_caller?(node), do: [{root, shape_label(node)} | acc], else: acc
      end

    Enum.reduce(Map.values(node), acc, &roster_hits(&1, opaque, &2))
  end

  defp roster_hits(list, opaque, acc) when is_list(list),
    do: Enum.reduce(list, acc, &roster_hits(&1, opaque, &2))

  defp roster_hits(_other, _opaque, acc), do: acc

  defp roster_root(node, opaque) do
    root = root_of(node["source"] || node["data_source"] || node["target"] || node["collection"])
    if is_binary(root) and MapSet.member?(opaque, root), do: root, else: nil
  end

  defp id_vs_caller?(node) do
    match_hit? = caller_value?(node["match_value"]) and (node["match_key"] || "id") == "id"

    compound_hit? =
      case node["match"] do
        m when is_map(m) -> caller_value?(Map.get(m, "id"))
        _ -> false
      end

    where_hit? =
      case node["where"] do
        clauses when is_list(clauses) ->
          Enum.any?(clauses, fn
            c when is_map(c) -> c["field"] == "id" and caller_value?(c["value"])
            _ -> false
          end)

        _ ->
          false
      end

    match_hit? or compound_hit? or where_hit?
  end

  # --------------------------------------------------------------------------
  # THE SAME MISMATCH ONE TABLE OVER: A FOREIGN KEY THAT CANNOT JOIN.
  #
  # An action stamps "student_id":"$context.caller_id" onto a bid, and the app
  # also keeps a "students" list whose ids are opaque. Every bid then points at
  # a student row that does not exist. Nothing compares them in the AST, so the
  # check above never sees it — but "my bids", "points per student", any
  # leaderboard that joins the two, and every future edit are already broken.
  #
  # This is the SUBJECT/MEMBER confusion in its most common disguise: a roster
  # of people the app TRACKS, plus records attributed to the person HOLDING the
  # device, with a column named as if they were the same population.
  #
  # Fires only when BOTH exist — a "<thing>_id" stamped from the caller AND a
  # list named for <thing> with opaque ids. An app with caller-stamped
  # attribution and no matching roster is untouched.
  # --------------------------------------------------------------------------
  defp foreign_key_errors(ast, opaque) do
    [Map.get(ast, "actions"), Map.get(ast, "triggers")]
    |> Enum.flat_map(&fk_walk/1)
    |> Enum.flat_map(fn {field, base} ->
      case Enum.find(candidate_roots(base), &MapSet.member?(opaque, &1)) do
        nil -> []
        root -> [foreign_key_error(field, root)]
      end
    end)
    |> Enum.uniq()
  end

  defp fk_walk(node) when is_map(node) do
    here =
      Enum.flat_map(@id_payload_keys, fn key ->
        case Map.get(node, key) do
          m when is_map(m) ->
            for {f, v} <- m,
                is_binary(f),
                f != "id",
                String.ends_with?(f, "_id"),
                caller_value?(v),
                do: {f, String.replace_suffix(f, "_id", "")}

          _ ->
            []
        end
      end)

    here ++ Enum.flat_map(Map.values(node), &fk_walk/1)
  end

  defp fk_walk(list) when is_list(list), do: Enum.flat_map(list, &fk_walk/1)
  defp fk_walk(_other), do: []

  # "student" -> students / student / studentes / (party -> parties)
  defp candidate_roots(base) do
    plural_y =
      if String.ends_with?(base, "y"),
        do: [String.replace_suffix(base, "y", "ies")],
        else: []

    [base <> "s", base, base <> "es"] ++ plural_y
  end

  # ---- shared ---------------------------------------------------------------

  defp shape_label(node) do
    cond do
      is_binary(node["from"]) -> node["from"]
      is_binary(node["type"]) -> node["type"]
      true -> "a `where` clause"
    end
  end

  defp root_of(v) when is_binary(v) do
    v
    |> String.replace_prefix("$state.", "")
    |> String.replace_prefix("$local.", "")
    |> String.split(".")
    |> List.first()
  end

  defp root_of(_), do: nil

  defp caller_value?(v) when is_binary(v),
    do: String.starts_with?(v, "$context.caller") or v in @identity_values

  defp caller_value?(_), do: false

  defp roster_identity_error(root, label, ast) do
    sample =
      case get_in(ast, ["state", root]) do
        [%{"id" => id} | _] when is_binary(id) -> "\"#{id}\""
        _ -> "a generated id"
      end

    "#{label} matches state.#{root} on \"id\" against the viewer's identity " <>
      "($context.caller*), but nothing that writes an id on #{root} writes it from " <>
      "the caller — the ids are #{sample}, not identities. This comparison can NEVER " <>
      "be true, for anyone, the owner included. The app will validate, render, and " <>
      "not work: blank totals, \"not enough\" on every spend, a highlight that never " <>
      "lands, and no error anywhere. A row's \"id\" is a RECORD id; the viewer is a " <>
      "different thing. Pick the shape that matches the app:\n" <>
      "  (a) ONE DEVICE, an operator acting FOR people (a teacher's classroom, a " <>
      "coach's bench, pass-and-play). #{root} stays DATA. Put a Select bound to " <>
      "\"$local.active_player_id\" on the screen and match on THAT — the chosen " <>
      "person is a device-local pointer, and $context never enters.\n" <>
      "  (b) EACH PERSON OPENS IT THEMSELVES. Then the rows are members: create the " <>
      "row on first use with \"value_source\":{\"id\":\"$context.caller_id\", ...} and " <>
      "read the viewer's own row with {\"from\":\"mine\",\"source\":\"#{root}\"}. " <>
      "Someone who has not opened the app has no row, and that is correct."
  end

  defp foreign_key_error(field, root) do
    "An action stamps \"#{field}\":\"$context.caller_id\" onto a record, but " <>
      "state.#{root} — the list that column names — holds ids that are never caller " <>
      "ids (they are baked literals or generated on insert). So \"#{field}\" points at " <>
      "a #{root} row that does not exist, and every join between them is empty: " <>
      "per-person totals, \"my\" views, any leaderboard built from both. Two " <>
      "populations are being treated as one — #{root} is people the app TRACKS, " <>
      "$context.caller_* is the person HOLDING the app. Either stamp the tracked " <>
      "person instead (\"#{field}\":\"$local.active_player_id\", chosen in a Select — " <>
      "right for one shared device), or drop the #{root} roster and let each row be " <>
      "created by the person it belongs to, keyed on $context.caller_id."
  end


  # --------------------------------------------------------------------------
  # SEED-ONLY DATE MACRO USED AT RUNTIME.
  #
  # "$today", "$today+3d", "$today@08:00", "$now+2h" are BAKE-TIME macros.
  # SeedDates.expand/1 is applied to exactly two things — Builds.load_state
  # expands `tree["state"]` (builds.ex:91) and `tree["local"]` (:113) — and
  # nothing else. At runtime the only date clause that exists is bare "$now"
  # (ActionExecutor.resolve_action_value/3); an offset form has no clause at
  # all, so it falls through to the literal and the value stays the string
  # "$today".
  #
  # The failure is silent and total. A count filtered with
  #   "where":[{"field":"created_at","op":"eq","value":"$today"}]
  # compares every row against the literal "$today", matches nothing, and the
  # card reads 0 forever while the list beside it shows the rows — the same
  # shape as a $state-prefixed derived source, one namespace over.
  #
  # The catalog teaches these macros under "ANY DATE YOU BAKE IS RELATIVE" and
  # never says seed-only, which is precisely the inference that goes wrong.
  #
  # Whole-string values only, and bare "$now" is always legal: that IS a runtime
  # root (the clock) on both engines. Verified against the template corpus — 90
  # legitimate macro uses inside state/local, zero anywhere else.
  # --------------------------------------------------------------------------
  @seed_macro ~r/^\$(?:today(?:[+\-@].*)?|now[+\-@].*|event_date(?:[+\-@].*)?)$/

  # Bare "$today" graduated from seed-macro to a REAL runtime token in ACTION
  # value slots (resolve_action_value → the caller's calendar day, the right
  # stamp for day-granular logs). So the flag is now subtree-aware:
  #   * actions / triggers / derived_keys — only OFFSET forms are seed-only
  #     ("$today+3d", "$now-2h"); bare "$today" resolves at runtime and is
  #     legal (action values via resolve_action_value; derived match_value /
  #     where "value" slots resolve through the same function).
  #   * everywhere else (UI bindings, schedules' only_if expressions) — bare
  #     "$today" is STILL dead (the client resolves it as a bare path → null,
  #     and expression injection never substitutes it), so it stays flagged.
  # Without the actions/triggers carve-out, the doctrine that teaches
  # {"date":"$today"} and this check reject each other and every habit build
  # fix-loops to death (shipped: build 413, validation_exhausted).
  # $event_date is seed-only in EVERY slot, bare form included — unlike bare
  # $today, which graduated to a runtime token. The executor has no clause for
  # it and never will: the anchor is a fact about the BUILD, and an action runs
  # against state.
  @seed_only_offsets ~r/^\$(?:today[+\-@].*|now[+\-@].*|event_date(?:[+\-@].*)?)$/

  defp collect_seed_only_macros(ast) when is_map(ast) do
    runtime_ok = [
      Map.get(ast, "actions", %{}),
      Map.get(ast, "triggers", []),
      Map.get(ast, "derived_keys", %{})
    ]

    ui_side =
      ast
      |> Map.drop(["state", "local", "actions", "triggers", "derived_keys"])
      |> macro_strings(@seed_macro, [])

    action_side =
      Enum.reduce(runtime_ok, [], fn part, acc ->
        macro_strings(part, @seed_only_offsets, acc)
      end)

    (ui_side ++ action_side)
    |> Enum.uniq()
    |> Enum.map(&seed_macro_error/1)
  end

  defp collect_seed_only_macros(_ast), do: []

  defp macro_strings(v, re, acc) when is_map(v),
    do: Enum.reduce(Map.values(v), acc, &macro_strings(&1, re, &2))

  defp macro_strings(v, re, acc) when is_list(v),
    do: Enum.reduce(v, acc, &macro_strings(&1, re, &2))

  defp macro_strings(v, re, acc) when is_binary(v) do
    if Regex.match?(re, v), do: [v | acc], else: acc
  end

  defp macro_strings(_v, _re, acc), do: acc

  defp seed_macro_error("$today") do
    "\"$today\" appears OUTSIDE an action value slot. As a bare token it is only " <>
      "live in two places: seeded in the top-level \"state\"/\"local\" maps (expanded " <>
      "once at open) and inside ACTION values ({\"date\":\"$today\"} — resolved to the " <>
      "caller's calendar day at execute time) — and a derived key's match_value " <>
      "or \"where\" value, which resolve through that same function. In a UI " <>
      "BINDING it resolves to NOTHING, silently. For \"rows from today\" use a date derivation: " <>
      "{\"from\":\"array_date_filter\",\"source\":\"<key>\",\"field\":\"created_at\"," <>
      "\"window\":\"today\"} and bind THAT key; to display today's date, bind \"$now\" " <>
      "with a date formatter."
  end

  defp seed_macro_error("$event_date" <> _ = macro) do
    "\"#{macro}\" is a SEED-TIME date macro used at runtime. The event's own date is " <>
      "a fact about the BUILD, not about state, so there is no clause for it in " <>
      "an action value, a derived key or a binding — the value stays the literal " <>
      "string \"#{macro}\". It expands only inside the top-level \"state\"/\"local\" " <>
      "maps, which is where a run of show is baked. To READ the event's date at " <>
      "runtime, bind \"$context.event.date\" — that is the platform fact, live and " <>
      "gated, and it moves when the organizer moves the event."
  end

  defp seed_macro_error(macro) do
    "\"#{macro}\" is a SEED-TIME date macro used at runtime. Offset forms expand only " <>
      "inside the top-level \"state\" and \"local\" maps, when the app first opens. " <>
      "Anywhere else the value stays the literal string \"#{macro}\", so a comparison " <>
      "against it NEVER matches and the number it feeds reads 0 forever — silently. " <>
      "For \"rows from today\" use a date derivation: " <>
      "{\"from\":\"array_date_filter\",\"source\":\"<key>\",\"field\":\"created_at\"," <>
      "\"window\":\"today\"} and count THAT key. Bare \"$now\" (an instant) and bare " <>
      "\"$today\" (the caller's day, in action values) are real runtime tokens; " <>
      "only the offset forms are seed-only."
  end

  # --------------------------------------------------------------------------
  # DEAD $local READ — an action reads a $local draft that NOTHING ever writes.
  #
  # The $state twin of this ("UI binding refers to state key ... neither
  # initialized nor targeted") has existed for a long time; $local had no
  # equivalent, and LocalDefaultRepair actively hides the problem: it declares
  # every REFERENCED $local key in the top-level "local" map with a typed empty.
  # That is right for input drafts, but it also turns a key nothing writes from
  # "unresolvable" into "resolves to empty, forever, silently".
  #
  # The failure that motivated this: a job tracker built its duplicate-detection
  # key with
  #     format_string  target:"$local.job_key"  template:"{c}-{r}"
  #                    fields:{c:"$local.draft_company", r:"$local.draft_role"}
  # then inserted with unique_by on that key. But the submitting Form used
  # KEY-based fields, which travel in the submit PAYLOAD and never touch
  # $local — so both drafts were "" on every run, job_key was the constant "-",
  # and the second application ever entered collided with the first. The user
  # saw "You or your friend already applied to this job!" forever. Nothing
  # errored anywhere; the app just refused to work.
  #
  # Scoped to be quiet: only flags a key that is READ, written by NOTHING, AND
  # whose declared seed is empty/absent — the same discriminator the dead-gate
  # check uses. A key seeded to a real value and never written is a deliberate
  # constant, not a bug. Renderer-owned reserved keys are exempt. Verified
  # against all 38 shipped exemplars: zero flagged.
  # --------------------------------------------------------------------------

  @local_write_props ~w(target append_to direction_target record_to)
  @reserved_local ~w(__screen__ __screen_params__)

  defp collect_dead_local_reads(ast) do
    writers = local_writers(ast, MapSet.new())
    seeds = Map.get(ast, "local") || %{}
    form_records = collection_form_records(ast)

    ~r/\$local\.([a-zA-Z_]\w*)/u
    |> Regex.scan(Jason.encode!(ast))
    |> Enum.map(fn [_, k] -> k end)
    |> Enum.uniq()
    |> Enum.reject(fn k ->
      k in @reserved_local or String.starts_with?(k, "__cf_") or MapSet.member?(writers, k) or
        MapSet.member?(form_records, k) or not empty_seed?(Map.get(seeds, k))
    end)
    |> Enum.sort()
    |> Enum.map(fn k ->
      "$local.#{k} is READ but nothing ever writes it — no input binds it, no action targets it, " <>
        "and it is declared empty — so it resolves to \"\" on every run and whatever depends on it " <>
        "is silently constant. If a Form/FormCard supplies this value, its fields travel in the " <>
        "SUBMIT PAYLOAD, so read \"$action_payload.<key>\" instead of \"$local.#{k}\". If a control " <>
        "should populate it, give that input \"bind\":\"$local.#{k}\"."
    end)
  rescue
    _ -> []
  end

  defp empty_seed?(v), do: v in [nil, "", [], %{}, 0, false]

  # A CollectionForm's "record" is the documented edit-mode prefill slot, and
  # the doctrine spells it "$local.<collection>_record" every time. The AST is
  # supposed to READ it and never write it: the managed-list macro synthesizes
  # the staged-edit action that fills it, and with no managed list the form
  # simply stays in add mode — a working, intended configuration.
  #
  # So the convention this validator teaches is the one it was rejecting, and
  # the advice it gives ("give that input a bind") is the one thing an author
  # must not do: binding a control to the record slot fights the macro. Two
  # shipped exemplars, portfolio-hq and price-watch, are flagged today.
  #
  # Scoped to keys an actual CollectionForm names, not every *_record key, so a
  # genuinely dead draft named foo_record is still caught.
  defp collection_form_records(ast) do
    Autogenesis.AstWalker.reduce_nodes(ast, MapSet.new(), fn node, acc ->
      with "CollectionForm" <- Map.get(node, "type"),
           "$local." <> key when is_binary(key) <- Map.get(node, "record") do
        MapSet.put(acc, key |> String.split(".") |> List.first())
      else
        _ -> acc
      end
    end)
  rescue
    _ -> MapSet.new()
  end

  defp local_writers(node, acc) when is_map(node) do
    acc =
      Enum.reduce(@local_write_props, acc, fn prop, a ->
        add_local_root(a, Map.get(node, prop))
      end)

    acc =
      [Map.get(node, "clear_bind"), Map.get(node, "clear_binds")]
      |> List.flatten()
      |> Enum.reduce(acc, &add_local_root(&2, &1))

    # A bare bind resolves to $local (StateResolver.normalizeBind), so an input
    # binding "draft" writes $local.draft just as "$local.draft" does.
    acc =
      case Map.get(node, "bind") do
        b when is_binary(b) and b != "" ->
          if String.starts_with?(b, "$") do
            add_local_root(acc, b)
          else
            MapSet.put(acc, b |> String.split(".") |> List.first())
          end

        _ ->
          acc
      end

    acc =
      if Map.get(node, "type") == "set_local_fields" and is_map(Map.get(node, "fields")) do
        node["fields"]
        |> Map.keys()
        |> Enum.reduce(acc, fn k, a ->
          MapSet.put(a, k |> String.replace_prefix("$local.", "") |> String.split(".") |> List.first())
        end)
      else
        acc
      end

    node |> Map.values() |> Enum.reduce(acc, &local_writers/2)
  end

  defp local_writers(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &local_writers/2)

  defp local_writers(_other, acc), do: acc

  defp add_local_root(acc, "$local." <> rest) when is_binary(rest),
    do: MapSet.put(acc, rest |> String.split(".") |> List.first())

  defp add_local_root(acc, _other), do: acc

  # --------------------------------------------------------------------------
  # POSTER GATE — an app whose UI binds data (Lists/Tables/Charts) but whose
  # actions map is EMPTY, with no on_mount, no triggers, no schedules, is a
  # poster: nothing the user can do, nothing that ever updates. This is the
  # mechanical backstop for the prompt's INTERACTIVITY FLOOR (prose
  # compliance measured ~80% across identical runs — gates are what make it
  # 100%). Scoped tightly: genuinely static pages (no data-bound components)
  # pass untouched.
  # --------------------------------------------------------------------------

  defp poster_gate(ast, ui) do
    actions_empty? = (Map.get(ast, "actions") || %{}) == %{}
    on_mount_empty? = (Map.get(ast, "on_mount") || []) == []
    triggers_empty? = (Map.get(ast, "triggers") || []) == []
    schedules_empty? = (Map.get(ast, "scheduled_actions") || []) == []

    # THE HOST'S OWN ROWS ARE CONTENT (Journey 17, the menu part): a List over
    # a literal array the page seeds in "state" – a menu, a kit list the host
    # writes in the list editor – is words on an event, not data waiting for
    # an app. Only a component over anything else makes the page a poster.
    seeded = for {k, v} <- Map.get(ast, "state") || %{}, is_list(v), into: MapSet.new(), do: k

    if actions_empty? and on_mount_empty? and triggers_empty? and schedules_empty? and
         has_data_components?(ui, seeded) do
      [
        "This app binds data into Lists/Tables/Charts but has ZERO actions, no on_mount, no triggers — " <>
          "nothing the user can do and nothing that ever updates. That is a poster, not an app. " <>
          "Apply the INTERACTIVITY FLOOR: add a SearchInput or filter for large tables, per-row drill-down " <>
          "(navigate to a detail screen bound from the iterator), and a domain-appropriate user action " <>
          "(favorite/note/mark). Do NOT add a fake refresh if nothing fetches."
      ]
    else
      []
    end
  end

  @data_components ~w(List Table Chart Leaderboard Calendar)

  # `source` counts alongside `data_source`: a dashboard whose charts aggregate
  # INLINE is exactly as much of a poster as one wired through derived keys, and
  # reading only data_source would have quietly let the INTERACTIVITY FLOOR
  # lapse for every app that adopted the newer spelling.
  defp has_data_components?(node, seeded) when is_map(node) do
    (node["type"] in @data_components and
       (is_binary(node["data_source"]) or is_binary(node["source"])) and
       not host_rows?(node["data_source"] || node["source"], seeded)) or
      Enum.any?(Map.values(node), &has_data_components?(&1, seeded))
  end

  defp has_data_components?(list, seeded) when is_list(list),
    do: Enum.any?(list, &has_data_components?(&1, seeded))

  defp has_data_components?(_, _), do: false

  defp host_rows?("$state." <> key, seeded), do: MapSet.member?(seeded, key)
  defp host_rows?(_, _), do: false

  # --------------------------------------------------------------------------
  # ORPHANED STATE KEYS — declared in "state" but referenced NOWHERE else in
  # the AST (no binding, no action target/source, no derivation, no schedule).
  # Usually a typo of a key the model meant to use ('apole' next to a UI that
  # hardcodes APOEL's stats as literals) or an abandoned plan — either way the
  # data is invisible and the app is less wired than it looks. Detection is
  # deliberately conservative: the key NAME not appearing as a word anywhere
  # outside the state map means nothing can possibly reference it.
  # --------------------------------------------------------------------------

  defp orphan_state_keys(ast, state_map) when map_size(state_map) > 0 do
    unused_seed_keys(ast)
    |> Enum.map(fn key ->
      if key in @reserved_junk_keys do
        # A key named after AST structure is a stray literal, and "remove it"
        # alone reads — for a key literally named "state" — like an instruction
        # to delete the whole state map, which the fix model (correctly)
        # refuses. Spell out the exact one-entry edit. (drop_reserved_junk_keys
        # normally removes these mechanically before validation; this message
        # is the backstop for any path that reaches the model anyway.)
        "The \"state\" map contains a stray entry whose KEY is the word '#{key}' — a " <>
          "structural word, not app data (a generation artifact). Delete ONLY that single " <>
          "entry ('#{key}': <value>) from inside the top-level \"state\" object. Do NOT " <>
          "delete or rename the \"#{key}\" section of the document itself — every other " <>
          "key in \"state\" stays exactly as it is."
      else
        "State key '#{key}' is declared but never bound, read, or written anywhere in the app. " <>
          "Either wire it up (bind it in the UI / use it in an action or derived key) or remove it. " <>
          "If it duplicates data shown as hardcoded literals elsewhere, bind those elements to this key instead."
      end
    end)
  end

  defp orphan_state_keys(_ast, _state_map), do: []

  @doc "Declared seed keys the native validator identifies as unreachable from this design."
  def unused_seed_keys(ast) do
    rest = ast |> Map.delete("state") |> Jason.encode!()
    for key <- Map.keys(ast["state"] || %{}),
        is_binary(key) and String.length(key) >= 3 and not runtime_owned?(key) and
          not referenced_anywhere?(rest, key),
        do: key
  end

  # A key is referenced when it appears as a `$state.<key>` path segment or as
  # an exact quoted JSON string ("<key>" — bare targets, derived sources,
  # collection names). The old check was a bare word-boundary `\b<key>\b` over
  # the encoded document — but every `$state.` token CONTAINS the word "state",
  # so a junk key literally named "state" (or "local", "type", "date"…) could
  # never be flagged: substring collision, not a real reference. Shipped
  # example: build 115 carried `"state": false` in its seed forever.
  defp referenced_anywhere?(rest, key) do
    esc = Regex.escape(key)

    Regex.match?(Regex.compile!("\\$state\\.#{esc}(?![A-Za-z0-9_])"), rest) or
      String.contains?(rest, "\"#{key}\"") or
      convention_written?(rest, key)
  end

  # RENDERER-CONVENTION keys: ProfileHeader's retired mood chip stamps and reads
  # "<status_bind>_updated_at" implicitly (ast_renderer's freshness suffix) —
  # the AST never names it, so "<base>_updated_at" is live whenever its base
  # key is referenced. Without this exemption the tightened reference check
  # flags an old event's status_updated_at as junk.
  defp convention_written?(rest, key) do
    base = String.replace_suffix(key, "_updated_at", "")
    base != key and base != "" and referenced_anywhere?(rest, base)
  end

  # --------------------------------------------------------------------------
  # DECORATIVE TOGGLE DETECTION
  #
  # A Toggle/Checkbox bound to a $state boolean that nothing ever CONSULTS is a
  # settings control that does nothing: it flips, it persists, it renders — and
  # no schedule only_if, trigger condition, gate, Match, conditional branch or
  # derived key ever reads it. The archetype (shipped, build 115): a "Daily
  # Reminder" toggle next to an UNCONDITIONAL scheduled notify — the reminder
  # fires forever, toggle on or off. Writing a key is not consuming it, and the
  # bind's own read-back (rendering the switch position) doesn't count either,
  # so this is invisible to orphan/write-only checks. Not auto-repairable —
  # WHAT the toggle should govern needs intent — so it routes to fix_code.
  # --------------------------------------------------------------------------

  @bool_controls ~w(Toggle Checkbox)

  defp collect_decorative_toggles(ast, ui, state_map) do
    binds = collect_bool_control_binds(ui)

    if binds == [] do
      []
    else
      consulted = consulted_blob(ast)

      binds
      |> Enum.uniq()
      |> Enum.flat_map(fn root ->
        seeded_bool? = is_boolean(Map.get(state_map, root))
        re = Regex.compile!("\\$state\\.#{Regex.escape(root)}(?![A-Za-z0-9_])")

        if seeded_bool? and not Regex.match?(re, consulted) do
          [
            "The Toggle/Checkbox bound to $state.#{root} is DECORATIVE: nothing in the app " <>
              "consults #{root} — no scheduled_actions only_if, no trigger condition, no " <>
              "show/visible_when/hidden_when/disabled_when gate, no Match, no conditional " <>
              "action, no derived key. Flipping it changes nothing, which reads as a broken " <>
              "app. Wire it to the behavior it names: a reminder/notification toggle belongs " <>
              "in that schedule's \"only_if\" (e.g. \"$state.#{root}\"), a feature toggle " <>
              "belongs in a gate or conditional. Do NOT delete the control — connect it."
          ]
        else
          []
        end
      end)
    end
  end

  # $state-bound boolean controls' roots. Bare binds normalize to $local on the
  # client and are per-viewer draft state — not this check's concern.
  defp collect_bool_control_binds(%{} = node) do
    here =
      with t when t in @bool_controls <- Map.get(node, "type"),
           "$state." <> rest when rest != "" <- Map.get(node, "bind") do
        [rest |> String.split(".") |> List.first()]
      else
        _ -> []
      end

    here ++ Enum.flat_map(Map.values(node), &collect_bool_control_binds/1)
  end

  defp collect_bool_control_binds(list) when is_list(list),
    do: Enum.flat_map(list, &collect_bool_control_binds/1)

  defp collect_bool_control_binds(_), do: []

  # Everything that CONSUMES state, as one searchable blob: every string value
  # in the document EXCEPT write slots (writing a key is not consuming it) and
  # the bool-controls' own binds (a switch rendering its own position is not
  # consumption either). Everything else counts — gates, only_if, trigger
  # conditions, Match "on", derived specs, ANOTHER component's bind (an
  # OpenSign displaying the boolean is a real consumer), text interpolation.
  # Deliberately a superset — over-collecting only makes this check quieter,
  # never wrong.
  @write_slot_props ~w(target clear_bind clear_binds append_to direction_target record_to)

  defp consulted_blob(ast) do
    [
      %{"children" => Autogenesis.AstRoots.roots(ast)},
      Map.get(ast, "actions", %{}),
      Map.get(ast, "derived_keys", %{}),
      Map.get(ast, "triggers", []),
      Map.get(ast, "scheduled_actions", [])
    ]
    |> Enum.flat_map(&collect_consult_values/1)
    |> Enum.join(" ")
  end

  defp collect_consult_values(%{} = node) do
    bool_control? = Map.get(node, "type") in @bool_controls

    Enum.flat_map(node, fn {prop, value} ->
      cond do
        prop in @write_slot_props -> []
        prop == "bind" and bool_control? -> []
        is_binary(value) -> [value]
        true -> collect_consult_values(value)
      end
    end)
  end

  defp collect_consult_values(list) when is_list(list),
    do: Enum.flat_map(list, &collect_consult_values/1)

  # Bare strings inside LISTS count too — all_of/any_of "conditions" are
  # exactly this shape, and an only_if-style consult must not be dropped.
  defp collect_consult_values(v) when is_binary(v), do: [v]

  defp collect_consult_values(_), do: []

  # Every bare top-level state key a DatePoll node names in "date_target"
  # (events pivot). Mirrors build_channel's date_poll_targets/1: the lock-in
  # writes exactly these, so they count as written for the dead-gate check.
  defp date_poll_targets(ast) do
    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_date_targets()
    |> MapSet.new()
  end

  # Every bare top-level state key an AvailabilityGrid names in "slot_target".
  # Mirrors build_channel's mirror_targets/3 for the same prop.
  defp slot_targets(ast) do
    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_slot_targets()
    |> MapSet.new()
  end

  defp collect_slot_targets(%{"type" => "AvailabilityGrid"} = node) do
    own =
      case Map.get(node, "slot_target") do
        key when is_binary(key) ->
          key = key |> String.trim() |> String.replace_prefix("$state.", "")
          if key != "" and not String.contains?(key, "."), do: [key], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_slot_targets(v) end)
  end

  defp collect_slot_targets(node) when is_map(node),
    do: Enum.flat_map(node, fn {_k, v} -> collect_slot_targets(v) end)

  defp collect_slot_targets(list) when is_list(list),
    do: Enum.flat_map(list, &collect_slot_targets/1)

  defp collect_slot_targets(_), do: []

  # The bare top-level state key the AST names in "goal_target" (STATS-PLAN
  # §2.1). One key, no tree walk — it is a page-level declaration like "pulse",
  # not a component prop, because no single node owns the target: a ProgressBar
  # reads it, so does the copy beside it, so does the derived "we did it".
  defp goal_targets(ast) do
    case Autogenesis.Outcome.goal_target(ast) do
      key when is_binary(key) -> MapSet.new([key])
      _ -> MapSet.new()
    end
  end

  # Every bare top-level state key an Rsvp node names in "headcount_target".
  # Mirrors build_channel's rsvp_targets/1: the platform writes exactly these.
  defp rsvp_targets(ast) do
    ast
    |> Autogenesis.AstRoots.roots()
    |> collect_rsvp_targets()
    |> MapSet.new()
  end

  defp collect_rsvp_targets(%{"type" => "Rsvp"} = node) do
    # headcount_target (HOST-PLAN §1c), needs_target (CARE-PLAN §1),
    # transport_target, mode_target (VIRTUAL-PLAN §M4, the hybrid split),
    # asks_target, sessions_target and guests_target (GUESTS §1, the attending
    # roster): the platform writes exactly these keys, on every RSVP write,
    # through Rsvps.mirror_headcount/2.
    own =
      Enum.flat_map(
        ["headcount_target", "needs_target", "transport_target", "mode_target", "asks_target", "sessions_target", "guests_target"],
        fn prop ->
          case Map.get(node, prop) do
            t when is_binary(t) ->
              t = t |> String.trim() |> String.replace_prefix("$state.", "")
              if t != "" and not String.contains?(t, "."), do: [t], else: []

            _ ->
              []
          end
        end
      )

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_rsvp_targets(v) end)
  end

  defp collect_rsvp_targets(node) when is_map(node),
    do: Enum.flat_map(node, fn {_k, v} -> collect_rsvp_targets(v) end)

  defp collect_rsvp_targets(list) when is_list(list),
    do: Enum.flat_map(list, &collect_rsvp_targets/1)

  defp collect_rsvp_targets(_), do: []

  defp collect_date_targets(%{"type" => "DatePoll"} = node) do
    own =
      case Map.get(node, "date_target") do
        t when is_binary(t) ->
          t = t |> String.trim() |> String.replace_prefix("$state.", "")
          if t != "" and not String.contains?(t, "."), do: [t], else: []

        _ ->
          []
      end

    own ++ Enum.flat_map(node, fn {_k, v} -> collect_date_targets(v) end)
  end

  defp collect_date_targets(node) when is_map(node),
    do: Enum.flat_map(node, fn {_k, v} -> collect_date_targets(v) end)

  defp collect_date_targets(list) when is_list(list),
    do: Enum.flat_map(list, &collect_date_targets/1)

  defp collect_date_targets(_), do: []

  # --------------------------------------------------------------------------
  # DEAD GATE DETECTION
  # --------------------------------------------------------------------------

  # hidden_when and disabled_when are gates on the same footing as show: a gate
  # wired to a key nothing ever writes never fires, whichever direction it gates.
  @gate_fields ["show", "visible_when", "hidden_when", "disabled_when"]

  defp collect_dead_gates(node, state_map, written, derived) when is_map(node) do
    here =
      Enum.flat_map(@gate_fields, fn field ->
        with v when is_binary(v) <- Map.get(node, field),
             root when is_binary(root) <- gate_state_root(v),
             false <- MapSet.member?(derived, root),
             false <- MapSet.member?(written, root),
             true <- Map.has_key?(state_map, root),
             false <- truthy?(Map.get(state_map, root)) do
          [
            "'#{field}' gate binds to $state.#{root}, but #{root} is a static " <>
              "#{inspect(Map.get(state_map, root))} in state — no action writes it and it " <>
              "is not a derived_key — so this gate can NEVER fire and the element it " <>
              "controls is frozen in one state. Wire it: make #{root} a " <>
              "derived_keys compute (e.g. {\"from\":\"compute\",\"expression\":\"$local.<key> == \\\"value\\\"\"}) " <>
              "that reads the control's $local key, or have an action set #{root}."
          ]
        else
          _ -> []
        end
      end)

    here ++
      Enum.flat_map(node, fn {_k, v} -> collect_dead_gates(v, state_map, written, derived) end)
  end

  defp collect_dead_gates(list, state_map, written, derived) when is_list(list),
    do: Enum.flat_map(list, &collect_dead_gates(&1, state_map, written, derived))

  defp collect_dead_gates(_, _, _, _), do: []

  # Whole-string single $state path → its root segment, else nil. (Bare paths
  # only; an interpolation/expression isn't a simple gate binding.)
  defp gate_state_root(v) do
    case Regex.run(~r/^\$state\.([a-zA-Z_]\w*)(?:\.\w+)*$/, String.trim(v)) do
      [_, root | _] -> root
      _ -> nil
    end
  end

  # Every state/$local root any action writes — deep through sequence steps and
  # conditional branches (extract_action_targets only sees top-level targets).
  defp all_written_roots(actions) when is_map(actions) do
    actions |> Map.values() |> Enum.flat_map(&written_in/1) |> MapSet.new()
  end

  defp all_written_roots(_), do: MapSet.new()

  defp written_in(%{} = a) do
    # target/clear_bind (state ops), collection (collection_* write state[name]),
    # plus every OTHER key the executor writes state through. That tail was
    # missing, and each omission produces the same false positive: a key the app
    # really does write reads as "nothing writes it", so a gate on it is reported
    # as permanently dead and a seed for it as an orphan.
    #
    #   state_flag        secret_assign / pick_winner — the "draw has happened"
    #                     flag, which is exactly the kind of key a visible_when
    #                     gates on (gift-exchange trips this today)
    #   direction_target  array_delta's up/down companion
    #   append_to         llm_prompt streaming into an existing key
    #   record_to         checkout's order record
    #   into              collection_fetch's row_field => state_field mapping
    #   target_state_key  subscribe_notification's latest-value key
    #
    # Audiences.collect_targets/2 already scans direction_target and append_to
    # for exactly this reason; this list had simply never caught up with it.
    direct =
      [
        a["target"],
        a["clear_bind"],
        a["collection"],
        a["state_flag"],
        a["direction_target"],
        a["append_to"],
        a["record_to"],
        a["target_state_key"]
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&(String.split(&1, ".") |> List.first()))

    # collection_fetch's "into" is a map of row_field => state_field.
    into =
      case a["into"] do
        m when is_map(m) ->
          m |> Map.values() |> Enum.filter(&is_binary/1)
          |> Enum.map(&(String.split(&1, ".") |> List.first()))

        _ ->
          []
      end

    direct = direct ++ into

    # set_local_fields writes each key in its "fields" map.
    slf =
      case a do
        %{"type" => "set_local_fields", "fields" => f} when is_map(f) ->
          f |> Map.keys() |> Enum.map(&(String.split(&1, ".") |> List.first()))

        _ ->
          []
      end

    direct ++ slf ++ Enum.flat_map(Map.values(a), &written_in/1)
  end

  defp written_in(list) when is_list(list), do: Enum.flat_map(list, &written_in/1)
  defp written_in(_), do: []

  defp truthy?(nil), do: false
  defp truthy?(false), do: false
  defp truthy?(0), do: false
  defp truthy?(""), do: false
  defp truthy?([]), do: false
  defp truthy?(%{} = m), do: map_size(m) > 0
  defp truthy?(_), do: true

  # ====================================================================
  # REPAIR
  # ====================================================================

  # Reserved-named junk keys (see @reserved_junk_keys at the top of the
  # module) must be dropped MECHANICALLY: the orphan-key error's "remove it"
  # phrasing reads, for a key literally named "state", like an instruction to
  # delete the whole state map — the fix model refused twice in a row and
  # build 413 died validation_exhausted on a one-key cleanup. Only fires when
  # the key is BOTH reserved-named and completely unreferenced (same test the
  # orphan error uses), so a legit app that really binds a key named
  # "theme"/"nav" is untouched.
  defp drop_reserved_junk_keys(ast) do
    state_map = Map.get(ast, "state", %{})

    junk =
      Enum.filter(@reserved_junk_keys, fn key ->
        Map.has_key?(state_map, key) and
          not referenced_anywhere?(
            ast |> Map.drop(["state"]) |> Jason.encode!(),
            key
          )
      end)

    case junk do
      [] -> ast
      keys -> Map.put(ast, "state", Map.drop(state_map, keys))
    end
  end

  def repair(ast) do
    ast = drop_reserved_junk_keys(ast)
    state_map = Map.get(ast, "state", %{})
    actions = Map.get(ast, "actions", %{})
    ui = %{"children" => Autogenesis.AstRoots.roots(ast)}

    initial_keys = Map.keys(state_map) |> MapSet.new()
    action_keys = extract_action_targets(actions)
    iterator_keys = extract_iterators(ui) |> MapSet.new()
    derived_keys = ast |> Map.get("derived_keys", %{}) |> Map.keys() |> MapSet.new()

    valid_roots =
      initial_keys
      |> MapSet.union(action_keys)
      |> MapSet.union(iterator_keys)
      |> MapSet.union(derived_keys)

    # Collect missing keys with the context of how they're used (so we can
    # pick a sensible default).
    contextual_refs = extract_contextual_refs(ui)

    missing =
      contextual_refs
      |> Enum.reduce(%{}, fn {ref, context}, acc ->
        root = String.split(ref, ".") |> List.first()

        cond do
          MapSet.member?(valid_roots, root) -> acc
          # Only initialize the root, not the deep path. If the LLM wrote
          # $state.weather.temperature, we add "weather" => %{}, not
          # "weather.temperature".
          Map.has_key?(acc, root) -> Map.update!(acc, root, &resolve_default(&1, context))
          true -> Map.put(acc, root, infer_default(context))
        end
      end)

    if map_size(missing) == 0 do
      ast
    else
      # existing wins on conflict
      new_state = Map.merge(missing, state_map)
      Map.put(ast, "state", new_state)
    end
  end

  # ====================================================================
  # DEFAULTS
  # ====================================================================

  defp infer_default(:text), do: ""
  defp infer_default(:number), do: 0
  defp infer_default(:bool), do: false
  defp infer_default(:list), do: []
  defp infer_default(:object), do: %{}
  defp infer_default(_), do: nil

  # When the same key is referenced in multiple contexts, prefer the most
  # specific type. e.g. if it's used as both a Toggle bind and a $state
  # interpolation, the Toggle (bool) wins over the unknown interpolation.
  defp resolve_default(current, context) do
    new_default = infer_default(context)

    # If we already inferred something concrete, keep it. Only upgrade from nil.
    if current == nil, do: new_default, else: current
  end

  # ====================================================================
  # CONTEXTUAL REFERENCE COLLECTION
  # Returns a list of {ref, context} tuples where context is one of
  # :text, :number, :bool, :list, :object, :unknown.
  # ====================================================================

  defp extract_contextual_refs(node) when is_map(node) do
    type = node["type"]

    here =
      case Map.get(node, "bind") do
        bind when is_binary(bind) ->
          cond do
            String.starts_with?(bind, "$local.") or String.starts_with?(bind, "$context.") or
                String.starts_with?(bind, "$rsvp.") ->
              []

            # Degenerate binds ("$state" with no key, a bare "$") reference
            # nothing seedable.
            bind in ["$", "$state"] ->
              []

            true ->
              # Strip the "$state." PREFIX before deriving the root — same as
              # the data_source clause below. Stripping only "$" turned
              # "$state.reminder_enabled" into ref "state.reminder_enabled",
              # whose first segment is "state" — so this repair INJECTED a
              # junk `"state" => false` into the seed of every app with a
              # $state-bound input (and never seeded the real key). The
              # validator's twin bug then accepted root "state" against the
              # injected seed: self-consistent pollution, shipped in every
              # such build until the orphan check learned to see it — at
              # which point repair and validator fought each other and build
              # 416 died validation_exhausted.
              ref =
                bind
                |> String.replace_prefix("$state.", "")
                |> String.replace_prefix("$", "")

              [{ref, context_for_bind(type)}]
          end

        _ ->
          []
      end

    # data_source on List/Table is a list reference.
    here =
      case Map.get(node, "data_source") do
        ds when is_binary(ds) ->
          ref = ds |> String.replace_prefix("$state.", "") |> String.replace_prefix("$", "")
          here ++ [{ref, :list}]

        _ ->
          here
      end

    # Inline $state.x interpolations are unknown-type unless we want to
    # peek at the surrounding key (overkill for now).
    interpolations =
      Enum.flat_map(node, fn {_k, v} ->
        if is_binary(v) do
          Regex.scan(~r/\$state\.([a-zA-Z0-9_]+)/, v)
          |> Enum.map(fn [_, root] -> {root, :unknown} end)
        else
          []
        end
      end)

    child_refs = Enum.flat_map(node, fn {_k, v} -> extract_contextual_refs(v) end)

    here ++ interpolations ++ child_refs
  end

  defp extract_contextual_refs(list) when is_list(list),
    do: Enum.flat_map(list, &extract_contextual_refs/1)

  defp extract_contextual_refs(_), do: []

  defp context_for_bind("TextInput"), do: :text
  defp context_for_bind("SearchInput"), do: :text
  defp context_for_bind("TextArea"), do: :text
  defp context_for_bind("Select"), do: :text
  defp context_for_bind("RadioGroup"), do: :text
  defp context_for_bind("SegmentedControl"), do: :text
  defp context_for_bind("DatePicker"), do: :text
  defp context_for_bind("FileInput"), do: :text
  defp context_for_bind("SignaturePad"), do: :text
  defp context_for_bind("BarcodeScanner"), do: :text
  defp context_for_bind("ColorPicker"), do: :text
  defp context_for_bind("NumberInput"), do: :number
  defp context_for_bind("Slider"), do: :number
  defp context_for_bind("Stepper"), do: :number
  defp context_for_bind("Rating"), do: :number
  defp context_for_bind("Pagination"), do: :number
  defp context_for_bind("Toggle"), do: :bool
  defp context_for_bind("Checkbox"), do: :bool
  defp context_for_bind("MultiSelect"), do: :list
  defp context_for_bind("TagInput"), do: :list
  defp context_for_bind("RangeSlider"), do: :list
  defp context_for_bind("DateRangePicker"), do: :list
  # Owner-fillable media slots: PhotoGallery binds a LIST of image urls;
  # AudioPlayer binds a single url string (a song of the moment).
  defp context_for_bind("PhotoGallery"), do: :list
  defp context_for_bind("AudioPlayer"), do: :text
  defp context_for_bind(_), do: :unknown

  # ====================================================================
  # ORIGINAL HELPERS (unchanged)
  # ====================================================================

  defp extract_action_targets(actions) do
    Enum.reduce(actions, MapSet.new(), fn {_id, action}, acc ->
      acc
      |> maybe_add_target(action["target"])
      |> maybe_add_target(action["clear_bind"])
    end)
  end

  defp maybe_add_target(set, nil), do: set

  defp maybe_add_target(set, target) when is_binary(target) do
    root = String.split(target, ".") |> List.first()
    MapSet.put(set, root)
  end

  defp maybe_add_target(set, _), do: set

  defp extract_iterators(node) when is_map(node) do
    iter = if node["type"] == "List", do: [node["iterator"] || "item"], else: []
    children = Enum.flat_map(node, fn {_k, v} -> extract_iterators(v) end)
    iter ++ children
  end

  defp extract_iterators(list) when is_list(list),
    do: Enum.flat_map(list, &extract_iterators/1)

  defp extract_iterators(_), do: []

  defp extract_ui_references(node) when is_map(node) do
    bind_refs =
      case Map.get(node, "bind") do
        bind when is_binary(bind) ->
          cond do
            String.starts_with?(bind, "$local.") or String.starts_with?(bind, "$context.") or
                String.starts_with?(bind, "$rsvp.") ->
              []

            bind in ["$", "$state"] ->
              []

            true ->
              # Strip "$state." BEFORE deriving the root — see the twin fix in
              # extract_contextual_refs. Stripping only "$" made every
              # $state-bound input resolve to root "state", which the repair's
              # injected junk seed then satisfied — the reference check never
              # actually validated the real key.
              [
                bind
                |> String.replace_prefix("$state.", "")
                |> String.replace_prefix("$", "")
              ]
          end

        _ ->
          []
      end

    str_refs =
      Enum.flat_map(node, fn {_k, v} ->
        if is_binary(v) do
          Regex.scan(~r/\$state\.([a-zA-Z0-9_]+)/, v)
          |> Enum.map(fn [_, root] -> root end)
        else
          []
        end
      end)

    child_refs = Enum.flat_map(node, fn {_k, v} -> extract_ui_references(v) end)

    bind_refs ++ str_refs ++ child_refs
  end

  defp extract_ui_references(list) when is_list(list),
    do: Enum.flat_map(list, &extract_ui_references/1)

  defp extract_ui_references(_), do: []
end
