defmodule Autogenesis.AgentDrafts.NodeEdits do
  @moduledoc "Read and restructure one authored surface by stable UI node ID. This layer never reads live event storage."
  alias Autogenesis.{AstWalker, Builds.Draft}

  def outline(tree) do
    for %{node: node, screen: screen, path: path} <- entries(tree) do
      label =
        Enum.find_value(~w(label title text heading content eyebrow subtitle), "", fn key ->
          case node[key] do
            text when is_binary(text) and text != "" -> String.slice(text, 0, 60)
            _ -> nil
          end
        end)

      %{
        "nid" => node["nid"],
        "type" => node["type"],
        "screen" => screen,
        "path" => path,
        "sibling_anchor" => path != ["ui"] and not match?(["screens", _], path),
        "label" => label
      }
    end
  end

  def read(tree, %{"view" => "node", "nid" => nid}) do
    with {:ok, entry} <- locate(tree, nid) do
      {:ok, %{"screen" => entry.screen, "path" => entry.path, "node" => entry.node}}
    end
  end

  def read(tree, %{"view" => "screen", "screen" => name}) when is_binary(name) do
    case Enum.find(roots(tree), fn {screen, _, _} -> screen == name end) do
      {^name, _, node} -> {:ok, %{"screen" => name, "node" => node}}
      nil -> {:error, :missing_screen}
    end
  end

  def read(tree, %{"view" => "seed", "key" => key}) do
    with {:ok, value} <- seed(tree, key), do: {:ok, %{"key" => key, "value" => value}}
  end

  def read(tree, %{"view" => "definition"} = args),
    do: Autogenesis.AgentDrafts.Definitions.read(tree, args)

  def read(_, _), do: {:error, :missing_selector}

  def edit(tree, %{"op" => "set_seed", "key" => key, "value" => value}) do
    with {:ok, _} <- seed(tree, key), do: {:ok, put_in(tree, ["state", key], value)}
  end

  def edit(tree, %{"op" => "replace_node", "nid" => nid, "subtree" => %{"type" => type} = node})
      when is_binary(type) and type != "" do
    with {:ok, entry} <- locate(tree, nid),
         true <- Map.get(node, "nid", nid) == nid do
      {:ok, put_in(tree, access(entry.path), Map.put(node, "nid", nid))}
    else
      false -> {:error, :replacement_nid_mismatch}
      error -> error
    end
  end

  def edit(tree, %{"op" => "remove_node", "nid" => nid}) do
    with {:ok, entry} <- movable(tree, nid) do
      case Autogenesis.Builds.NodeLocation.at(tree, entry.path) do
        {:single, _} ->
          Draft.apply_node_op(tree, "delete", entry.path, entry.node["type"], %{"nid" => nid})
        _ ->
          {_removed, remaining} = pop_in(tree, access(entry.path))
          {:ok, remaining}
      end
    end
  end

  def edit(tree, %{"op" => "move_node", "nid" => nid, "anchor_nid" => anchor} = op) do
    position = Map.get(op, "position", "after")

    with true <- position in ["before", "after"],
         {:ok, source} <- movable(tree, nid),
         {:destination, {:ok, dest}} <- {:destination, locate(tree, anchor)},
         false <- List.starts_with?(dest.path, source.path),
         {:ok, path, _actual} <- Draft.insertion_paths(tree, dest.path, position) do
      Draft.apply_node_op(tree, "move_node", source.path, source.node["type"], %{
        "to" => path,
        "nid" => nid
      })
    else
      false -> {:error, :invalid_position}
      true -> {:error, :move_cycle}
      {:destination, {:error, :missing_node}} -> {:error, :missing_anchor}
      {:destination, error} -> error
      {:error, :bad_path} -> {:error, :invalid_anchor}
      error -> error
    end
  end

  def edit(_, _), do: {:error, :invalid_operation}

  def locate(tree, nid) when is_binary(nid) and nid != "" do
    case Enum.filter(entries(tree), &(&1.node["nid"] == nid)) do
      [entry] -> {:ok, entry}
      [] -> {:error, :missing_node}
      _ -> {:error, :duplicate_node_id}
    end
  end

  def locate(_, _), do: {:error, :missing_node}

  defp movable(tree, nid) do
    case locate(tree, nid) do
      {:ok, %{path: ["ui"]}} -> {:error, :screen_root}
      {:ok, %{path: ["screens", _]}} -> {:error, :screen_root}
      result -> result
    end
  end

  defp seed(tree, key) when is_binary(key) and key != "" do
    cond do
      String.starts_with?(key, "$") or Regex.match?(~r/^_c\d+$/, key) -> {:error, :reserved_seed}
      Map.has_key?(tree["state"] || %{}, key) -> {:ok, tree["state"][key]}
      true -> {:error, :undeclared_seed}
    end
  end

  defp seed(_, _), do: {:error, :undeclared_seed}

  def entries(tree) do
    Enum.flat_map(roots(tree), fn {screen, path, node} -> walk(node, path, screen) end)
  end

  defp roots(%{"screens" => screens}) when is_map(screens) and map_size(screens) > 0 do
    for {name, node} <- screens, is_map(node), do: {name, ["screens", name], node}
  end

  defp roots(%{"ui" => node}) when is_map(node), do: [{"main", ["ui"], node}]
  defp roots(_), do: []

  defp walk(node, path, screen) do
    entry =
      if is_binary(node["type"]) and is_binary(node["nid"]),
        do: [%{node: node, path: path, screen: screen}],
        else: []

    entry ++
      Enum.flat_map(AstWalker.child_entries(node), fn {relative, child} ->
        walk(child, path ++ relative, screen)
      end)
  end

  def access(path),
    do:
      Enum.map(path, fn
        i when is_integer(i) -> Access.at!(i)
        k -> Access.key!(k)
      end)
end
