defmodule Autogenesis.CollectionHydrationRepair do
  @moduledoc """
  Mechanical repair for the "empty until someone writes" build: the app declares
  a durable collection, binds a view to `$state.<name>`, and never runs a
  `collection_query` on mount — so nothing loads it.

  There is NO automatic hydration. `Builds.load_state` runs exactly the actions
  listed in `on_mount` and nothing else. These apps LOOK fine to their author
  because `collection_insert` mirrors the whole collection into `$state[name]`
  after a write and that state persists, so the first post makes the feed appear
  and it never appears broken again. What is actually broken:

    * a viewer who joins BEFORE anyone has written sees an empty view forever;
    * rows written out of band (CSV import, another surface, an automation)
      never reach `$state`;
    * `apply_auto_refresh` is a permanent no-op, because the `qspec:<name>` it
      replays is only ever written by a `collection_query` that has run.

  The `collections` macro already generates a `load_<name>` query per collection
  (`AstMacros.expand_one/2`); this repair is for the hand-rolled ASTs that skip
  the macro. Doctrine states the rule in two places (ai.ex "a view reads a
  collection with no on_mount collection_query -> add it") — it was simply never
  enforced.

  Unambiguous, and idempotent (a second pass finds the query on_mount, no-ops):

    * the collection must be WRITTEN by some action (collection_insert/update/
      upsert/delete/clear/move/react/…), so we only hydrate real collections and
      never invent one from a stray binding;
    * `$state.<name>` must actually be READ by a node (data_source /
      options_source / collection / items / source), so we don't add cost for a
      collection nothing renders;
    * if a `collection_query` action for that collection already exists but is
      merely missing from `on_mount`, the EXISTING action is added rather than a
      duplicate synthesized.

  Runs inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  # Action types that prove a name is a durable collection.
  @writers ~w(collection_insert collection_update collection_upsert collection_delete
              collection_clear collection_move collection_set_field collection_increment_field
              collection_decrement_field collection_toggle_field react transfer)

  # Node props whose value may bind a collection into a view.
  @source_props ~w(data_source options_source source items collection)

  def repair(ast) when is_map(ast) do
    actions = map_or_empty(ast["actions"])

    written = written_collections(actions)

    if written == [] do
      ast
    else
      rendered = rendered_names(ast)
      queried = queried_collections(actions, on_mount_list(ast))

      written
      |> Enum.filter(&(&1 in rendered and &1 not in queried))
      |> Enum.sort()
      |> Enum.reduce(ast, &hydrate(&2, &1, actions))
    end
  end

  def repair(ast), do: ast

  # ------------------------------------------------------------------

  defp hydrate(ast, name, actions) do
    # Prefer an existing query action over synthesizing a second one.
    case existing_query_id(actions, name) do
      nil ->
        id = "load_#{name}"

        ast
        |> put_action(id, %{
          "type" => "collection_query",
          "collection" => name,
          "target" => name
        })
        |> add_on_mount(id)
        |> seed_state(name)

      id ->
        ast |> add_on_mount(id) |> seed_state(name)
    end
  end

  defp written_collections(actions) do
    actions
    |> flatten_actions()
    |> Enum.filter(&(&1["type"] in @writers))
    |> Enum.map(& &1["collection"])
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  defp queried_collections(actions, on_mount) do
    mounted = MapSet.new(on_mount)

    actions
    |> Enum.filter(fn {id, _} -> MapSet.member?(mounted, id) end)
    |> Enum.flat_map(fn {_id, a} -> flatten_one(a) end)
    |> Enum.filter(&(&1["type"] == "collection_query"))
    |> Enum.map(& &1["collection"])
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  defp existing_query_id(actions, name) do
    Enum.find_value(actions, fn {id, a} ->
      if is_map(a) and a["type"] == "collection_query" and a["collection"] == name,
        do: id,
        else: nil
    end)
  end

  # Every `$state.<root>` referenced through a source-ish prop, plus bare
  # collection names on the components that take one (Guestbook, Reviews,
  # Waitlist, StickerWall, CollectionForm…) — then expanded TRANSITIVELY
  # through derived_keys sources. The workout-streak class of miss: the List
  # binds `$state.recent_workouts` (an array_top_n DERIVED key over
  # "workouts"), so the collection's own name never appears in a source prop,
  # this repair skipped it, and a viewer who joined before any write — or
  # after a CSV import / automation write / version restore — saw an empty
  # feed and a zero streak forever. A collection rendered THROUGH a derived
  # key is rendered; follow the chain (filter → top_n → count all count).
  defp rendered_names(ast) do
    direct =
      ast
      |> Autogenesis.AstRoots.roots()
      |> Enum.flat_map(&collect_sources/1)
      |> Enum.uniq()

    expand_through_derived(direct, derived_sources(ast))
  end

  # derived key -> the state roots its spec reads (source / lookup_source /
  # sources list). Strings only; anything else isn't a root name.
  defp derived_sources(ast) do
    case ast["derived_keys"] do
      derived when is_map(derived) ->
        Map.new(derived, fn {key, spec} ->
          srcs =
            if is_map(spec) do
              [spec["source"], spec["lookup_source"]] ++ List.wrap(spec["sources"])
            else
              []
            end

          {key, Enum.filter(srcs, &is_binary/1)}
        end)

      _ ->
        %{}
    end
  end

  # Fixpoint expansion: any rendered name that is a derived key also renders
  # that key's sources (a chain of derivations bottoms out at the real root).
  # Bounded by the derived-key count, so a cycle can't loop forever.
  defp expand_through_derived(names, derived_map) when map_size(derived_map) == 0, do: names

  defp expand_through_derived(names, derived_map) do
    expand_through_derived(MapSet.new(names), derived_map, map_size(derived_map) + 1)
    |> MapSet.to_list()
  end

  defp expand_through_derived(set, _derived_map, 0), do: set

  defp expand_through_derived(set, derived_map, budget) do
    grown =
      Enum.reduce(set, set, fn name, acc ->
        case Map.get(derived_map, name) do
          srcs when is_list(srcs) -> Enum.reduce(srcs, acc, &MapSet.put(&2, &1))
          _ -> acc
        end
      end)

    if MapSet.equal?(grown, set),
      do: set,
      else: expand_through_derived(grown, derived_map, budget - 1)
  end

  defp collect_sources(%{} = node) do
    here =
      @source_props
      |> Enum.flat_map(fn prop ->
        case Map.get(node, prop) do
          "$state." <> rest -> [rest |> String.split(".") |> List.first()]
          name when is_binary(name) -> if prop == "collection", do: [name], else: []
          _ -> []
        end
      end)

    here ++ Enum.flat_map(Map.values(node), &collect_sources/1)
  end

  defp collect_sources(list) when is_list(list), do: Enum.flat_map(list, &collect_sources/1)
  defp collect_sources(_), do: []

  # ------------------------------------------------------------------

  defp flatten_actions(actions), do: Enum.flat_map(actions, fn {_id, a} -> flatten_one(a) end)

  # Nested steps/branches count — a collection written only inside a sequence
  # is still a real collection.
  defp flatten_one(%{} = a) do
    nested =
      ~w(steps on_true on_false on_fire do)
      |> Enum.flat_map(fn k ->
        case Map.get(a, k) do
          l when is_list(l) -> Enum.flat_map(l, &flatten_one/1)
          _ -> []
        end
      end)

    [a | nested]
  end

  defp flatten_one(_), do: []

  defp put_action(ast, id, action) do
    a = map_or_empty(ast["actions"])
    Map.put(ast, "actions", Map.put_new(a, id, action))
  end

  defp add_on_mount(ast, id) do
    om = on_mount_list(ast)
    if id in om, do: ast, else: Map.put(ast, "on_mount", om ++ [id])
  end

  # The query overwrites this on mount, but a declared seed means the first
  # paint binds an empty list instead of nil (an EmptyState, not a blank).
  defp seed_state(ast, name) do
    state = map_or_empty(ast["state"])
    Map.put(ast, "state", Map.put_new(state, name, []))
  end

  defp on_mount_list(ast) do
    case Map.get(ast, "on_mount") do
      l when is_list(l) -> Enum.filter(l, &is_binary/1)
      _ -> []
    end
  end

  defp map_or_empty(m) when is_map(m), do: m
  defp map_or_empty(_), do: %{}
end
