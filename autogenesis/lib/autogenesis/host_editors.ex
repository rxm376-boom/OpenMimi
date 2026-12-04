defmodule Autogenesis.HostEditors do
  @moduledoc """
  CRUD-PLAN §4D — THE HOST EDITS HOST-DECIDED ROWS ON THE NORMAL PAGE.

  The audit's finding, in one line: content the host decides — schedule rows,
  checklist items, bookable slots, candidate dates — had no way to change on
  the page. Each component needed the model to author an add form, an edit
  form and a remove action, and 22 templates ended up add-only while 8 had no
  write at all. A per-page answer did not hold up, so this is a platform one.

  THE CONTRACT IS THIS TABLE. `@policies` names, per component type, where
  its rows live (the node prop holding a bare `$state.<key>` binding) and the
  row columns a host may write — each column either a fixed name or the value
  of the node prop that names it (Agenda's `title` prop names the title
  column). The renderer's host editor draws exactly these columns; the channel
  event `host_list_op` refuses any other. The renderer mirrors the table in
  `kHostListColumns` (`ast_renderer.dart`) and `host_editors_test.exs` holds
  the two to each other.

  WHAT IT WILL NOT TOUCH:
    * a source that is not a bare `$state.<key>` (a derived key, a nested
      path, a literal) — there is nothing honest to write to;
    * any column outside the policy, and any value that is not a short
      string, number or boolean;
    * rows by a client-supplied index — rows are addressed by `id`, scalar
      lists (DatePoll's candidate dates) by value.

  Host-gated at the channel. The write runs through the ordinary executor
  inside the per-build writer, so collection-backed lists get server stamps
  and page-state lists get the same array ops the page's own actions use.
  """

  @max_text 280

  @policies %{
    "Agenda" => %{
      source: "data_source",
      columns: [
        %{prop: "title", default: "title", kind: "text", label: "Title"},
        %{prop: "date_field", default: "date", kind: "datetime", label: "When"},
        %{prop: "subtitle", default: "subtitle", kind: "text", label: "Details"}
      ],
      defaults: %{}
    },
    "Checklist" => %{
      source: "data_source",
      columns: [%{prop: nil, default: "label", kind: "text", label: "Item"}],
      # Existing rows may name their text any of these (the renderer reads the
      # first present); an edit writes to whichever the row already uses.
      aliases: %{"label" => ~w(label title text name)},
      defaults: %{"done" => false}
    },
    "SlotBoard" => %{
      source: "data_source",
      # DAYS-AND-SLOTS-PLAN §B8: an optional When beside each slot, like the
      # schedule's – a timed slot is reminded before its own time.
      columns: [
        %{prop: "label_key", default: "label", kind: "text", label: "Slot"},
        %{prop: "at_key", default: "at", kind: "datetime", label: "When"}
      ],
      defaults_from: [{"available_key", "available", true}],
      defaults: %{}
    },
    # A seating plan's tables (WALK-LOG Journey 37): its name and how many
    # sit at it. Who sits where is the guests' (and the host's "seat
    # someone") – never a column here.
    "SeatingChart" => %{
      source: "data_source",
      columns: [
        %{prop: "label_field", default: "name", kind: "text", label: "Table"},
        %{prop: "capacity_field", default: "seats", kind: "number", label: "Seats"}
      ],
      defaults: %{}
    },
    "DatePoll" => %{
      source: "options",
      scalar: true,
      columns: [%{prop: nil, default: "value", kind: "date", label: "Date"}],
      defaults: %{}
    }
  }

  @doc "Component types that carry a host editor."
  def types, do: Map.keys(@policies)

  @doc "The policy for a node, or nil."
  def policy(%{"type" => type}), do: Map.get(@policies, type)
  def policy(_), do: nil

  @doc """
  The writable columns for THIS node: `[%{"key", "kind", "label"}]`, with
  prop-named columns resolved against the node.
  """
  def columns(node) do
    case policy(node) do
      %{columns: cols} ->
        Enum.map(cols, fn c ->
          key =
            case c.prop && node[c.prop] do
              k when is_binary(k) and k != "" -> k
              _ -> c.default
            end

          %{"key" => key, "kind" => c.kind, "label" => c.label}
        end)

      _ ->
        []
    end
  end

  @doc """
  The state key a node's rows live in, when it is a bare `$state.<key>` the
  page declared as state (never a derived key).
  """
  def source_key(ast, node) do
    with %{source: prop} <- policy(node),
         "$state." <> key <- node[prop],
         true <- key != "" and not String.contains?(key, "."),
         false <- Map.has_key?(Map.get(ast, "derived_keys") || %{}, key) do
      {:ok, key}
    else
      _ -> :error
    end
  end

  @doc "Find a node by its stamped nid anywhere in the document."
  def find_node(ast, nid) when is_binary(nid) and nid != "" do
    walk(ast, nid)
  end

  def find_node(_, _), do: nil

  defp walk(%{"nid" => nid} = node, nid), do: node

  defp walk(map, nid) when is_map(map) do
    Enum.find_value(Map.values(map), &walk(&1, nid))
  end

  defp walk(list, nid) when is_list(list), do: Enum.find_value(list, &walk(&1, nid))
  defp walk(_, _), do: nil

  @doc """
  Plan one host edit: `{:ok, plan}` or `{:error, message}`.

      op: "add"    fields: %{column => value}
      op: "update" id: row id, fields
      op: "remove" id: row id — or, on a scalar list, value: the entry

  The plan is DATA, never an executor action: a host's typed text that starts
  with "$" must not be read as a binding, so the write is applied directly by
  `apply_to_list/2` (page state) or row-by-row through `Collections`
  (collection-backed lists).
  """
  def plan(ast, node, op, params) when is_map(ast) and is_map(node) and is_map(params) do
    with %{} = pol <- policy(node) || {:error, "This block has no host editor."},
         {:ok, key} <- source_key(ast, node) |> or_error("This list can't be edited here."),
         {:ok, fields} <- clean_fields(node, pol, params["fields"], op),
         {:ok, target} <- target(op, pol, params) do
      {:ok,
       %{
         key: key,
         op: op,
         scalar: Map.get(pol, :scalar, false),
         collection: collection?(ast, key),
         fields: fields,
         target: target,
         defaults: row_defaults(pol, node),
         # Chosen once, so a row added in Make it yours keeps the id the
         # host's next change to it names when the op is replayed on Save.
         row_id: if(op == "add", do: Ecto.UUID.generate())
       }}
    end
  end

  def plan(_, _, _, _), do: {:error, "Bad request."}

  defp or_error({:ok, _} = ok, _msg), do: ok
  defp or_error(_, msg), do: {:error, msg}

  defp target("add", _pol, _params), do: {:ok, nil}

  # A scalar list has no identity to change in place: remove and add.
  defp target("update", %{scalar: true}, _), do: {:error, "Remove the date and add the new one."}
  defp target(_op, %{scalar: true}, %{"value" => v}) when is_binary(v) and v != "", do: {:ok, v}
  defp target(_op, %{scalar: true}, _), do: {:error, "Which one?"}
  defp target(op, _pol, %{"id" => id}) when op in ~w(update remove) and is_binary(id) and id != "", do: {:ok, id}
  defp target(op, _pol, _) when op in ~w(update remove), do: {:error, "Which one?"}
  defp target(_op, _pol, _), do: {:error, "Unknown edit."}

  # ---- fields ------------------------------------------------------------

  defp clean_fields(_node, _pol, _fields, "remove"), do: {:ok, %{}}

  defp clean_fields(node, pol, fields, _op) when is_map(fields) and map_size(fields) > 0 do
    allowed = allowed_keys(node, pol)

    cleaned =
      for {k, v} <- fields, k in allowed, (c = clean_value(v)) != :error, into: %{}, do: {k, c}

    cond do
      map_size(cleaned) < map_size(fields) -> {:error, "That field can't be edited here."}
      true -> {:ok, cleaned}
    end
  end

  defp clean_fields(_node, _pol, _fields, _op), do: {:error, "Nothing to save."}

  defp allowed_keys(node, pol) do
    base = node |> columns() |> Enum.map(& &1["key"])
    aliases = pol |> Map.get(:aliases, %{}) |> Map.values() |> List.flatten()
    Enum.uniq(base ++ aliases)
  end

  defp clean_value(v) when is_binary(v) do
    t = String.trim(v)
    if String.length(t) > @max_text, do: String.slice(t, 0, @max_text), else: t
  end

  defp clean_value(v) when is_number(v) or is_boolean(v), do: v
  defp clean_value(_), do: :error

  # ---- applying ----------------------------------------------------------

  @doc """
  Apply a page-state plan to the stored list. Pure: `{:ok, new_list}` or
  `{:error, message}`.
  """
  def apply_to_list(list, %{scalar: true, op: "add", fields: fields}) do
    case Map.values(fields) do
      # The one scalar list is a DatePoll's candidates, so a value must be one
      # the poll can hold: a day, or (MULTIDAY-PLAN §5) a "first/last" range –
      # the same reader the validator and the lock-in use. Anything else
      # would sit in the list and never render.
      [v] when is_binary(v) and v != "" ->
        case Autogenesis.ComponentReference.date_poll_option(v) do
          {:ok, _} -> if v in list, do: {:ok, list}, else: {:ok, list ++ [v]}
          {:error, why} -> {:error, why}
        end

      _ ->
        {:error, "Nothing to add."}
    end
  end

  def apply_to_list(list, %{scalar: true, op: "remove", target: v}),
    do: {:ok, Enum.reject(list, &(&1 == v))}

  def apply_to_list(list, %{op: "add", fields: fields, defaults: defaults} = plan) do
    id = Map.get(plan, :row_id) || Ecto.UUID.generate()

    # Replaying an add that already landed (a second Save of the same op)
    # changes nothing.
    if Enum.any?(list, &row_id?(&1, id)) do
      {:ok, list}
    else
      row = defaults |> Map.merge(fields) |> Map.put("id", id)
      {:ok, list ++ [row]}
    end
  end

  def apply_to_list(list, %{op: "update", target: id, fields: fields}) do
    if Enum.any?(list, &row_id?(&1, id)) do
      {:ok, Enum.map(list, fn r -> if row_id?(r, id), do: Map.merge(r, fields), else: r end)}
    else
      {:error, "That one is gone – it may have just been removed."}
    end
  end

  def apply_to_list(list, %{op: "remove", target: id}),
    do: {:ok, Enum.reject(list, &row_id?(&1, id))}

  def apply_to_list(_list, _plan), do: {:error, "Unknown edit."}

  defp row_id?(r, id), do: is_map(r) and to_string(Map.get(r, "id")) == to_string(id)

  @doc "The new row for a collection-backed add (Collections stamps the rest)."
  def new_row(%{fields: fields, defaults: defaults} = plan),
    do: defaults |> Map.merge(fields) |> Map.put("id", Map.get(plan, :row_id) || Ecto.UUID.generate())

  @doc """
  Write a plan for build `build_id` on `surface`: `{:ok, new_state}` or
  `{:error, message}`. A page-state list is rewritten inside the per-build
  writer; a collection-backed list is written row by row and its state key
  refreshed from the rows, the way the executor's own collection ops do.
  """
  def write(build_id, ast, surface, %{collection: true} = plan, user_id) do
    alias Autogenesis.Collections

    written =
      case plan.op do
        "add" ->
          Collections.insert(build_id, plan.key, Map.put(new_row(plan), "created_by", user_id), surface)

        "update" ->
          case Enum.find(Collections.list(build_id, plan.key, surface), &(to_string(&1["id"]) == plan.target)) do
            nil -> {:error, "That one is gone – it may have just been removed."}
            row -> Collections.update_records(build_id, plan.key, [Map.merge(row, plan.fields)], surface)
          end

        "remove" ->
          Collections.delete_by_ids(build_id, plan.key, [plan.target], surface)
      end

    case written do
      {:error, msg} when is_binary(msg) ->
        {:error, msg}

      {:error, _} ->
        {:error, "Couldn't save that."}

      _ ->
        rows = Collections.list(build_id, plan.key, surface)

        Autogenesis.Builds.StateServer.update_on(build_id, surface, fn stored ->
          ns = Map.put(base_state(stored, ast), plan.key, rows)
          {ns, ns}
        end)
    end
  end

  def write(build_id, ast, surface, plan, _user_id) do
    result =
      Autogenesis.Builds.StateServer.update_on(build_id, surface, fn stored ->
        base = base_state(stored, ast)

        list =
          case Map.get(base, plan.key) do
            l when is_list(l) -> l
            _ -> []
          end

        case apply_to_list(list, plan) do
          {:ok, next} ->
            ns = Map.put(base, plan.key, next)
            {ns, {:ok, ns}}

          {:error, _} = err ->
            {base, err}
        end
      end)

    case result do
      {:ok, {:ok, ns}} -> {:ok, ns}
      {:ok, {:error, _} = err} -> err
      _ -> {:error, "Couldn't save that."}
    end
  end

  # The stored state, or — first write ever — the page's baked seed.
  defp base_state(stored, _ast) when is_map(stored) and map_size(stored) > 0, do: stored
  defp base_state(_stored, ast), do: Map.get(ast, "state") || %{}

  defp row_defaults(pol, node) do
    from_props =
      for {prop, default_col, value} <- Map.get(pol, :defaults_from, []), into: %{} do
        col =
          case node[prop] do
            k when is_binary(k) and k != "" -> k
            _ -> default_col
          end

        {col, value}
      end

    Map.merge(Map.get(pol, :defaults, %{}), from_props)
  end

  # A list is collection-backed when the page loads it from a collection of
  # that name or declares a schema for it.
  @doc false
  def collection?(ast, key) do
    Map.has_key?(Map.get(ast, "schemas") || %{}, key) or
      Enum.any?(Map.values(Map.get(ast, "actions") || %{}), fn a ->
        is_map(a) and a["type"] == "collection_query" and a["collection"] == key
      end)
  end
end
