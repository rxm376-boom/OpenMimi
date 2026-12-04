defmodule Autogenesis.DeadFilterRepair do
  @moduledoc """
  Mechanical repair for the "dead filter" build: the model wires up a filter
  CONTROL (Select/SegmentedControl/RadioGroup bound to `$local.K`) and a
  `derived array_filter` that matches on `$local.K`, but then binds the actual
  browse view (List/Table/Calendar/Kanban) to the UNFILTERED collection — so the
  control moves but nothing on screen ever changes. Validation passes; the app is
  silently broken. (The couple-calendar "scope" filter bug.)

  When the intent is unambiguous we rebind the view(s) to the filtered derived:

    * view bound to the RAW collection  ("$state.events")        -> "$state.<F>"
    * view bound to a SORT of it        ("$state.upcoming")      -> a chained
      "<F>__sorted" = array_sort(source: F, key/order copied from that sort),
      so the filter applies WITHOUT losing the sort.

  Strictly conservative — every guard below must hold, else we leave the AST for
  fix_code rather than risk rewiring a deliberately-unfiltered view:

    * the filter's match_value is "$local.K" AND some control `bind`s $local.K
      (a real, user-driven filter — not a constant);
    * the filter derived is DEAD: no node's data_source renders it;
    * EXACTLY ONE such dead filter exists on that base collection (no guessing
      which filter a view wanted);
    * only List/Table/Calendar/Kanban/Timeline/Checklist views are rebound, and
      only when bound to the raw base or a direct array_sort of it.

  Idempotent (a second pass finds the filter rendered, so it no-ops). Runs inside
  `AstRepair.repair_all`, wrapped in `safe`.
  """

  # Browse views where a filter control is unambiguously meant to apply. Charts,
  # Sparklines and Stats are excluded — they often summarize the WHOLE set.
  @rebindable ~w(List Table Calendar Kanban Timeline Checklist)

  def repair(ast) when is_map(ast) do
    derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}
    roots = Autogenesis.AstRoots.roots(ast)

    {binds, rendered} = collect_binds_and_rendered(roots)
    sorts = collect_sorts(derived)
    actionable = actionable_filters(derived, binds, rendered)

    if map_size(actionable) == 0 do
      ast
    else
      {ast, chained} = rebind_roots(ast, roots, actionable, sorts)
      merge_chained(ast, chained)
    end
  end

  def repair(ast), do: ast

  # --------------------------------------------------------------------------
  # SCAN
  # --------------------------------------------------------------------------

  # {set of $local keys some control binds, set of state keys some view renders}
  defp collect_binds_and_rendered(roots) do
    Enum.reduce(roots, {MapSet.new(), MapSet.new()}, fn root, acc ->
      walk_scan(root, acc)
    end)
  end

  defp walk_scan(node, {binds, rendered}) when is_map(node) do
    binds =
      case node["bind"] do
        "$local." <> _ = b -> MapSet.put(binds, strip(b))
        _ -> binds
      end

    rendered =
      case node["data_source"] do
        "$state." <> _ = ds -> MapSet.put(rendered, strip(ds))
        _ -> rendered
      end

    node
    |> Map.values()
    |> Enum.reduce({binds, rendered}, fn v, a -> walk_scan(v, a) end)
  end

  defp walk_scan(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &walk_scan/2)

  defp walk_scan(_other, acc), do: acc

  # name => {base_source, key, order} for every array_sort derived.
  defp collect_sorts(derived) do
    derived
    |> Enum.flat_map(fn
      {name, %{"from" => "array_sort", "source" => src} = s} when is_binary(src) ->
        [{name, {src, s["key"] || s["sort_by"], s["order"] || "asc"}}]

      _ ->
        []
    end)
    |> Map.new()
  end

  # base_source => filter_name, ONLY for bases with exactly one dead, control-
  # driven array_filter.
  defp actionable_filters(derived, binds, rendered) do
    derived
    |> Enum.flat_map(fn
      {name, %{"from" => "array_filter", "source" => base, "match_value" => "$local." <> _ = mv}}
      when is_binary(base) ->
        cond do
          not MapSet.member?(binds, strip(mv)) -> []
          MapSet.member?(rendered, name) -> []
          true -> [{base, name}]
        end

      _ ->
        []
    end)
    |> Enum.group_by(fn {base, _} -> base end, fn {_, name} -> name end)
    |> Enum.flat_map(fn
      {base, [only]} -> [{base, only}]
      _ -> []
    end)
    |> Map.new()
  end

  # --------------------------------------------------------------------------
  # REBIND
  # --------------------------------------------------------------------------

  defp rebind_roots(ast, roots, actionable, sorts) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        {new_screens, chained} =
          Enum.reduce(screens, {%{}, %{}}, fn {name, node}, {acc, chained} ->
            {r, c2} = walk_rebind(node, actionable, sorts, chained)
            {Map.put(acc, name, r), c2}
          end)

        {Map.put(ast, "screens", new_screens), chained}

      _ ->
        {r, chained} = walk_rebind(List.first(roots) || %{}, actionable, sorts, %{})
        {Map.put(ast, "ui", r), chained}
    end
  end

  defp walk_rebind(node, actionable, sorts, chained) when is_map(node) do
    {node, chained} = maybe_rebind(node, actionable, sorts, chained)

    Enum.reduce(node, {node, chained}, fn {k, v}, {n, ch} ->
      {v2, ch2} = walk_rebind(v, actionable, sorts, ch)
      {Map.put(n, k, v2), ch2}
    end)
  end

  defp walk_rebind(list, actionable, sorts, chained) when is_list(list) do
    Enum.map_reduce(list, chained, fn item, ch -> walk_rebind(item, actionable, sorts, ch) end)
  end

  defp walk_rebind(other, _actionable, _sorts, chained), do: {other, chained}

  defp maybe_rebind(%{"type" => type, "data_source" => "$state." <> _ = ds} = node, actionable, sorts, chained)
       when type in @rebindable do
    src = strip(ds)

    cond do
      # bound to the raw collection -> point straight at the filtered derived
      Map.has_key?(actionable, src) ->
        {Map.put(node, "data_source", "$state.#{actionable[src]}"), chained}

      # bound to a SORT of an actionable base -> filter THEN sort
      true ->
        case Map.get(sorts, src) do
          {ssrc, key, order} ->
            case Map.get(actionable, ssrc) do
              nil ->
                {node, chained}

              filter_name ->
                new_name = "#{filter_name}__sorted"
                spec = sort_spec(filter_name, key, order)
                {Map.put(node, "data_source", "$state.#{new_name}"),
                 Map.put_new(chained, new_name, spec)}
            end

          _ ->
            {node, chained}
        end
    end
  end

  defp maybe_rebind(node, _actionable, _sorts, chained), do: {node, chained}

  defp sort_spec(filter_name, key, order) do
    %{"from" => "array_sort", "source" => filter_name}
    |> then(fn s -> if is_binary(key), do: Map.put(s, "key", key), else: s end)
    |> then(fn s -> if order in [nil, "asc"], do: s, else: Map.put(s, "order", order) end)
  end

  # --------------------------------------------------------------------------

  defp merge_chained(ast, chained) when map_size(chained) == 0, do: ast

  defp merge_chained(ast, chained) do
    derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}
    Map.put(ast, "derived_keys", Map.merge(chained, derived))
  end

  defp strip("$local." <> rest), do: rest
  defp strip("$state." <> rest), do: rest
  defp strip(other), do: other
end
