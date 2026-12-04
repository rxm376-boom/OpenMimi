defmodule Autogenesis.PayloadContractValidator do
  @moduledoc """
  Enforces `ComponentReference.action_payloads/0`: the action a component
  fires must read the payload that component actually sends.

  THE CLASS OF BUG THIS KILLS. A FormCard collects fields and submits them as
  `$action_payload.<key>` — but nothing checked that the submit action reads
  those keys, so every drift shipped silently as a working-looking dead form:

    * the action reads `$action_payload.amount` while the field key is "amt"
      (typo/mismatch): the record's amount is nil forever, no error anywhere;
    * the action reads `$local.walk_notes` while the FormCard emits
      `{"notes": ...}` (the shadow-draft bug, shipped live on build 420): the
      form LOOKS wired — validators saw a declared local key and a resolvable
      action — but what the user typed never reaches the record;
    * a Checklist fires its action with the tapped item's ID — a SCALAR — and
      the action reads `$action_payload.id`, which is nil on a scalar, so the
      toggle toasts success and toggles nothing.

  Every rule here compares two things the AST fully declares: what the
  emitting node sends (from the contract table + the node's own fields) and
  what the action reads (every `$action_payload` token in its steps). No
  inference, no heuristics — misses mean "this read can never resolve".

  FALSE-POSITIVE DISCIPLINE. An action can be fired by several surfaces (a
  Form AND a Button with an authored `action_payload`). Reads are validated
  against the UNION of every constrained emitter's keys, and one reference
  from a surface whose payload this module genuinely can't see (a "$..."
  authored payload that resolves to an unknown shape at runtime, a fields
  prop bound to state, a ref prop with its own component-side convention)
  marks the action unconstrained and skips the read checks entirely. A
  LITERAL authored `action_payload` is not that: a scalar literal is a scalar
  contract and a map literal's KEYS are a contract even when its values are
  bindings — see loose_constraint/3 and the build-424 postmortem inline. The
  per-node shadow-draft rule is the one exception to the union: reading
  `$local.<field key>` INSTEAD of the payload is wrong no matter who else
  fires the action.

  Walks the base tree and every `audiences` fork.
  """

  alias Autogenesis.ComponentReference

  # Props (besides the contract table's own) whose string value names an
  # action — a reference from one of these on a NON-table component makes the
  # target action unconstrained (that surface's payload is authored/unknown).
  @ref_props ~w(action_id submit submit_action toggle_action toggle_action_id
                check_action reverse_action_id undo_action_id swipe_action
                reorder_action settle_action)

  @payload_re ~r/\$action_payload(?:\.([A-Za-z_]\w*))?/u
  @local_re ~r/\$local\.([A-Za-z_]\w*)/u

  def validate(ast) when is_map(ast) do
    errors =
      ast
      |> trees()
      |> Enum.flat_map(fn {label, tree} -> check_tree(tree, label) end)
      |> Enum.uniq()

    case errors do
      [] -> :ok
      list -> {:error, list}
    end
  end

  def validate(_), do: :ok

  # ------------------------------------------------------------------

  defp trees(ast) do
    forks =
      case Map.get(ast, "audiences") do
        %{} = a ->
          a
          |> Enum.filter(fn {_tier, tree} -> is_map(tree) end)
          |> Enum.map(fn {tier, tree} -> {"audiences.#{tier} ", tree} end)

        _ ->
          []
      end

    [{"", ast} | forks]
  end

  defp check_tree(tree, label) do
    actions = Map.get(tree, "actions") || %{}
    roots = Map.values(Map.get(tree, "screens") || %{}) ++ List.wrap(Map.get(tree, "ui"))

    emitters = Enum.flat_map(roots, &collect_emitters/1)

    by_action =
      Enum.reduce(emitters, %{}, fn {action_id, constraint}, acc ->
        Map.update(acc, action_id, [constraint], &[constraint | &1])
      end)

    union_errors =
      Enum.flat_map(by_action, fn {action_id, constraints} ->
        check_action(action_id, constraints, actions, label)
      end)

    shadow_errors =
      emitters
      |> Enum.flat_map(fn
        {action_id, {:fields, component, keys}} ->
          shadow_draft_errors(action_id, component, keys, actions, label)

        _ ->
          []
      end)

    double_roll_errors =
      roots
      |> Enum.flat_map(&collect_spinners/1)
      |> Enum.flat_map(fn spinner -> double_roll_errors(spinner, actions, label) end)

    union_errors ++ shadow_errors ++ double_roll_errors
  end

  # ------------------------------------------------------------------
  # THE DOUBLE ROLL — a SpinWheel's action re-randomizing the pick.
  # ------------------------------------------------------------------
  # The SpinWheel (wheel or bottle) picks its winner CLIENT-SIDE — the spin
  # is the pick, and the landed value arrives as the action's scalar payload.
  # When the fired action then runs its own random_pick over the SAME list the
  # wheel spun over, there are TWO independent randoms: the wheel visibly
  # lands on "Me" while the server quietly picks "Girlfriend", and the banner,
  # counter, and history all follow the server. With two options the app looks
  # broken exactly half the time — and "worked at first" the other half, which
  # is what makes it ship. Observed live on build 433.
  #
  # The rule is deliberately NARROW: only a random_pick whose "source" equals
  # the wheel's own "options_source" is flagged. A SpinWheel action may
  # legitimately random_pick from a DIFFERENT list (the bottle picks the
  # person, the action draws them a random dare) — that is composition, not a
  # double roll.
  defp collect_spinners(node) when is_map(node) do
    own =
      with "SpinWheel" <- node["type"],
           id when is_binary(id) <- node["action_id"],
           src when is_binary(src) and src != "" <- node["options_source"] do
        [%{action_id: id, source: src}]
      else
        _ -> []
      end

    own ++ Enum.flat_map(Map.values(node), &collect_spinners/1)
  end

  defp collect_spinners(list) when is_list(list),
    do: Enum.flat_map(list, &collect_spinners/1)

  defp collect_spinners(_), do: []

  defp double_roll_errors(%{action_id: action_id, source: src}, actions, label) do
    case Map.get(actions, action_id) do
      %{} = action ->
        reroll? =
          action
          |> flatten(actions, MapSet.new())
          |> Enum.any?(fn
            %{"type" => "random_pick", "source" => s} -> same_source?(s, src)
            _ -> false
          end)

        if reroll? do
          [
            "#{label}actions.#{action_id}: fired by a SpinWheel spinning over \"#{src}\" but " <>
              "re-rolls with random_pick over that same list — TWO independent randoms, so the " <>
              "wheel visibly lands on one option while the app records another. The wheel's " <>
              "landed value IS the winner and arrives as the scalar $action_payload: drop the " <>
              "random_pick and use \"$action_payload\" directly (e.g. match_value: " <>
              "\"$action_payload\" against the row's name/label field, or store it as-is). A " <>
              "random_pick from a DIFFERENT list (a random prize for the landed person) is fine."
          ]
        else
          []
        end

      _ ->
        []
    end
  end

  defp same_source?(a, b) when is_binary(a) and is_binary(b) do
    norm = fn s -> s |> String.trim() |> String.trim_leading("$state.") end
    String.trim(a) == String.trim(b) or norm.(a) == norm.(b)
  end

  defp same_source?(_, _), do: false

  # ------------------------------------------------------------------
  # Pass 1 — every (action_id, payload constraint) pair the UI declares.

  defp collect_emitters(node) when is_map(node) do
    own =
      case Map.get(node, "type") do
        type when is_binary(type) -> node_emitters(type, node)
        _ -> []
      end

    own ++ Enum.flat_map(Map.values(node), &collect_emitters/1)
  end

  defp collect_emitters(list) when is_list(list),
    do: Enum.flat_map(list, &collect_emitters/1)

  defp collect_emitters(_), do: []

  defp node_emitters(type, node) do
    contract = Map.get(ComponentReference.action_payloads(), type)

    contracted =
      case contract do
        {props, shape} ->
          for p <- props, id = node[p], is_binary(id), not reserved?(id) do
            {id, resolve_shape(shape, type, node)}
          end

        _ ->
          []
      end

    contracted_props =
      case contract do
        {props, _} -> props
        _ -> []
      end

    # References from other action props. Originally ALL of these were left
    # unconstrained "to avoid false mismatches" — and build 424 shipped through
    # that exact gap: Buttons authored "action_payload": "p1" (a literal
    # SCALAR) while the action read $action_payload.id, so every condition
    # comparing it resolved "0", the stop branch fired on every tap, and the
    # app logged 0-second segments forever. An AUTHORED LITERAL payload is
    # statically knowable and should constrain:
    #   * a literal scalar ("p1", 5, true)  -> scalar contract
    #   * a literal map                     -> its KEYS are the contract, even
    #     when the values are bindings ({"id": "$item.id"} still only has "id")
    #   * a "$..." string                   -> resolves at runtime to an
    #     unknown shape (a ListRow's "$item" is a whole row) -> unconstrained
    #   * no action_payload at all          -> unconstrained (rows and other
    #     contexts may inject defaults; absence is not evidence)
    # Only the action_id/action_payload pairing is read this way — the other
    # ref props (check_action, swipe_action, …) have their own component-side
    # payload conventions and stay loose.
    loose =
      for p <- @ref_props -- contracted_props,
          id = node[p],
          is_binary(id),
          not reserved?(id) do
        {id, loose_constraint(p, node, type)}
      end

    # write_action is universal: _emitInput always sends {"value": ...}.
    guarded =
      case node["write_action"] do
        id when is_binary(id) and id != "" -> [{id, {:map, type, ["value"]}}]
        _ -> []
      end

    contracted ++ loose ++ guarded
  end

  defp reserved?(id), do: String.starts_with?(id, "__")

  defp loose_constraint("action_id", %{"action_payload" => ap}, type) do
    cond do
      is_map(ap) ->
        {:amap, type, Map.keys(ap)}

      is_binary(ap) and String.starts_with?(ap, "$") ->
        :unconstrained

      is_binary(ap) or is_number(ap) or is_boolean(ap) ->
        {:scalar, type, "the authored action_payload literal"}

      true ->
        :unconstrained
    end
  end

  defp loose_constraint(_prop, _node, _type), do: :unconstrained

  defp resolve_shape({:fields, _desc}, type, node) do
    case field_keys(node) do
      # CollectionForm carries the bound record's "id" alongside the fields
      # when editing (the renderer adds it so a collection_upsert can match) —
      # grounded in _collectionForm's submit: `record['id'] = rec['id']`.
      {:ok, keys} when type == "CollectionForm" -> {:fields, type, Enum.uniq(["id" | keys])}
      {:ok, keys} -> {:fields, type, keys}
      # fields bound to state — the keys aren't statically visible.
      :dynamic -> :unconstrained
    end
  end

  defp resolve_shape({:scalar, desc}, type, _node), do: {:scalar, type, desc}
  defp resolve_shape({:map, keys, _desc}, type, _node), do: {:map, type, keys}
  defp resolve_shape({:none, desc}, type, _node), do: {:none, type, desc}

  # Merged: the component spreads the authored payload map and adds its own
  # keys, so the contract is the union. An authored non-map (scalar or "$"
  # binding) lands under the component's own keys ({"id": <it>} on the Status
  # pair), which component_keys already covers. Modeled as :amap — bare reads
  # legal, union contributes to the cross-emitter allowed set, no shadow rule.
  defp resolve_shape({:merged, payload_props, base_keys}, type, node) do
    authored =
      payload_props
      |> Enum.map(&Map.get(node, &1))
      |> Enum.find(&(not is_nil(&1)))

    keys =
      case authored do
        %{} = m -> Enum.uniq(base_keys ++ Map.keys(m))
        _ -> base_keys
      end

    {:amap, type, keys}
  end

  defp field_keys(node) do
    case Map.get(node, "fields") do
      fields when is_list(fields) ->
        keys =
          for f <- fields, is_map(f) do
            case {f["key"], f["bind"]} do
              {k, _} when is_binary(k) and k != "" -> k
              {_, b} when is_binary(b) -> b |> String.split(".") |> List.last()
              _ -> nil
            end
          end

        {:ok, Enum.reject(keys, &is_nil/1)}

      _ ->
        :dynamic
    end
  end

  # ------------------------------------------------------------------
  # Pass 2 — validate the action's $action_payload reads against the union
  # of its constrained emitters.

  defp check_action(action_id, constraints, actions, label) do
    with false <- Enum.member?(constraints, :unconstrained),
         %{} = action <- Map.get(actions, action_id) do
      steps = flatten(action, actions, MapSet.new())
      reads = payload_reads(steps)

      dotted = for {:field, f} <- reads, uniq: true, do: f
      bare? = Enum.any?(reads, &(&1 == :bare))

      allowed =
        constraints
        |> Enum.flat_map(fn
          {:fields, _t, keys} -> keys
          {:map, _t, keys} -> keys
          {:amap, _t, keys} -> keys
          _ -> []
        end)
        |> Enum.uniq()

      # :amap (an authored payload map) allows a bare read — storing the whole
      # authored object is an ordinary pattern — unlike :map (a component's
      # fixed wrapper like write_action's {"value"}), where a bare read stores
      # the wrapper itself.
      bare_ok? =
        Enum.any?(constraints, fn
          {:scalar, _t, _d} -> true
          {:fields, _t, _k} -> true
          {:amap, _t, _k} -> true
          _ -> false
        end)

      none_only? = Enum.all?(constraints, &match?({:none, _, _}, &1))
      scalar_only? = allowed == [] and Enum.any?(constraints, &match?({:scalar, _, _}, &1))
      emitters_desc = describe(constraints)

      cond do
        none_only? and (dotted != [] or bare?) ->
          [
            "#{label}action '#{action_id}' reads $action_payload, but #{emitters_desc} fires " <>
              "it with NO payload — every read resolves empty. Bind the data it needs to " <>
              "$local/$state instead, or fire it from a surface that sends a payload."
          ]

        scalar_only? and dotted != [] ->
          [
            "#{label}action '#{action_id}' reads $action_payload.#{hd(dotted)}, but " <>
              "#{emitters_desc} sends the value ITSELF as the payload — a scalar has no " <>
              "fields, so this read is always nil (and nil compares as 0, which silently " <>
              "flips conditions). Either read bare $action_payload, or author the " <>
              "action_payload as a map whose keys match the reads " <>
              "(e.g. {\"#{hd(dotted)}\": ...})."
          ]

        true ->
          case Enum.reject(dotted, &(&1 in allowed)) do
            [] ->
              maybe_bare_error(action_id, bare?, bare_ok?, allowed, emitters_desc, label)

            unknown ->
              [
                "#{label}action '#{action_id}' reads $action_payload.#{hd(unknown)}, which " <>
                  "#{emitters_desc} never sends — the payload keys are: " <>
                  "#{Enum.join(allowed, ", ")}. Fix the read (or add/rename the field) so " <>
                  "the names match; a mismatched key resolves nil forever with no error."
              ]
          end
      end
    else
      _ -> []
    end
  end

  # Bare $action_payload as a value is legal for a fields map (store the whole
  # record) and for scalars — but against a fixed-key contract ({"value"} from
  # write_action, {id, label} from SlotPicker) it stores the wrapper map where
  # a value was meant.
  defp maybe_bare_error(action_id, true = _bare?, false = _bare_ok?, allowed, desc, label)
       when allowed != [] do
    [
      "#{label}action '#{action_id}' reads bare $action_payload, but #{desc} sends a map " <>
        "with keys {#{Enum.join(allowed, ", ")}} — storing the whole map where a value was " <>
        "meant. Read $action_payload.#{hd(allowed)}."
    ]
  end

  defp maybe_bare_error(_id, _bare?, _bare_ok?, _allowed, _desc, _label), do: []

  defp describe(constraints) do
    constraints
    |> Enum.map(fn
      {:fields, t, _} -> t
      {:scalar, t, _} -> t
      {:map, t, ["value"]} -> "#{t}'s write_action"
      {:map, t, _} -> t
      {:amap, t, _} -> t
      {:none, t, _} -> t
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.join("/")
    |> case do
      "" -> "the emitting component"
      s -> s
    end
  end

  # ------------------------------------------------------------------
  # The shadow-draft rule: a fields emitter submits field K as
  # $action_payload.K — an action that reads $local.K (or $local.draft_K)
  # while never reading the payload is reading a key the form never writes.

  defp shadow_draft_errors(action_id, component, keys, actions, label) do
    case Map.get(actions, action_id) do
      %{} = action ->
        steps = flatten(action, actions, MapSet.new())
        reads = payload_reads(steps)
        locals = local_reads(steps)
        bare? = Enum.any?(reads, &(&1 == :bare))
        dotted = for {:field, f} <- reads, do: f

        cond do
          # TIER 1 — the action reads NO payload at all. The form collects
          # fields and the action ignores every one of them: what the user
          # typed never arrives, however the action spells its inputs. This
          # is how build 420 shipped — end_walk read $local.walk_notes while
          # its FormCard emitted {"notes": ...}; the exact-name tier below
          # can't see a prefixed draft, but "zero payload reads on a submit
          # action" catches every spelling of the same bug.
          not bare? and dotted == [] ->
            hint =
              case Enum.filter(locals, fn l -> Enum.any?(keys, &String.ends_with?(l, &1)) end) do
                [] -> ""
                ls -> " (it reads $local.#{hd(ls)} — a draft key the form never writes)"
              end

            [
              "#{label}action '#{action_id}' is #{component}'s submit action but never reads " <>
                "$action_payload#{hint} — the submitted fields " <>
                "(#{Enum.join(keys, ", ")}) are all discarded. The form holds its OWN field " <>
                "state and submits it as the payload: read $action_payload.<key>."
            ]

          # TIER 2 — some payload is read, but a specific field is shadowed
          # by an exact-name (or draft_-prefixed) $local read.
          not bare? ->
            keys
            |> Enum.filter(fn k ->
              k not in dotted and (k in locals or "draft_#{k}" in locals)
            end)
            |> Enum.map(fn k ->
              "#{label}action '#{action_id}' reads $local.#{shadow_name(k, locals)} for field " <>
                "'#{k}', but #{component} submits its fields as the ACTION PAYLOAD — the form " <>
                "never writes that $local key, so what the user typed never arrives. Read " <>
                "$action_payload.#{k} instead."
            end)

          true ->
            []
        end

      _ ->
        []
    end
  end

  defp shadow_name(k, locals), do: if("draft_#{k}" in locals, do: "draft_#{k}", else: k)

  # ------------------------------------------------------------------
  # Action flattening — inline steps plus named references, cycle-safe.

  defp flatten(action, actions, seen) when is_map(action) do
    nested =
      case action do
        %{"type" => "sequence", "steps" => steps} when is_list(steps) ->
          Enum.flat_map(steps, &flatten_step(&1, actions, seen))

        %{"type" => "conditional"} = a ->
          Enum.flat_map(
            List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]),
            &flatten_step(&1, actions, seen)
          )

        %{"type" => "dispatch"} = a ->
          cases = if is_map(a["cases"]), do: Map.values(a["cases"]), else: []

          Enum.flat_map(cases ++ List.wrap(a["default"]), fn
            v when is_list(v) -> Enum.flat_map(v, &flatten_step(&1, actions, seen))
            v -> flatten_step(v, actions, seen)
          end)

        _ ->
          []
      end

    [action | nested]
  end

  defp flatten(_, _, _), do: []

  defp flatten_step(step, actions, seen) when is_binary(step) do
    if MapSet.member?(seen, step) do
      []
    else
      case Map.get(actions, step) do
        %{} = a -> flatten(a, actions, MapSet.put(seen, step))
        _ -> []
      end
    end
  end

  defp flatten_step(step, actions, seen) when is_map(step), do: flatten(step, actions, seen)
  defp flatten_step(_, _, _), do: []

  # ------------------------------------------------------------------
  # Read extraction: every $action_payload / $local token in any string value
  # of the flattened steps (payload references interpolate everywhere —
  # value_source, match_value, messages, templates).

  defp payload_reads(steps) do
    steps
    |> strings()
    |> Enum.flat_map(fn s ->
      Regex.scan(@payload_re, s)
      |> Enum.map(fn
        [_, field] -> {:field, field}
        [_] -> :bare
      end)
    end)
    |> Enum.uniq()
  end

  # WRITE positions don't count as reads: an action that CLEARS the form's
  # draft key ({"type":"clear_state","target":"$local.notes"}) is not reading
  # it, and counting it would fire the shadow rule on a perfectly wired form.
  @write_keys ~w(target clear_bind)

  defp local_reads(steps) do
    steps
    |> Enum.flat_map(&string_values(&1, :skip_writes))
    |> Enum.uniq()
    |> Enum.flat_map(fn s -> Regex.scan(@local_re, s) |> Enum.map(fn [_, k] -> k end) end)
    |> Enum.uniq()
  end

  defp strings(steps) do
    steps
    |> Enum.flat_map(&string_values(&1, :all))
    |> Enum.uniq()
  end

  defp string_values(v, _mode) when is_binary(v), do: [v]

  defp string_values(v, mode) when is_map(v) do
    v
    |> Enum.reject(fn {k, _} -> mode == :skip_writes and k in @write_keys end)
    |> Enum.flat_map(fn {_, val} -> string_values(val, mode) end)
  end

  defp string_values(v, mode) when is_list(v),
    do: Enum.flat_map(v, &string_values(&1, mode))

  defp string_values(_, _), do: []
end
