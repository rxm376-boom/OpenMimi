defmodule Autogenesis.AgentDrafts.DefinitionReferences do
  @moduledoc "Direct authored dependencies and addressable use sites for a named draft definition."
  alias Autogenesis.{AstWalker, Pointers}
  alias Autogenesis.SavedSections.References
  alias Autogenesis.AgentDrafts.NodeEdits

  @maps %{"actions" => "action", "derived_keys" => "derivation", "schemas" => "schema"}
  @platform_readers %{
    "claims" => ["commitments", "coverage"],
    "agenda" => ["event agenda", "calendar export"],
    "poll" => ["event voting"],
    "pulse" => ["home event headline"]
  }

  def describe(tree, family, key, value, args) do
    target = {family, key}
    offset = Map.get(args, "offset", 0)
    limit = Map.get(args, "limit", 20)

    if is_integer(offset) and offset >= 0 and is_integer(limit) and limit in 1..40 do
      readers =
        tree
        |> locations()
        |> Enum.filter(fn {_location, refs} -> MapSet.member?(refs, target) end)
        |> Enum.map(&elem(&1, 0))

      dependencies =
        definition_names(tree, family, key, value)
        |> Enum.sort()
        |> Enum.map(fn {f, k} -> %{"family" => f, "key" => k} end)

      {:ok,
       %{
         "family" => family,
         "key" => key,
         "value" => value,
         "dependencies" => dependencies,
         "readers" => Enum.slice(readers, offset, limit),
         "total_readers" => length(readers),
         "next_offset" => if(offset + limit < length(readers), do: offset + limit),
         "platform_readers" => if(family == "pointer", do: @platform_readers[key], else: [])
       }}
    else
      {:error, :invalid_definition_selector}
    end
  end

  defp locations(tree) do
    nodes =
      for %{path: path, node: node} <- NodeEdits.entries(tree) do
        # Keep properties of this block, including tab labels, while letting each
        # rendered child report its own stable ID. Replacing a child with nil keeps indexes.
        props =
          Enum.reduce(AstWalker.child_entries(node), node, fn {child, _}, acc ->
            put_in(acc, NodeEdits.access(child), nil)
          end)

        refs = names(tree, props)
        # Editable text can be lowered into a platform-owned copy seed. Return the
        # actual displaying block when its text interpolates another state value.
        refs =
          Enum.reduce(refs, refs, fn
            {"seed", "_c" <> _ = copy}, found ->
              MapSet.union(found, names(tree, get_in(tree, ["state", copy])))

            _, found ->
              found
          end)

        {%{"path" => path, "nid" => node["nid"], "type" => node["type"]}, refs}
      end

    named =
      for {root, family} <- @maps,
          {key, value} <- tree[root] || %{} do
        {%{"path" => [root, key], "family" => family, "key" => key}, names(tree, value)}
      end

    hooks =
      for root <- ~w(on_mount triggers scheduled_actions),
          {item, i} <- Enum.with_index(tree[root] || []) do
        {%{"path" => [root, i]}, names(tree, %{root => item})}
      end

    pointers =
      for key <- Pointers.all(), Map.has_key?(tree, key) do
        {%{"path" => [key], "family" => "pointer", "key" => key},
         definition_names(tree, "pointer", key, tree[key])}
      end

    Enum.sort_by(nodes ++ named ++ hooks ++ pointers, fn {location, _} -> location["path"] end)
  end

  # Agenda, Claims and Poll fall back to the durable collection when their
  # projected state is empty. A declaration can depend on both at once.
  defp definition_names(tree, "pointer", key, term) when key in ~w(claims agenda poll) do
    sources = Map.get(Pointers.sources(%{key => term}), key, [])

    Enum.reduce(sources, names(tree, term), fn name, refs ->
      if Map.has_key?(tree["schemas"] || %{}, name),
        do: MapSet.put(refs, {"schema", name}),
        else: refs
    end)
  end

  defp definition_names(tree, _, _, term), do: names(tree, term)

  defp names(tree, term) do
    for {type, name} <- References.refs(term), into: MapSet.new() do
      family =
        case type do
          "collection" ->
            "schema"

          "state" ->
            cond do
              Map.has_key?(tree["derived_keys"] || %{}, name) -> "derivation"
              Map.has_key?(tree["state"] || %{}, name) -> "seed"
              Map.has_key?(tree["schemas"] || %{}, name) -> "schema"
              true -> "state"
            end

          other ->
            other
        end

      {family, name}
    end
  end
end
