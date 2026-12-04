defmodule Autogenesis.DataContract do
  @moduledoc """
  Carry an event's data across a RENAME (DATA-PLAN §2).

  The prompt states a data contract for every evolve — "you may not rename,
  retype or drop a key that holds real data … a renamed key orphans every row
  and their data is gone" — and until now that contract was enforced by asking
  the model nicely. `ValidatorSuite.run/1` takes ONE tree; nothing in the
  pipeline compared the new tree against the old. One old-versus-new pass
  already existed for another concern (`NodeIdentity.reassociate/2` carries node
  ids across a re-emission); this is the second, and it is the one the guests
  notice.

  A DROP is already safe: `SeedMerge` preserves a live key the declaration no
  longer mentions, so its rows survive un-displayed. A RENAME is the loss —
  the rows sit under the old name while the page binds the new one, and the
  event reads as empty to everyone who opens it.

  WHY MIGRATE RATHER THAN REFUSE. A refusal here goes to fix_code, which
  spends a model call and a cold prefix teaching the builder to un-break
  working code; a false rejection is the most expensive defect class on this
  platform. Carrying the data is also simply the right answer: the host asked
  for a redesign and should get one, with their guests' work still in it.

  IT REFUSES TO GUESS, and the refusal matters more here than anywhere else in
  the codebase, because a WRONG pairing does not lose one list — it pours one
  list into another (a guest roster into a bring list). So a pairing is made
  only when it is UNAMBIGUOUS, by one of two routes:

    * A DECLARATION fingerprint the two share and nothing else does — the set
      of declared row ids for a skeleton list, or the declared value itself for
      a scalar. Two unrelated lists do not share four row ids.
    * A BINDING fingerprint: the set of NODE IDS that read the key. This is the
      route that covers a participation list, which is declared `[]` and so has
      nothing in its declaration to match on — but which is read by particular
      nodes, and `NodeIdentity.reassociate/2` carries a node's id across a
      re-emission, so "the same node now reads a differently-named key" is
      close to a signed confession. When the model rebuilds that part of the
      page from scratch the nids do not survive, the fingerprint does not
      match, and nothing is carried — which is the correct failure.

  There is deliberately NO one-in-one-out fallback. "Exactly one key left on
  each side" is arithmetic, not evidence: an evolve that drops a question list
  holding forty answers and adds an empty photo list satisfies it perfectly,
  and the result is forty answers poured into the photo list. Everything else —
  two dropped and two added with no fingerprint, a list against a scalar, a
  destination that already holds data — is left alone. Data under its old name
  is invisible and recoverable; a wrong pour is neither.
  """

  require Logger

  alias Autogenesis.Collections

  # ====================================================================
  # STATE KEYS
  # ====================================================================

  @doc """
  Carry live values across renamed state keys. Returns `{stored, renames}`
  where `renames` is a list of `{from, to}` actually applied.

  The source key is LEFT IN PLACE. The contract's own instruction is to leave
  a key declared and unused rather than delete it, and an un-displayed copy
  costs nothing next to the chance that the pairing was wrong.
  """
  def migrate_state(base_raw, new_raw, stored, bindings \\ {%{}, %{}})

  def migrate_state(base_raw, new_raw, stored, bindings)
      when is_map(base_raw) and is_map(new_raw) and is_map(stored) do
    renames = renames(base_raw, new_raw, stored, bindings)

    migrated =
      Enum.reduce(renames, stored, fn {from, to}, acc ->
        Map.put(acc, to, Map.get(acc, from))
      end)

    {migrated, renames}
  end

  def migrate_state(_base_raw, _new_raw, stored, _bindings), do: {stored, []}

  @doc """
  The pairings this evolve justifies. Pure, so the rule can be tested without
  a database.
  """
  def renames(base_raw, new_raw, stored, bindings \\ {%{}, %{}})

  def renames(base_raw, new_raw, stored, {base_binds, new_binds})
      when is_map(base_raw) and is_map(new_raw) and is_map(stored) do
    dropped =
      base_raw
      |> Map.keys()
      |> Enum.reject(&Map.has_key?(new_raw, &1))
      |> Enum.filter(&holds_data?(stored, &1))

    added =
      new_raw
      |> Map.keys()
      |> Enum.reject(&Map.has_key?(base_raw, &1))
      |> Enum.reject(&holds_data?(stored, &1))

    {declared, dropped_left, added_left} = by_fingerprint(dropped, added, base_raw, new_raw)

    {bound, _, _} =
      by_fingerprint(
        dropped_left,
        added_left,
        nid_prints(base_binds),
        nid_prints(new_binds)
      )

    # Belt and braces on the binding route: the same node reading a new key is
    # strong evidence, but a list is still never carried into a scalar.
    bound =
      Enum.filter(bound, fn {d, a} ->
        same_kind?(Map.get(base_raw, d), Map.get(new_raw, a))
      end)

    declared ++ bound
  end

  def renames(_base_raw, _new_raw, _stored, _bindings), do: []

  @doc """
  Which node ids read each state key, from a surface tree. The second
  fingerprint: a node keeps its id across a re-emission, so a key read by the
  same nodes under a new name is a rename rather than a coincidence.
  """
  def bindings(tree) when is_map(tree) do
    tree
    |> collect_bindings(nil, %{})
    |> Map.new(fn {key, nids} -> {key, Enum.sort(nids)} end)
  end

  def bindings(_tree), do: %{}

  defp collect_bindings(node, nid, acc) when is_map(node) do
    here = Map.get(node, "nid") || nid

    acc =
      Enum.reduce(node, acc, fn {_k, v}, inner ->
        if is_binary(v), do: note_refs(v, here, inner), else: inner
      end)

    Enum.reduce(node, acc, fn {_k, v}, inner ->
      if is_map(v) or is_list(v), do: collect_bindings(v, here, inner), else: inner
    end)
  end

  defp collect_bindings(list, nid, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_bindings(&1, nid, &2))

  defp collect_bindings(_node, _nid, acc), do: acc

  defp note_refs(_value, nil, acc), do: acc

  defp note_refs(value, nid, acc) do
    ~r/\$state\.([A-Za-z0-9_]+)/
    |> Regex.scan(value)
    |> Enum.reduce(acc, fn [_, key], inner ->
      Map.update(inner, key, MapSet.new([nid]), &MapSet.put(&1, nid))
    end)
  end

  # A binding set is only a fingerprint when there IS one; a key nothing reads
  # has nothing to say about where it went.
  defp nid_prints(binds) when is_map(binds) do
    Map.new(binds, fn
      {key, nids} when is_list(nids) and nids != [] -> {key, Enum.join(Enum.sort(nids), "|")}
      {key, _} -> {key, ""}
    end)
  end

  defp nid_prints(_binds), do: %{}

  # A fingerprint two declarations share, where no THIRD declaration on either
  # side shares it — otherwise the match is not a pairing, it is a coincidence
  # with more than one answer.
  defp by_fingerprint(dropped, added, base_values, new_values) do
    # Lists, not maps: a `for` comprehension with an assignment in its filter
    # position is the shape that has bitten this codebase before, and a bare
    # `[x] = expr` there raises on the first list that is not one element long.
    from = Enum.map(dropped, &{&1, fingerprint(Map.get(base_values, &1))})
    to = Enum.map(added, &{&1, fingerprint(Map.get(new_values, &1))})

    pairs =
      from
      |> Enum.reject(fn {_d, print} -> print == :weak end)
      |> Enum.flat_map(fn {d, print} ->
        with 1 <- Enum.count(from, fn {_k, p} -> p == print end),
             [{a, _}] <- Enum.filter(to, fn {_a, p} -> p == print end) do
          [{d, a}]
        else
          _ -> []
        end
      end)

    {pairs, dropped -- Enum.map(pairs, &elem(&1, 0)), added -- Enum.map(pairs, &elem(&1, 1))}
  end

  # The declared row ids of a skeleton list, or a scalar's declared value.
  # An empty list, a nil or an empty string has nothing distinguishing in it.
  defp fingerprint(value) when is_list(value) and value != [] do
    ids = Enum.map(value, fn row -> is_map(row) and row["id"] end)
    if Enum.all?(ids, &is_binary/1), do: {:ids, Enum.sort(ids)}, else: :weak
  end

  defp fingerprint(value) when is_binary(value) and value != "", do: {:value, value}
  defp fingerprint(value) when is_number(value), do: {:value, value}
  defp fingerprint(_value), do: :weak

  defp same_kind?(a, b) when is_list(a) and is_list(b), do: true
  defp same_kind?(a, b) when is_map(a) and is_map(b), do: true
  defp same_kind?(a, b) when is_binary(a) and is_binary(b), do: true
  defp same_kind?(a, b) when is_number(a) and is_number(b), do: true
  defp same_kind?(a, b) when is_boolean(a) and is_boolean(b), do: true
  defp same_kind?(_a, _b), do: false

  # "Real data" in the contract's sense: something a guest would miss.
  defp holds_data?(stored, key) do
    case Map.get(stored, key) do
      nil -> false
      [] -> false
      "" -> false
      %{} = m -> map_size(m) > 0
      _ -> true
    end
  end

  # ====================================================================
  # SCHEMA FIELD TYPES
  # ====================================================================

  # The five declared schema spellings that mean "this field holds a date".
  @date_types ~w(date datetime timestamp time date-time)

  @doc """
  JSON-string form of `carry_schema_types/2`; passes non-binaries through,
  exactly like `NodeIdentity.reassociate_json/2` beside which it is called.
  """
  def carry_schema_types_json(old_json, new_json)
      when is_binary(old_json) and is_binary(new_json) do
    with {:ok, old_ast} <- Jason.decode(old_json),
         {:ok, new_ast} <- Jason.decode(new_json),
         repaired when is_map(repaired) <- carry_schema_types(old_ast, new_ast),
         {:ok, encoded} <- Jason.encode(repaired) do
      encoded
    else
      _ -> new_json
    end
  end

  def carry_schema_types_json(_old_json, new_json), do: new_json

  @doc """
  Restore a collection field's DATE type that a rewrite retyped away.

  This is the one retype with a silent, total failure mode. The declared type
  is not documentation: the platform builds the event's date index by walking
  "schemas" and keeping only the fields typed as dates, so a field demoted from
  "date" to "text" keeps rendering, keeps its values, and simply stops existing
  to every reader of dates. It shipped exactly once already (Big Days: a real
  DatePicker, a real collection, ISO values, one word wrong) and
  `SchemaDateRepair` exists because of it — but that repair reads ONE tree and
  infers from structure, so it can only fix a field a picker demonstrably
  feeds. Here there is better evidence than inference: the PREVIOUS version of
  this same event declared it a date, and that declaration was itself validated
  and shipped.

  ONE DIRECTION ONLY. Losing a date type is silent and total; gaining one, or
  any other retype (text -> number, say), is visible in the rendering and can
  be a legitimate change. So this restores a date and never touches anything
  else — the asymmetry is the point, not an omission.
  """
  def carry_schema_types(old_ast, new_ast) when is_map(old_ast) and is_map(new_ast) do
    old = schemas_of(old_ast)
    new = schemas_of(new_ast)

    # flat_map rather than a comprehension: an assignment in a filter position
    # is the shape this file warns about twenty lines up, and here two of them
    # would be relied on to be nil-filtering, which is a subtlety nobody should
    # have to re-derive while reading a data-loss guard.
    restored =
      Enum.flat_map(old, fn {name, old_spec} ->
        new_fields = fields_of_spec(Map.get(new, name))

        Enum.flat_map(fields_of_spec(old_spec), fn {field, old_type} ->
          new_type = Map.get(new_fields, field)

          if date_type?(old_type) and is_binary(new_type) and not date_type?(new_type),
            do: [{name, field, old_type}],
            else: []
        end)
      end)

    Enum.reduce(restored, new_ast, fn {name, field, old_type}, ast ->
      Logger.info(
        "DataContract: restoring #{name}.#{field} to #{inspect(old_type)} " <>
          "(a rewrite retyped it away from a date)"
      )

      put_in(ast, ["schemas", name, "fields", field], old_type)
    end)
  end

  def carry_schema_types(_old_ast, new_ast), do: new_ast

  defp schemas_of(ast) do
    case Map.get(ast, "schemas") do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  defp fields_of_spec(spec) when is_map(spec) do
    case Map.get(spec, "fields") do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  defp fields_of_spec(_spec), do: %{}

  defp date_type?(type) when is_binary(type), do: String.downcase(type) in @date_types
  defp date_type?(_type), do: false

  # ====================================================================
  # COLLECTIONS
  # ====================================================================

  @doc """
  The same rule for durable collections, which carry the heavier half of an
  event's data. Compares the recorded `schemas` against the new ones and moves
  the rows when the pairing is unambiguous. Returns the renames applied.

  A collection's rows are keyed by NAME, so a rename leaves them in the
  database and invisible to the page — the same failure as a state key, with
  more in it.
  """
  def migrate_collections(build_id, base_schemas, new_schemas, surface \\ "internal")

  def migrate_collections(build_id, base_schemas, new_schemas, surface)
      when is_integer(build_id) and is_map(base_schemas) and is_map(new_schemas) do
    dropped =
      base_schemas
      |> Map.keys()
      |> Enum.reject(&Map.has_key?(new_schemas, &1))
      |> Enum.filter(&(Collections.count(build_id, &1, surface) > 0))

    added =
      new_schemas
      |> Map.keys()
      |> Enum.reject(&Map.has_key?(base_schemas, &1))
      |> Enum.filter(&(Collections.count(build_id, &1, surface) == 0))

    # The schema's own field map is the fingerprint, and unlike a $state array
    # a collection ALWAYS declares one — including a participation collection.
    # That is a real argument for the doctrine's storage preference, not just a
    # convenience here: rows in a collection are the better protected.
    {pairs, _dropped_left, _added_left} =
      by_fingerprint(dropped, added, fields_of(base_schemas), fields_of(new_schemas))

    Enum.each(pairs, fn {from, to} ->
      Collections.rename(build_id, from, to, surface)

      Logger.info(
        "DataContract: build #{build_id} collection #{inspect(from)} -> #{inspect(to)} (rows carried)"
      )
    end)

    pairs
  end

  def migrate_collections(_build_id, _base_schemas, _new_schemas, _surface), do: []

  # A schema's declared field map is its fingerprint: the same columns, in any
  # order, is a strong signal for two declarations of the same records.
  defp fields_of(schemas) do
    Map.new(schemas, fn {name, spec} ->
      fields = if is_map(spec), do: Map.get(spec, "fields"), else: nil
      {name, if(is_map(fields) and map_size(fields) > 0, do: canonical(fields), else: "")}
    end)
  end

  defp canonical(fields) do
    fields
    |> Enum.map(fn {k, v} -> "#{k}:#{inspect(v)}" end)
    |> Enum.sort()
    |> Enum.join(",")
  end
end
