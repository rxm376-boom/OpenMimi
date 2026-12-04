defmodule Autogenesis.AstIntegrityValidator do
  @moduledoc """
  Validates referential integrity in an AST:
    - Every action_id / toggle_action / toggle_action_id / write_action used in the UI
      must exist as a key in the "actions" map.
    - Every action_id listed in "on_mount" must exist in "actions".
    - Inside actions (sequence steps, conditional branches), nested action
      references must also exist.

  Returns :ok or {:error, [reasons]}.
  """

  @doc """
  Walk the AST and collect all referential integrity errors.
  """
  def validate(ast) when is_map(ast) do
    actions = Map.get(ast, "actions", %{})
    defined_action_ids = Map.keys(actions) |> MapSet.new()

    # Screen names that exist (multi-screen apps). Legacy single-`ui` apps have
    # an empty set; their root is walked via the `ui` fallback below.
    screens = Map.get(ast, "screens", %{})
    defined_screens = if is_map(screens), do: MapSet.new(Map.keys(screens)), else: MapSet.new()

    errors = []

    # Check every screen's UI tree (or the legacy single `ui` root).
    roots =
      cond do
        is_map(screens) and map_size(screens) > 0 -> Map.values(screens)
        true -> [Map.get(ast, "ui", %{})]
      end

    errors =
      Enum.reduce(roots, errors, fn root, acc ->
        check_ui_references(root, defined_action_ids, acc)
      end)

    # Modal triggers: every opens_modal / closes_modal must reference a real
    # Modal "id" — on the SAME screen. Modal open-state is renderer-owned and a
    # Modal only renders where it is declared, so a cross-screen reference is a
    # dead trigger even though the id "exists".
    errors = check_modal_refs(ast, roots, errors)

    # A UI node parked OUTSIDE a render slot.
    errors = check_stray_screen_nodes(ast, errors)

    # An action that mutates state but nothing ever fires.
    errors = check_unfired_actions(ast, errors)

    # initial_screen must name a real screen (when screens are used).
    errors =
      if MapSet.size(defined_screens) > 0 do
        case Map.get(ast, "initial_screen") do
          nil ->
            ["Multi-screen app is missing \"initial_screen\"." | errors]

          name ->
            if MapSet.member?(defined_screens, name),
              do: errors,
              else: ["initial_screen \"#{name}\" is not a defined screen." | errors]
        end
      else
        errors
      end

    # Every navigate action must target an existing screen.
    errors = check_navigate_targets(actions, defined_screens, errors)

    # Check on_mount entries
    on_mount = Map.get(ast, "on_mount", [])
    errors = check_on_mount(on_mount, defined_action_ids, errors)

    # Check action-internal references (start_timer.action_id, etc.)
    errors = check_action_internals(actions, defined_action_ids, errors)

    # ROLE REFERENCES — visible_roles / read_roles name the platform's built-in
    # roles only, and an action's "open_to" is "everyone" or absent.
    errors = check_roles(ast, errors)

    # ROLE-GATE SECURITY — a privileged action reachable ONLY from visible_roles-
    # gated UI must also carry host_only / owner_only (server enforcement), or it leaks.
    errors = check_privileged_role_gates(ast, errors)

    # UPSERT IDENTITY — a caller-attributed upsert whose row identity comes
    # raw from the payload lets one member clobber another's row.
    errors = check_forgeable_upsert_identity(ast, errors)

    # SCREEN REACHABILITY — every screen must be walkable from an entry point;
    # unreachable screens are invisible features (often a duplicated CRUD flow
    # from blended scaffolds holding the ONLY UI for a capability).
    errors = check_screen_reachability(ast, errors)

    # DEAD STAGING TAPS — a control whose action only stages $local fields,
    # with no opens_modal / then_navigate and nothing on the same screen
    # reading the staged keys, does nothing the user can see.
    errors = check_dead_staging_taps(ast, errors)

    case errors do
      [] -> :ok
      _ -> {:error, Enum.reverse(errors)}
    end
  end

  def validate(_), do: :ok

  # ====================================================================
  # REPAIR — unambiguous, idempotent fixes that would otherwise cost a fix_code
  # round-trip. Each has exactly one correct answer. Anything needing intent
  # (inventing a missing action/screen, correcting a role typo) is NOT repaired
  # here and still falls through to validate/1 -> fix_code.
  # ====================================================================
  def repair(ast) when is_map(ast) do
    ast
    |> repair_initial_screen()
    |> drop_declared_roles()
    |> migrate_allowed_roles()
    |> repair_privileged_gates()
    |> repair_system_only_guards()
  end

  def repair(ast), do: ast

  # ====================================================================
  # SYSTEM-ONLY ACTION GUARDS
  # ====================================================================
  # An action NO UI node references is still WIRE-DISPATCHABLE: the channel's
  # authorize_action gates on the action's OWN owner_only/host_only, never
  # on whether any control exposes it. The incident class: a "reveal_results"
  # fired only by a Sunday-night schedule carried no guard, so any member
  # could push dispatch_action("reveal_results") and flip the reveal early —
  # the sibling of check_privileged_role_gates ("visible_when is UX, this is
  # the security"), for actions whose only legitimate caller is the PLATFORM
  # (scheduled_actions, triggers, notification-rule effects, automations).
  #
  # The hoist is unambiguous and loss-free: every platform fire path
  # (ScheduleRunner, trigger do-actions, rule effects, on_mount) executes
  # server-side and never passes through authorize_action, so owner_only
  # changes nothing for them; no UI references the action, so no member-facing
  # control can break; the owner can still fire it manually. Only the bare
  # wire is closed — which is the hole.
  #
  # Reachability is deliberately GENEROUS (misses guard, never breaks): seeds
  # are every action id quoted ANYWHERE outside the actions/scheduled_actions/
  # triggers maps — screens, nav, on_mount, audience forks — then closed over
  # action→action references (dispatch cases, nested steps, "then" chains), so
  # a sub-action of a UI-fired sequence is never guarded. Only actions that
  # touch shared state (privileged?/1) and carry no guard of their own are
  # hoisted.
  defp repair_system_only_guards(ast) do
    actions = Map.get(ast, "actions")

    if is_map(actions) and map_size(actions) > 0 do
      reachable = ui_reachable_action_ids(ast, actions)

      fixed =
        Map.new(actions, fn {id, action} ->
          if is_map(action) and not MapSet.member?(reachable, id) and
               not guarded?(action) and privileged?(action) do
            {id, Map.put(action, "owner_only", true)}
          else
            {id, action}
          end
        end)

      Map.put(ast, "actions", fixed)
    else
      ast
    end
  rescue
    _ -> ast
  end

  defp ui_reachable_action_ids(ast, actions) do
    reachable_action_ids(Map.drop(ast, ["scheduled_actions", "triggers"]), actions)
  end

  @doc "Declared entry points and the transitive set of named actions they use, including platform schedules and triggers."
  def reachable_action_ids(ast, actions) do
    seed_json = ast |> Map.delete("actions") |> Jason.encode!()

    encoded = for {id, a} <- actions, into: %{}, do: {id, Jason.encode!(a)}

    seeds =
      actions
      |> Map.keys()
      |> Enum.filter(&String.contains?(seed_json, Jason.encode!(&1)))
      |> MapSet.new()

    close_action_refs(seeds, MapSet.to_list(seeds), encoded)
  end

  # BFS closure: an action reachable from the UI makes every action id quoted
  # inside its body reachable too (dispatch branches, sequence steps naming
  # actions, subscribe_notification on_fire, start_timer action_id).
  defp close_action_refs(reachable, [], _encoded), do: reachable

  defp close_action_refs(reachable, [id | rest], encoded) do
    body = Map.get(encoded, id, "")

    found =
      encoded
      |> Map.keys()
      |> Enum.filter(fn other ->
        not MapSet.member?(reachable, other) and String.contains?(body, Jason.encode!(other))
      end)

    close_action_refs(
      Enum.reduce(found, reachable, &MapSet.put(&2, &1)),
      found ++ rest,
      encoded
    )
  end

  # A multi-screen app missing/mis-pointing "initial_screen" -> a real landing
  # screen. NEVER a present:"sheet" screen: a sheet is a transient overlay, so
  # landing on one is always wrong, and — because nothing navigates TO the real
  # home when a sheet is the entry — it leaves home UNREACHABLE, which the
  # reachability lint then flags and fix_code has to undo. That round-trip fired
  # on every launch-tracker build (home + a detail sheet, and the fallback
  # `List.first(Map.keys)` happened to pick "detail"). Prefer the first non-sheet
  # screen; correct an initial_screen that is missing, undefined, OR points at a
  # sheet. Fall back to the first screen only in the degenerate all-sheets case.
  defp repair_initial_screen(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        names = Map.keys(screens)
        current = Map.get(ast, "initial_screen")

        current_ok? =
          is_binary(current) and current in names and
            not sheet_screen?(Map.get(screens, current))

        if current_ok? do
          ast
        else
          # Never the Memories page ("after"): the Plans page is what every
          # invitation opens.
          fallback =
            Enum.find(names, fn n -> n != Autogenesis.EventPages.after_screen() and not sheet_screen?(Map.get(screens, n)) end) ||
              List.first(names)

          Map.put(ast, "initial_screen", fallback)
        end

      _ ->
        ast
    end
  end

  defp sheet_screen?(%{"present" => "sheet"}), do: true
  defp sheet_screen?(_), do: false

  # PAGES DO NOT DECLARE ROLES (Sep 16 2026). Owner, co-host and guest are the
  # platform's; the custom-role engine (a top-level "roles" list with defaults,
  # home screens, inheritance and capability flags) was removed. A list the
  # model still writes is dropped: nothing reads it, and there is exactly one
  # correct answer.
  defp drop_declared_roles(ast), do: Map.delete(ast, "roles")

  # "allowed_roles" BECAME "open_to" (Sep 16 2026). With custom roles gone the
  # list only ever meant two things, so a list the model still writes has one
  # correct reading: naming "visitor" opens the action to everyone who came by
  # the link; naming only "owner" (or "host") is a host control; anything else
  # ("participant", the guest list) is what no gate already means.
  defp migrate_allowed_roles(%{"actions" => actions} = ast) when is_map(actions) do
    Map.put(ast, "actions", Map.new(actions, fn {id, action} -> {id, migrate_action_roles(action)} end))
  end

  defp migrate_allowed_roles(ast), do: ast

  defp migrate_action_roles(%{"allowed_roles" => roles} = action) do
    action = Map.delete(action, "allowed_roles")
    ids = if is_list(roles), do: Enum.map(roles, &to_string/1), else: []

    cond do
      "visitor" in ids -> Map.put_new(action, "open_to", "everyone")
      ids != [] and Enum.all?(ids, &(&1 in ["owner", "host"])) -> Map.put_new(action, "host_only", true)
      true -> action
    end
  end

  defp migrate_action_roles(action), do: action

  # SECURITY, mechanically: an action reachable ONLY from owner-gated UI
  # (visible_roles ["owner"]) that mutates shared state but has no guard is a
  # leak (§ check_privileged_role_gates). The fix is unambiguous — enforce
  # server-side what the UI already gates — so we do it here instead of
  # round-tripping to fix_code. The renderer lets the whole hosting team past
  # an "owner" view gate, so the matching guard is host_only.
  defp repair_privileged_gates(ast) do
    actions = Map.get(ast, "actions", %{})

    if is_map(actions) and map_size(actions) > 0 do
      info =
        role_roots(ast)
        |> Enum.reduce(%{}, fn root, acc ->
          collect_gate_info(root, MapSet.new(), false, acc)
        end)

      updated =
        Enum.reduce(info, actions, fn {aid, %{gated_roles: groles, ungated: ungated?}}, acc ->
          action = Map.get(acc, aid)

          cond do
            ungated? -> acc
            MapSet.size(groles) == 0 -> acc
            not is_map(action) -> acc
            guarded?(action) -> acc
            not privileged?(action) -> acc
            true -> Map.put(acc, aid, Map.put(action, "host_only", true))
          end
        end)

      Map.put(ast, "actions", updated)
    else
      ast
    end
  end

  # Like collect_action_refs, but tracks the ACTUAL gate roles (not just a count)
  # so the repair can enforce them. Per action id: the union of visible_roles that
  # gate every reference, and whether any reference is ungated.
  defp collect_gate_info(node, roles, gated?, acc) when is_map(node) do
    {roles, gated?} =
      case restricting_roles(Map.get(node, "visible_roles")) do
        [] -> {roles, gated?}
        l -> {MapSet.union(roles, MapSet.new(l)), true}
      end

    acc =
      ["action_id", "toggle_action", "toggle_action_id", "write_action"]
      |> Enum.reduce(acc, fn field, a ->
        case Map.get(node, field) do
          aid when is_binary(aid) ->
            cur = Map.get(a, aid, %{gated_roles: MapSet.new(), ungated: false})

            cur =
              if gated?,
                do: %{cur | gated_roles: MapSet.union(cur.gated_roles, roles)},
                else: %{cur | ungated: true}

            Map.put(a, aid, cur)

          _ ->
            a
        end
      end)

    node
    |> Map.values()
    |> Enum.reduce(acc, fn v, a -> collect_gate_info(v, roles, gated?, a) end)
  end

  defp collect_gate_info(list, roles, gated?, acc) when is_list(list) do
    Enum.reduce(list, acc, fn item, a -> collect_gate_info(item, roles, gated?, a) end)
  end

  defp collect_gate_info(_, _roles, _gated?, acc), do: acc

  # ====================================================================
  # UI TREE
  # ====================================================================

  defp check_ui_references(node, defined, errors) when is_map(node) do
    errors = check_node_action_refs(node, defined, errors)

    # Recurse into EVERY nested value — not just children/template — so an
    # action ref anywhere in the UI tree is checked: List/Kanban templates,
    # TabView tabs[].children, Accordion items, DetailView actions, etc. (Walks
    # UI roots only, so this never touches the actions map.)
    node
    |> Map.values()
    |> Enum.reduce(errors, fn v, acc -> check_ui_references(v, defined, acc) end)
  end

  defp check_ui_references(list, defined, errors) when is_list(list) do
    Enum.reduce(list, errors, fn item, acc ->
      check_ui_references(item, defined, acc)
    end)
  end

  defp check_ui_references(_, _, errors), do: errors

  # ---- Modal trigger integrity --------------------------------------------
  # A Button (or any node) may open/close a Modal by its "id" via
  # "opens_modal"/"closes_modal". Flag references with no matching Modal id —
  # and, screen-aware: a reference to a Modal declared ONLY on a different
  # screen. Modals render exclusively on the screen where they are declared
  # (open-state is renderer-ephemeral, keyed by id, shown only where the
  # Modal node mounts), so a cross-screen ref sets a flag nothing displays.
  defp check_modal_refs(ast, roots, errors) do
    all_ids = Enum.reduce(roots, MapSet.new(), &collect_modal_ids/2)
    screens = Map.get(ast, "screens", %{})

    scoped =
      if is_map(screens) and map_size(screens) > 0,
        do: Enum.to_list(screens),
        else: [{nil, Map.get(ast, "ui", %{})}]

    Enum.reduce(scoped, errors, fn {screen_name, root}, acc ->
      local_ids = collect_modal_ids(root, MapSet.new())
      refs = collect_modal_refs(root, [])

      Enum.reduce(refs, acc, fn {field, ref}, a ->
        cond do
          MapSet.member?(local_ids, ref) ->
            a

          MapSet.member?(all_ids, ref) ->
            [
              "#{field} \"#{ref}\"#{on_screen(screen_name)} references a Modal declared on a DIFFERENT screen. " <>
                "Modals only render on the screen where they are declared, so this trigger does nothing. " <>
                "Declare a Modal with that id on this screen (duplicate it with fresh nids if both screens need it) or move the trigger to the Modal's screen."
              | a
            ]

          true ->
            ["#{field} \"#{ref}\" does not match any Modal \"id\" in the app." | a]
        end
      end)
    end)
  end

  defp on_screen(nil), do: ""
  defp on_screen(name), do: " on screen \"#{name}\""

  # ---- Stray UI nodes (declared, but nowhere the renderer looks) ----------
  # A screen root renders ONE slot: "children". Everything else on it is
  # configuration (present / layout / max_width / nid / type).
  #
  # This gap is invisible to every other check because the validators walk the
  # document structurally (`node |> Map.values()`, every key) while the renderer
  # reads NAMED slots. So a Modal declared at screens.<name>.actions[0] is found
  # by collect_modal_ids, satisfies every opens_modal reference pointing at it,
  # and then never mounts — the trigger flips a flag nothing is listening to and
  # the control is silently dead. Observed exactly that way on a chore-rent
  # build whose "Add chore" button did nothing.
  #
  # Verified against all 38 shipped exemplars: no screen root has a typed node
  # under any key but "children", so this is a clean rule, not a heuristic.
  @screen_config_keys ~w(type children nid present layout max_width show visible_when
                         hidden_when visible_roles animate hidden accent accent2 style)

  defp check_stray_screen_nodes(ast, errors) do
    scoped =
      case Map.get(ast, "screens") do
        s when is_map(s) and map_size(s) > 0 -> Enum.to_list(s)
        _ -> [{nil, Map.get(ast, "ui", %{})}]
      end

    Enum.reduce(scoped, errors, fn {screen_name, root}, acc ->
      if is_map(root) do
        root
        |> Map.drop(@screen_config_keys)
        |> Enum.reduce(acc, fn {key, value}, a ->
          case typed_node_types(value, []) do
            [] ->
              a

            types ->
              [
                "screen root#{on_screen(screen_name)} declares UI node(s) #{inspect(Enum.uniq(types))} " <>
                  "under \"#{key}\", which is NOT a render slot — a screen renders \"children\" and " <>
                  "nothing else, so these nodes never mount and anything targeting them (an " <>
                  "opens_modal trigger, a navigate) silently does nothing. Move them into the " <>
                  "screen's \"children\" array."
                | a
              ]
          end
        end)
      else
        acc
      end
    end)
  end

  defp typed_node_types(node, acc) when is_map(node) do
    acc = if is_binary(Map.get(node, "type")), do: [Map.get(node, "type") | acc], else: acc
    node |> Map.values() |> Enum.reduce(acc, &typed_node_types/2)
  end

  defp typed_node_types(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &typed_node_types/2)

  defp typed_node_types(_other, acc), do: acc

  # ---- Actions that mutate state but nothing fires ------------------------
  # An app whose core loop has no trigger is not "mostly working" — it is
  # decorative. Observed: a chore-rent build defined complete_chore (mark done,
  # push to the ledger, celebrate when rent is met) and NO node referenced it,
  # so points could never be earned and the goal could never be reached.
  #
  # Reference detection is deliberately CRUDE and biased toward silence: the
  # whole document is encoded once and an id counts as referenced if its quoted
  # form appears more than the single occurrence its own definition key
  # contributes. That catches every reference site — action_id, write_action,
  # check_action, submit, on_mount, dispatch cases, start_timer, a trigger step
  # — without enumerating them, and a coincidental match (a label with the same
  # text) only ever causes a MISS, never a false rejection.
  #
  # The document must be encoded WHOLE, actions included. Excluding the actions
  # map hid action-to-action references (one action naming another in a dispatch
  # case or a nested step) and produced false rejections on three of the shipped
  # exemplars; counting past the definition key is what makes it safe.
  @mutating_prefixes ~w(update_ toggle_ increment_ decrement_ set_ clear_ cast_
                        append_ format_ object_ array_ collection_ date_)
  @mutating_types ~w(compute spend checkout transfer react pick_winner
                     secret_assign secret_reveal void_order)

  defp check_unfired_actions(ast, errors) do
    actions = Map.get(ast, "actions")

    if is_map(actions) and map_size(actions) > 0 do
      json = Jason.encode!(ast)

      Enum.reduce(actions, errors, fn {id, action}, acc ->
        quoted = "\"#{id}\""
        referenced? = length(String.split(json, quoted)) - 1 > 1

        if referenced? or not mutating_action?(action) do
          acc
        else
          [unfired_action_error(id, action, ast) | acc]
        end
      end)
    else
      errors
    end
  rescue
    _ -> errors
  end

  # WHY THIS MESSAGE FORKS.
  #
  # "Wire it, or delete it" reads as two equal options, and fix_code takes the
  # cheap branch. On a real build (a classroom points auction) the unfired
  # action was `place_bid`; fix_code deleted it, and shipped an AUCTION APP WITH
  # NO WAY TO BID — three `$item.high_bid` / `$item.high_bidder_name` fields
  # still on screen, frozen at "No bids yet" forever, plus an orphaned
  # `$local.draft_bid_amount` and a dead `bids` list. Clean validation, dead app.
  #
  # The tell is mechanical and it was right there: the UI already READS what the
  # unfired action WRITES. That means the display half of the feature was built
  # and only its control is missing — deleting the action cannot be right,
  # because it strands the fields that render its output. When the writes are
  # read nowhere, deletion IS the honest fix and the message still offers it.
  defp unfired_action_error(id, action, ast) do
    head =
      "action \"#{id}\" changes shared state but NOTHING fires it — no control " <>
        "references it, it is not in on_mount, and no trigger or schedule runs it. " <>
        "Whatever it was meant to do can never happen. "

    case read_writes(action, ast) do
      [] ->
        head <>
          "Nothing in the UI reads what it writes, so it is genuinely dead: wire it to " <>
          "the control that should perform it (a Button/ListRow action_id, a CheckRow " <>
          "check_action, a row action), or delete it along with any state it was the " <>
          "only writer of."

      shown ->
        head <>
          "DO NOT DELETE IT — the UI already DISPLAYS what it writes " <>
          "(#{Enum.map_join(Enum.take(shown, 4), ", ", &"\"#{&1}\"")}). Those fields are " <>
          "on screen with no way to ever change: the display half of this feature was " <>
          "built and only its CONTROL is missing. Add the control that performs it — a " <>
          "Button with \"action_id\":\"#{id}\" (plus the input it needs bound to a " <>
          "$local key), or a row action on the list this acts upon. Deleting the action " <>
          "strands every field above at its seed value forever."
    end
  end

  # Field names this action writes into records / state that the UI reads back.
  defp read_writes(action, ast) do
    ui = Jason.encode!(Autogenesis.AstRoots.roots(ast))

    action
    |> written_field_names([])
    |> Enum.uniq()
    |> Enum.filter(&String.contains?(ui, "." <> &1))
  end

  @write_payload_keys ~w(value_source update_payload merge_payload set fields)

  defp written_field_names(node, acc) when is_map(node) do
    acc =
      Enum.reduce(@write_payload_keys, acc, fn key, a ->
        case Map.get(node, key) do
          m when is_map(m) -> Enum.filter(Map.keys(m), &is_binary/1) ++ a
          _ -> a
        end
      end)

    acc = if is_binary(node["field"]), do: [node["field"] | acc], else: acc

    Enum.reduce(Map.values(node), acc, &written_field_names/2)
  end

  defp written_field_names(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &written_field_names/2)

  defp written_field_names(_other, acc), do: acc

  defp mutating_action?(action) when is_map(action) do
    type = Map.get(action, "type")

    cond do
      is_binary(type) and type in @mutating_types ->
        true

      is_binary(type) and Enum.any?(@mutating_prefixes, &String.starts_with?(type, &1)) ->
        true

      true ->
        action |> Map.values() |> Enum.any?(&mutating_action?/1)
    end
  end

  defp mutating_action?(list) when is_list(list), do: Enum.any?(list, &mutating_action?/1)
  defp mutating_action?(_other), do: false

  defp collect_modal_ids(node, acc) when is_map(node) do
    acc =
      if Map.get(node, "type") == "Modal" do
        case Map.get(node, "id") do
          id when is_binary(id) and id != "" -> MapSet.put(acc, id)
          _ -> acc
        end
      else
        acc
      end

    node |> Map.values() |> Enum.reduce(acc, &collect_modal_ids/2)
  end

  defp collect_modal_ids(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_modal_ids/2)

  defp collect_modal_ids(_, acc), do: acc

  defp collect_modal_refs(node, acc) when is_map(node) do
    acc =
      ["opens_modal", "closes_modal"]
      |> Enum.reduce(acc, fn field, a ->
        case Map.get(node, field) do
          ref when is_binary(ref) and ref != "" -> [{field, ref} | a]
          _ -> a
        end
      end)

    node |> Map.values() |> Enum.reduce(acc, &collect_modal_refs/2)
  end

  defp collect_modal_refs(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_modal_refs/2)

  defp collect_modal_refs(_, acc), do: acc

  defp check_node_action_refs(node, defined, errors) do
    # Fields where the LLM puts action IDs on UI components.
    #
    # submit_action / delete_action were absent here, so a form pointing at an
    # action that doesn't exist passed every check: RequiredPropsValidator
    # confirms the prop is PRESENT, nobody confirmed it RESOLVES. The form
    # rendered, the button enabled, and the tap came back action_not_found at
    # runtime. (CollectionFormRepair now synthesizes the obvious ones from the
    # form's `collection` before this runs, so anything still dangling here is
    # a genuine mis-reference.)
    action_id_fields = [
      "action_id",
      "toggle_action",
      "toggle_action_id",
      "write_action",
      "submit_action",
      "delete_action",
      # AvailabilityGrid's toggle pair and Bracket's decide action — a dangling
      # ref here is a grid/bracket that taps and does nothing.
      "mark_action",
      "unmark_action",
      "advance_action"
    ]

    errors =
      if Map.get(node, "type") in ["TextInput", "SearchInput", "NumberInput", "TextArea"] and
           is_binary(Map.get(node, "action_id")) do
        [
          "Component <#{node["type"]}> declares action_id, but text inputs only update their bind. " <>
            "Use an explicit Button to submit/fetch (or a Select for a discrete on-change action)."
          | errors
        ]
      else
        errors
      end

    Enum.reduce(action_id_fields, errors, fn field, acc ->
      case Map.get(node, field) do
        nil ->
          acc

        action_id when is_binary(action_id) ->
          # A reserved platform intent resolves in the RENDERER, not in the
          # page's "actions" map — see CapabilityRegistry.authorable_intents/0,
          # which is the one list, so a typo is still caught here.
          if MapSet.member?(defined, action_id) or
               Autogenesis.CapabilityRegistry.authorable_intent?(action_id) do
            acc
          else
            component_type = Map.get(node, "type", "?")
            [
              "Component <#{component_type}> references action \"#{action_id}\" in field `#{field}`, but no such action is defined in the \"actions\" map. " <>
                "Fix the INTENT, not the reference: either point `#{field}` at the action that already does this job, or write the action it needs. " <>
                "Do NOT declare an empty/placeholder action to satisfy the reference — that ships a control which looks live and does nothing. " <>
                "If the control should have no behavior beyond writing its own bind, remove `#{field}` entirely; if it has no purpose, remove the component."
              | acc
            ]
          end

        _ ->
          acc
      end
    end)
  end

  # ====================================================================
  # NAVIGATE TARGETS — every navigate.screen must be a defined screen
  # ====================================================================

  defp check_navigate_targets(actions, defined_screens, errors) when is_map(actions) do
    Enum.reduce(actions, errors, fn {action_id, action}, acc ->
      check_navigate_in(action_id, action, defined_screens, acc)
    end)
  end

  defp check_navigate_targets(_, _, errors), do: errors

  defp check_navigate_in(parent_id, %{"type" => "navigate"} = action, defined_screens, errors) do
    case Map.get(action, "screen") do
      nil ->
        ["Action \"#{parent_id}\" (navigate) is missing a \"screen\"." | errors]

      screen ->
        if MapSet.member?(defined_screens, screen),
          do: errors,
          else: [
            "Action \"#{parent_id}\" navigates to screen \"#{screen}\", which is not defined in \"screens\"."
            | errors
          ]
    end
  end

  defp check_navigate_in(parent_id, %{"type" => "sequence", "steps" => steps}, defined_screens, errors)
       when is_list(steps) do
    Enum.with_index(steps)
    |> Enum.reduce(errors, fn {step, idx}, acc ->
      check_navigate_in("#{parent_id}.steps[#{idx}]", step, defined_screens, acc)
    end)
  end

  defp check_navigate_in(parent_id, %{"type" => "conditional"} = action, defined_screens, errors) do
    (Map.get(action, "on_true", []) ++ Map.get(action, "on_false", []))
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {step, idx}, acc ->
      check_navigate_in("#{parent_id}.branch[#{idx}]", step, defined_screens, acc)
    end)
  end

  defp check_navigate_in(_parent_id, _action, _defined_screens, errors), do: errors

  # ====================================================================
  # ON_MOUNT
  # ====================================================================

  defp check_on_mount(on_mount, defined, errors) when is_list(on_mount) do
    Enum.reduce(on_mount, errors, fn action_id, acc ->
      cond do
        not is_binary(action_id) ->
          ["on_mount contains a non-string entry: #{inspect(action_id)}" | acc]

        not MapSet.member?(defined, action_id) ->
          [
            "on_mount references action \"#{action_id}\", but no such action is defined."
            | acc
          ]

        true ->
          acc
      end
    end)
  end

  defp check_on_mount(_, _, errors), do: errors

  # ====================================================================
  # ACTION INTERNALS
  # Some actions reference other actions: start_timer.action_id, and
  # conditional/sequence wrap nested actions whose internals we should
  # also check.
  # ====================================================================

  defp check_action_internals(actions, defined, errors) when is_map(actions) do
    Enum.reduce(actions, errors, fn {action_id, action}, acc ->
      check_action_internal_refs(action_id, action, defined, acc)
    end)
  end

  defp check_action_internal_refs(parent_id, %{"type" => "start_timer", "action_id" => target} = _action, defined, errors) do
    if MapSet.member?(defined, target) do
      errors
    else
      [
        "Action \"#{parent_id}\" (start_timer) references action \"#{target}\", but no such action is defined."
        | errors
      ]
    end
  end

  defp check_action_internal_refs(parent_id, %{"type" => "sequence", "steps" => steps}, defined, errors) when is_list(steps) do
    Enum.with_index(steps)
    |> Enum.reduce(errors, fn {step, idx}, acc ->
      check_action_internal_refs("#{parent_id}.steps[#{idx}]", step, defined, acc)
    end)
  end

  defp check_action_internal_refs(parent_id, %{"type" => "conditional"} = action, defined, errors) do
    true_branch = Map.get(action, "on_true", [])
    false_branch = Map.get(action, "on_false", [])

    errors =
      Enum.with_index(true_branch)
      |> Enum.reduce(errors, fn {step, idx}, acc ->
        check_action_internal_refs("#{parent_id}.on_true[#{idx}]", step, defined, acc)
      end)

    Enum.with_index(false_branch)
    |> Enum.reduce(errors, fn {step, idx}, acc ->
      check_action_internal_refs("#{parent_id}.on_false[#{idx}]", step, defined, acc)
    end)
  end

  defp check_action_internal_refs(_parent_id, _action, _defined, errors), do: errors

  # ====================================================================
  # ROLES – references only. A page declares no roles (owner, co-host and
  # guest are the platform's); visible_roles (anywhere in the UI) and scope
  # read_roles must name a built-in id, and an action's open_to is "everyone". A typo'd
  # id locks people out silently at runtime, so it is caught at build time.
  # ====================================================================

  # Always-present platform roles. Referencing these is legal even when the app
  # declares no custom roles (owner = the build owner; guest = signed-out;
  # participant = the default for a signed-in non-owner when no roles exist;
  # visitor = the external-tier pseudo-role, never assignable; an ACTION is
  # opened to link viewers with "open_to": "everyone", not with a role id).
  @builtin_roles MapSet.new(["owner", "guest", "participant", "visitor"])

  @no_declared_roles "This page declares a top-level \"roles\" list. Pages do not declare roles: the owner, co-hosts and guests are the platform's. Remove \"roles\"; gate a host control with \"host_only\": true (or \"owner_only\": true), and open an action to anyone with the link with \"open_to\": \"everyone\"."

  # Effect types that touch NO shared state — purely local, navigational, or
  # presentational. Anything NOT here (array_*, transfer, notify_all, secret_*,
  # …) is treated as privileged: fail-safe, so a new mutation type is protected
  # by default rather than silently unguarded.
  @local_effect_types MapSet.new([
                        "navigate",
                        "set_local_fields",
                        "show_toast",
                        "toast",
                        "copy_to_clipboard",
                        "share",
                        "open_url",
                        "request_prompt",
                        "start_timer",
                        "stop_timer"
                        # "noop" was listed here. No executor clause implements
                        # it and CapabilityRegistry does not register it, so its
                        # only effect was to make a placeholder action look
                        # blessed to this check. ActionShapeValidator now
                        # rejects an empty container outright; an unknown type
                        # is already rejected by name.
                      ])

  defp check_roles(ast, errors) do
    errors =
      if Map.has_key?(ast, "roles"),
        do: [@no_declared_roles | errors],
        else: errors

    errors = check_open_to(Map.get(ast, "actions", %{}), errors)

    errors =
      role_roots(ast)
      |> Enum.reduce(errors, fn root, acc -> check_visible_roles_refs(root, acc) end)

    # Read-scoping declarations (top-level "scopes") reference roles too.
    check_scopes(ast, errors)
  end

  # ---- read-scope (server-side projection) declarations ----

  defp check_scopes(ast, errors) do
    case Map.get(ast, "scopes") do
      nil ->
        errors

      scopes when is_map(scopes) ->
        Enum.reduce(scopes, errors, fn {key, rule}, acc ->
          acc = check_scope_rule(key, rule, acc)
          check_scope_seal(key, rule, ast, acc)
        end)

      other ->
        ["\"scopes\" must be a map of state-key => rule, got: #{inspect(other)}." | errors]
    end
  end

  defp check_scope_rule(key, rule, errors) when is_map(rule) do
    errors
    |> check_scope_read_roles(key, Map.get(rule, "read_roles"))
    |> check_scope_row(key, Map.get(rule, "row_scope"))
    |> check_scope_hide_fields(key, Map.get(rule, "hide_fields"))
  end

  defp check_scope_rule(key, _rule, errors),
    do: ["scopes.\"#{key}\" must be an object (read_roles / row_scope / hide_fields / sealed_until)." | errors]

  # SEALED SCOPES (sealed_until). The flag must be a real, SEEDED state key —
  # a seal gating on a key nothing declares is permanently closed for every
  # non-owner (falsy forever), which reads as "the app never shows results".
  # while_sealed is a closed two-value enum.
  defp check_scope_seal(key, rule, ast, errors) when is_map(rule) do
    errors =
      case Map.get(rule, "while_sealed") do
        nil ->
          errors

        v when v in ["own", "none"] ->
          errors

        other ->
          [
            "scopes.\"#{key}\".while_sealed must be \"own\" or \"none\", got: #{inspect(other)}."
            | errors
          ]
      end

    case Map.get(rule, "sealed_until") do
      nil ->
        errors

      flag when is_binary(flag) and flag != "" ->
        bare = String.replace_prefix(flag, "$state.", "") |> String.split(".") |> hd()
        state = if is_map(ast["state"]), do: ast["state"], else: %{}
        derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}

        if Map.has_key?(state, bare) or Map.has_key?(derived, bare) do
          errors
        else
          [
            "scopes.\"#{key}\".sealed_until names \"#{flag}\", but no such key is declared " <>
              "in \"state\" (or derived_keys) — the seal would never open for non-owners. " <>
              "Seed the flag (e.g. \"state\":{\"#{bare}\":false}) and flip it with an " <>
              "owner_only update_state (a Reveal button, optionally also fired by a " <>
              "scheduled_action at the deadline)."
            | errors
          ]
        end

      other ->
        [
          "scopes.\"#{key}\".sealed_until must be the name of a boolean state key " <>
            "(e.g. \"revealed\"), got: #{inspect(other)}."
          | errors
        ]
    end
  end

  defp check_scope_seal(_key, _rule, _ast, errors), do: errors

  defp check_scope_read_roles(errors, _key, nil), do: errors

  defp check_scope_read_roles(errors, key, roles) when is_list(roles) do
    Enum.reduce(roles, errors, fn role, acc ->
      validate_role_ref(role, "scopes.\"#{key}\".read_roles", acc)
    end)
  end

  defp check_scope_read_roles(errors, key, other),
    do: ["scopes.\"#{key}\".read_roles must be a list of roles, got: #{inspect(other)}." | errors]

  defp check_scope_row(errors, _key, nil), do: errors
  defp check_scope_row(errors, _key, "author"), do: errors

  defp check_scope_row(errors, key, other),
    do: ["scopes.\"#{key}\".row_scope must be \"author\" (the only supported mode), got: #{inspect(other)}." | errors]

  defp check_scope_hide_fields(errors, _key, nil), do: errors

  defp check_scope_hide_fields(errors, key, hides) when is_map(hides) do
    Enum.reduce(hides, errors, fn {field, spec}, acc ->
      case spec do
        %{"read_roles" => roles} when is_list(roles) ->
          Enum.reduce(roles, acc, fn role, a ->
            validate_role_ref(role, "scopes.\"#{key}\".hide_fields.#{field}.read_roles", a)
          end)

        %{} ->
          # No read_roles -> owner-only field. Valid.
          acc

        _ ->
          ["scopes.\"#{key}\".hide_fields.#{field} must be an object." | acc]
      end
    end)
  end

  defp check_scope_hide_fields(errors, key, other),
    do: ["scopes.\"#{key}\".hide_fields must be an object, got: #{inspect(other)}." | errors]

  defp role_roots(ast) do
    case Map.get(ast, "screens") do
      s when is_map(s) and map_size(s) > 0 -> Map.values(s)
      _ -> [Map.get(ast, "ui", %{})]
    end
  end

  defp check_open_to(actions, errors) when is_map(actions) do
    Enum.reduce(actions, errors, fn {aid, action}, acc ->
      case action do
        %{"allowed_roles" => _} ->
          ["Action \"#{aid}\" uses \"allowed_roles\", which no longer exists. Write \"open_to\": \"everyone\" to open it to anyone with the link, \"host_only\": true for a host control, or nothing for everyone on the guest list." | acc]

        %{"open_to" => "everyone"} ->
          acc

        %{"open_to" => other} ->
          ["Action \"#{aid}\" has \"open_to\": #{inspect(other)}. The only value is \"everyone\" (anyone with the link); leave it out for everyone on the guest list." | acc]

        _ ->
          acc
      end
    end)
  end

  defp check_open_to(_, errors), do: errors

  defp check_visible_roles_refs(node, errors) when is_map(node) do
    errors =
      case Map.get(node, "visible_roles") do
        list when is_list(list) ->
          type = Map.get(node, "type", "?")

          Enum.reduce(list, errors, fn role, acc ->
            validate_role_ref(role, "Component <#{type}> visible_roles", acc)
          end)

        _ ->
          errors
      end

    node
    |> Map.values()
    |> Enum.reduce(errors, fn v, acc -> check_visible_roles_refs(v, acc) end)
  end

  defp check_visible_roles_refs(list, errors) when is_list(list) do
    Enum.reduce(list, errors, fn item, acc -> check_visible_roles_refs(item, acc) end)
  end

  defp check_visible_roles_refs(_, errors), do: errors

  # Words that NAME THE EVERYONE-SET rather than a role. "member" is the
  # platform's own term for anyone who opens the event, so it is the first word
  # a model reaches for when it means "any joiner may do this". It is not, and
  # cannot be, a role: gating on the everyone-set is what NOT gating means, so
  # this gets its own message rather than the unknown-id one.
  @everyone_words MapSet.new(~w(member members user users everyone anyone
                                joiner joiners authenticated logged_in))

  defp validate_role_ref(role, where, errors) do
    cond do
      not is_binary(role) ->
        ["#{where} contains a non-string role: #{inspect(role)}." | errors]

      MapSet.member?(@builtin_roles, role) ->
        errors

      MapSet.member?(@everyone_words, String.downcase(role)) ->
        [
          "#{where} references \"#{role}\", which is not a role — it names everyone who joined, and gating on the everyone-set is what NOT gating means. Leave the gate off. (Built-in role ids: owner, guest, participant, visitor.)"
          | errors
        ]

      true ->
        [
          "#{where} references role \"#{role}\", which is not a role. Pages do not declare roles – the only ids are owner, guest, participant and visitor. Gate a host control with \"host_only\": true (or \"owner_only\": true); open an action to anyone with the link with \"open_to\": \"everyone\"; gate nothing if everyone on the guest list may do this."
          | errors
        ]
    end
  end

  # ====================================================================
  # ROLE-GATE SECURITY (#3)
  # An action reachable ONLY through visible_roles-gated UI, that mutates shared
  # state, MUST also carry host_only (or owner_only). visible_roles is a
  # renderer-side UX gate — without server enforcement a user lacking the role
  # can still craft the action over the wire. If the action is ALSO reachable
  # from an ungated node it's intentionally public, so we don't flag it.
  # ====================================================================

  defp check_privileged_role_gates(ast, errors) do
    actions = Map.get(ast, "actions", %{})

    if is_map(actions) and map_size(actions) > 0 do
      refs =
        role_roots(ast)
        |> Enum.reduce(%{}, fn root, acc -> collect_action_refs(root, false, acc) end)

      Enum.reduce(refs, errors, fn {aid, %{gated: gated, total: total}}, acc ->
        action = Map.get(actions, aid)

        cond do
          total == 0 -> acc
          # some call site is ungated → the action is meant to be public
          gated < total -> acc
          not is_map(action) -> acc
          guarded?(action) -> acc
          not privileged?(action) -> acc
          true ->
            [
              "Action \"#{aid}\" is only reachable from host-gated UI (visible_roles) but has no \"host_only\" — anyone else could still invoke it over the wire. Add \"host_only\": true to the action so it is enforced server-side."
              | acc
            ]
        end
      end)
    else
      errors
    end
  end

  defp collect_action_refs(node, ancestor_gated?, acc) when is_map(node) do
    gated? = ancestor_gated? or role_gated_node?(node)

    acc =
      ["action_id", "toggle_action", "toggle_action_id", "write_action"]
      |> Enum.reduce(acc, fn field, a ->
        case Map.get(node, field) do
          aid when is_binary(aid) -> bump_ref(a, aid, gated?)
          _ -> a
        end
      end)

    node
    |> Map.values()
    |> Enum.reduce(acc, fn v, a -> collect_action_refs(v, gated?, a) end)
  end

  defp collect_action_refs(list, ancestor_gated?, acc) when is_list(list) do
    Enum.reduce(list, acc, fn item, a -> collect_action_refs(item, ancestor_gated?, a) end)
  end

  defp collect_action_refs(_, _ancestor_gated?, acc), do: acc

  # A view gate restricts PRIVILEGE only when it names the owner alone; one that
  # admits a guest id (participant, visitor, guest) hides a node from nobody who
  # could not already run its action.
  defp restricting_roles(list) when is_list(list) do
    ids = Enum.map(list, &to_string/1)
    if ids != [] and Enum.all?(ids, &(&1 == "owner")), do: ids, else: []
  end

  defp restricting_roles(_list), do: []

  defp role_gated_node?(node), do: restricting_roles(Map.get(node, "visible_roles")) != []

  defp bump_ref(acc, aid, gated?) do
    cur = Map.get(acc, aid, %{gated: 0, total: 0})

    Map.put(acc, aid, %{
      gated: cur.gated + if(gated?, do: 1, else: 0),
      total: cur.total + 1
    })
  end

  defp guarded?(%{"owner_only" => true}), do: true
  defp guarded?(%{"host_only" => true}), do: true
  defp guarded?(_), do: false

  # Does the action touch SHARED state (vs. purely local/navigational)? Fail-safe:
  # unknown types count as privileged. Sequences/conditionals are privileged if
  # any nested step is.
  defp privileged?(action) when is_map(action) do
    case Map.get(action, "type") do
      "sequence" ->
        Map.get(action, "steps", []) |> Enum.any?(&privileged?/1)

      "conditional" ->
        (Map.get(action, "on_true", []) ++ Map.get(action, "on_false", []))
        |> Enum.any?(&privileged?/1)

      "update_state" ->
        not String.starts_with?(to_string(Map.get(action, "target", "")), "$local")

      t when is_binary(t) ->
        not MapSet.member?(@local_effect_types, t)

      _ ->
        true
    end
  end

  defp privileged?(_), do: false

  # ====================================================================
  # UPSERT IDENTITY — caller-attributed rows must not be addressed by a
  # raw payload value
  # ====================================================================
  # The pattern: an UNGUARDED action (no owner_only / host_only) contains
  # an array_upsert / collection_upsert that STAMPS caller identity into the
  # row ($context.caller_id in value_source) but MATCHES the row to replace on
  # a value taken raw from $action_payload. The honest client composes the
  # match value from its own id ("$context.caller_id-$opt.poll_id" in the
  # payload), so it works in testing — but the match is the ENFORCEMENT point,
  # and a hostile member can dispatch the same action with someone ELSE's
  # composed value, clobbering that person's row (and, since the replacement
  # is stamped with the attacker's id, double-counting the attacker in any
  # per-person tally). Same doctrine as forced created_by: identity is the
  # server's to assert. Observed in two shipped exemplars (group-vote,
  # prediction-pool cast/pick slots) before this check existed.
  #
  # NOT flagged (each is a different, legitimate shape):
  #   * guarded actions — owner/role holders are trusted to address any row;
  #   * a match that ALSO references $context.caller_id (compound identity
  #     like {"category": ..., "voter_id": "$context.caller_id"}) — the caller
  #     can only ever hit their own rows. NOTE what does NOT count: a string
  #     that merely CONTAINS the path. There is no composition in a value slot,
  #     so "$context.caller_id-$action_payload.x" is one unresolvable path that
  #     resolves to "" — it addresses whatever row holds nothing, which is a
  #     worse bug than the one this check exists to stop. It was recommended in
  #     three places in this codebase (including the message below) until
  #     somebody ran the resolver; caller_scoped?/1 is why it no longer passes;
  #   * upserts that don't stamp caller identity — collaborative records
  #     anyone may edit are open by design, not a forgery target.
  #
  # ERROR, not repair: the correct composition of the identity key (which
  # payload field completes it) is intent, and inventing it mechanically
  # could silently change which rows an app treats as "the same".
  defp check_forgeable_upsert_identity(ast, errors) do
    actions = Map.get(ast, "actions")

    if is_map(actions) do
      Enum.reduce(actions, errors, fn {id, action}, acc ->
        if is_map(action) and not guarded?(action) do
          action
          |> upsert_steps([])
          |> Enum.reduce(acc, fn step, a ->
            if forgeable_upsert?(step) do
              key = step["target"] || step["collection"]

              [
                "action \"#{id}\": its upsert into \"#{key}\" stamps the caller's identity " <>
                  "($context.caller_id) into the row but matches the row to replace on a raw " <>
                  "$action_payload value — any member can send another member's match value " <>
                  "and overwrite their row. Address the row with a compound match, one clause " <>
                  "per half (e.g. \"match\": {\"item_id\": \"$action_payload.item_id\", " <>
                  "\"voter_id\": \"$context.caller_id\"}) — it works on the collection ops and " <>
                  "on array_upsert/array_update/array_remove alike, and the caller half is " <>
                  "resolved server-side. Do NOT try to build the key as a string: " <>
                  "\"$context.caller_id-$action_payload.item_id\" is not a composite, it is one " <>
                  "unresolvable path that resolves to \"\". The client should never send the " <>
                  "finished identity key."
                | a
              ]
            else
              a
            end
          end)
        else
          acc
        end
      end)
    else
      errors
    end
  rescue
    _ -> errors
  end

  # Every upsert step nested anywhere in the action (sequence / conditional /
  # dispatch branches).
  defp upsert_steps(node, acc) when is_map(node) do
    acc =
      if Map.get(node, "type") in ["array_upsert", "collection_upsert"],
        do: [node | acc],
        else: acc

    node |> Map.values() |> Enum.reduce(acc, &upsert_steps/2)
  end

  defp upsert_steps(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &upsert_steps/2)

  defp upsert_steps(_other, acc), do: acc

  defp forgeable_upsert?(step) do
    match_strings = upsert_match_strings(step)

    stamps_caller?(Map.get(step, "value_source")) and
      Enum.any?(match_strings, &String.contains?(&1, "$action_payload")) and
      not Enum.any?(match_strings, &caller_scoped?/1)
  end

  # A match clause is caller-scoped only if it IS the caller path — the resolver
  # has no string composition, so a value that merely embeds the path resolves
  # to "" and scopes nothing. Anything else here would wave through the exact
  # shape this check exists to catch, wearing a reassuring substring.
  defp caller_scoped?(s) when is_binary(s),
    do: s == "$context.caller_id" or String.starts_with?(s, "$context.caller_id.")

  defp caller_scoped?(_), do: false

  defp upsert_match_strings(step) do
    case Map.get(step, "match") do
      m when is_map(m) -> collect_strings(m, [])
      _ -> collect_strings(Map.get(step, "match_value"), [])
    end
  end

  defp stamps_caller?(value_source),
    do: value_source |> collect_strings([]) |> Enum.any?(&String.contains?(&1, "$context.caller_id"))

  defp collect_strings(v, acc) when is_binary(v), do: [v | acc]

  defp collect_strings(v, acc) when is_map(v),
    do: v |> Map.values() |> Enum.reduce(acc, &collect_strings/2)

  defp collect_strings(v, acc) when is_list(v),
    do: Enum.reduce(v, acc, &collect_strings/2)

  defp collect_strings(_v, acc), do: acc

  # ====================================================================
  # SCREEN REACHABILITY
  # Walk from every entry point — initial_screen, nav items, role homes,
  # and navigation performed by ambient actions (on_mount / triggers /
  # automations / schedules, which run without any particular screen on
  # show) — following navigate / then_navigate / __screen__ writes made by
  # actions invocable from a reachable screen's tree, plus inline "screen"
  # props (NavBar-style items). Screens the walk never touches are
  # invisible: dead weight at best, and at worst (observed: a blended
  # list/form CRUD scaffold alongside modal-based editing) they hold the
  # ONLY UI for a capability. Wiring them up vs deleting the duplicate
  # flow requires intent, so this is an ERROR for fix_code, not a repair.
  # ====================================================================

  defp check_screen_reachability(ast, errors) do
    screens = Map.get(ast, "screens")
    actions = Map.get(ast, "actions", %{})

    if is_map(screens) and map_size(screens) > 1 do
      defined = MapSet.new(Map.keys(screens))

      nav_screens =
        case get_in(ast, ["nav", "items"]) do
          items when is_list(items) ->
            for %{"screen" => s} <- items, is_binary(s), do: s

          _ ->
            []
        end

      ambient_targets =
        (List.wrap(Map.get(ast, "on_mount")) ++ collect_ambient_action_ids(ast))
        |> Enum.filter(&is_binary/1)
        |> Enum.flat_map(fn id -> action_nav_targets(Map.get(actions, id)) end)

      # COMPONENT-CONTRACT-PLAN §1: the Memories page ("after") is an entry
      # too – the platform shows it once the event is over, no edge needed.
      entries =
        ([Map.get(ast, "initial_screen"), Autogenesis.EventPages.after_screen()] ++ nav_screens ++ ambient_targets)
        |> Enum.filter(&(is_binary(&1) and MapSet.member?(defined, &1)))
        |> Enum.uniq()

      reachable = walk_screens(MapSet.new(entries), entries, screens, actions)

      case MapSet.difference(defined, reachable) |> Enum.sort() do
        [] ->
          errors

        names ->
          [
            "Screens #{inspect(names)} are UNREACHABLE — no navigate or then_navigate leads to them from the Plans or Memories page, so users can never see them. " <>
              "If they duplicate a flow that already exists elsewhere (e.g. separate list/form screens for records the app already edits through modals), DELETE the duplicate screens and their now-unused actions. Otherwise wire them in: a Button with a navigate from a reachable screen."
            | errors
          ]
      end
    else
      errors
    end
  rescue
    # A reachability lint must never sink a build on a shape it didn't foresee.
    _ -> errors
  end

  defp walk_screens(seen, [], _screens, _actions), do: seen

  defp walk_screens(seen, [name | rest], screens, actions) do
    root = Map.get(screens, name, %{})

    targets =
      (root
       |> collect_screen_action_ids(MapSet.new())
       |> Enum.flat_map(fn id -> action_nav_targets(Map.get(actions, id)) end)) ++
        collect_inline_screen_refs(root, [])

    fresh =
      targets
      |> Enum.filter(
        &(is_binary(&1) and Map.has_key?(screens, &1) and not MapSet.member?(seen, &1))
      )
      |> Enum.uniq()

    walk_screens(Enum.reduce(fresh, seen, &MapSet.put(&2, &1)), fresh ++ rest, screens, actions)
  end

  @screen_action_ref_fields ~w(action_id toggle_action toggle_action_id row_action_id close_action)

  defp collect_screen_action_ids(node, acc) when is_map(node) do
    acc =
      Enum.reduce(@screen_action_ref_fields, acc, fn f, a ->
        case Map.get(node, f) do
          id when is_binary(id) and id != "" -> MapSet.put(a, id)
          _ -> a
        end
      end)

    node |> Map.values() |> Enum.reduce(acc, &collect_screen_action_ids/2)
  end

  defp collect_screen_action_ids(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_screen_action_ids/2)

  defp collect_screen_action_ids(_, acc), do: acc

  # Inline "screen" props on nodes (NavBar-style items, breadcrumb links that
  # navigate without a declared action) count as edges too.
  defp collect_inline_screen_refs(node, acc) when is_map(node) do
    acc =
      case Map.get(node, "screen") do
        s when is_binary(s) and s != "" -> [s | acc]
        _ -> acc
      end

    node |> Map.values() |> Enum.reduce(acc, &collect_inline_screen_refs/2)
  end

  defp collect_inline_screen_refs(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_inline_screen_refs/2)

  defp collect_inline_screen_refs(_, acc), do: acc

  # Every screen an action can land on: navigate.screen, set_local_fields'
  # then_navigate, an explicit __screen__ write, recursing sequence steps and
  # conditional branches.
  defp action_nav_targets(%{"type" => "sequence"} = a),
    do: a |> Map.get("steps") |> List.wrap() |> Enum.flat_map(&action_nav_targets/1)

  defp action_nav_targets(%{"type" => "conditional"} = a) do
    (List.wrap(Map.get(a, "on_true")) ++ List.wrap(Map.get(a, "on_false")))
    |> Enum.flat_map(&action_nav_targets/1)
  end

  defp action_nav_targets(%{"type" => "navigate"} = a), do: List.wrap(Map.get(a, "screen"))

  defp action_nav_targets(%{} = a) do
    then_nav = List.wrap(Map.get(a, "then_navigate"))

    screen_write =
      case a do
        %{"fields" => %{"__screen__" => s}} when is_binary(s) ->
          [s]

        %{"type" => "update_state", "target" => t} when t in ["__screen__", "$local.__screen__"] ->
          List.wrap(a["value"] || a["value_source"])

        _ ->
          []
      end

    then_nav ++ screen_write
  end

  defp action_nav_targets(_), do: []

  # Actions wired to run WITHOUT a screen on show — trigger/automation/schedule
  # declarations anywhere in those blocks.
  defp collect_ambient_action_ids(ast) do
    ~w(triggers automations schedules)
    |> Enum.flat_map(fn key -> collect_action_id_strings(Map.get(ast, key), []) end)
  end

  defp collect_action_id_strings(node, acc) when is_map(node) do
    acc =
      Enum.reduce(["action_id", "action"], acc, fn f, a ->
        case Map.get(node, f) do
          id when is_binary(id) -> [id | a]
          _ -> a
        end
      end)

    node |> Map.values() |> Enum.reduce(acc, &collect_action_id_strings/2)
  end

  defp collect_action_id_strings(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_action_id_strings/2)

  defp collect_action_id_strings(_, acc), do: acc

  # ====================================================================
  # DEAD STAGING TAPS
  # A control whose action ONLY stages $local fields (set_local_fields,
  # no then_navigate), on a node with no opens_modal, where no staged key
  # is read anywhere on the SAME screen or in derived_keys: the tap has
  # no visible effect. Observed: a Calendar item firing an "open_pay"
  # stager on a screen that has no pay modal — a dead tap. The right fix
  # (add the modal here, navigate, or drop the wiring) needs intent → ERROR.
  # ====================================================================

  defp check_dead_staging_taps(ast, errors) do
    actions = Map.get(ast, "actions", %{})
    screens = Map.get(ast, "screens", %{})
    derived_json = Jason.encode!(Map.get(ast, "derived_keys") || %{})

    scoped =
      if is_map(screens) and map_size(screens) > 0,
        do: Enum.to_list(screens),
        else: [{nil, Map.get(ast, "ui", %{})}]

    Enum.reduce(scoped, errors, fn {screen_name, root}, acc ->
      screen_json = Jason.encode!(root)

      root
      |> collect_staging_taps(actions, [])
      |> Enum.uniq()
      |> Enum.reduce(acc, fn {node_type, aid, keys}, a ->
        used? =
          keys == [] or
            Enum.any?(keys, fn k ->
              String.contains?(screen_json, k) or String.contains?(derived_json, k)
            end)

        if used? do
          a
        else
          [
            "<#{node_type}>#{on_screen(screen_name)} fires \"#{aid}\", which only stages $local fields (#{inspect(keys)}) — but the node has no opens_modal, the action has no then_navigate, and nothing on this screen reads those fields. Tapping it does nothing visible. " <>
              "Pair the trigger with opens_modal (declaring the Modal on THIS screen), add then_navigate to the action, or remove the wiring."
            | a
          ]
        end
      end)
    end)
  rescue
    _ -> errors
  end

  defp collect_staging_taps(node, actions, acc) when is_map(node) do
    acc =
      with aid when is_binary(aid) and aid != "" <- Map.get(node, "action_id"),
           false <- is_binary(Map.get(node, "opens_modal")) and Map.get(node, "opens_modal") != "",
           %{"type" => "set_local_fields"} = action <- Map.get(actions, aid),
           nil <- Map.get(action, "then_navigate") do
        keys = action |> Map.get("fields", %{}) |> Map.keys() |> Enum.filter(&is_binary/1)
        [{Map.get(node, "type", "?"), aid, keys} | acc]
      else
        _ -> acc
      end

    node |> Map.values() |> Enum.reduce(acc, fn v, a -> collect_staging_taps(v, actions, a) end)
  end

  defp collect_staging_taps(list, actions, acc) when is_list(list),
    do: Enum.reduce(list, acc, fn item, a -> collect_staging_taps(item, actions, a) end)

  defp collect_staging_taps(_, _actions, acc), do: acc
end
