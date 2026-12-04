defmodule Autogenesis.Warehouse do
  @moduledoc """
  The shared upstream-data cache — v2.

  v1 was 40 lines over a raw append-only table: no TTL (four callers each
  hand-rolled their own `fetched_at` freshness check, four slightly
  different ways), no upsert (every store appended a row and reads raced on
  same-second timestamps), a `%{"error" => ...}` sentinel for misses that
  every caller had to know about, and no protection against N concurrent
  cold callers each paying for the same upstream fetch (for web_extract that
  is N paid scrapes + N LLM calls).

  v2 keeps the same table and the same `@>` lookup semantics, and adds:

    * `lookup/2` → `{:ok, payload} | :miss` (no sentinel), honoring a real
      `expires_at` column so freshness lives HERE, once
    * `store/4` with `ttl_seconds`, upserting on `(topic, lookup_keys)` —
      the table stops growing per write
    * `get_or_fetch/4` — read-through with SINGLE-FLIGHT: concurrent cold
      callers for one key collapse to one upstream call, the rest poll the
      cache and pick up the winner's result
    * `fetch/2` — the v1 API, unchanged shape, now expiry-aware, so
      un-migrated callers keep working

  Run migration `20260805150000_warehouse_v2.exs` before deploying: it
  dedupes the append-only history, adds `expires_at`, the unique upsert
  index, and the GIN index the `@>` lookup has needed all along.
  """

  import Ecto.Query
  alias Autogenesis.Repo

  require Logger

  @lock_table :warehouse_single_flight
  # A crashed fetch's lock is stealable after this long.
  @lock_steal_ms 60_000
  # How losers wait for the winner: poll the cache.
  @wait_poll_ms 150
  @wait_max_ms 25_000

  # ====================================================================
  # READ
  # ====================================================================

  @doc """
  `{:ok, payload}` for a live entry, `:miss` otherwise (absent or expired).

  Matching keeps v1's `@>` containment semantics: a stored row whose
  `lookup_keys` is a superset of `requested_params` matches. Pass the same
  key map to `store/4` and `lookup/2` and it behaves as exact-match.
  """
  @spec lookup(String.t(), map()) :: {:ok, term()} | :miss
  def lookup(topic, requested_params \\ %{}) do
    # HITS read through an open Autogenesis.ReadScope — a build join asked for
    # the same reverse geocode twice. A miss is never cached: it is followed
    # by a fetch and a store, and the next lookup must see that store.
    key = {:warehouse, topic, requested_params}

    if Autogenesis.ReadScope.active?(:warehouse) do
      case Autogenesis.ReadScope.fetch(key, fn -> lookup_uncached(topic, requested_params) end) do
        :miss ->
          Autogenesis.ReadScope.forget(key)
          :miss

        hit ->
          hit
      end
    else
      lookup_uncached(topic, requested_params)
    end
  end

  defp lookup_uncached(topic, requested_params) do
    now = DateTime.utc_now()

    query =
      from w in "warehouse_cache",
        where: w.topic == ^topic,
        where: fragment("? @> ?", w.lookup_keys, ^requested_params),
        where: is_nil(w.expires_at) or w.expires_at > ^now,
        order_by: [desc: w.inserted_at],
        select: w.payload,
        limit: 1

    case Repo.one(query) do
      nil -> :miss
      data -> {:ok, data}
    end
  rescue
    e ->
      # A DB hiccup inside a spawned TopicServer fetch must degrade to a
      # cache miss, not unwind the fetch process.
      Logger.warning("Warehouse.lookup failed for #{topic}: #{Exception.message(e)}")
      :miss
  end

  @doc """
  v1-compatible read: payload map on hit, `%{"error" => ...}` sentinel on
  miss. Expiry-aware. Prefer `lookup/2` in new code.
  """
  def fetch(topic, requested_params \\ %{}) do
    case lookup(topic, requested_params) do
      {:ok, data} -> data
      :miss -> %{"error" => "Data not available in the internal warehouse."}
    end
  end

  # ====================================================================
  # WRITE
  # ====================================================================

  @doc """
  Upsert one entry. `opts`:

    * `:ttl_seconds` — sets `expires_at`; omit for no expiry (the caller
      owns freshness, e.g. web_extract's content-hash keys)
  """
  def store(topic, lookup_keys, payload, opts \\ []) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    expires_at =
      case Keyword.get(opts, :ttl_seconds) do
        n when is_integer(n) and n > 0 -> NaiveDateTime.add(now, n, :second)
        _ -> nil
      end

    Repo.insert_all(
      "warehouse_cache",
      [
        %{
          topic: topic,
          lookup_keys: lookup_keys,
          payload: payload,
          expires_at: expires_at,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: {:replace, [:payload, :expires_at, :inserted_at, :updated_at]},
      conflict_target: [:topic, :lookup_keys]
    )
    |> tap(fn _ ->
      # Containment matching means a store can answer lookups under other key
      # maps, so every cached hit for the topic goes.
      Autogenesis.ReadScope.forget_where(&match?({:warehouse, ^topic, _}, &1))
    end)
  rescue
    e ->
      # Before the v2 migration runs there is no unique index; fall back to
      # v1 append so a deploy-order mistake degrades instead of erroring
      # every fetch path.
      Logger.warning("Warehouse.store upsert failed (#{Exception.message(e)}); appending")

      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      Repo.insert_all("warehouse_cache", [
        %{topic: topic, lookup_keys: lookup_keys, payload: payload, inserted_at: now, updated_at: now}
      ])
  end

  @doc "Delete expired rows. Called by Workers.DataPruner."
  def sweep_expired do
    now = DateTime.utc_now()

    from(w in "warehouse_cache", where: not is_nil(w.expires_at) and w.expires_at < ^now)
    |> Repo.delete_all()
  end

  # ====================================================================
  # READ-THROUGH WITH SINGLE-FLIGHT
  # ====================================================================

  @doc """
  Cache read-through: return the live cached payload, or run `fun` (which
  must return `{:ok, payload}` or `{:error, reason}`) and cache its success
  for `ttl_seconds`.

  SINGLE-FLIGHT: concurrent cold callers for the same `(topic, keys)` elect
  one winner via an ETS lock; losers poll the cache until the winner stores
  (or until `@wait_max_ms`, after which they fetch themselves rather than
  fail — correctness over thrift). Errors are NOT cached; pass
  `negative_ttl_seconds` to cache an error payload deliberately (the
  ScraperProxy negative-result pattern).
  """
  @spec get_or_fetch(String.t(), map(), pos_integer(), (-> {:ok, term()} | {:error, term()})) ::
          {:ok, term()} | {:error, term()}
  def get_or_fetch(topic, lookup_keys, ttl_seconds, fun) do
    case lookup(topic, lookup_keys) do
      {:ok, data} ->
        {:ok, data}

      :miss ->
        lock_key = {topic, lookup_keys}

        if acquire_lock(lock_key) do
          try do
            case fun.() do
              {:ok, payload} = ok ->
                store(topic, lookup_keys, payload, ttl_seconds: ttl_seconds)
                ok

              other ->
                other
            end
          after
            release_lock(lock_key)
          end
        else
          wait_for_winner(topic, lookup_keys, fun, ttl_seconds)
        end
    end
  end

  defp acquire_lock(key) do
    Autogenesis.BoundedCache.ensure_table(@lock_table)
    now = System.system_time(:millisecond)

    case :ets.insert_new(@lock_table, {key, now}) do
      true ->
        true

      false ->
        # Steal a stale lock left by a crashed fetch.
        case :ets.lookup(@lock_table, key) do
          [{^key, at}] when now - at > @lock_steal_ms ->
            :ets.delete(@lock_table, key)
            :ets.insert_new(@lock_table, {key, now})

          _ ->
            false
        end
    end
  end

  defp release_lock(key) do
    :ets.delete(@lock_table, key)
    :ok
  end

  defp wait_for_winner(topic, lookup_keys, fun, ttl_seconds, waited_ms \\ 0) do
    Process.sleep(@wait_poll_ms)
    waited_ms = waited_ms + @wait_poll_ms

    case lookup(topic, lookup_keys) do
      {:ok, data} ->
        {:ok, data}

      :miss ->
        lock_free? = :ets.lookup(@lock_table, {topic, lookup_keys}) == []

        cond do
          # Winner finished (lock released) but stored nothing — it errored.
          # Fetch ourselves rather than propagate an error we never saw.
          lock_free? ->
            case fun.() do
              {:ok, payload} = ok ->
                store(topic, lookup_keys, payload, ttl_seconds: ttl_seconds)
                ok

              other ->
                other
            end

          waited_ms >= @wait_max_ms ->
            case fun.() do
              {:ok, payload} = ok ->
                store(topic, lookup_keys, payload, ttl_seconds: ttl_seconds)
                ok

              other ->
                other
            end

          true ->
            wait_for_winner(topic, lookup_keys, fun, ttl_seconds, waited_ms)
        end
    end
  end
end
