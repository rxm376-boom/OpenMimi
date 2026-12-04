defmodule Autogenesis.Topics.TableOwner do
  @moduledoc """
  Boot-time owner of the data layer's shared ETS tables:

    * rate limiter buckets + daily budgets (`Topics.RateLimiter`)
    * per-vendor circuit breakers (`Autogenesis.CircuitBreaker`)
    * bounded caches (`Autogenesis.BoundedCache` tables for Feed, Markets,
      Spotify)
    * Warehouse single-flight locks

  Why a dedicated owner: v1's rate limiter created its ETS table inside its
  own GenServer, so a crash of that process destroyed the table and every
  `check_out` failed open — the limiter disappeared exactly when the system
  was already unhealthy. This process does nothing but own tables; it has no
  message handlers to crash. If it somehow dies, the supervisor restarts it
  and `create/1` tolerates pre-existing tables.
  """

  use GenServer

  @tables [
    # rate limiter
    :topics_rate_limiter,
    :topics_rate_budgets,
    # circuit breakers
    :provider_circuit_breakers,
    # bounded caches
    :feed_http_cache,
    :feed_discovery_cache,
    :markets_gecko_ids,
    # linked-account state ($context.connected_spotify / now_playing). Owned
    # here rather than created lazily so the cache survives a caller crash —
    # a lazily-made table dies with whichever request happened to make it.
    :spotify_cache,
    # warehouse single-flight
    :warehouse_single_flight
  ]

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker, restart: :permanent}
  end

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl GenServer
  def init(_opts) do
    Enum.each(@tables, &create/1)
    {:ok, %{}}
  end

  defp create(name) do
    case :ets.whereis(name) do
      :undefined ->
        :ets.new(name, [:set, :public, :named_table, read_concurrency: true, write_concurrency: true])

      _ ->
        :ok
    end
  rescue
    # Raced another creator (lazy fallbacks in the library modules) — fine.
    ArgumentError -> :ok
  end
end
