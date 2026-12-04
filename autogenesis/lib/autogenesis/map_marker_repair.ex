defmodule Autogenesis.MapMarkerRepair do
  @moduledoc """
  Build-time repair for Map markers that name a PLACE but carry no coordinates.
  A Map renders pins from `markers` records `{lat, lng/lon, label?}`. When the
  model has an address/venue/place field but no numeric coords (and we don't want
  it inventing them), this geocodes the place via Geoapify and bakes the coords
  in — so the map ships ready to render and needs zero runtime geocoding.

  Handles both `"markers":"$state.<collection>"` (fills the seeded rows) and an
  inline `"markers":[{...}]` array. Conservative and bounded:

    * only rows WITHOUT numeric coords AND WITH a recognizable place field are
      touched (rows with coords, or with no place text, are left — the renderer
      drops/notes truly unplaceable markers);
    * at most #{10} geocodes per build (shared budget), so a giant list can't fan
      out into a geocode storm;
    * every lookup is cached (Geoapify.geocode) and a miss simply leaves the row.

  No-op unless Geoapify is configured. Runs inside `AstRepair.repair_all`,
  wrapped in `safe`.
  """

  alias Autogenesis.Geoapify

  @place_keys ~w(address formatted_address location place venue addr street full_address)
  @max_geocodes 10

  def repair(ast) when is_map(ast) do
    if Geoapify.configured?() do
      keys = collect_state_sources(ast)
      {ast, budget} = fill_state_sources(ast, keys, @max_geocodes)
      fill_inline(ast, budget)
    else
      ast
    end
  end

  def repair(ast), do: ast

  # ====================================================================
  # COLLECT "$state.<key>" marker sources
  # ====================================================================

  defp collect_state_sources(ast) do
    Autogenesis.AstRoots.roots(ast)
    |> Enum.reduce(MapSet.new(), &collect/2)
  end

  defp collect(%{"type" => "Map", "markers" => "$state." <> key} = node, acc),
    do: collect_children(node, MapSet.put(acc, key))

  defp collect(node, acc) when is_map(node), do: collect_children(node, acc)
  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_other, acc), do: acc

  defp collect_children(node, acc), do: node |> Map.values() |> Enum.reduce(acc, &collect/2)

  # ====================================================================
  # FILL — state-backed collections
  # ====================================================================

  defp fill_state_sources(ast, keys, budget) do
    state = Map.get(ast, "state", %{})

    {state, budget} =
      Enum.reduce(keys, {state, budget}, fn key, {st, b} ->
        case Map.get(st, key) do
          rows when is_list(rows) ->
            {rows2, b2} = fill_rows(rows, b)
            {Map.put(st, key, rows2), b2}

          _ ->
            {st, b}
        end
      end)

    {Map.put(ast, "state", state), budget}
  end

  # ====================================================================
  # FILL — inline marker arrays on Map nodes
  # ====================================================================

  defp fill_inline(ast, budget) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        {new_screens, _b} =
          Enum.reduce(screens, {%{}, budget}, fn {k, root}, {acc, b} ->
            {r, b2} = walk_inline(root, b)
            {Map.put(acc, k, r), b2}
          end)

        Map.put(ast, "screens", new_screens)

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) ->
            {r, _b} = walk_inline(ui, budget)
            Map.put(ast, "ui", r)

          _ ->
            ast
        end
    end
  end

  defp walk_inline(%{"type" => "Map", "markers" => markers} = node, budget) when is_list(markers) do
    {markers2, b2} = fill_rows(markers, budget)
    walk_inline_children(Map.put(node, "markers", markers2), b2)
  end

  defp walk_inline(node, budget) when is_map(node), do: walk_inline_children(node, budget)

  defp walk_inline(list, budget) when is_list(list),
    do: Enum.map_reduce(list, budget, &walk_inline/2)

  defp walk_inline(other, budget), do: {other, budget}

  defp walk_inline_children(node, budget) do
    Enum.reduce(node, {node, budget}, fn {k, v}, {n, b} ->
      {v2, b2} = walk_inline(v, b)
      {Map.put(n, k, v2), b2}
    end)
  end

  # ====================================================================
  # ROW FILL
  # ====================================================================

  defp fill_rows(rows, budget) do
    Enum.map_reduce(rows, budget, fn row, b ->
      cond do
        b <= 0 -> {row, b}
        not is_map(row) -> {row, b}
        has_coords?(row) -> {row, b}
        true -> geocode_row(row, b)
      end
    end)
  end

  defp geocode_row(row, b) do
    case place_of(row) do
      nil ->
        {row, b}

      place ->
        case Geoapify.geocode(place) do
          {:ok, %{"lat" => lat, "lon" => lon}} ->
            {row |> Map.put("lat", lat) |> Map.put("lng", lon), b - 1}

          _ ->
            {row, b - 1}
        end
    end
  end

  defp has_coords?(m), do: is_number(m["lat"]) and (is_number(m["lng"]) or is_number(m["lon"]))

  defp place_of(m) do
    Enum.find_value(@place_keys, fn k ->
      case Map.get(m, k) do
        v when is_binary(v) -> if String.trim(v) != "", do: String.trim(v), else: nil
        _ -> nil
      end
    end)
  end
end
