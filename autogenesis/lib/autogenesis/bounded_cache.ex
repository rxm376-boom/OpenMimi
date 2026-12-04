defmodule Autogenesis.BoundedCache do
  @moduledoc """
  Small bounded TTL cache on ETS — the replacement for the layer's
  `:persistent_term` abuse.

  `:persistent_term.put/2` triggers a global GC scan across every process
  and copies the term to a literal area that is never reclaimed until
  erased. Feed was keying it on arbitrary user-supplied URLs (including the
  full parsed item list per feed) and Markets on arbitrary user symbols —
  unbounded, permanent, node-degrading growth. An ETS table with a TTL and a
  hard entry cap has none of those properties: writes are cheap and local,
  entries expire, and the cap evicts oldest-first when a keyspace is abused.

  Tables are created lazily and owned by whoever creates them first (with
  `Autogenesis.Topics.TableOwner` creating the known ones at boot so
  ownership is stable). All operations are safe if the table is missing.
  """

  @doc """
  Get a live entry. Returns `{:ok, value}` (value may be nil) or `:miss`.
  A present-but-expired entry is deleted and reported as `:miss`.
  """
  @spec get(atom(), term()) :: {:ok, term()} | :miss
  def get(table, key) do
    ensure_table(table)

    case :ets.lookup(table, key) do
      [{^key, value, expires_at}] ->
        if expires_at == :infinity or System.system_time(:millisecond) < expires_at do
          {:ok, value}
        else
          :ets.delete(table, key)
          :miss
        end

      [] ->
        :miss
    end
  end

  @doc """
  Put an entry with a TTL (ms, or :infinity). Enforces `max_entries` by
  evicting the entries closest to expiry when full (cheap approximate LRU:
  soonest-to-expire first, which for uniform TTLs is oldest-written first).
  """
  @spec put(atom(), term(), term(), non_neg_integer() | :infinity, pos_integer()) :: :ok
  def put(table, key, value, ttl_ms, max_entries \\ 10_000) do
    ensure_table(table)

    expires_at =
      case ttl_ms do
        :infinity -> :infinity
        ms -> System.system_time(:millisecond) + ms
      end

    if :ets.info(table, :size) >= max_entries and not :ets.member(table, key) do
      evict(table, max(div(max_entries, 20), 1))
    end

    :ets.insert(table, {key, value, expires_at})
    :ok
  end

  @doc "Delete one entry."
  def delete(table, key) do
    ensure_table(table)
    :ets.delete(table, key)
    :ok
  end

  @doc "Entry count (0 when the table doesn't exist yet)."
  def size(table) do
    case :ets.info(table, :size) do
      :undefined -> 0
      n -> n
    end
  end

  # Drop the n entries with the earliest expiry. :infinity sorts after
  # integers in Erlang term order, so permanent entries are evicted last.
  defp evict(table, n) do
    victims =
      table
      |> :ets.tab2list()
      |> Enum.sort_by(fn {_k, _v, exp} -> exp end)
      |> Enum.take(n)

    Enum.each(victims, fn {k, _v, _e} -> :ets.delete(table, k) end)
  end

  @doc false
  def ensure_table(table) do
    case :ets.whereis(table) do
      :undefined ->
        try do
          :ets.new(table, [:set, :public, :named_table, read_concurrency: true, write_concurrency: true])
        rescue
          ArgumentError -> :ok
        end

      _ ->
        :ok
    end

    :ok
  end
end
