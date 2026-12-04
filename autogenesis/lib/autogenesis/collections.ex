defmodule Autogenesis.Collections do
  @moduledoc """
  Durable per-build collections, one DB row per record.

  Replaces the blob-per-collection model (build_stores "collection:<name>"
  holding the whole array), which had three scale problems: every mutation
  rewrote the entire array (TOAST/WAL churn), queries loaded everything to
  filter in Elixir, and the design forced a hard record cap.

  Semantics preserved exactly for the executor's collection actions:
    - records are string-keyed maps carrying "id" (plus the auto-stamped
      "created_by"/"created_at")
    - list/2 returns insertion order (matching the old append order)
    - filtering/sorting/paging for collection_query is PUSHED INTO SQL by
      query/2 (numeric-aware CASE cast, indexed where/order_by) so a large
      collection ships only the requested page. The executor's in-app
      filter/sort (query_fallback) is now only a SAFETY NET for the rare
      clause query/2 declines to push (unknown op, malformed in/between).

  LEGACY LIFT: the first touch of a (build, collection) that still has a
  blob in build_stores migrates its items into rows once, then tombstones
  the blob. Collection mutations run inside the per-build StateServer (the
  executor runs there), so the lift is effectively serialized per build.
  """

  import Ecto.Query
  require Logger

  alias Autogenesis.Repo
  alias Autogenesis.Sandbox.{CollectionRecord, Store}

  @max_records 50_000

  # ====================================================================
  # READ
  # ====================================================================

  @doc "All records for a collection, insertion-ordered, as data maps."
  def list(build_id, name, surface \\ "internal") do
    ensure_migrated(build_id, name, surface)

    # Read-through an open Autogenesis.ReadScope, which a list handler may have
    # PRIMED in batch (the memories wall — see Memories.prime_tiles/1). Every
    # write below forgets its collection, and so does a legacy lift.
    Autogenesis.ReadScope.fetch({:collection, build_id, to_string(name), surface}, fn ->
      from(r in CollectionRecord,
        where: r.build_id == ^build_id and r.surface == ^surface and r.collection == ^name,
        order_by: [asc: r.inserted_at, asc: r.id],
        select: r.data
      )
      |> Repo.all()
    end)
  end

  @doc """
  Prime an open `Autogenesis.ReadScope` with `list/3` for every
  `{build_id, name}` pair (internal surface) — one legacy-blob query and one
  records query for all of them, where calling `list/3` per pair costs two
  queries each.

  A pair whose legacy blob still holds items is left unprimed, so its first
  `list/3` performs the lift exactly as before. No-op without a scope that
  caches `:collection`.
  """
  def prime_lists(pairs) when is_list(pairs) do
    pairs = pairs |> Enum.map(fn {id, name} -> {id, to_string(name)} end) |> Enum.uniq()

    if pairs != [] and Autogenesis.ReadScope.active?(:collection) do
      ids = pairs |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
      names = pairs |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

      # Every legacy blob the lists will check, in ONE query however many
      # distinct names there are (reminders span tenants, meetings, plans…).
      keys = Enum.map(names, &("collection:" <> &1))

      stored =
        from(s in Store,
          where: s.build_id in ^ids and s.key in ^keys,
          select: {s.build_id, s.key, s.value}
        )
        |> Repo.all()
        |> Map.new(fn {id, key, value} -> {{id, key}, value} end)

      for {id, name} <- pairs do
        key = "collection:" <> name

        Autogenesis.ReadScope.prime(
          {:store, id, key},
          if(Map.has_key?(stored, {id, key}), do: {:ok, stored[{id, key}]}, else: :none)
        )
      end

      records =
        from(r in CollectionRecord,
          where: r.build_id in ^ids and r.surface == "internal" and r.collection in ^names,
          order_by: [asc: r.inserted_at, asc: r.id],
          select: {r.build_id, r.collection, r.data}
        )
        |> Repo.all()
        |> Enum.group_by(fn {id, name, _} -> {id, name} end, fn {_, _, data} -> data end)

      for {id, name} = pair <- pairs,
          not match?(%{"items" => [_ | _]}, Map.get(stored, {id, "collection:" <> name})) do
        Autogenesis.ReadScope.prime({:collection, id, name, "internal"}, Map.get(records, pair, []))
      end
    end

    :ok
  end

  # A write to a collection voids any cached list of it, on every surface.
  defp forget(build_id, name) do
    name = to_string(name)
    Autogenesis.ReadScope.forget_where(&match?({:collection, ^build_id, ^name, _}, &1))
  end

  def count(build_id, name, surface \\ "internal") do
    ensure_migrated(build_id, name, surface)

    from(r in CollectionRecord,
      where: r.build_id == ^build_id and r.surface == ^surface and r.collection == ^name
    )
    |> Repo.aggregate(:count)
  end

  @doc """
  Fetch records by their record_ids — the BELONGS_TO side of a relation (resolve
  a foreign key to one related row). One indexed query for the whole page.
  """
  def fetch_by_ids(build_id, name, ids, surface \\ "internal")

  def fetch_by_ids(_build_id, _name, [], _surface), do: []

  def fetch_by_ids(build_id, name, ids, surface) when is_list(ids) do
    ensure_migrated(build_id, name, surface)

    rids = ids |> Enum.reject(&is_nil/1) |> Enum.map(&to_string/1) |> Enum.uniq()

    if rids == [] do
      []
    else
      from(r in CollectionRecord,
        where:
          r.build_id == ^build_id and r.surface == ^surface and r.collection == ^name and
            r.record_id in ^rids,
        select: r.data
      )
      |> Repo.all()
    end
  end

  @doc """
  Fetch child records whose data field `fk` is in `parent_ids` — the HAS_MANY
  side of a relation (a parent's children). One query for the whole page.
  """
  def fetch_children(build_id, name, fk, parent_ids, surface \\ "internal")

  def fetch_children(_build_id, _name, _fk, [], _surface), do: []

  def fetch_children(build_id, name, fk, parent_ids, surface)
      when is_binary(fk) and is_list(parent_ids) do
    ensure_migrated(build_id, name, surface)

    pids =
      parent_ids |> Enum.reject(&is_nil/1) |> Enum.map(&to_string/1) |> Enum.uniq()

    if pids == [] do
      []
    else
      from(r in CollectionRecord,
        where:
          r.build_id == ^build_id and r.surface == ^surface and r.collection == ^name and
            fragment("? ->> ? = ANY(?)", r.data, ^fk, ^pids),
        select: r.data
      )
      |> Repo.all()
    end
  end

  @doc """
  Fetch a filtered / ordered / paged view, pushing the work into SQL so a large
  collection ships only the requested page (the read-scale win).

  Returns `{:rows, list}` when it pushed the whole query, or `:fallback` when an
  unrecognized op (or malformed `in`/`between` value) means the caller should
  filter/sort in app code.

  SAFETY ON DIRTY DATA (apps can be anything): numeric comparisons and numeric
  ordering use a regex-guarded CASE cast — a non-numeric value yields NULL
  rather than erroring the whole query, and ordering is numeric-aware (so 9 < 10)
  with a text tiebreak.
  """
  def query(build_id, name, spec, surface \\ "internal") when is_map(spec) do
    ensure_migrated(build_id, name, surface)

    clauses =
      (spec["where"] || [])
      |> List.wrap()
      |> Enum.filter(fn c ->
        is_map(c) and is_binary(c["field"]) and c["value"] not in [nil, "", "all"]
      end)

    if not Enum.all?(clauses, &pushable_clause?/1) do
      :fallback
    else
      desc = spec["order"] == "desc"
      limit = to_int(spec["limit"])
      offset = to_int(spec["offset"]) || 0

      base =
        from(r in CollectionRecord,
          where: r.build_id == ^build_id and r.surface == ^surface and r.collection == ^name
        )

      q =
        clauses
        |> Enum.reduce(base, &push_clause/2)
        |> apply_order(spec["order_by"], desc)

      q = if is_integer(limit) and limit >= 0, do: from(r in q, limit: ^limit), else: q
      q = if offset > 0, do: from(r in q, offset: ^offset), else: q

      {:rows, Repo.all(from(r in q, select: r.data))}
    end
  end

  # Every recognized op is pushable; `in`/`between` need a well-formed value.
  defp pushable_clause?(%{"op" => "in", "value" => v}), do: is_list(v)
  defp pushable_clause?(%{"op" => "between", "value" => v}), do: is_list(v) and length(v) == 2
  defp pushable_clause?(%{"op" => op}),
    do: op in ["eq", "neq", "contains", "gt", "gte", "lt", "lte"]

  defp pushable_clause?(_), do: true

  # Numeric guard: only cast values that look like a number (optional minus,
  # digits, optional single decimal). Non-matching values become NULL via CASE,
  # so a dirty row can never error the query.
  @num_re "^-{0,1}[0-9]+(\\.[0-9]+){0,1}$"

  defp push_clause(%{"field" => f} = c, q) do
    v = c["value"]

    case c["op"] || "eq" do
      "eq" ->
        from(r in q, where: fragment("? ->> ? = ?", r.data, ^f, ^to_string(v)))

      "neq" ->
        from(r in q, where: fragment("? ->> ? IS DISTINCT FROM ?", r.data, ^f, ^to_string(v)))

      "contains" ->
        from(r in q,
          where: fragment("? ->> ? ILIKE ?", r.data, ^f, ^("%" <> to_string(v) <> "%"))
        )

      "in" when is_list(v) ->
        from(r in q,
          where: fragment("? ->> ? = ANY(?)", r.data, ^f, ^Enum.map(v, &to_string/1))
        )

      "gt" ->
        from(r in q,
          where:
            fragment(
              "(CASE WHEN ? ->> ? ~ ? THEN (? ->> ?)::float8 ELSE NULL END) > ?",
              r.data, ^f, @num_re, r.data, ^f, ^to_float(v)
            )
        )

      "gte" ->
        from(r in q,
          where:
            fragment(
              "(CASE WHEN ? ->> ? ~ ? THEN (? ->> ?)::float8 ELSE NULL END) >= ?",
              r.data, ^f, @num_re, r.data, ^f, ^to_float(v)
            )
        )

      "lt" ->
        from(r in q,
          where:
            fragment(
              "(CASE WHEN ? ->> ? ~ ? THEN (? ->> ?)::float8 ELSE NULL END) < ?",
              r.data, ^f, @num_re, r.data, ^f, ^to_float(v)
            )
        )

      "lte" ->
        from(r in q,
          where:
            fragment(
              "(CASE WHEN ? ->> ? ~ ? THEN (? ->> ?)::float8 ELSE NULL END) <= ?",
              r.data, ^f, @num_re, r.data, ^f, ^to_float(v)
            )
        )

      "between" when is_list(v) and length(v) == 2 ->
        [lo, hi] = v

        from(r in q,
          where:
            fragment(
              "(CASE WHEN ? ->> ? ~ ? THEN (? ->> ?)::float8 ELSE NULL END) BETWEEN ? AND ?",
              r.data, ^f, @num_re, r.data, ^f, ^to_float(lo), ^to_float(hi)
            )
        )

      _ ->
        q
    end
  end

  defp push_clause(_c, q), do: q

  # nil order_by → insertion order (index-covered). A field → numeric-aware sort
  # (numeric values sorted as numbers, everything else by text), so "9" < "10".
  defp apply_order(q, nil, true), do: from(r in q, order_by: [desc: r.inserted_at, desc: r.id])
  defp apply_order(q, nil, false), do: from(r in q, order_by: [asc: r.inserted_at, asc: r.id])

  defp apply_order(q, field, desc) when is_binary(field) do
    dir = if desc, do: :desc, else: :asc

    from(r in q,
      order_by: [
        {^dir,
         fragment(
           "(CASE WHEN ? ->> ? ~ ? THEN (? ->> ?)::float8 ELSE NULL END)",
           r.data, ^field, @num_re, r.data, ^field
         )},
        {^dir, fragment("? ->> ?", r.data, ^field)}
      ]
    )
  end

  defp apply_order(q, _other, _desc), do: q

  defp to_float(v) when is_number(v), do: v * 1.0

  defp to_float(v) when is_binary(v) do
    case Float.parse(v) do
      {f, _} ->
        f

      :error ->
        case Integer.parse(v) do
          {n, _} -> n * 1.0
          :error -> 0.0
        end
    end
  end

  defp to_float(_), do: 0.0

  defp to_int(nil), do: nil
  defp to_int(v) when is_integer(v), do: v
  defp to_int(v) when is_float(v), do: trunc(v)

  defp to_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp to_int(_), do: nil

  # ====================================================================
  # WRITE
  # ====================================================================

  @doc "Append one record (a string-keyed map carrying \"id\"). O(1) write."
  def insert(build_id, name, record, surface \\ "internal") when is_map(record) do
    ensure_migrated(build_id, name, surface)

    if count(build_id, name, surface) >= @max_records do
      {:error, :collection_full}
    else
      %CollectionRecord{}
      |> CollectionRecord.changeset(%{
        build_id: build_id,
        surface: surface,
        collection: name,
        record_id: to_string(record["id"]),
        data: record,
        created_by: int_or_nil(record["created_by"])
      })
      |> Repo.insert(
        on_conflict: {:replace, [:data, :created_by, :updated_at]},
        conflict_target: [:build_id, :surface, :collection, :record_id]
      )
      |> tap(fn _ -> forget(build_id, name) end)
      |> case do
        {:ok, _} -> :ok
        {:error, cs} -> {:error, cs}
      end
    end
  end

  @doc "Replace specific records (matched by their data[\"id\"]) with new data."
  def update_records(build_id, name, updated_records, surface \\ "internal")
      when is_list(updated_records) do
    ensure_migrated(build_id, name, surface)

    Enum.each(updated_records, fn record ->
      rid = to_string(record["id"])

      from(r in CollectionRecord,
        where:
          r.build_id == ^build_id and r.surface == ^surface and r.collection == ^name and
            r.record_id == ^rid
      )
      |> Repo.update_all(
        set: [
          data: record,
          created_by: int_or_nil(record["created_by"]),
          updated_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
        ]
      )
    end)

    forget(build_id, name)
    :ok
  end

  @doc "Delete records by their data[\"id\"]s."
  def delete_by_ids(build_id, name, record_ids, surface \\ "internal")

  def delete_by_ids(_build_id, _name, [], _surface), do: :ok

  def delete_by_ids(build_id, name, record_ids, surface) when is_list(record_ids) do
    ensure_migrated(build_id, name, surface)
    rids = Enum.map(record_ids, &to_string/1)

    from(r in CollectionRecord,
      where:
        r.build_id == ^build_id and r.surface == ^surface and r.collection == ^name and
          r.record_id in ^rids
    )
    |> Repo.delete_all()

    forget(build_id, name)
    :ok
  end

  @doc "Replace the whole collection (CSV re-upload in replace mode)."
  def replace_all(build_id, name, records, surface \\ "internal") when is_list(records) do
    ensure_migrated(build_id, name, surface)

    # Atomic: a failure mid-replace must not leave the collection wiped-but-empty.
    Repo.transaction(fn ->
      from(r in CollectionRecord,
        where: r.build_id == ^build_id and r.surface == ^surface and r.collection == ^name
      )
      |> Repo.delete_all()

      append_rows(build_id, name, records, surface)
    end)
  end

  @doc """
  Move every row from one collection name to another, in place.

  DATA-PLAN §2: a collection's rows are keyed by NAME, so an evolve that
  renames one leaves them in the database and invisible to the page. The rows
  are the heaviest thing an event owns and losing them reads as "my event is
  empty", so `Autogenesis.DataContract` carries them across whenever the
  pairing is unambiguous.

  Refuses when the destination already holds rows — merging two collections is
  a different operation with no safe answer here, and the caller has already
  decided it wants a rename.
  """
  def rename(build_id, from_name, to_name, surface \\ "internal")
      when is_integer(build_id) and is_binary(from_name) and is_binary(to_name) do
    ensure_migrated(build_id, from_name, surface)
    ensure_migrated(build_id, to_name, surface)

    if from_name != to_name and count(build_id, to_name, surface) == 0 do
      {moved, _} =
        from(r in CollectionRecord,
          where:
            r.build_id == ^build_id and r.surface == ^surface and r.collection == ^from_name
        )
        |> Repo.update_all(set: [collection: to_name])

      forget(build_id, from_name)
      forget(build_id, to_name)
      {:ok, moved}
    else
      {:ok, 0}
    end
  end

  @doc "Bulk append (CSV seeding/appending). Capped; returns total count."
  def append_rows(build_id, name, records, surface \\ "internal") when is_list(records) do
    ensure_migrated(build_id, name, surface)

    existing = count(build_id, name, surface)
    room = max(@max_records - existing, 0)
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    rows =
      records
      |> Enum.filter(&is_map/1)
      |> Enum.take(room)
      |> Enum.map(fn record ->
        record =
          if Map.has_key?(record, "id"),
            do: record,
            else: Map.put(record, "id", Ecto.UUID.generate())

        %{
          build_id: build_id,
          surface: surface,
          collection: name,
          record_id: to_string(record["id"]),
          data: record,
          created_by: int_or_nil(record["created_by"]),
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(CollectionRecord, rows,
      on_conflict: {:replace, [:data, :updated_at]},
      conflict_target: [:build_id, :surface, :collection, :record_id]
    )

    forget(build_id, name)
    existing + length(rows)
  end

  # ====================================================================
  # LEGACY LIFT
  # ====================================================================

  @doc """
  Lift a legacy blob collection (build_stores "collection:<name>") into rows,
  once. The blob is tombstoned afterward so subsequent touches skip the read.
  """
  def ensure_migrated(build_id, name, surface \\ "internal")

  # Non-internal surfaces have no legacy blob to lift: the blob-per-collection
  # model predates surfaces, so all legacy data is internal. Nothing to do.
  def ensure_migrated(_build_id, _name, surface) when surface != "internal", do: :ok

  def ensure_migrated(build_id, name, "internal") do
    key = "collection:" <> to_string(name)

    case Store.get_raw(build_id, key, nil) do
      %{"items" => items} when is_list(items) and items != [] ->
        already =
          from(r in CollectionRecord,
            where:
              r.build_id == ^build_id and r.surface == "internal" and r.collection == ^name,
            limit: 1
          )
          |> Repo.exists?()

        unless already do
          now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

          rows =
            items
            |> Enum.filter(&is_map/1)
            |> Enum.map(fn record ->
              %{
                build_id: build_id,
                surface: "internal",
                collection: to_string(name),
                record_id: to_string(record["id"] || Ecto.UUID.generate()),
                data: record,
                created_by: int_or_nil(record["created_by"]),
                inserted_at: now,
                updated_at: now
              }
            end)

          Repo.insert_all(CollectionRecord, rows, on_conflict: :nothing)
          forget(build_id, name)
          Logger.info("Collections: lifted #{length(rows)} legacy records for build #{build_id}/#{name}")
        end

        Store.put(build_id, key, %{"items" => [], "migrated" => true})
        :ok

      _ ->
        :ok
    end
  end

  defp int_or_nil(v) when is_integer(v), do: v
  defp int_or_nil(_), do: nil
end
