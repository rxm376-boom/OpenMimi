defmodule Autogenesis.SavedSections.Fragment do
  @moduledoc """
  Captures an authored subtree and its reachable declarations. Collection
  rows and live state are never inputs. Native event mirrors rebind to the
  destination, while each installed collection, action and UI identity is new.
  """
  alias Autogenesis.{AstWalker, Builds.Draft, NodeIdentity}
  alias Autogenesis.AgentDrafts.{DeliveryProgram, NodeEdits}
  alias Autogenesis.SavedSections.References
  alias Autogenesis.AI.ContentPasses

  @tables %{
    "state" => "state",
    "derived_keys" => "state",
    "schemas" => "collection",
    "scopes" => "state",
    "actions" => "action",
    "local" => "local"
  }
  @unsafe_types ~w(navigate scroll_to fetch_data fetch_bundle llm_prompt open_url checkout void_order
    schedule_once start_timer stop_timer subscribe_notification emit_signal call_webhook http_request
    contact_member pay_member request_from_member share_to_member transfer page_edit secret_assign secret_reveal)
  @effects ~w(notify notify_contact notify_all)
  @platform_types ~w(Rsvp DatePoll PlaceVote Memories SessionPicker)
  @visibility ~w(hidden show visible_when hidden_when visible_roles)
  @max_bytes 262_144

  def capture(ast, ["audiences", "external" | path]) do
    case get_in(ast, ["audiences", "external"]) do
      %{} = fork -> capture(fork, path)
      _ -> {:error, "Choose a section on the current guest page."}
    end
  end

  def capture(ast, %{"path" => path, "nid" => nid}) when is_list(path) and is_binary(nid) do
    case Autogenesis.Builds.NodeLocation.at(ast, path) do
      {_, %{"nid" => ^nid}} -> capture(ast, path)
      _ -> {:error, "That section moved. Select it again to save."}
    end
  end

  def capture(ast, selector) when is_map(ast) do
    with {:ok, %{node: %{"type" => "Section"}, path: path}} <- locate(ast, selector) do
      # Resolve the source event's editable words before allocating fresh word
      # slots. Only page design is read, including staged copy supplied by the editor.
      source = ContentPasses.lower_content(ast, %{})
      node = get_in(source, NodeEdits.access(path))
      guards = ancestor_guards!(source, path)
      ties = mirror_keys(source)
      refs = closure(source, References.refs([node, guards]))
      related = data_only(refs, ties)
      companions = companion_controls(source, path, related)
      node = node |> append_companions(companions) |> enclose(guards)

      pointers =
        for name <- ~w(claims poll agenda),
            spec <- List.wrap(source[name]),
            is_map(spec),
            not MapSet.disjoint?(References.refs(spec), related),
            do: [name, spec]

      triggers = related_effects(source["triggers"], source, related)
      schedules = related_effects(source["scheduled_actions"], source, related)
      effects = References.refs([triggers, schedules, pointers])
      refs = closure(source, refs |> MapSet.union(References.refs(node)) |> MapSet.union(effects))

      tables =
        Map.new(@tables, fn {table, family} ->
          names =
            for {kind, key} <- refs,
                kind == family or (table == "scopes" and kind == "collection"),
                do: key

          {table, Map.take(source[table] || %{}, names)}
        end)

      check_refs!(source, refs)
      check_portable!([node, tables["actions"], triggers, schedules])

      # A local binding may be introduced by the UI with no declaration.
      locals = for {"local", key} <- refs, into: %{}, do: {key, clean_seed(tables["local"][key])}
      state = Map.new(tables["state"], fn {key, val} -> {key, clean_seed(val)} end)
      mirrors = Map.take(ties, Map.keys(state))

      if Enum.any?(Map.keys(mirrors), &Map.has_key?(tables["scopes"], &1)),
        do:
          unsupported(
            "The section gates an event-wide RSVP value. Use a section with its own scoped data."
          )

      settings = settings(tables["state"], mirrors, node)
      tables = tables |> Map.put("state", state) |> Map.put("local", locals)

      mounts =
        Enum.filter(source["on_mount"] || [], fn name -> Map.has_key?(tables["actions"], name) end)

      fragment = %{
        "node" => AstWalker.map_node(node, &Map.delete(&1, "nid")),
        "tables" => tables,
        "on_mount" => mounts,
        "mirrors" => mirrors,
        "pointers" => pointers,
        "triggers" => triggers,
        "scheduled_actions" => schedules,
        "settings" => settings,
        "delivery" =>
          DeliveryProgram.sends?(tables["actions"]) or
            Enum.any?(triggers ++ schedules, &delivers?(&1, tables["actions"]))
      }

      if byte_size(Jason.encode!(fragment)) <= @max_bytes,
        do: {:ok, fragment},
        else: {:error, "This section is too large to save."}
    else
      _ -> {:error, "Choose a Section in the event editor to save."}
    end
  catch
    {:unsupported, message} -> {:error, message}
  end

  @doc "Names already used by an event, including implicit editor bindings and forked surfaces."
  def reserved_names(ast) do
    [ast | Map.values(ast["audiences"] || %{})]
    |> Enum.flat_map(fn surface ->
      Enum.flat_map(@tables, fn {group, _} -> Map.keys(surface[group] || %{}) end)
    end)
    |> MapSet.new()
    |> MapSet.union(MapSet.new(References.refs(ast), fn {_family, key} -> key end))
  end

  def install(ast, fragment, args) when is_map(ast) and is_map(fragment) and is_map(args) do
    reserved = MapSet.union(reserved_names(ast), Map.get(args, :reserved_names, MapSet.new()))

    case args do
      %{"path" => ["audiences", "external" | path]} ->
        case get_in(ast, ["audiences", "external"]) do
          %{} = fork ->
            with {:ok, changed} <-
                   install_surface(fork, fragment, Map.put(args, "path", path), reserved),
                 do: {:ok, put_in(ast, ["audiences", "external"], changed)}

          _ ->
            {:error, "Choose an insertion point on the current guest page."}
        end

      _ ->
        install_surface(ast, fragment, args, reserved)
    end
  end

  defp install_surface(ast, fragment, args, reserved) do
    with {:ok, path} <- insert_path(ast, args),
         {:ok, settings} <- bind_settings(fragment["settings"], Map.get(args, "settings", %{})),
         enabled when is_boolean(enabled) <- Map.get(args, "enable_delivery", false),
         {:ok, tree, shared} <- bind_mirrors(ast, fragment["mirrors"]) do
      tables = fragment["tables"]
      mapping = allocate(tree, tables, shared, fragment["scheduled_actions"], reserved)
      node = fragment["node"] |> References.rewrite(mapping) |> NodeIdentity.stamp_subtree()

      {node, words, _} =
        ContentPasses.hoist_node(node, %{}, ContentPasses.next_word_index(tree), false)

      pointers =
        for [name, spec] <- fragment["pointers"], do: {name, References.rewrite(spec, mapping)}

      with {:ok, tree} <- Draft.insert_materialized_node(tree, path, node, args),
           {:ok, tree} <- Draft.merge_saved_pointers(tree, pointers) do
        merged =
          Enum.reduce(@tables, tree, fn {table, family}, acc ->
            declared =
              if table == "state", do: Map.merge(tables[table], settings), else: tables[table]

            entries =
              for {key, value} <- declared,
                  not (table == "state" and Map.has_key?(shared, key)),
                  into: %{} do
                renamed = mapping[{family, key}]
                value = if table == "actions" and not enabled, do: silence(value), else: value
                {renamed, References.rewrite(value, mapping)}
              end

            merge(acc, table, entries)
          end)

        merged = merge(merged, "state", words)
        mounts = Enum.map(fragment["on_mount"], &Map.fetch!(mapping, {"action", &1}))
        merged = append(merged, "on_mount", mounts)

        triggers =
          if enabled,
            do: fragment["triggers"],
            else: local_triggers(fragment["triggers"], tables["actions"])

        schedules =
          Enum.flat_map(fragment["scheduled_actions"], fn line ->
            if enabled or not delivers?(line, tables["actions"]) do
              rewritten = References.rewrite(line, mapping)

              [
                if(is_binary(line["id"]),
                  do: Map.put(rewritten, "id", mapping[{"schedule", line["id"]}]),
                  else: rewritten
                )
              ]
            else
              []
            end
          end)

        {:ok,
         merged
         |> append("triggers", References.rewrite(triggers, mapping))
         |> append("scheduled_actions", schedules)}
      end
    else
      error when is_tuple(error) -> error
      _ -> {:error, "Choose whether to enable notifications and schedules for this event."}
    end
  end

  defp locate(ast, selector) when is_list(selector) do
    case Autogenesis.Builds.NodeLocation.at(ast, selector) do
      {_, node} -> {:ok, %{node: node, path: selector}}
      _ -> {:error, :missing_node}
    end
  end

  defp locate(ast, selector), do: NodeEdits.locate(ast, selector)

  defp insert_path(_, %{"path" => path}) when is_list(path), do: {:ok, path}

  defp insert_path(ast, %{"anchor" => anchor} = args) do
    with {:ok, %{path: path, node: node}} <- locate(ast, anchor) do
      case Map.get(args, "placement", "after") do
        "inside" ->
          case node["children"] do
            nil -> {:ok, path ++ ["children", 0]}
            list when is_list(list) -> {:ok, path ++ ["children", length(list)]}
            _ -> {:error, "This block cannot hold a section."}
          end

        position ->
          case Draft.insertion_paths(ast, path, position) do
            {:ok, input, _} -> {:ok, input}
            _ -> {:error, "Choose a block beside which to add this section."}
          end
      end
    else
      _ -> {:error, "The selected insertion point is no longer on the page."}
    end
  end

  defp insert_path(_, _), do: {:error, "Choose an insertion point on the page."}

  # Collection queries are incoming edges: reading a list must bring its
  # loader even when the selected block doesn't dispatch it itself.
  defp closure(source, refs) do
    actions = source["actions"] || %{}

    expanded =
      Enum.reduce(refs, refs, fn {family, key}, acc ->
        spec =
          case family do
            "action" -> actions[key]
            "state" -> get_in(source, ["derived_keys", key])
            _ -> nil
          end

        acc = MapSet.union(acc, References.refs(spec))

        acc =
          if family in ["state", "collection"],
            do: MapSet.union(acc, References.refs(get_in(source, ["scopes", key]))),
            else: acc

        if family == "state" do
          Enum.reduce(actions, acc, fn
            {id, %{"type" => "collection_query", "target" => ^key}}, set ->
              MapSet.put(set, {"action", id})

            _, set ->
              set
          end)
        else
          acc
        end
      end)

    if MapSet.equal?(refs, expanded), do: refs, else: closure(source, expanded)
  end

  defp data_only(refs, mirrors),
    do:
      MapSet.filter(refs, fn {family, key} ->
        family in ["state", "collection"] and not Map.has_key?(mirrors, key)
      end)

  # A data-only trigger or clock remains part of the working section. Resolve
  # named calls before deciding if a step could send to another person.
  defp delivers?(term, actions, seen \\ MapSet.new()) do
    DeliveryProgram.sends?(term) or
      Enum.any?(References.refs(term), fn
        {"action", name} ->
          not MapSet.member?(seen, name) and
            delivers?(actions[name], actions, MapSet.put(seen, name))

        _ ->
          false
      end)
  end

  defp local_triggers(triggers, actions) do
    Enum.flat_map(triggers, fn
      %{"do" => steps} = line when is_list(steps) ->
        case Enum.reject(steps, &delivers?(%{"do" => [&1]}, actions)) do
          [] -> []
          local -> [Map.put(line, "do", local)]
        end

      line ->
        if delivers?(line, actions), do: [], else: [line]
    end)
  end

  defp related_effects(lines, source, related) do
    Enum.filter(lines || [], fn line ->
      expanded = closure(source, References.refs(line))
      not MapSet.disjoint?(expanded, related)
    end)
  end

  # When a host-only page contains controls that write this section's data
  # (receipt approval, the amount and deadline), carry those controls with the
  # section and preserve the page's enclosing access gate.
  defp companion_controls(source, source_path, related) do
    for {screen, %{"visible_when" => "$context.is_host", "children" => kids} = page} <-
          source["screens"] || %{},
        not List.starts_with?(source_path, ["screens", screen]),
        %{"type" => "Section"} = section <- kids,
        refs = References.refs(section),
        Enum.any?(refs, fn
          {"action", key} ->
            action = get_in(source, ["actions", key])

            is_map(action) and action["host_only"] == true and
              not MapSet.disjoint?(References.refs(action), related)

          _ ->
            false
        end),
        do: enclose(section, [Map.take(page, @visibility)])
  end

  # A section can inherit a host/guest visibility gate from a page or card.
  # Preserve each gate independently so a source parent's restrictions cannot
  # dissolve when the host installs it on a different surface.
  defp ancestor_guards!(tree, path) do
    Enum.flat_map(1..(length(path) - 1)//1, fn count ->
      case Autogenesis.Builds.NodeLocation.at(tree, Enum.take(path, count)) do
        {_, node} ->
          if node["type"] in ~w(List Match TabView Kanban Wizard SplitView) do
            unsupported(
              "This section depends on its surrounding #{node["type"]}. Select a section that includes that block."
            )
          end

          case Map.take(node, @visibility) do
            gate when map_size(gate) == 0 -> []
            gate -> [gate]
          end

        _ ->
          []
      end
    end)
  end

  defp enclose(node, guards) do
    Enum.reduce(Enum.reverse(guards), node, fn gate, child ->
      Map.merge(gate, %{"type" => "Flex", "direction" => "column", "children" => [child]})
    end)
  end

  defp append_companions(node, []), do: node

  defp append_companions(node, sections) do
    Map.update(node, "children", sections, &(&1 ++ sections))
  end

  defp check_refs!(source, refs) do
    Enum.each(refs, fn {family, key} ->
      defined =
        case family do
          "action" ->
            Map.has_key?(source["actions"] || %{}, key)

          "state" ->
            Map.has_key?(source["state"] || %{}, key) or
              Map.has_key?(source["derived_keys"] || %{}, key)

          "collection" ->
            Map.has_key?(source["schemas"] || %{}, key)

          "local" ->
            true
        end

      if not defined,
        do:
          unsupported("The section references #{family} “#{key}” without a portable declaration.")
    end)
  end

  defp check_portable!(%{} = m) do
    Enum.each(m, fn {field, value} ->
      if field == "collection" or field == "action_id" or
           String.ends_with?(field, ["_action", "_action_id"]) do
        if is_binary(value) and not Regex.match?(~r/^[A-Za-z_][A-Za-z0-9_]*$/, value),
          do:
            unsupported(
              "The section uses a dynamic or unsupported #{field}. Give it a declared name before saving."
            )
      end
    end)

    cond do
      m["type"] in @unsafe_types or m["type"] in @platform_types or Map.has_key?(m, "navigate_to") ->
        unsupported(
          "This section links to an event-specific capability (#{m["type"] || "navigation"}). Save a section with self-contained controls."
        )

      m["type"] in @effects ->
        for key <- ~w(to to_token email), recipient = m[key], recipient != nil do
          if not (is_binary(recipient) and
                    Regex.match?(~r/^\$(owner$|context\.|action_payload\.|item\.)/, recipient)),
             do:
               unsupported(
                 "Replace the fixed message recipient with a role or the acting participant before saving."
               )
        end

      true ->
        :ok
    end

    Enum.each(Map.values(m), &check_portable!/1)
  end

  defp check_portable!(list) when is_list(list), do: Enum.each(list, &check_portable!/1)
  defp check_portable!(_), do: :ok
  defp unsupported(message), do: throw({:unsupported, message})

  defp mirror_keys(ast) do
    AstWalker.reduce_nodes(ast, %{}, fn
      %{"type" => "Rsvp"} = node, acc ->
        Enum.reduce(node, acc, fn {prop, key}, mirrors ->
          if String.ends_with?(prop, "_target") and is_binary(key),
            do: Map.put(mirrors, key, prop),
            else: mirrors
        end)

      _, acc ->
        acc
    end)
  end

  defp bind_mirrors(ast, mirrors) do
    Enum.reduce_while(mirrors, {:ok, ast, %{}}, fn {source_key, prop}, {:ok, tree, bound} ->
      rsvps =
        AstWalker.reduce_nodes(tree, [], fn node, acc ->
          if node["type"] == "Rsvp", do: [node | acc], else: acc
        end)

      case Enum.find(rsvps, &is_binary(&1[prop])) || List.first(rsvps) do
        nil ->
          {:halt,
           {:error,
            "Add an RSVP block to the destination to supply #{String.replace_suffix(prop, "_target", "")}."}}

        node ->
          target = node[prop] || fresh_mirror(tree, prop)

          tree =
            AstWalker.map_ast(tree, fn n ->
              if n == node, do: Map.put(n, prop, target), else: n
            end)

          initial = if prop == "headcount_target", do: 0, else: %{}

          tree =
            Map.update(tree, "state", %{target => initial}, &Map.put_new(&1, target, initial))

          {:cont, {:ok, tree, Map.put(bound, source_key, target)}}
      end
    end)
  end

  defp fresh_mirror(tree, prop) do
    Stream.iterate(1, &(&1 + 1))
    |> Enum.find_value(fn i ->
      key = String.replace_suffix(prop, "_target", "") <> "_shared" <> Integer.to_string(i)
      if not Map.has_key?(tree["state"] || %{}, key), do: key
    end)
  end

  defp allocate(tree, tables, shared, schedules, reserved) do
    wanted = for {group, family} <- @tables, key <- Map.keys(tables[group]), do: {family, key}
    wanted = Enum.uniq(wanted ++ for(%{"id" => key} <- schedules, do: {"schedule", key}))

    taken = Enum.reduce(tree["scheduled_actions"] || [], reserved, &MapSet.put(&2, &1["id"]))

    # Removing a declaration from a draft doesn't delete the event's stored
    # rows. A fresh namespace prevents a later install from reviving those rows
    # even if no trace of their names remains in the current document.
    Stream.repeatedly(fn ->
      "s" <> Base.encode32(:crypto.strong_rand_bytes(10), case: :lower, padding: false) <> "_"
    end)
    |> Enum.find_value(fn prefix ->
      mapping =
        Map.new(wanted, fn {family, key} = slot ->
          name =
            if family == "state" and Map.has_key?(shared, key),
              do: shared[key],
              else: portable_name(prefix, key)

          {slot, name}
        end)

      if Enum.all?(mapping, fn {{family, k}, v} ->
           (family == "state" and Map.has_key?(shared, k)) or not MapSet.member?(taken, v)
         end),
         do: mapping
    end)
  end

  defp portable_name(prefix, key) when byte_size(prefix) + byte_size(key) <= 80, do: prefix <> key

  defp portable_name(prefix, key) do
    digest = :crypto.hash(:sha256, key) |> Base.encode16(case: :lower) |> binary_part(0, 12)
    prefix <> binary_part(key, 0, 80 - byte_size(prefix) - 13) <> "_" <> digest
  end

  defp settings(state, mirrors, node) do
    dates = AstWalker.reduce_nodes(%{"ui" => node}, MapSet.new(), fn
      %{"type" => "DatePicker", "bind" => "$state." <> key}, acc -> MapSet.put(acc, key)
      _, acc -> acc
    end)

    for {key, value} <- Enum.sort(state),
        not Map.has_key?(mirrors, key),
        type = if(MapSet.member?(dates, key), do: "date", else: setting_type(value)),
        type != nil,
        do: %{
          "key" => key,
          "label" => setting_label(key),
          "type" => type,
          "default" => clean_seed(value)
        }
  end

  defp setting_label(key) do
    key
    |> String.replace(~r/^(?:s[a-z2-7]{16}_)+/, "")
    |> String.replace("_", " ")
    |> String.capitalize()
  end

  defp setting_type(v) when is_boolean(v), do: "boolean"
  defp setting_type(v) when is_number(v), do: "number"

  defp setting_type(v) when is_binary(v),
    do: if(match?({:ok, _}, Date.from_iso8601(v)), do: "date", else: "text")

  defp setting_type(_), do: nil

  defp clean_seed(v) when is_list(v), do: []
  defp clean_seed(v) when is_map(v), do: %{}

  defp clean_seed(v) when is_binary(v),
    do: if(match?({:ok, _}, Date.from_iso8601(v)), do: v, else: "")

  defp clean_seed(v), do: v

  defp bind_settings(settings, values) when is_map(values) do
    types = Map.new(settings, &{&1["key"], &1["type"]})

    Enum.reduce_while(values, {:ok, %{}}, fn {k, v}, {:ok, acc} ->
      valid =
        case types[k] do
          "text" -> is_binary(v) and byte_size(v) <= 4096
          "date" -> v == "" or (is_binary(v) and match?({:ok, _}, Date.from_iso8601(v)))
          "number" -> is_number(v)
          "boolean" -> is_boolean(v)
          _ -> false
        end

      if valid,
        do: {:cont, {:ok, Map.put(acc, k, v)}},
        else: {:halt, {:error, "Invalid setting: #{k}."}}
    end)
  end

  defp bind_settings(_, _), do: {:error, "Supply settings as named values."}

  # A mixed sequence still records the payment or response. An explicit
  # send-only button gives feedback when delivery was left off at insertion.
  defp silence(%{"type" => type} = step) when type in @effects do
    step
    |> Map.take(~w(open_to host_only plan))
    |> Map.merge(%{
      "type" => "show_toast",
      "message" => "Notifications are turned off for this section."
    })
  end

  defp silence(%{"type" => "sequence", "steps" => steps} = sequence) when is_list(steps) do
    kept = Enum.reject(steps, fn step -> is_map(step) and step["type"] in @effects end)

    case kept do
      [] -> silence(Map.put(sequence, "type", "notify"))
      _ -> Map.put(sequence, "steps", Enum.map(kept, &silence/1))
    end
  end

  defp silence(%{} = m), do: Map.new(m, fn {k, v} -> {k, silence(v)} end)
  defp silence(l) when is_list(l), do: Enum.map(l, &silence/1)
  defp silence(v), do: v

  defp merge(tree, _, m) when map_size(m) == 0, do: tree
  defp merge(tree, key, m), do: Map.update(tree, key, m, &Map.merge(&1, m))
  defp append(tree, _, []), do: tree
  defp append(tree, key, list), do: Map.update(tree, key, list, &(&1 ++ list))
end
