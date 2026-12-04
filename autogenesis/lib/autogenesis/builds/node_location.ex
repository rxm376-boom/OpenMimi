defmodule Autogenesis.Builds.NodeLocation do
  @moduledoc false
  alias Autogenesis.{AstWalker, ComponentReference}

  # A selected node has an actual document path. Only renderer-owned child
  # locations can be traversed; data, action maps and form specifications
  # never become editable UI nodes merely because they have a "type" key.
  def at(tree, ["audiences", "external" | path]),
    do: at(get_in(tree, ["audiences", "external"]), path)

  def at(%{"screens" => screens}, ["screens", screen | rest]) when is_map(screens),
    do: descend(screens[screen], rest, :root)

  def at(%{"ui" => root}, ["ui" | rest]), do: descend(root, rest, :root)
  def at(_, _), do: nil

  defp descend(%{"type" => _} = node, [], kind), do: {kind, node}

  defp descend(%{} = node, path, _) do
    Enum.find_value(AstWalker.child_entries(node), fn {steps, child} ->
      if List.starts_with?(path, steps) do
        kind =
          cond do
            is_integer(List.last(steps)) -> :indexed
            node["type"] == "Match" -> :branch
            true -> :single
          end

        descend(child, Enum.drop(path, length(steps)), kind)
      end
    end)
  end

  defp descend(_, _, _), do: nil

  # A list can be a legal drop target even when there is no child to find.
  def list?(ast, path) do
    case Enum.reverse(path) do
      [key, i, "tabs" | rest] when key in ["children", "content"] and is_integer(i) and i >= 0 ->
        with {_, %{"type" => "TabView", "tabs" => tabs}} when is_list(tabs) <-
               at(ast, Enum.reverse(rest)),
             tab when is_map(tab) <- Enum.at(tabs, i) do
          active =
            if is_nil(tab["children"]) and not is_nil(tab["content"]),
              do: "content",
              else: "children"

          key == active && is_list(tab[key] || [])
        else
          _ -> false
        end

      ["children" | rest] ->
        not is_nil(at(ast, Enum.reverse(rest)))

      [name, "slots" | rest] ->
        case at(ast, Enum.reverse(rest)) do
          {_, %{"type" => type}} -> name in ComponentReference.slots_for(type)
          _ -> false
        end

      [name, "cases" | rest] ->
        case at(ast, Enum.reverse(rest)) do
          {_, %{"type" => "Match", "cases" => cases}} when is_map(cases) -> is_list(cases[name])
          _ -> false
        end

      ["default" | rest] ->
        case at(ast, Enum.reverse(rest)) do
          {_, %{"type" => "Match", "default" => nodes}} -> is_list(nodes)
          _ -> false
        end

      _ ->
        false
    end
  end
end
