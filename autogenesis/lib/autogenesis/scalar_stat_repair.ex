defmodule Autogenesis.ScalarStatRepair do
  @moduledoc """
  Mechanical repair: a StatCard / Stat "value" is a single number, but the model
  sometimes binds it straight to a COLLECTION/array (`"value":"$state.orders"`),
  which renders blank or `[object]`. When the bound key is provably list-typed —
  a collection_query target, a []-seeded state key, or a list-producing derived —
  we wrap it in an `array_count` derived (`<key>_count`) and repoint the value at
  that count. That's the obvious intent for a stat over a list, and it saves an
  fix_code round-trip.

  Conservative: only rewrites a bare `$state.<key>` whose key is KNOWN to be a list
  (scalar derived like array_count / array_sum are left alone, so a correct stat is
  never touched). Runs inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  # Derivation kinds that emit a LIST (not a scalar). array_count/sum/avg/min/max/
  # count_where/distinct_count/median are scalars and are intentionally excluded.
  @list_froms ~w(array_filter array_sort array_group_by array_group_count
                 array_group_agg array_time_bucket array_top_n array_paginate
                 array_cumulative array_histogram array_compute_field
                 array_lookup_field array_map_to
                 array_annotate_exists next_occurrence array_map_field)

  def repair(ast) when is_map(ast) do
    list_keys = list_typed_keys(ast)

    if MapSet.size(list_keys) == 0 do
      ast
    else
      {roots, needed} = walk_roots(ast, list_keys)

      ast =
        case Map.get(ast, "screens") do
          s when is_map(s) and map_size(s) > 0 -> Map.put(ast, "screens", roots)
          _ -> Map.put(ast, "ui", roots)
        end

      add_count_deriveds(ast, needed)
    end
  end

  def repair(ast), do: ast

  # ====================================================================
  # LIST-TYPED STATE KEYS
  # ====================================================================
  defp list_typed_keys(ast) do
    state_lists =
      ast
      |> Map.get("state", %{})
      |> Enum.flat_map(fn {k, v} -> if is_list(v), do: [k], else: [] end)
      |> MapSet.new()

    coll_targets =
      ast
      |> Map.get("actions", %{})
      |> Map.values()
      |> Enum.flat_map(fn
        %{"type" => "collection_query", "target" => t} when is_binary(t) -> [t]
        _ -> []
      end)
      |> MapSet.new()

    derived_lists =
      ast
      |> Map.get("derived_keys", %{})
      |> Enum.flat_map(fn
        {k, %{"from" => f}} when f in @list_froms -> [k]
        _ -> []
      end)
      |> MapSet.new()

    state_lists |> MapSet.union(coll_targets) |> MapSet.union(derived_lists)
  end

  # ====================================================================
  # WALK + REWRITE
  # ====================================================================
  defp walk_roots(ast, list_keys) do
    case Map.get(ast, "screens") do
      s when is_map(s) and map_size(s) > 0 ->
        Enum.reduce(s, {%{}, MapSet.new()}, fn {name, node}, {acc, needed} ->
          {r, n2} = walk(node, list_keys, needed)
          {Map.put(acc, name, r), n2}
        end)

      _ ->
        walk(Map.get(ast, "ui", %{}), list_keys, MapSet.new())
    end
  end

  defp walk(node, list_keys, needed) when is_map(node) do
    {node, needed} =
      case node do
        %{"type" => t, "value" => v} when t in ["StatCard", "Stat"] and is_binary(v) ->
          case array_key(v, list_keys) do
            nil -> {node, needed}
            k -> {Map.put(node, "value", "$state.#{k}_count"), MapSet.put(needed, k)}
          end

        # StatRow packs its stats into items[].value — same list-bound-to-a-stat
        # slip, one level down. Rewrite each item's value the same way.
        %{"type" => "StatRow", "items" => items} when is_list(items) ->
          {new_items, needed2} =
            Enum.map_reduce(items, needed, fn item, acc ->
              case item do
                %{"value" => v} when is_binary(v) ->
                  case array_key(v, list_keys) do
                    nil -> {item, acc}
                    k -> {Map.put(item, "value", "$state.#{k}_count"), MapSet.put(acc, k)}
                  end

                _ ->
                  {item, acc}
              end
            end)

          {Map.put(node, "items", new_items), needed2}

        _ ->
          {node, needed}
      end

    Enum.reduce(node, {node, needed}, fn {key, val}, {n, acc} ->
      {v2, acc2} = walk(val, list_keys, acc)
      {Map.put(n, key, v2), acc2}
    end)
  end

  defp walk(list, list_keys, needed) when is_list(list) do
    Enum.map_reduce(list, needed, fn item, acc -> walk(item, list_keys, acc) end)
  end

  defp walk(other, _list_keys, needed), do: {other, needed}

  # "$state.<key>" (bare, single segment) whose key is list-typed -> the key.
  defp array_key(v, list_keys) do
    case Regex.run(~r/^\$state\.([a-zA-Z_]\w*)$/, v) do
      [_, k] -> if MapSet.member?(list_keys, k), do: k, else: nil
      _ -> nil
    end
  end

  defp add_count_deriveds(ast, needed) do
    if MapSet.size(needed) == 0 do
      ast
    else
      derived = Map.get(ast, "derived_keys", %{})

      merged =
        Enum.reduce(needed, derived, fn k, acc ->
          ck = "#{k}_count"

          if Map.has_key?(acc, ck),
            do: acc,
            else: Map.put(acc, ck, %{"from" => "array_count", "source" => k})
        end)

      Map.put(ast, "derived_keys", merged)
    end
  end
end
