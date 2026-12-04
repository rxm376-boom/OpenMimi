defmodule Autogenesis.Lots do
  @moduledoc """
  An auction's lots, read off the page the way the doctrine teaches an
  auction (AUCTION: a bid is accepted only when it beats `high_bid`): a state
  list the HOST adds rows to (a host-only `array_push`) whose new row
  carries `high_bid`. A lot is sold when its `status` is "sold".

  Read for Run it again (MANUAL-LIFECYCLE-AUDIT, Journey 51 – the copy of a
  benefit auction came back with no lots). The host picks: bring the unsold
  lots (the default), or start with none. A lot that comes along is the lot
  as the host posted it – its own words and opening bid, and every field the
  add sets to a fixed value (no bid, no bidder, open, unpaid) put back to
  that value. Anything a later act wrote beside it (who paid, how much) does
  not come along. Sold lots never do.

  No declaration: the shape is the one the platform already teaches, and a
  page with no such list has no lots.
  """

  @doc """
  `[%{source: key, fresh: %{field => value}, fields: [field]}]` – each lot
  list on the page, the fixed values its host add writes, and every field
  that add writes.
  """
  def specs(ast) when is_map(ast) do
    seeded = Map.get(ast, "state") || %{}

    (Map.get(ast, "actions") || %{})
    |> Map.values()
    |> Enum.flat_map(&pushes(&1, false))
    |> Enum.filter(fn {source, row} -> Map.has_key?(row, "high_bid") and is_list(Map.get(seeded, source, [])) end)
    |> Enum.map(fn {source, row} ->
      fresh = for {k, v} <- row, not binding?(v), into: %{}, do: {k, v}
      %{source: source, fresh: fresh, fields: Map.keys(row)}
    end)
    |> Enum.uniq_by(& &1.source)
  rescue
    _ -> []
  end

  def specs(_), do: []

  @doc "A lot that has sold."
  def sold?(row) when is_map(row), do: Map.get(row, "status") == "sold" or Map.get(row, "sold") == true
  def sold?(_), do: false

  @doc """
  A lot the host withdrew after it was paid for: it stays on the page as the
  record of whom to refund (MANUAL-LIFECYCLE-AUDIT F47) and never comes along
  to a copy.
  """
  def withdrawn?(row) when is_map(row), do: Map.get(row, "status") == "withdrawn"
  def withdrawn?(_), do: false

  # Brought along to a copy: neither sold nor withdrawn.
  defp carried?(row), do: is_map(row) and not sold?(row) and not withdrawn?(row)

  @doc "The lot as the host posted it: its own fields, the fixed ones put back."
  def reopen(row, %{fresh: fresh, fields: fields}) when is_map(row) do
    row |> Map.take(fields) |> Map.merge(fresh)
  end

  @doc "How many lots on `state` would come along: not sold, not withdrawn."
  def unsold_count(ast, state) when is_map(state) do
    ast
    |> specs()
    |> Enum.map(fn spec -> state |> Map.get(spec.source, []) |> List.wrap() |> Enum.count(&carried?/1) end)
    |> Enum.sum()
  end

  def unsold_count(_, _), do: 0

  @doc "`words` with each lot list down to its unsold lots, each as posted."
  def carry_unsold(words, ast) do
    Enum.reduce(specs(ast), words, fn spec, acc ->
      case Map.get(acc, spec.source) do
        rows when is_list(rows) ->
          kept = for r <- rows, carried?(r), do: reopen(r, spec)
          Map.put(acc, spec.source, kept)

        _ ->
          acc
      end
    end)
  end

  # Every host-gated array_push in an action, however deep in its steps.
  defp pushes(%{} = a, gated) do
    gated = gated or a["host_only"] == true or a["owner_only"] == true

    here =
      case a do
        %{"type" => "array_push", "target" => t, "value_source" => %{} = row} when gated and is_binary(t) ->
          [{t |> String.replace_prefix("$state.", "") |> String.split(".") |> hd(), row}]

        _ ->
          []
      end

    here ++ Enum.flat_map(Map.values(a), &pushes(&1, gated))
  end

  defp pushes(l, gated) when is_list(l), do: Enum.flat_map(l, &pushes(&1, gated))
  defp pushes(_, _), do: []

  defp binding?(v) when is_binary(v), do: String.starts_with?(v, "$")
  defp binding?(_), do: false
end
