defmodule Autogenesis.AgentDrafts.DeliveryProgram do
  @moduledoc "Find the page behavior that can affect an outgoing notification."
  alias Autogenesis.AstWalker

  @tables ~w(actions state local derived_keys schemas)
  @delivery ~w(notify notify_contact notify_all subscribe_notification)
  @containers ~w(Page Section Flex Container Card)

  def sends?(%{"type" => type}) when type in @delivery, do: true
  def sends?(map) when is_map(map), do: Enum.any?(Map.values(map), &sends?/1)
  def sends?(list) when is_list(list), do: Enum.any?(list, &sends?/1)
  def sends?(_), do: false

  def project(tree) do
    tree =
      tree
      |> Map.drop(~w(theme suggested_reminders))
      |> AstWalker.map_ast(fn node ->
        node =
          Map.drop(node, ~w(nid treatment variant padding gap align size weight tone background))

        if node["type"] in ~w(Heading Text Overline), do: Map.delete(node, "content"), else: node
      end)

    if sends?(tree), do: protected_behavior(tree), else: :no_delivery
  end

  defp protected_behavior(tree) do
    # Triggers, schedules, mount actions, policies and widget-specific contracts
    # are always protected. Definitions are connected by action names, data keys,
    # bindings and control payloads, in both directions (readers and writers).
    definitions =
      for table <- @tables, {name, value} <- tree[table] || %{}, do: {{table, name}, value}

    screens = tree["screens"] || %{}
    names = MapSet.new(Map.keys(screens) ++ Enum.map(definitions, fn {{_, name}, _} -> name end))
    metadata = Map.drop(tree, @tables ++ ~w(screens ui))

    entries =
      Enum.map(definitions, fn {{_, name} = slot, value} ->
        {slot, value, MapSet.put(symbols(value, names), name), sends?(value)}
      end)

    expand(tree, entries, screens, metadata, names, symbols(metadata, names), 0)
  end

  # Protect the complete document for unusually deep chains.
  defp expand(tree, _, _, _, _, _, 32), do: tree

  defp expand(tree, entries, screens, metadata, names, needed, depth) do
    active =
      Enum.filter(entries, fn {_, _, refs, sends} ->
        sends or not MapSet.disjoint?(refs, needed)
      end)

    {selected, expanded} =
      Enum.reduce(screens, {%{}, needed}, fn {name, screen}, {kept, refs} ->
        case control(screen, names, needed) do
          nil ->
            {kept, refs}

          page ->
            {Map.put(kept, name, page),
             refs |> MapSet.put(name) |> MapSet.union(symbols(page, names))}
        end
      end)

    ui = control(tree["ui"], names, needed)

    expanded =
      Enum.reduce(active, MapSet.union(expanded, symbols(ui, names)), fn {_, _, refs, _}, acc ->
        MapSet.union(acc, refs)
      end)

    if MapSet.equal?(expanded, needed) do
      {metadata, selected, ui, Map.new(active, fn {slot, value, _, _} -> {slot, value} end)}
    else
      expand(tree, entries, screens, metadata, names, expanded, depth + 1)
    end
  end

  # Preserve the enclosing visibility rules and ordering of relevant controls.
  # Composite input widgets are indivisible. A sibling that operates solely on
  # its own data, such as a shift board beside a potluck form, is independent.
  defp control(%{"type" => type, "children" => children} = node, names, needed)
       when type in @containers and is_list(children) do
    own = Map.delete(node, "children")
    kept = children |> Enum.map(&control(&1, names, needed)) |> Enum.reject(&is_nil/1)
    if kept != [] or related?(own, names, needed), do: Map.put(own, "children", kept)
  end

  defp control(nil, _, _), do: nil
  defp control(node, names, needed), do: if(related?(node, names, needed), do: node)

  defp related?(node, names, needed),
    do: sends?(node) or not MapSet.disjoint?(symbols(node, names), needed)

  defp symbols(value, names), do: collect(value, names, MapSet.new())

  defp collect(value, names, acc) when is_binary(value) do
    if MapSet.member?(names, value) do
      MapSet.put(acc, value)
    else
      Regex.scan(~r/[A-Za-z_][A-Za-z_0-9]*/, value)
      |> Enum.reduce(acc, fn [word], set ->
        if MapSet.member?(names, word), do: MapSet.put(set, word), else: set
      end)
    end
  end

  defp collect(map, names, acc) when is_map(map),
    do: Enum.reduce(map, acc, fn {k, v}, set -> collect(v, names, collect(k, names, set)) end)

  defp collect(list, names, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect(&1, names, &2))

  defp collect(_, _, acc), do: acc
end
