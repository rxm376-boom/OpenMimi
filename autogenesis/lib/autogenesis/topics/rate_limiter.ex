defmodule Autogenesis.Topics.RateLimiter do
  @moduledoc """
  Token-bucket rate limiter per upstream provider — v2.

  What changed from v1, and why (each of these was a live defect):

    * DRIP refill. v1 reset the bucket to full capacity on a fixed timer,
      which permitted a 2x burst across every window boundary and made all
      rate-limited TopicServers retry in the same instant (a thundering
      herd, on schedule). v2 refills continuously: each `check_out` computes
      tokens accrued since the last refill at `capacity / period_ms`, so
      pressure spreads instead of synchronizing.

    * PROPORTIONAL cost. v1 charged one token per checkout while a markets
      watchlist poll made up to 8-24 upstream calls and a sports slate
      geocoded every venue. `check_out(provider, cost)` charges what the
      call actually spends.

    * FAIL-CLOSED for paid vendors. v1 rescued a missing table/bucket to
      `:ok` for everyone — so the exact moment the limiter crashed, every
      upstream went unmetered, including the ones that cost money. Unknown
      FREE providers still fail open (typos shouldn't block data), but
      providers in `@paid` fail closed when their bucket is unreachable.

    * DAILY BUDGETS. Per-minute buckets are burst caps, not spend caps. The
      `@budgets` table adds a per-day ceiling for the vendors where quota is
      the real limit (Firecrawl, Geoapify credits, extraction LLM, Pexels).
      Exhaustion returns `{:error, :budget_exhausted}` so callers/UI can
      distinguish "wait a minute" from "done for today".

    * BUCKETS FOR EVERY VENDOR we actually call. v1 had no bucket for
      Open-Meteo, Google News RSS, Pexels, iTunes/OpenLibrary, or Wikipedia
      — combined with fail-open that meant half the layer was unmetered.

  Storage is a supervisor-owned public ETS table (created at boot by
  `Autogenesis.Topics.TableOwner`); this module is a plain library, not a
  GenServer, so there is no single process whose crash resets the buckets.

  Still per-node by design; see the v1 note (divide budgets by node count
  when clustering).
  """

  @table :topics_rate_limiter
  @budget_table :topics_rate_budgets

  # {capacity, period_ms} — burst caps. Conservative; tune after the
  # telemetry from ProviderHTTP has real numbers.
  @defaults %{
    finnhub: {50, 60_000},
    coingecko: {25, 60_000},
    sportsdb: {100, 60_000},
    tvmaze: {15, 10_000},
    web_extract_llm: {10, 60_000},
    frankfurter: {30, 60_000},
    feed: {60, 60_000},
    firecrawl: {30, 60_000},
    geoapify: {600, 60_000},
    # Open-Meteo serves weather AND air_quality; ~10k/day/IP upstream budget.
    # 60/min keeps a worst-case poll storm inside it with headroom.
    openmeteo: {60, 60_000},
    # Google News RSS is an undocumented endpoint; be a quiet consumer.
    gnews_rss: {30, 60_000},
    # Pexels free tier is 200/hr; 20/min short-window cap under it.
    pexels: {20, 60_000},
    # Media badge lookups (iTunes / OpenLibrary / logo.dev).
    media_lookup: {60, 60_000},
    # Wikipedia REST — polite ceiling; research bursts are small.
    wikipedia: {30, 60_000},
    # Launch Library 2 (events topic): free tier is 15/hr unauthenticated.
    # The Warehouse read-through + 60m poll keeps real usage ~1/hr/server.
    launch_library: {10, 3_600_000},
    # Nager.Date (holidays topic) — keyless and generous, but the Warehouse
    # read-through means real traffic is ~4/day/country; polite ceiling.
    nager: {30, 60_000},
    # Free Dictionary API (dictionary topic) — keyless community service;
    # lookups are user-driven one-shots behind a 30-day cache.
    dictionary_api: {30, 60_000}
  }

  # Per-day ceilings for the vendors where money/credits are the real limit.
  # A day is a UTC day; counters reset lazily on rollover.
  @budgets %{
    firecrawl: 2_000,
    geoapify: 25_000,
    web_extract_llm: 2_000,
    pexels: 4_000
  }

  # Paid/credit vendors fail CLOSED when the limiter is unreachable.
  @paid MapSet.new([:firecrawl, :geoapify, :web_extract_llm, :pexels, :finnhub, :sportsdb])

  # ====================================================================
  # PUBLIC API
  # ====================================================================

  @doc """
  Consume `cost` tokens from a provider's bucket (default 1). Pass the real
  upstream call count: a 6-symbol watchlist poll is `check_out(:finnhub, 6)`.

  Returns `:ok`, `{:error, :rate_limited}` (bucket empty — retry next tick),
  or `{:error, :budget_exhausted}` (daily ceiling hit — done until UTC
  midnight).
  """
  @spec check_out(atom(), pos_integer()) ::
          :ok | {:error, :rate_limited} | {:error, :budget_exhausted}
  def check_out(provider, cost \\ 1) when is_atom(provider) and is_integer(cost) and cost > 0 do
    try do
      with :ok <- take_tokens(provider, cost) do
        take_budget(provider, cost)
      end
    rescue
      ArgumentError ->
        # Table or row unreachable. Free/unknown providers fail open (a typo
        # shouldn't block data); paid vendors fail closed (an unmetered paid
        # vendor at the exact moment something is already wrong is how a
        # bad night becomes a bad invoice).
        if MapSet.member?(@paid, provider), do: {:error, :rate_limited}, else: :ok
    end
  end

  @doc """
  Inspect a provider's bucket + budget. For /health/providers.
  """
  def bucket_state(provider) do
    ensure_tables()

    case :ets.lookup(@table, provider) do
      [{^provider, tokens, capacity, period_ms, _last_refill}] ->
        %{
          tokens: max(tokens, 0),
          capacity: capacity,
          period_ms: period_ms,
          budget: budget_state(provider)
        }

      [] ->
        nil
    end
  end

  # ====================================================================
  # BUCKET MECHANICS (lock-free-ish; small race windows self-correct)
  # ====================================================================

  defp take_tokens(provider, cost) do
    # ensure_row inserts a bucket for a KNOWN provider; an unknown one has no
    # row, so lookup_element below raises ArgumentError → check_out's rescue
    # applies the open/closed policy. (refill also no-ops on a missing row.)
    ensure_row(provider)
    refill(provider)

    prev = :ets.lookup_element(@table, provider, 2)

    if prev >= cost do
      new = :ets.update_counter(@table, provider, {2, -cost})

      if new < 0 do
        # Lost a race; restore and report limited.
        :ets.update_counter(@table, provider, {2, cost})
        {:error, :rate_limited}
      else
        :ok
      end
    else
      {:error, :rate_limited}
    end
  end

  # Continuous refill: credit tokens accrued since last_refill_ms at
  # capacity/period, capped at capacity. Row: {provider, tokens, capacity,
  # period_ms, last_refill_ms}.
  defp refill(provider) do
    now = System.system_time(:millisecond)

    case :ets.lookup(@table, provider) do
      [{^provider, tokens, capacity, period_ms, last}] ->
        elapsed = now - last
        accrued = div(elapsed * capacity, max(period_ms, 1))

        if accrued > 0 do
          # Advance last_refill by exactly the time the accrued tokens
          # represent, so fractional accrual isn't lost between calls.
          consumed_ms = div(accrued * period_ms, capacity)
          new_tokens = min(tokens + accrued, capacity)
          :ets.insert(@table, {provider, new_tokens, capacity, period_ms, last + consumed_ms})
        end

      # Unknown provider (no bucket) — nothing to refill; take_tokens'
      # lookup_element raises ArgumentError next and the policy applies.
      [] ->
        :ok
    end

    :ok
  end

  defp ensure_row(provider) do
    if not :ets.member(@table, provider) do
      case Map.get(@defaults, provider) do
        {capacity, period_ms} ->
          :ets.insert_new(
            @table,
            {provider, capacity, capacity, period_ms, System.system_time(:millisecond)}
          )

        nil ->
          # Unknown provider: no row. take_tokens will raise ArgumentError on
          # lookup_element and check_out's rescue applies the open/closed
          # policy. (Deliberate — we don't mint buckets for typos.)
          :ok
      end
    end

    :ok
  end

  # ====================================================================
  # DAILY BUDGETS
  # ====================================================================

  defp take_budget(provider, cost) do
    case Map.get(@budgets, provider) do
      nil ->
        :ok

      ceiling ->
        today = Date.to_iso8601(Date.utc_today())
        key = {provider, today}

        # First touch of a new day inserts a fresh counter; stale days are
        # left behind and swept lazily (bounded: one row per provider-day,
        # four providers).
        :ets.insert_new(@budget_table, {key, 0})
        spent = :ets.update_counter(@budget_table, key, {2, cost})

        if spent > ceiling do
          # Refund the overage credit on the bucket side is pointless (the
          # call is not happening), but roll back the budget counter so the
          # recorded spend stays honest.
          :ets.update_counter(@budget_table, key, {2, -cost})
          {:error, :budget_exhausted}
        else
          :ok
        end
    end
  end

  defp budget_state(provider) do
    case Map.get(@budgets, provider) do
      nil ->
        nil

      ceiling ->
        today = Date.to_iso8601(Date.utc_today())

        spent =
          case :ets.lookup(@budget_table, {provider, today}) do
            [{_, n}] -> n
            [] -> 0
          end

        %{spent_today: spent, daily_ceiling: ceiling}
    end
  end

  # ====================================================================
  # TABLES — normally created at boot by Topics.TableOwner; lazy fallback
  # for tests/iex.
  # ====================================================================

  @doc false
  def ensure_tables do
    Autogenesis.BoundedCache.ensure_table(@table)
    Autogenesis.BoundedCache.ensure_table(@budget_table)
    :ok
  end

  # ====================================================================
  # LEGACY SHIM — v1 was a GenServer started from the supervision tree.
  # Keep child_spec/start_link so an un-updated supervisor entry boots a
  # no-op owner instead of crashing the app. TableOwner supersedes this.
  # ====================================================================

  use GenServer

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker, restart: :permanent}
  end

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl GenServer
  def init(_opts) do
    ensure_tables()
    {:ok, %{}}
  end
end
