defmodule Autogenesis.AgentDrafts.Compiler do
  @moduledoc """
  Compiles editable, literal Mimi surface documents. None of these functions mounts
  a build, performs a data fetch, persists records, or asks a model for repairs.
  """
  alias Autogenesis.{
    AI,
    AstMacros,
    AstRepair,
    Audiences,
    CapabilityRegistry,
    DataContract,
    Headline,
    NodeIdentity,
    Templates,
    ValidatorSuite
  }

  alias Autogenesis.AI.ContentPasses
  alias Autogenesis.AgentDrafts.NodeEdits

  def restricted_actions, do: CapabilityRegistry.platform_only_actions()
  def restricted_topics, do: []

  @mount_reads ~w(collection_query collection_count fetch_data fetch_bundle)

  def blank(_title) do
    %{
      "initial_screen" => "home",
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "Text", "content" => "$context.event.title"},
            %{
              "type" => "Rsvp",
              "title" => "Can you make it?",
              "headcount_target" => "headcount",
              "show_list" => true
            }
          ]
        },
        "after" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "Section",
              "title" => "Memories",
              "children" => [%{"type" => "PhotoDrop"}]
            }
          ]
        }
      },
      "actions" => %{},
      "state" => %{"headcount" => 0}
    }
    |> canonical()
  end

  def from_template(template, title) do
    template["ast"]
    |> Templates.materialize_ast()
    |> Headline.adopt(title)
    |> Templates.clear_samples(template["samples"])
    |> ContentPasses.lower_content(%{})
  end

  def author_document(persisted, state_for) do
    Enum.reduce(surfaces(persisted), %{}, fn {name, tree}, acc ->
      current = state_for.(name)
      words = Map.new(Autogenesis.WordsEdit.host_words(tree, current))

      lowered =
        ContentPasses.lower_content(tree, current) |> Map.update!("state", &Map.merge(&1, words))

      Audiences.splice(acc, name, lowered)
    end)
  end

  def surfaces(doc), do: [{"internal", Audiences.base(doc)} | Map.to_list(Audiences.forks(doc))]
  def surface(doc, "internal"), do: Audiences.base(doc)
  def surface(doc, "external"), do: Audiences.forks(doc)["external"] || Audiences.base(doc)

  def outline(surface, offset, limit) do
    initial = surface["initial_screen"]

    blocks =
      NodeEdits.outline(surface)
      |> Enum.sort_by(fn entry ->
        {entry["screen"] != initial, not entry["sibling_anchor"], length(entry["path"]),
         entry["screen"], entry["path"]}
      end)

    %{
      "screens" => Map.keys(surface["screens"] || %{}),
      "initial_screen" => initial,
      "blocks" =>
        Enum.slice(blocks, offset, limit)
        |> Enum.map(&Map.take(&1, ~w(nid type label screen path sibling_anchor))),
      "total_blocks" => length(blocks),
      "next_offset" => if(offset + limit < length(blocks), do: offset + limit)
    }
  end

  def edit(doc, op) do
    with {:ok, updated, _inserted_nid} <- edit_with_receipt(doc, op), do: {:ok, updated}
  end

  def edit_with_receipt(doc, op) do
    name = Map.get(op, "surface", "internal")

    if name in ~w(internal external) do
      case edit_surface(surface(doc, name), op) do
        {:ok, tree, nid} -> {:ok, Audiences.splice(doc, name, tree), nid}
        {:ok, tree} -> {:ok, Audiences.splice(doc, name, tree), nil}
        error -> error
      end
    else
      {:error, :invalid_surface}
    end
  end

  defp edit_surface(old, %{"op" => "replace_surface", "document" => new}) when is_map(new) do
    with :ok <- raw_shape(new),
         :ok <- Autogenesis.ComponentProperties.check_document(new),
         [] <- policy_errors(new, old) do
      result =
        new
        |> canonical()
        |> then(&NodeIdentity.reassociate(old, &1, :authored))
        |> then(&DataContract.carry_schema_types(old, &1))

      {:ok, result}
    else
      [_ | _] = errors -> {:error, errors}
      error -> error
    end
  end

  defp edit_surface(tree, %{"op" => op} = command)
       when op in ~w(replace_node remove_node move_node set_seed) do
    with :ok <- Autogenesis.ComponentProperties.check_subtree(command["subtree"]),
         {:ok, updated} <- NodeEdits.edit(tree, command) do
      case policy_errors(updated, tree) do
        # Keep the inputs addressable for the next operation. Role hoisting
        # and other repairs must see the completed batch, since a replacement
        # can temporarily leave an action with no control.
        [] -> {:ok, NodeIdentity.stamp(updated)}
        errors -> {:error, errors}
      end
    else
      {:error, reason} when op == "set_seed" and reason in [:undeclared_seed, :reserved_seed] ->
        {:error,
         %{
           "code" => Atom.to_string(reason),
           "key" => if(is_binary(command["key"]), do: String.slice(command["key"], 0, 100)),
           "message" =>
             "Use a seed_keys name from the insert_recipe receipt for this surface. Inspect it with get_draft view=seed, or read the bound node with view=node."
         }}

      error ->
        error
    end
  end

  defp edit_surface(tree, %{"op" => op} = command) when op in ~w(set_definition remove_definition) do
    Autogenesis.AgentDrafts.Definitions.edit(tree, command)
  end

  defp edit_surface(tree, %{"op" => "patch_node", "nid" => nid, "props" => props})
       when is_map(props) do
    with {:ok, entry} <- NodeEdits.locate(tree, nid) do
      structural = case entry.node["type"] do
        "Match" -> ~w(cases default)
        "TabView" -> ~w(tabs)
        "SplitView" -> ~w(master detail)
        _ -> []
      end
      rejected = Enum.filter(~w(nid type children child slots template) ++ structural, &Map.has_key?(props, &1))
      if rejected == [] do
        with :ok <- Autogenesis.ComponentProperties.check_patch(entry.node, props) do
          {:ok, update_in(tree, NodeEdits.access(entry.path), &Map.merge(&1, props)) |> canonical()}
        end
      else
        {:error, %{"code" => "structural_properties", "rejected_properties" => rejected,
          "message" => "Read this nid with get_draft view=node, then use replace_node with the edited subtree and the same root nid."}}
      end
    end
  end

  defp edit_surface(tree, %{"op" => "insert_recipe", "anchor_nid" => nid, "recipe" => recipe} = cmd) do
    with {:ok, entry} <- NodeEdits.locate(tree, nid),
         {:ok, insertion, actual} <- Autogenesis.Builds.Draft.insertion_paths(tree, entry.path, Map.get(cmd, "position", "after")),
         {:ok, updated} <- Autogenesis.Builds.Draft.apply_node_op(tree, "insert", insertion, recipe, Map.take(cmd, ["inputs"])),
         %{"nid" => id} <- get_in(updated, NodeEdits.access(actual)) do
      {:ok, ContentPasses.lower_content(updated, %{}) |> canonical(), id}
    else
      {:error, :invalid_recipe_inputs} ->
        {:error, %{"code" => "invalid_recipe_inputs", "recipe" => recipe, "reference" => "recipe:" <> recipe}}
      _ -> {:error, :invalid_recipe_or_location}
    end
  end

  defp edit_surface(tree, %{"op" => "insert_block", "anchor_nid" => nid, "subtree" => %{"type" => type} = block} = cmd)
       when is_binary(type) do
    with :ok <- Autogenesis.ComponentProperties.check_subtree(block),
         {:ok, entry} <- NodeEdits.locate(tree, nid),
         {:ok, path, _actual} <- Autogenesis.Builds.Draft.insertion_paths(tree, entry.path, Map.get(cmd, "position", "after")),
         {:ok, updated} <- Autogenesis.Builds.Draft.insert_materialized_node(tree, path, block, %{}) do
      {:ok, canonical(updated)}
    else
      {:error, reason} when reason in [:missing_node, :bad_path] -> {:error, :missing_anchor}
      error -> error
    end
  end

  defp edit_surface(tree, %{"op" => "set_theme", "theme" => theme}) when is_map(theme),
    do: {:ok, canonical(Map.put(tree, "theme", theme))}

  defp edit_surface(_, _), do: {:error, :invalid_operation}

  @doc "Finish scoped edits after the whole ordered batch so an action can move between controls."
  def finalize_node_edits(old, updated, ops) do
    ops
    |> Enum.group_by(&Map.get(&1, "surface", "internal"), & &1["op"])
    |> Enum.reduce(updated, fn {name, operations}, doc ->
      cond do
        Enum.any?(operations, &(&1 in ["remove_node", "replace_node"])) ->
          full_replacement? = "replace_surface" in operations
          next = retire_unused(surface(old, name), surface(doc, name), full_replacement?)
          Audiences.splice(doc, name, canonical(next))

        Enum.any?(operations, &(&1 in ["set_seed", "move_node", "set_definition", "remove_definition"])) ->
          Audiences.splice(doc, name, canonical(surface(doc, name)))

        true ->
          doc
      end
    end)
  end

  defp retire_unused(before, next, full_replacement?) do
    old_actions = before["actions"] || %{}
    new_actions = next["actions"] || %{}
    baseline = Autogenesis.AstIntegrityValidator.reachable_action_ids(before, old_actions)
    final = Autogenesis.AstIntegrityValidator.reachable_action_ids(next, new_actions)

    retired =
      MapSet.difference(baseline, final)
      |> Enum.filter(&unchanged_action?(old_actions[&1], new_actions[&1], full_replacement?))

    next = if retired == [], do: next, else: Map.update!(next, "actions", &Map.drop(&1, retired))

    unused =
      Autogenesis.StateBindingValidator.unused_seed_keys(next) --
        Autogenesis.StateBindingValidator.unused_seed_keys(before)

    retired_seeds =
      Enum.filter(unused, fn key ->
        Map.fetch(before["state"] || %{}, key) == Map.fetch(next["state"] || %{}, key)
      end)

    if retired_seeds == [],
      do: next,
      else: Map.update!(next, "state", &Map.drop(&1, retired_seeds))
  end

  # Other operations in the batch may have run role hoisting while an action
  # temporarily had no controls. Preserve an explicit whole-document policy.
  defp unchanged_action?(old, new, full_replacement?) do
    old == new or
      (not full_replacement? and is_map(old) and is_map(new) and new["owner_only"] == true and
         Map.delete(new, "owner_only") == Map.delete(old, "owner_only"))
  end

  def canonical(ast), do: ast |> AstMacros.expand() |> AstRepair.repair_all()

  defp raw_shape(ast) do
    cond do
      Map.has_key?(ast, "audiences") ->
        {:error, :choose_surface}

      not (is_map(ast["ui"]) or (is_map(ast["screens"]) and map_size(ast["screens"]) > 0)) ->
        {:error, :missing_screens}

      not Enum.all?(~w(state actions local derived_keys), &is_map(Map.get(ast, &1, %{}))) ->
        {:error, :invalid_contract}

      not is_list(Map.get(ast, "on_mount", [])) ->
        {:error, :invalid_mount}

      true ->
        :ok
    end
  end

  # A built-in template may initialize native features when members open it.
  # Record the program before editing. A freeform document cannot grant itself
  # this exception, and changing the program invalidates it.
  def starter_mounts(doc) do
    for {surface, tree} <- surfaces(doc),
        Enum.any?(tree["on_mount"] || [], &(not read_mount?(get_in(tree, ["actions", &1])))),
        into: %{},
        do: {surface, mount_fingerprint(tree)}
  end

  defp mount_fingerprint(tree) do
    :crypto.hash(:sha256, :erlang.term_to_binary(mount_program(tree), [:deterministic]))
    |> Base.encode16(case: :lower)
  end

  # A button may introduce an independent action. Include all named actions
  # reachable from the startup program or its triggers, including transitive
  # dispatch/timer targets, while allowing unrelated button actions to change.
  defp mount_program(tree) do
    program = Map.take(tree, ~w(on_mount triggers derived_keys schemas scopes))
    actions = tree["actions"] || %{}
    ids = Autogenesis.AstIntegrityValidator.reachable_action_ids(program, actions)
    Map.put(program, "actions", Map.take(actions, MapSet.to_list(ids)))
  end

  def diagnostics(doc, base \\ %{}, starter_mounts \\ %{}) do
    Enum.flat_map(surfaces(doc), fn {name, tree} ->
      previous = if base == %{}, do: nil, else: surface(base, name)
      static = ValidatorSuite.flat(tree)
      baseline = if previous, do: ValidatorSuite.flat(previous), else: MapSet.new()

      errors =
        static
        |> MapSet.difference(baseline)
        |> Enum.sort()
        |> Enum.map(&%{"code" => "invalid_document", "message" => &1})

      policy = policy_errors(tree, previous, starter_mounts[name])
      Enum.map(policy ++ errors, &Map.put(&1, "surface", name))
    end)
  end

  def policy_errors(tree), do: policy_errors(tree, nil)

  defp policy_errors(tree, previous, starter_mount \\ nil) do
    forbidden = restricted_actions()

    type_errors =
      inspect_json(Map.delete(tree, "suggested_reminders"), [], fn m, path ->
        cond do
          m["type"] in ~w(checkout void_order) and not match?(["actions", _ | _], path) ->
            [%{"code" => "order_requires_buyer_action", "path" => path}]

          m["type"] == "checkout" and not match?("$local." <> _, m["cart"]) ->
            [%{"code" => "checkout_requires_buyers_local_cart", "path" => path}]

          m["type"] == "void_order" and m["own_only"] != true and not hosted_action?(tree, path) ->
            [%{"code" => "cancellation_requires_order_owner", "path" => path}]

          m["type"] in forbidden and original_at(previous, path) != m ->
            [%{"code" => "restricted_effect", "path" => path, "type" => m["type"]}]

          true ->
            []
        end
      end)

    original_starter? = is_binary(starter_mount) and starter_mount == mount_fingerprint(tree)

    mount_errors =
      for id <- List.wrap(tree["on_mount"]),
          not (is_binary(id) and is_map(get_in(tree, ["actions", id])) and
                 (read_mount?(get_in(tree, ["actions", id])) or
                    original_mount?(tree, previous, id) or original_starter?)),
          do: %{"code" => "mount_requires_read_action", "path" => ["on_mount"], "action" => id}

    ids =
      Autogenesis.AstWalker.reduce_nodes(tree, [], fn node, ids ->
        if node["nid"], do: [node["nid"] | ids], else: ids
      end)

    id_errors =
      if length(ids) != MapSet.size(MapSet.new(ids)),
        do: [%{"code" => "duplicate_node_id"}],
        else: []

    id_errors ++
      type_errors ++
      mount_errors ++
      automatic_orders(tree) ++
      reminder_errors(tree) ++
      Autogenesis.AgentEvents.DeclaredControls.errors(tree)
  end

  defp original_mount?(tree, %{} = previous, id) do
    id in List.wrap(previous["on_mount"]) and mount_program(tree) == mount_program(previous)
  end

  defp original_mount?(_, _, _), do: false

  defp original_at(value, []), do: value
  defp original_at(map, [key | rest]) when is_map(map), do: original_at(map[key], rest)

  defp original_at(list, [i | rest]) when is_list(list) and is_integer(i),
    do: original_at(Enum.at(list, i), rest)

  defp original_at(_, _), do: nil

  defp reminder_errors(tree) do
    items = Map.get(tree, "suggested_reminders", [])

    if is_list(items) and length(items) <= 20 and Enum.all?(items, &suggested_reminder?/1),
      do: [],
      else: [%{"code" => "invalid_suggested_reminders", "path" => ["suggested_reminders"]}]
  end

  defp suggested_reminder?(
         %{
           "id" => id,
           "action" => %{"type" => "notify", "message" => message} = a,
           "schedule" => %{} = schedule
         } = item
       ) do
    is_binary(id) and byte_size(id) in 1..100 and is_binary(message) and
      byte_size(message) in 1..1_000 and
      (is_nil(a["to"]) or is_binary(a["to"])) and Map.keys(a) -- ~w(type to message) == [] and
      (not Map.has_key?(item, "anchor_nid") or
         (is_binary(item["anchor_nid"]) and byte_size(item["anchor_nid"]) in 1..100)) and
      Map.keys(item) -- ~w(id action schedule anchor_nid) == [] and
      Map.keys(schedule) -- ~w(id action_id at_minute every_minutes only_if time_zone weekdays) ==
        [] and
      Enum.all?(
        Map.values(schedule),
        &(is_integer(&1) or is_binary(&1) or is_nil(&1) or
            (is_list(&1) and Enum.all?(&1, fn d -> is_integer(d) or is_binary(d) end)))
      )
  end

  defp suggested_reminder?(_), do: false

  defp hosted_action?(tree, ["actions", id | _]) do
    action = tree["actions"][id]
    action["host_only"] == true or action["owner_only"] == true
  end

  defp hosted_action?(_, _), do: false

  # A checkout may settle stock and issue a receipt to the actual buyer. Only
  # an explicit interaction may reach it. Include transitive named dispatches
  # and timers as well as inline actions when checking autonomous entry points.
  defp automatic_orders(tree) do
    actions = tree["actions"] || %{}
    order_names = for {id, a} <- actions, contains_order?(a), into: MapSet.new(), do: id

    case MapSet.size(order_names) do
      0 ->
        []

      _ ->
        reachable = order_callers(actions, order_names)
        entries = [tree["on_mount"], tree["triggers"], tree["scheduled_actions"]]

        timers =
          inspect_json(actions, [], fn node, _ ->
            if node["type"] == "start_timer", do: [node["action_id"]], else: []
          end)

        if references?(entries ++ timers, reachable),
          do: [
            %{
              "code" => "order_requires_buyer_action",
              "message" =>
                "Remove the timer, trigger or schedule that can run a checkout or cancellation."
            }
          ],
          else: []
    end
  end

  defp order_callers(actions, order_names) do
    ids = MapSet.new(Map.keys(actions))

    callers =
      Enum.reduce(actions, %{}, fn {caller, body}, acc ->
        body
        |> named_refs(ids)
        |> Enum.reduce(acc, fn target, graph ->
          Map.update(graph, target, [caller], &[caller | &1])
        end)
      end)

    reachable_callers(MapSet.to_list(order_names), callers, order_names)
  end

  defp reachable_callers([], _, seen), do: seen

  defp reachable_callers([node | rest], graph, seen) do
    fresh = Enum.reject(Map.get(graph, node, []), &MapSet.member?(seen, &1))
    reachable_callers(fresh ++ rest, graph, Enum.reduce(fresh, seen, &MapSet.put(&2, &1)))
  end

  defp named_refs(m, ids) when is_map(m), do: m |> Map.values() |> named_refs(ids)
  defp named_refs(l, ids) when is_list(l), do: Enum.flat_map(l, &named_refs(&1, ids))
  defp named_refs(v, ids) when is_binary(v), do: if(MapSet.member?(ids, v), do: [v], else: [])
  defp named_refs(_, _), do: []

  defp contains_order?(%{"type" => t}) when t in ~w(checkout void_order), do: true
  defp contains_order?(m) when is_map(m), do: Enum.any?(Map.values(m), &contains_order?/1)
  defp contains_order?(l) when is_list(l), do: Enum.any?(l, &contains_order?/1)
  defp contains_order?(_), do: false
  defp references?(v, known) when is_binary(v), do: MapSet.member?(known, v)
  defp references?(m, known) when is_map(m), do: Enum.any?(Map.values(m), &references?(&1, known))
  defp references?(l, known) when is_list(l), do: Enum.any?(l, &references?(&1, known))
  defp references?(_, _), do: false

  defp read_mount?(%{"type" => t}) when t in @mount_reads, do: true
  defp read_mount?(%{"type" => "update_state", "target" => "$local." <> _}), do: true

  defp read_mount?(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.all?(steps, &read_mount?/1)

  defp read_mount?(%{"type" => "conditional"} = action),
    do: Enum.all?(List.wrap(action["on_true"]) ++ List.wrap(action["on_false"]), &read_mount?/1)

  defp read_mount?(_), do: false

  defp inspect_json(map, path, f) when is_map(map),
    do:
      f.(map, Enum.reverse(path)) ++
        Enum.flat_map(map, fn {k, v} -> inspect_json(v, [k | path], f) end)

  defp inspect_json(list, path, f) when is_list(list),
    do:
      list |> Enum.with_index() |> Enum.flat_map(fn {v, i} -> inspect_json(v, [i | path], f) end)

  defp inspect_json(_, _, _), do: []

  # Reuse the live slot of an unchanged node/property, even after a reorder.
  # A changed or newly inserted value receives a fresh slot, so a live value at
  # the old slot cannot mask the newly accepted edit. No runtime row is erased.
  def for_storage(doc, old, state_for) do
    Enum.reduce(surfaces(doc), %{}, fn {name, tree}, acc ->
      prior = surface(old, name)
      previous_values = Map.merge(prior["state"] || %{}, state_for.(name))

      used =
        previous_values
        |> Map.keys()
        |> Enum.flat_map(fn key ->
          case Regex.run(~r/^_c(\d{1,12})$/, key) do
            [_, n] -> [String.to_integer(n)]
            _ -> []
          end
        end)

      next = AI.hoist_content(tree)
      previous = slot_sites(prior)

      {mapping, _} =
        next
        |> slot_sites()
        |> Enum.sort()
        |> Enum.reduce({%{}, Enum.max(used, fn -> -1 end) + 1}, fn {site, new_slot},
                                                                   {mapping, counter} ->
          old_slot = previous[site]

          if old_slot && previous_values[old_slot] == next["state"][new_slot] do
            {Map.put(mapping, new_slot, old_slot), counter}
          else
            {Map.put(mapping, new_slot, "_c#{counter}"), counter + 1}
          end
        end)

      values = Map.new(next["state"] || %{}, fn {k, v} -> {Map.get(mapping, k, k), v} end)
      next = Map.put(next, "state", values) |> translate_slots(mapping)
      Audiences.splice(acc, name, next)
    end)
  end

  defp slot_sites(tree) do
    # A typed descendant starts its own stable location. Slot content nested
    # in a non-node list or object uses its relative path on the owning node.
    walk_slots(Map.take(tree, ~w(screens ui)), nil, [], %{})
  end

  defp walk_slots(%{"nid" => id} = m, _, _, acc) when is_binary(id),
    do: walk_slot_map(m, id, [], acc)

  defp walk_slots(m, id, path, acc) when is_map(m), do: walk_slot_map(m, id, path, acc)

  defp walk_slots(list, id, path, acc) when is_list(list),
    do:
      list
      |> Enum.with_index()
      |> Enum.reduce(acc, fn {v, i}, a -> walk_slots(v, id, [i | path], a) end)

  defp walk_slots("$state._c" <> n, id, path, acc) when is_binary(id) do
    if Regex.match?(~r/^\d+$/, n), do: Map.put(acc, {id, path}, "_c" <> n), else: acc
  end

  defp walk_slots(_, _, _, acc), do: acc

  defp walk_slot_map(map, id, path, acc),
    do: Enum.reduce(map, acc, fn {k, v}, a -> walk_slots(v, id, [k | path], a) end)

  defp translate_slots(m, mapping) when is_map(m),
    do: Map.new(m, fn {k, v} -> {k, translate_slots(v, mapping)} end)

  defp translate_slots(l, mapping) when is_list(l), do: Enum.map(l, &translate_slots(&1, mapping))

  defp translate_slots("$state._c" <> n = text, mapping),
    do: if(key = mapping["_c" <> n], do: "$state." <> key, else: text)

  defp translate_slots(value, _), do: value
end
