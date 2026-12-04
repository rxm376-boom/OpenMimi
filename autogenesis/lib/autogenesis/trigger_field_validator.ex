defmodule Autogenesis.TriggerFieldValidator do
  @moduledoc """
  Validates the `"triggers"` block's data-shape references. A `becomes` or `due`
  trigger names a `collection` and a record `field` it watches:

      {"collection":"tasks","field":"status","becomes":"done","do":[...]}
      {"due":{"collection":"tasks","field":"due_date","within_minutes":1440},"do":[...]}

  If the collection doesn't exist, or the watched field is never a field on that
  collection's records, the trigger can NEVER fire — the build looks fine but the
  automation is silently dead. We can't repair it (we don't know the intended
  field), so this routes to fix_code.

  Conservative, to never round-trip a CORRECT build:

    * The collection's record SHAPE is taken from its SEED rows in `state`
      (the model's own declared example records) UNIONED with every literal
      field name written to it anywhere (collection_* `update_payload` /
      `value_source` / `record` keys, `match_key`, and `field`). A field check
      only fires when that authoritative set is known (the collection is seeded
      with at least one example record). A collection seeded as `[]` (shape
      unknown at build time) is NOT field-checked.
    * The trigger's OWN selector is never treated as evidence the field exists
      (only `actions`, `scheduled_actions`, and each trigger's `do` body are
      scanned for real writes) — otherwise every trigger would self-certify.
    * `when` / `on_change` forms reference expressions/paths, not collection
      fields, so they're out of scope here.
  """

  def validate(ast) when is_map(ast) do
    case Map.get(ast, "triggers") do
      triggers when is_list(triggers) and triggers != [] ->
        {seeded, colls, write} = known(ast)

        errors =
          triggers
          |> Enum.flat_map(&check(&1, seeded, colls, write))
          |> Enum.uniq()

        if errors == [], do: :ok, else: {:error, errors}

      _ ->
        :ok
    end
  end

  def validate(_), do: :ok

  # --------------------------------------------------------------------------

  defp check(%{"becomes" => _, "collection" => c, "field" => f}, seeded, colls, write)
       when is_binary(c),
       do: field_check(c, f, "becomes", seeded, colls, write)

  defp check(%{"due" => %{"collection" => c, "field" => f}}, seeded, colls, write)
       when is_binary(c),
       do: field_check(c, f, "due", seeded, colls, write)

  # A `due` over a $state ARRAY (Sep 2026), which is how a TEMPLATE declares one
  # — a clone does not seed collections, so its rows are baked. known/1 already
  # reads every state key holding maps, so the same check covers it; only the
  # noun in the message changes.
  defp check(%{"due" => %{"source" => s, "field" => f}}, seeded, colls, write)
       when is_binary(s),
       do: field_check(s, f, "due", seeded, colls, write, "state array")

  defp check(_other, _seeded, _colls, _write), do: []

  defp field_check(c, f, form, seeded, colls, write, noun \\ "collection") do
    cond do
      not MapSet.member?(colls, c) ->
        [
          "trigger (#{form}) watches #{noun} '#{c}', which is never defined — " <>
            "no seeded state.#{c} and no collection_* action targets it. The trigger can never fire. " <>
            "Use a real one, or add the write that creates it."
        ]

      Map.has_key?(seeded, c) and is_binary(f) ->
        fields = MapSet.union(Map.get(seeded, c, MapSet.new()), Map.get(write, c, MapSet.new()))

        if MapSet.size(fields) > 0 and not MapSet.member?(fields, f) do
          [
            "trigger (#{form}) watches field '#{f}' on '#{c}', but no record of '#{c}' has that field " <>
              "(known fields: #{known_list(fields)}). Watch a field that exists on the records."
          ]
        else
          []
        end

      true ->
        []
    end
  end

  # --------------------------------------------------------------------------
  # KNOWN COLLECTIONS & RECORD FIELDS
  # --------------------------------------------------------------------------

  # {seeded: %{coll => MapSet(fields from example rows)},
  #  colls:  MapSet(every collection name we can resolve),
  #  write:  %{coll => MapSet(fields written by real collection_* actions)}}
  defp known(ast) do
    state = if is_map(ast["state"]), do: ast["state"], else: %{}

    seeded =
      state
      |> Enum.flat_map(fn
        {k, v} when is_list(v) ->
          keys =
            v
            |> Enum.filter(&is_map/1)
            |> Enum.flat_map(&Map.keys/1)
            |> MapSet.new()

          if MapSet.size(keys) > 0, do: [{k, keys}], else: []

        _ ->
          []
      end)
      |> Map.new()

    # A trigger may legitimately watch a DERIVATION rather than a raw collection.
    # "Notify when this computed flag flips" is the natural spelling for a
    # threshold, and the flag only exists on the derived rows:
    #
    #   derived_keys: {"watch_rows": {"from":"row_compute","source":"watches",
    #                   "fields":{"at_target":"$item.price <= $item.target"}}}
    #   triggers:     [{"collection":"watch_rows","field":"at_target","becomes":true, …}]
    #
    # Counting only seeded state and collection_* targets called that "never
    # defined" and advised pointing the trigger at a real collection — where the
    # field it needs does not exist. price-watch ships exactly this shape.
    derived =
      case Map.get(ast, "derived_keys") do
        m when is_map(m) -> m |> Map.keys() |> MapSet.new()
        _ -> MapSet.new()
      end

    list_state =
      state
      |> Enum.flat_map(fn {k, v} -> if is_list(v), do: [k], else: [] end)
      |> MapSet.new()
      |> MapSet.union(derived)

    # Scan ONLY real action bodies for collection writes — never the trigger
    # selectors themselves (each trigger's `do` body IS scanned, since those are
    # genuine actions whose field names are real).
    scan_roots =
      [Map.get(ast, "actions", %{}), Map.get(ast, "scheduled_actions", [])] ++
        (Map.get(ast, "triggers", [])
         |> Enum.flat_map(fn
           %{"do" => do_body} when not is_nil(do_body) -> [do_body]
           _ -> []
         end))

    {colls, write} =
      Enum.reduce(scan_roots, {list_state, %{}}, fn root, acc ->
        walk_collections(root, acc)
      end)

    {seeded, colls, write}
  end

  defp walk_collections(node, {colls, write}) when is_map(node) do
    {colls, write} =
      case node["collection"] do
        c when is_binary(c) ->
          fields =
            MapSet.new()
            |> add_map_keys(node["value_source"])
            |> add_map_keys(node["update_payload"])
            |> add_map_keys(node["record"])
            |> add_map_keys(node["value"])
            |> add_field(node["field"])
            |> add_field(node["match_key"])

          {MapSet.put(colls, c), Map.update(write, c, fields, &MapSet.union(&1, fields))}

        _ ->
          {colls, write}
      end

    node
    |> Map.values()
    |> Enum.reduce({colls, write}, fn v, acc -> walk_collections(v, acc) end)
  end

  defp walk_collections(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &walk_collections/2)

  defp walk_collections(_other, acc), do: acc

  defp add_map_keys(set, m) when is_map(m), do: MapSet.union(set, MapSet.new(Map.keys(m)))
  defp add_map_keys(set, _), do: set

  defp add_field(set, f) when is_binary(f), do: MapSet.put(set, f)
  defp add_field(set, _), do: set

  defp known_list(fields) do
    fields |> Enum.sort() |> Enum.take(20) |> Enum.map(&"\"#{&1}\"") |> Enum.join(", ")
  end
end
