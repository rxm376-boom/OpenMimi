defmodule Autogenesis.AgentDrafts.Insertions do
  @moduledoc "Compact handles for inserted recipe roots and the data their final design uses."
  alias Autogenesis.{AstIntegrityValidator, DataContract, Pointers}
  alias Autogenesis.AgentDrafts.{Compiler, NodeEdits}

  def attach(summary, _document, []), do: summary

  def attach(summary, document, insertions) do
    receipts =
      Enum.map(insertions, fn receipt ->
        tree = Compiler.surface(document, receipt["surface"])

        case NodeEdits.locate(tree, receipt["nid"]) do
          {:ok, entry} -> Map.merge(receipt, bindings(tree, entry))
          _ -> Map.merge(receipt, %{"present" => false, "seed_keys" => [], "collections" => []})
        end
      end)

    Map.put(summary, "insertions", receipts)
  end

  defp bindings(tree, %{node: node, screen: screen}) do
    actions = tree["actions"] || %{}
    reachable = AstIntegrityValidator.reachable_action_ids(%{"ui" => node}, actions)
    handlers = Map.take(actions, MapSet.to_list(reachable))
    # Start at design bindings only. Text labels do not establish data ownership.
    fragment = %{"nid" => node["nid"], "ui" => node, "actions" => handlers}
    # Native inputs and named action writes can bind a bare key as well.
    bare =
      Enum.filter(bare_names(fragment, &seed_property?/1), fn key ->
        Map.has_key?(tree["state"] || %{}, key) or Map.has_key?(tree["derived_keys"] || %{}, key)
      end)

    roots = Map.keys(DataContract.bindings(fragment)) ++ bare

    drawn = Pointers.drawn_keys(%{"ui" => roots, "derived_keys" => tree["derived_keys"] || %{}})

    loaded =
      for id <- tree["on_mount"] || [],
          %{"type" => "collection_query", "target" => target, "collection" => source} <- [
            actions[id]
          ],
          MapSet.member?(drawn, target),
          is_binary(source),
          do: source

    collections = Enum.sort(Enum.uniq(loaded ++ bare_names(fragment, &(&1 == "collection"))))

    seed_keys =
      (MapSet.to_list(drawn) ++ collections)
      |> Enum.filter(fn key ->
        match?({:ok, _}, NodeEdits.read(tree, %{"view" => "seed", "key" => key}))
      end)
      |> Enum.uniq()
      |> Enum.sort()

    %{
      "present" => true,
      "type" => node["type"],
      "screen" => screen,
      "seed_keys" => seed_keys,
      "collections" => collections
    }
  end

  defp seed_property?(key),
    do: key in ~w(bind source target) or String.ends_with?(key, ["_source", "_target"])

  defp bare_names(map, field?) when is_map(map) do
    Enum.flat_map(map, fn {key, value} ->
      if is_binary(value) and field?.(key), do: [value], else: bare_names(value, field?)
    end)
  end

  defp bare_names(list, field?) when is_list(list),
    do: Enum.flat_map(list, &bare_names(&1, field?))

  defp bare_names(_, _), do: []
end
