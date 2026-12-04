defmodule Autogenesis.AgentDrafts.Impacts do
  @moduledoc "Read-only review of live storage a proposed page stops exposing. Never loads guest rows into a tool result."
  import Ecto.Query
  alias Autogenesis.{Pointers, Repo}
  alias Autogenesis.AgentDrafts.Compiler
  alias Autogenesis.Sandbox.{CollectionRecord, Store}

  def list(nil, _, _, _), do: []

  def list(build, old, document, revision) do
    # A pointer whose block was removed is pruned at compile time. Compare
    # against that output, so deleting just its last renderer is reviewed too.
    {next, _} = Pointers.prune(document)

    for {surface, before} <- Compiler.surfaces(old),
        impact <- changes(build.id, surface, before, Compiler.surface(next, surface)),
        do: identify(impact, revision)
  end

  defp changes(id, surface, old, new) do
    namespace = if surface == "internal", do: "app_state", else: "app_state:" <> surface
    live = Store.get_raw(id, namespace, %{}) || %{}
    old_schemas = old["schemas"] || %{}
    new_schemas = new["schemas"] || %{}

    schema_changes =
      for {name, spec} <- old_schemas,
          fields = dropped_fields(spec, new_schemas[name]),
          is_nil(new_schemas[name]) or fields != [],
          count = rows(id, name, surface),
          count > 0,
          do: %{
            "kind" => "collection",
            "source" => name,
            "removed_fields" => fields,
            "records" => count
          }

    # Only real participant data counts, never boilerplate wording or unmodified seeds.
    no_longer_drawn = MapSet.difference(Pointers.drawn_keys(old), Pointers.drawn_keys(new))

    changed_state =
      for {name, seed} <- old["state"] || %{},
          not Map.has_key?(new["state"] || %{}, name) or MapSet.member?(no_longer_drawn, name),
          not String.starts_with?(name, "_c"),
          live[name] != seed,
          size = value_count(live[name]),
          size > 0,
          do: %{"kind" => "stored_state", "source" => name, "records" => size}

    new_pointers = Pointers.sources(new)

    pointer_changes =
      for {pointer, sources} <- Pointers.sources(old),
          source <- sources -- (new_pointers[pointer] || []),
          count = max(rows(id, source, surface), value_count(live[source])),
          count > 0,
          do: %{"kind" => "pointer", "pointer" => pointer, "source" => source, "records" => count}

    Enum.map(schema_changes ++ changed_state ++ pointer_changes, &Map.put(&1, "surface", surface))
  end

  defp dropped_fields(%{"fields" => old}, %{"fields" => new}) when is_map(old) and is_map(new),
    do: Enum.sort(Map.keys(old) -- Map.keys(new))

  defp dropped_fields(_, _), do: []

  defp rows(id, name, surface) do
    count =
      Repo.aggregate(
        from(r in CollectionRecord,
          where: r.build_id == ^id and r.surface == ^surface and r.collection == ^name
        ),
        :count
      )

    if count == 0 and surface == "internal" do
      case Store.get_raw(id, "collection:" <> name) do
        %{"items" => records} when is_list(records) -> length(records)
        _ -> 0
      end
    else
      count
    end
  end

  defp value_count(value) when is_list(value), do: length(value)
  defp value_count(value) when is_map(value), do: map_size(value)
  defp value_count(value) when value in [nil, "", 0, false], do: 0
  defp value_count(_), do: 1

  defp identify(impact, revision) do
    id =
      :crypto.hash(:sha256, :erlang.term_to_binary({revision, impact}, [:deterministic]))
      |> Base.url_encode64(padding: false)

    Map.put(impact, "id", id)
  end
end
