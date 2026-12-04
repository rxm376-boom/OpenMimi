defmodule Autogenesis.AstRepair.Bindings do
  @moduledoc """
  Binding and wiring repairs: grouped lookup keys, bare derived sources, write-action payloads, redundant bind actions, dead open_url buttons, modal integrity.

  Split out of `Autogenesis.AstRepair` (CLEANUP-PLAN, section 7): the passes
  are listed and ordered in `Autogenesis.AstRepair.steps/0`.
  """

  import Autogenesis.AstRepair.Walk

  # ====================================================================
  # GROUPED-SERIES JOIN KEY — array_lookup_field onto a grouped derivation must
  # match on "label".
  #
  # Every grouping derivation emits the SAME row shape regardless of what it
  # grouped by: %{"label" => <the group key>, "value" => <the aggregate>}. The
  # name of the field that was grouped on does not survive into the output. So a
  # join written as lookup_key: "member_id" against a series grouped by
  # member_id finds nothing — array_lookup_field indexes on Map.get(row, lkey),
  # every row yields nil, and EVERY source row falls through to `default`.
  #
  # Nothing errors. A roster joined to per-person point totals simply shows 0
  # for everyone, forever, which reads as "the app doesn't work" rather than as
  # a bad join. Observed exactly that way on a chore-rent build: chores logged
  # fine, and nobody was ever credited.
  #
  # Fully decidable — the producing derivation's output shape is fixed by the
  # engine (identically in Elixir and in the Dart twin), so if lookup_source
  # names a grouped derived key there is exactly one correct lookup_key. `bring`
  # is deliberately left alone: "value" is usual, but array_group_argmax also
  # exposes "winner", and that choice is the author's.
  # ====================================================================

  @label_keyed_derivations ~w(array_group_agg array_group_count array_group_argmax
                              array_time_bucket array_cumulative array_histogram
                              array_pivot)

  # ====================================================================
  # ONE ROW WHERE A LIST GOES — `"schedule": {"id": "i1", "title": "Doors
  # open"}` bound as a List's or an Agenda's data_source.
  #
  # WALK-LOG journey 7: a full rewrite (to add reactions elsewhere on the page)
  # re-wrote the day-of schedule's seed from a list of one row to that row on
  # its own. Both engines read a map as an empty list, so the schedule and its
  # list each said "No schedule yet", and every "add to schedule" write after
  # it would have appended to a map. Nothing errors.
  #
  # Decidable only for a ROW: a map with an "id" whose values are all plain.
  # A keyed map (reactions by post id, a lookup table) is a map on purpose and
  # is left alone, and so is anything a non-row-reading component points at.
  # ====================================================================

  @row_readers ~w(List Agenda Table Timeline Kanban Calendar PhotoGallery Collage
                  Checklist AttachmentList Carousel Leaderboard)

  def wrap_single_row_seeds(%{"state" => state} = ast) when is_map(state) do
    keys =
      Autogenesis.AstWalker.reduce_nodes(ast, MapSet.new(), fn
        %{"type" => t, "data_source" => "$state." <> key}, acc when t in @row_readers ->
          if String.contains?(key, "."), do: acc, else: MapSet.put(acc, key)

        _, acc ->
          acc
      end)

    wrapped =
      Enum.reduce(keys, state, fn key, st ->
        case Map.get(st, key) do
          %{"id" => _} = row -> if Enum.all?(Map.values(row), &plain?/1), do: Map.put(st, key, [row]), else: st
          _ -> st
        end
      end)

    Map.put(ast, "state", wrapped)
  end

  def wrap_single_row_seeds(ast), do: ast

  defp plain?(v), do: is_binary(v) or is_number(v) or is_boolean(v) or is_nil(v)

  # ====================================================================
  # A BOARD THAT GROUPS READS `source` — the review of Journeys 35–36.
  #
  # Chart, Leaderboard, Funnel and Sparkline aggregate their own rows only
  # from `source`; `data_source` is rows already counted, and a `group_by` or
  # `bucket` beside it is ignored by both engines. Eleven gallery Memories
  # boards shipped that way ("Who cooked": two blank numbered rows) and the
  # model writes the same spelling. Asking to group says which one was meant,
  # so the binding moves to `source`. A node that already has a `source` is
  # the author's and is left alone.
  # ====================================================================

  @aggregators ~w(Chart Leaderboard Funnel Sparkline)

  def group_on_source(ast) when is_map(ast) do
    Autogenesis.AstWalker.map_ast(ast, fn
      %{"type" => t, "data_source" => "$state." <> _ = ds} = n when t in @aggregators ->
        if not Map.has_key?(n, "source") and (is_binary(n["group_by"]) or is_binary(n["bucket"])),
          do: n |> Map.delete("data_source") |> Map.put("source", ds),
          else: n

      n ->
        n
    end)
  end

  def group_on_source(ast), do: ast

  # ====================================================================
  # DERIVED SOURCES ARE BARE KEYS — "meals", not "$state.meals".
  #
  # `data_source` on a component is a BINDING ("$state.meals"); `source` on a
  # derived key is a BARE STATE KEY ("meals"). They sit inches apart in the same
  # AST and only one takes the prefix, so a model writes it in both — and BOTH
  # engines then read nothing. The server does Map.get(state, "$state.meals");
  # the Dart engine checks mergedState.containsKey("$state.meals") then falls
  # back to _state[...]. Each misses and yields [].
  #
  # The failure is total and silent: every count, sum, filter and total in the
  # app resolves empty while the raw list right below renders fine, because THAT
  # one is a binding. A fast-food tracker shipped reading "0 this month" above a
  # history list showing two entries — zero validator errors, zero fix_code
  # retries.
  #
  # Exactly one correct answer, so repair rather than reject. Only "$state." is
  # stripped: a flat "$local.x" key genuinely exists in the merged map, so
  # rewriting that spelling could break a source that works today.
  # ====================================================================
  @bare_key_slots ~w(source lookup_source)

  # ====================================================================
  # WRITE_ACTION PAYLOAD — the guarded input channel fires its action with
  # {"value": <new value>}, so the action must read "$action_payload.value".
  #
  # Both the doctrine and the generated prop table say this explicitly ("fires
  # that action with {"value": ...} (read it as $action_payload.value)"), and
  # models still drop the ".value" and write the whole payload. The result is
  # not an error anywhere — update_state faithfully stores the MAP — so the
  # bound display renders the literal "{value: 20}" and every numeric read of
  # that key (a ProgressBar max, a >= gate) silently degrades to nothing.
  # Observed on a chore-rent build whose rent target rendered as "{value: 20}".
  #
  # Decidable with no ambiguity: the payload shape on this channel is fixed by
  # the renderer, so "$action_payload" in a value_source is ALWAYS the wrapper.
  # Only rewritten when write_action is the action's ONLY caller — an action
  # also fired by a Button receives whatever that node's action_payload says,
  # and there the bare form is correct.
  # ====================================================================

  @action_ref_props ~w(action_id check_action toggle_action toggle_action_id
                       reverse_action_id row_action_id close_action submit
                       submit_action delete_action remove_action)

  # ====================================================================
  # DROP REDUNDANT BIND ACTIONS — see the steps/0 comment. The renderer fires
  # a bound input's action_id AFTER the bind write, so an action that only
  # mutates the bind's own root re-flips the just-written value: the control
  # visually springs back and the user reads the app as broken.
  # ====================================================================

  # VALUE-INDEPENDENT re-appliers only. The renderer's bind write has already
  # stored the control's new value when action_id fires, so a toggle_boolean
  # re-FLIPS it (spring-back) and an increment/decrement double-STEPS it —
  # broken every time, no legitimate reading. Value-DEPENDENT twins are
  # deliberately excluded: an update_state from "$action_payload" rewrites the
  # same value (benign, and often carries owner_only authorization intent —
  # event-rsvp's capacity Stepper), a cast_number normalizes the typed string,
  # a set_timestamp stamps intentionally. Those stay wired.
  @bind_mutators ~w(toggle_boolean increment_number decrement_number)

  # ====================================================================
  # MODAL INTEGRITY — dangling opens_modal/closes_modal refs, and dead
  # staging taps that a Modal on the same screen can absorb.
  #
  # AstIntegrityValidator DETECTS these (check_modal_refs, check_dead_staging_
  # taps) and its own repair/1 fixes NONE of them, so each one cost a full
  # fix_code round-trip. When that round-trip fails at the transport layer the
  # entire build is discarded — which is how a "tenant tracker" died on two
  # dangling refs and one dead tap, with a 3-pass repair budget untouched.
  #
  # What this pass decides mechanically:
  #   1. ref that is a NEAR-MISS of a Modal on the SAME screen ("payModal",
  #      "modal_pay", "pay-modal" vs "pay_modal") -> snap to the real id.
  #   2. ref to a Modal declared on ANOTHER screen -> clone that Modal onto
  #      this screen (nids stripped, so node_identity_stamp mints fresh ones).
  #      Modals render only where they are declared, so this is exactly the
  #      fix the validator's own message prescribes.
  #   3. ref matching no Modal anywhere -> DROP the prop. The reference is
  #      already inert at runtime — the renderer flips modal_open#<id> and no
  #      Modal with that id ever mounts — so dropping it changes nothing a
  #      viewer can see. It only stops a dead prop from failing the build.
  #   4. dead staging tap whose ACTION ID names a Modal on the same screen
  #      ("open_pay_modal" -> "pay_modal") -> pair them with opens_modal.
  #      Runs after 1-3, so a node whose dangling ref was just dropped gets
  #      considered here, and a freshly cloned Modal is available as a target.
  #
  # Deliberately conservative. A ref that already resolves is never touched.
  # No Modal is ever INVENTED: a referenced Modal that exists nowhere is a
  # missing feature, not a malformation, and guessing its contents would be
  # guessing at intent — that stays with fix_code.
  #
  # AMBIGUITY IS LEFT AS AN ERROR, NOT DROPPED. When two Modals on the screen
  # normalize to the same key ("pay_modal" and "modal_pay"), the author plainly
  # meant one of them and we cannot tell which. Dropping the ref would clear
  # the build while silently turning a button into a no-op — the exact silent
  # degradation this pass exists to stop. So we leave the ref intact, the
  # validator still reports it, and fix_code resolves it with intent. Rule 3's
  # drop applies ONLY when no Modal in the app is a plausible target at all,
  # where the ref is provably inert and dropping costs nothing.
  # ====================================================================

  @modal_ref_props ~w(opens_modal closes_modal)

  # A screen root renders ONE slot: "children". A Modal declared under any other
  # key (models reach for an "actions"/"overlays" slot that does not exist) is
  # found by every structural walker — including collect_modals below — so every
  # opens_modal reference to it validates, and then it never mounts and the
  # trigger is silently dead.
  #
  # ONLY Modals are relocated. A Modal is an OVERLAY: its position in the child
  # list carries no meaning, so moving it is lossless. A stray Card or Section is
  # different — order IS its meaning, and where it belongs needs intent — so
  # those stay an AstIntegrityValidator error for fix_code to place.
  @screen_config_keys ~w(type children nid present layout max_width show visible_when
                         hidden_when visible_roles animate hidden accent accent2 style)

  def grouped_lookup_key_repair(ast) when is_map(ast) do
    derived = Map.get(ast, "derived_keys")

    if is_map(derived) do
      grouped =
        for {name, spec} <- derived,
            is_map(spec),
            Map.get(spec, "from") in @label_keyed_derivations,
            into: MapSet.new(),
            do: name

      if MapSet.size(grouped) == 0 do
        ast
      else
        patched =
          Map.new(derived, fn {name, spec} -> {name, fix_lookup_key(spec, grouped)} end)

        Map.put(ast, "derived_keys", patched)
      end
    else
      ast
    end
  end

  def grouped_lookup_key_repair(ast), do: ast

  defp fix_lookup_key(
         %{"from" => "array_lookup_field", "lookup_source" => lsrc, "lookup_key" => lkey} = spec,
         grouped
       )
       when is_binary(lsrc) and is_binary(lkey) and lkey != "label" do
    if MapSet.member?(grouped, strip_state_prefix(lsrc)), do: Map.put(spec, "lookup_key", "label"), else: spec
  end

  defp fix_lookup_key(spec, _grouped), do: spec

  def normalize_derived_sources(ast) when is_map(ast) do
    case Map.get(ast, "derived_keys") do
      derived when is_map(derived) and map_size(derived) > 0 ->
        Map.put(ast, "derived_keys", Map.new(derived, fn {k, spec} -> {k, bare_source(spec)} end))

      _ ->
        ast
    end
  end

  def normalize_derived_sources(ast), do: ast

  defp bare_source(spec) when is_map(spec) do
    spec =
      Enum.reduce(@bare_key_slots, spec, fn slot, acc ->
        case Map.get(acc, slot) do
          v when is_binary(v) -> Map.put(acc, slot, strip_state_prefix(v))
          _ -> acc
        end
      end)

    # array_concat takes a LIST of bare keys.
    case Map.get(spec, "sources") do
      l when is_list(l) ->
        Map.put(
          spec,
          "sources",
          Enum.map(l, fn
            v when is_binary(v) -> strip_state_prefix(v)
            other -> other
          end)
        )

      _ ->
        spec
    end
  end

  defp bare_source(spec), do: spec

  def drop_redundant_bind_actions(ast) when is_map(ast) do
    actions = Map.get(ast, "actions")

    if is_map(actions) and map_size(actions) > 0 do
      {rewritten, dropped_ids} =
        Enum.reduce(
          collect_redundant_bind_refs(ast, actions),
          {ast, MapSet.new()},
          fn {_nid, action_id}, {acc, ids} ->
            {strip_redundant_action_id(acc, action_id, actions), MapSet.put(ids, action_id)}
          end
        )

      prune_unreferenced_actions(rewritten, dropped_ids)
    else
      ast
    end
  end

  def drop_redundant_bind_actions(ast), do: ast

  # [{nid-or-nil, action_id}] for every bound input whose action_id action
  # only mutates the bind's own $state root.
  defp collect_redundant_bind_refs(ast, actions) do
    Autogenesis.AstRoots.roots(ast)
    |> Enum.flat_map(&collect_redundant_in_node(&1, actions))
    |> Enum.uniq()
  end

  defp collect_redundant_in_node(%{} = node, actions) do
    here =
      with bind when is_binary(bind) <- node["bind"],
           action_id when is_binary(action_id) and action_id != "" <- node["action_id"],
           "$state." <> rest when rest != "" <- bind,
           root = rest |> String.split(".") |> List.first(),
           action when is_map(action) <- Map.get(actions, action_id),
           true <- only_mutates_root?(action, root) do
        [{node["nid"], action_id}]
      else
        _ -> []
      end

    here ++ Enum.flat_map(Map.values(node), &collect_redundant_in_node(&1, actions))
  end

  defp collect_redundant_in_node(list, actions) when is_list(list),
    do: Enum.flat_map(list, &collect_redundant_in_node(&1, actions))

  defp collect_redundant_in_node(_, _), do: []

  # Every leaf (through sequence/conditional nesting) is a pure mutation of
  # exactly this root. One toast, navigate, or foreign-target write → false.
  defp only_mutates_root?(%{"type" => "sequence", "steps" => steps}, root) when is_list(steps),
    do: steps != [] and Enum.all?(steps, &only_mutates_root?(&1, root))

  defp only_mutates_root?(%{"type" => "conditional"} = a, root) do
    branches = List.wrap(a["on_true"]) ++ List.wrap(a["on_false"])
    branches != [] and Enum.all?(branches, &only_mutates_root?(&1, root))
  end

  defp only_mutates_root?(%{"type" => t, "target" => target} = leaf, root)
       when t in @bind_mutators and is_binary(target) do
    # An authorization-bearing action is never "just an echo" — dropping it
    # would erase gating intent even where the mutation looks redundant.
    not Map.has_key?(leaf, "owner_only") and not Map.has_key?(leaf, "host_only") and
      not Map.has_key?(leaf, "open_to") and
      (target == root or target == "$state.#{root}")
  end

  defp only_mutates_root?(_, _), do: false

  # Remove the action_id prop from bound inputs referencing this action —
  # but ONLY where the node's OWN bind root is the root the action mutates.
  # A second control could bind a DIFFERENT root and fire the same action;
  # there the action writes a foreign key, which is real behavior, not an
  # echo, and must be left wired.
  defp strip_redundant_action_id(ast, action_id, actions) do
    action = Map.get(actions, action_id)

    Autogenesis.AstWalker.map_ast(ast, fn
      %{"bind" => "$state." <> rest, "action_id" => ^action_id} = node when rest != "" ->
        root = rest |> String.split(".") |> List.first()

        if only_mutates_root?(action, root),
          do: Map.delete(node, "action_id"),
          else: node

      node ->
        node
    end)
  end

  # Delete each dropped action that nothing else references (same string-count
  # test AstIntegrityValidator's unfired check uses: the definition key itself
  # contributes exactly one occurrence).
  defp prune_unreferenced_actions(ast, dropped_ids) do
    if MapSet.size(dropped_ids) == 0 do
      ast
    else
      json = Jason.encode!(ast)

      orphaned =
        Enum.filter(dropped_ids, fn id ->
          length(String.split(json, "\"#{id}\"")) - 1 <= 1
        end)

      case orphaned do
        [] -> ast
        ids -> Map.update!(ast, "actions", &Map.drop(&1, ids))
      end
    end
  end

  def write_action_payload_repair(ast) when is_map(ast) do
    actions = Map.get(ast, "actions")

    if is_map(actions) do
      {write_ids, other_ids} = collect_action_refs(ast, {MapSet.new(), MapSet.new()})

      targets =
        write_ids
        |> MapSet.difference(other_ids)
        |> MapSet.difference(MapSet.new(List.wrap(Map.get(ast, "on_mount"))))

      if MapSet.size(targets) == 0 do
        ast
      else
        patched =
          Map.new(actions, fn {id, action} ->
            if MapSet.member?(targets, id), do: {id, unwrap_payload(action)}, else: {id, action}
          end)

        Map.put(ast, "actions", patched)
      end
    else
      ast
    end
  end

  def write_action_payload_repair(ast), do: ast

  # ====================================================================
  # DEAD open_url BUTTON REPAIR
  # ====================================================================
  # open_url reads `action["url"] || action["payload"]` server-side, and the
  # Dart short-circuit reads `action["url"]` else the dispatched payload. So an
  # open_url action with NO url, fired by a Button/Link that passes NO
  # action_payload, resolves to "" on both paths — a button that silently does
  # nothing. The validator can't reject a bare open_url (a bare one that
  # receives its url via action_payload is a real, shipped pattern), so this is
  # the mechanical backstop.
  #
  # The repair fires ONLY on an unambiguous intent signal: the button gates its
  # own visibility on a single bare $…<url-ish> path (visible_when / show —
  # "only show this button when the row actually has a link"). That gate path
  # IS the url the button means to open, so we inject it as the node's
  # action_payload. open_url then reads it (server: action["payload"]; client:
  # the resolved payload fallback) and opens the link. Per-node, so a single
  # shared open_url action referenced by several rows each keep their own url.
  # Idempotent: a node that already carries action_payload/payload is skipped.
  def wire_dead_open_url_buttons(ast) when is_map(ast) do
    actions = Map.get(ast, "actions")

    if is_map(actions) do
      # 1. SYNTHESIZE a missing open_url action for a node that clearly intends
      #    a link — it references an undefined action_id AND carries a url-ish
      #    action_payload (or a url visibility gate). The model routinely names
      #    such an action after the type ("open_url") and forgets to define it;
      #    AstIntegrityValidator then rejects the dangling reference and
      #    fix_code tends to "resolve" it by adding a bare placeholder anyway —
      #    so do it here, correctly and for free, saving the round-trip. A bare
      #    {"type":"open_url"} reads the node's action_payload, so together with
      #    the row's url payload (or the gate-injected payload from step 2) it
      #    is a working control, not a placeholder. Runs AFTER the navigate /
      #    scroll synthesizers (earlier in steps/0), so any nav/scroll-intent
      #    reference is already defined and never misread as a link here.
      actions = synthesize_missing_open_url(ast, actions)
      ast = Map.put(ast, "actions", actions)

      bare = bare_open_url_ids(actions)

      if MapSet.size(bare) == 0 do
        ast
      else
        Autogenesis.AstWalker.map_ast(ast, fn node -> wire_open_url_node(node, bare) end)
      end
    else
      ast
    end
  end

  def wire_dead_open_url_buttons(ast), do: ast

  # Add {"type":"open_url"} for each undefined action id referenced by a
  # link-intent node. Link intent = the node's action_payload is a bare
  # $…<url-ish> path, OR it has a url visibility gate (step 2 will then supply
  # the payload). Name alone is NOT enough — synthesizing a urlless open_url
  # for a name-only reference would ship a dead button, worse than routing to
  # fix_code — so a url signal is required.
  defp synthesize_missing_open_url(ast, actions) do
    defined = MapSet.new(Map.keys(actions))

    missing =
      Autogenesis.AstWalker.reduce_nodes(ast, MapSet.new(), fn node, acc ->
        case Map.get(node, "action_id") do
          id when is_binary(id) and id != "" ->
            if not MapSet.member?(defined, id) and link_intent_node?(node),
              do: MapSet.put(acc, id),
              else: acc

          _ ->
            acc
        end
      end)

    Enum.reduce(missing, actions, fn id, acc -> Map.put(acc, id, %{"type" => "open_url"}) end)
  end

  defp link_intent_node?(node) do
    url_leaf_value?(Map.get(node, "action_payload")) or url_gate_path(node) != nil
  end

  defp url_leaf_value?(v) when is_binary(v), do: bare_state_path?(v) and url_leaf?(v)
  defp url_leaf_value?(_), do: false

  # open_url action ids that resolve NO url from the action itself — neither a
  # literal/binding url nor a preset payload. (url_source/value_source are
  # accepted spellings other repairs normalize toward, guarded here too.)
  defp bare_open_url_ids(actions) do
    actions
    |> Enum.filter(fn {_id, a} ->
      is_map(a) and a["type"] == "open_url" and
        open_url_blank?(a["url"]) and open_url_blank?(a["url_source"]) and
        open_url_blank?(a["value_source"]) and open_url_blank?(a["payload"])
    end)
    |> Enum.map(fn {id, _a} -> id end)
    |> MapSet.new()
  end

  defp open_url_blank?(nil), do: true
  defp open_url_blank?(v) when is_binary(v), do: String.trim(v) == ""
  defp open_url_blank?(_), do: false

  defp wire_open_url_node(%{"action_id" => id} = node, bare) when is_binary(id) do
    cond do
      not MapSet.member?(bare, id) -> node
      not open_url_blank?(node["action_payload"]) -> node
      not open_url_blank?(node["payload"]) -> node
      true ->
        case url_gate_path(node) do
          nil -> node
          path -> Map.put(node, "action_payload", path)
        end
    end
  end

  defp wire_open_url_node(node, _bare), do: node

  # A visibility gate that is a SINGLE bare $-path whose leaf segment names a
  # URL — the "show only when there's a link" pattern. Returns that path, or
  # nil. hidden_when/disabled_when are deliberately NOT read (their truthiness
  # points the opposite way, so a url path there is not "the link to open").
  defp url_gate_path(node) do
    Enum.find_value(["visible_when", "show"], fn key ->
      v = Map.get(node, key)
      if is_binary(v) and bare_state_path?(v) and url_leaf?(v), do: v, else: nil
    end)
  end

  # A lone binding path like "$local.x.url" or "$item.url" — no operators, no
  # interpolation, at least one dotted segment.
  defp bare_state_path?(v) do
    Regex.match?(~r/^\$[a-zA-Z_][a-zA-Z0-9_]*(?:\.[a-zA-Z_][a-zA-Z0-9_]*)+$/, v)
  end

  defp url_leaf?(v) do
    leaf = v |> String.split(".") |> List.last() |> String.downcase()
    leaf in ~w(url link href website web site source_url link_url page_url launch_website)
  end

  defp collect_action_refs(node, {w, o}) when is_map(node) do
    w =
      case Map.get(node, "write_action") do
        v when is_binary(v) and v != "" -> MapSet.put(w, v)
        _ -> w
      end

    o =
      Enum.reduce(@action_ref_props, o, fn prop, acc ->
        case Map.get(node, prop) do
          v when is_binary(v) and v != "" -> MapSet.put(acc, v)
          _ -> acc
        end
      end)

    node |> Map.values() |> Enum.reduce({w, o}, &collect_action_refs/2)
  end

  defp collect_action_refs(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_action_refs/2)

  defp collect_action_refs(_other, acc), do: acc

  defp unwrap_payload(%{"value_source" => "$action_payload"} = action),
    do: action |> Map.put("value_source", "$action_payload.value") |> unwrap_steps()

  defp unwrap_payload(action) when is_map(action), do: unwrap_steps(action)
  defp unwrap_payload(other), do: other

  defp unwrap_steps(%{"steps" => steps} = action) when is_list(steps),
    do: Map.put(action, "steps", Enum.map(steps, &unwrap_payload/1))

  defp unwrap_steps(action), do: action

  def modal_integrity_repair(ast) when is_map(ast) do
    actions = Map.get(ast, "actions") || %{}
    derived = Map.get(ast, "derived_keys") || %{}
    screens = Map.get(ast, "screens")
    ui = Map.get(ast, "ui")

    cond do
      is_map(screens) and map_size(screens) > 0 ->
        all = collect_modals(screens, %{})

        repaired =
          Map.new(screens, fn {name, root} ->
            {name, repair_modal_screen(root, all, actions, derived)}
          end)

        Map.put(ast, "screens", repaired)

      is_map(ui) ->
        Map.put(ast, "ui", repair_modal_screen(ui, collect_modals(ui, %{}), actions, derived))

      true ->
        ast
    end
  end

  def modal_integrity_repair(ast), do: ast

  defp repair_modal_screen(root, all_modals, actions, derived) when is_map(root) do
    # FIRST: a Modal declared on the screen root outside "children" never mounts.
    root = hoist_stray_modals(root)

    local = collect_modals(root, %{})
    local_ids = local |> Map.keys() |> MapSet.new()

    ctx = %{
      local_ids: local_ids,
      local_by_key: key_index(local),
      all: all_modals,
      all_by_key: key_index(all_modals),
      ambiguous: MapSet.union(ambiguous_keys(local), ambiguous_keys(all_modals))
    }

    {root, clone_ids} = rewrite_modal_refs(root, ctx, MapSet.new())

    root = clone_modals_into(root, clone_ids, all_modals)

    wire_dead_staging_taps(root, collect_modals(root, %{}), actions, derived)
  end

  defp repair_modal_screen(root, _all, _actions, _derived), do: root

  defp hoist_stray_modals(root) when is_map(root) do
    case Map.get(root, "children") do
      children when is_list(children) ->
        {root, hoisted} =
          root
          |> Map.drop(@screen_config_keys)
          |> Map.keys()
          |> Enum.reduce({root, []}, fn key, {r, acc} ->
            case split_modals(Map.get(r, key)) do
              {_kept, []} -> {r, acc}
              {:empty, modals} -> {Map.delete(r, key), acc ++ modals}
              {kept, modals} -> {Map.put(r, key, kept), acc ++ modals}
            end
          end)

        if hoisted == [],
          do: root,
          else: Map.put(root, "children", children ++ hoisted)

      _ ->
        root
    end
  end

  defp hoist_stray_modals(root), do: root

  defp split_modals(%{"type" => "Modal"} = modal), do: {:empty, [modal]}

  defp split_modals(list) when is_list(list) do
    {modals, kept} = Enum.split_with(list, &match?(%{"type" => "Modal"}, &1))
    if kept == [], do: {:empty, modals}, else: {kept, modals}
  end

  defp split_modals(other), do: {other, []}

  defp collect_modals(node, acc) when is_map(node) do
    acc =
      if Map.get(node, "type") == "Modal" do
        case Map.get(node, "id") do
          id when is_binary(id) and id != "" -> Map.put_new(acc, id, node)
          _ -> acc
        end
      else
        acc
      end

    node |> Map.values() |> Enum.reduce(acc, &collect_modals/2)
  end

  defp collect_modals(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_modals/2)

  defp collect_modals(_other, acc), do: acc

  # key -> id, but ONLY for keys exactly one Modal claims. A collision means we
  # cannot tell which was meant, so we decline rather than guess.
  # Keys claimed by MORE THAN ONE Modal — unresolvable by normalization.
  defp ambiguous_keys(modals) do
    modals
    |> Map.keys()
    |> Enum.group_by(&modal_key/1)
    |> Enum.reduce(MapSet.new(), fn
      {"", _ids}, acc -> acc
      {_k, [_one]}, acc -> acc
      {k, _many}, acc -> MapSet.put(acc, k)
    end)
  end

  defp key_index(modals) do
    modals
    |> Map.keys()
    |> Enum.group_by(&modal_key/1)
    |> Enum.reduce(%{}, fn
      {"", _ids}, acc -> acc
      {k, [id]}, acc -> Map.put(acc, k, id)
      {_k, _many}, acc -> acc
    end)
  end

  defp rewrite_modal_refs(node, ctx, clones) when is_map(node) do
    {node, clones} =
      Enum.reduce(@modal_ref_props, {node, clones}, fn prop, {n, cl} ->
        case Map.get(n, prop) do
          ref when is_binary(ref) and ref != "" ->
            k = modal_key(ref)
            snapped_local = Map.get(ctx.local_by_key, k)
            snapped_any = Map.get(ctx.all_by_key, k)

            cond do
              MapSet.member?(ctx.local_ids, ref) -> {n, cl}
              is_binary(snapped_local) -> {Map.put(n, prop, snapped_local), cl}
              Map.has_key?(ctx.all, ref) -> {n, MapSet.put(cl, ref)}
              is_binary(snapped_any) -> {Map.put(n, prop, snapped_any), MapSet.put(cl, snapped_any)}
              # Two plausible targets, no way to pick: leave it erroring.
              MapSet.member?(ctx.ambiguous, k) -> {n, cl}
              true -> {Map.delete(n, prop), cl}
            end

          _ ->
            {n, cl}
        end
      end)

    Enum.reduce(node, {node, clones}, fn {k, v}, {n, cl} ->
      {v2, cl2} = rewrite_modal_refs(v, ctx, cl)
      {Map.put(n, k, v2), cl2}
    end)
  end

  defp rewrite_modal_refs(list, ctx, clones) when is_list(list),
    do: Enum.map_reduce(list, clones, fn item, cl -> rewrite_modal_refs(item, ctx, cl) end)

  defp rewrite_modal_refs(other, _ctx, clones), do: {other, clones}

  defp clone_modals_into(root, clone_ids, all_modals) do
    clones =
      clone_ids
      |> MapSet.to_list()
      |> Enum.sort()
      |> Enum.map(&Map.get(all_modals, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&strip_nids/1)

    children = Map.get(root, "children")

    if clones == [] or not is_list(children) do
      root
    else
      Map.put(root, "children", children ++ clones)
    end
  end

  defp strip_nids(node) when is_map(node),
    do: node |> Map.delete("nid") |> Map.new(fn {k, v} -> {k, strip_nids(v)} end)

  defp strip_nids(list) when is_list(list), do: Enum.map(list, &strip_nids/1)
  defp strip_nids(other), do: other

  # Mirrors AstIntegrityValidator.collect_staging_taps/3 exactly, so a node this
  # wires is provably a node that would otherwise have errored.
  defp wire_dead_staging_taps(root, local_modals, actions, derived) do
    by_key = key_index(local_modals)

    if map_size(by_key) == 0 do
      root
    else
      wire_taps(root, actions, by_key, Jason.encode!(root), Jason.encode!(derived))
    end
  end
end
