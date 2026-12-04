defmodule Autogenesis.AstRoots do
  @moduledoc """
  Shared helper for validators/walkers: returns the list of root UI nodes for an
  AST. Multi-screen apps store roots under "screens" (a name→node map); legacy
  single-root apps use "ui". Every validator that walks the UI tree must iterate
  ALL roots, or screens past the first go unchecked.
  """

  @doc "All root UI nodes: screens' values, or [ui] when there are no screens."
  def roots(ast) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.values(screens)

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> [ui]
          _ -> []
        end
    end
  end

  def roots(_), do: []

  @doc """
  Map every root through `fun` (a `{node, acc} -> {node, acc}` reducer),
  wherever the roots live – the write-side twin of `roots/1`. Returns
  `{ast, acc}`.
  """
  def map_reduce_roots(ast, acc, fun) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        {screens, acc} =
          Enum.reduce(screens, {%{}, acc}, fn {name, root}, {out, a} ->
            {root, a} = fun.(root, a)
            {Map.put(out, name, root), a}
          end)

        {Map.put(ast, "screens", screens), acc}

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) ->
            {ui, acc} = fun.(ui, acc)
            {Map.put(ast, "ui", ui), acc}

          _ ->
            {ast, acc}
        end
    end
  end

  def map_reduce_roots(ast, acc, _fun), do: {ast, acc}
end