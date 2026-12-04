defmodule Autogenesis.CalendarDateRepair do
  @moduledoc """
  Mechanical repair: a Calendar's `date_field` (default "date") names the record
  key holding each event's date. When the model binds the Calendar to a
  collection whose records use a DIFFERENT date key ("starts_at", "event_date",
  "when", …) and leaves `date_field` at the default — or sets it to a key that
  doesn't exist — every event fails to parse and the calendar renders empty. The
  renderer now surfaces those as "undated" rather than dropping them, but the
  right fix is to point `date_field` at the real key, which is unambiguous when
  exactly one date-ish key exists on the records.

  TWO WAYS the real key is knowable. When the data_source is a date-producing
  DERIVATION (recurring_dates / next_occurrence) the key is declared by the
  derivation's own `as` (default "occurrence_date") — no seed data required.
  Otherwise fall back to inspecting seeded records.

  Conservative: the record-inspection path only acts when the bound collection
  has SEEDED example records
  (so the record shape is known), the declared `date_field` is absent from them,
  and a recognizable date-ish key IS present. Otherwise it leaves the node alone
  (the undated bucket keeps it visible). Idempotent. Runs inside
  `AstRepair.repair_all`, wrapped in `safe`.
  """

  # Record key names that conventionally hold a date/time, in priority order.
  @date_keys ~w(date day datetime date_time start start_date start_time starts_at
                start_at when due due_date scheduled_at scheduled_for event_date
                event_time time timestamp on at)

  def repair(ast) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(ast, "screens", Map.new(screens, fn {k, root} -> {k, walk(root, ast)} end))

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", walk(ui, ast))
          _ -> ast
        end
    end
  end

  def repair(ast), do: ast

  # --------------------------------------------------------------------------

  defp walk(%{"type" => "Calendar"} = node, ast) do
    node = maybe_fix(node, ast)
    Map.new(node, fn {k, v} -> {k, walk(v, ast)} end)
  end

  defp walk(node, ast) when is_map(node), do: Map.new(node, fn {k, v} -> {k, walk(v, ast)} end)
  defp walk(list, ast) when is_list(list), do: Enum.map(list, &walk(&1, ast))
  defp walk(other, _ast), do: other

  defp maybe_fix(%{"data_source" => "$state." <> key} = node, ast) do
    declared = node["date_field"] || "date"
    fields = record_fields(ast, key)

    cond do
      # A DATE-PRODUCING DERIVATION knows its own output key, so this case needs
      # no seeded rows at all — which matters, because the apps that most want a
      # calendar are collection-backed and seed nothing. recurring_dates and
      # next_occurrence copy the source row through and add ONE key named by
      # `as` (default "occurrence_date"); the model has no way to know that name
      # — it appears in neither the component reference nor the prompt — so it
      # writes date_field:"date" and every event lands in the "Undated" bucket
      # with the real date sitting unread in the row. Deterministic to fix here.
      derived_date_key(ast, key, 0) not in [nil, declared] ->
        Map.put(node, "date_field", derived_date_key(ast, key, 0))

      MapSet.size(fields) == 0 ->
        node

      MapSet.member?(fields, declared) ->
        node

      true ->
        case pick_date_key(fields) do
          nil -> node
          pick when pick == declared -> node
          pick -> Map.put(node, "date_field", pick)
        end
    end
  end

  defp maybe_fix(node, _ast), do: node

  # Record field names for a data_source key: the seeded rows of the ultimate
  # base collection (following derived_keys' `source` chain — a Calendar bound to
  # a filtered/sorted view still describes the same records).
  defp record_fields(ast, key) do
    base = base_key(ast, key, 0)

    case get_in(ast, ["state", base]) do
      list when is_list(list) ->
        list
        |> Enum.filter(&is_map/1)
        |> Enum.flat_map(&Map.keys/1)
        |> MapSet.new()

      _ ->
        MapSet.new()
    end
  end

  defp base_key(_ast, key, depth) when depth > 6, do: key

  defp base_key(ast, key, depth) do
    state = Map.get(ast, "state", %{})

    cond do
      is_list(Map.get(state, key)) ->
        key

      true ->
        case get_in(ast, ["derived_keys", key, "source"]) do
          src when is_binary(src) -> base_key(ast, src, depth + 1)
          _ -> key
        end
    end
  end

  # Derivations that ADD a date key to each row. Walk the `source` chain the same
  # way base_key/3 does, so a Calendar bound to a sorted/filtered view of a
  # recurring_dates key still finds the key that view carries.
  @date_producing ~w(recurring_dates next_occurrence)

  defp derived_date_key(_ast, _key, depth) when depth > 6, do: nil

  defp derived_date_key(ast, key, depth) do
    case get_in(ast, ["derived_keys", key]) do
      %{"from" => from} = spec when from in @date_producing ->
        case spec["as"] do
          as when is_binary(as) and as != "" -> as
          _ -> "occurrence_date"
        end

      %{"source" => src} when is_binary(src) ->
        derived_date_key(ast, src, depth + 1)

      _ ->
        nil
    end
  end

  defp pick_date_key(fields) do
    lower = Map.new(fields, fn f -> {String.downcase(f), f} end)
    Enum.find_value(@date_keys, fn cand -> Map.get(lower, cand) end)
  end
end
