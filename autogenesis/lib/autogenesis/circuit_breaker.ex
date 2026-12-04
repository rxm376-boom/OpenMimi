defmodule Autogenesis.CircuitBreaker do
  @moduledoc """
  Per-VENDOR circuit breaker for upstream data providers.

  Why per-vendor and not per-(topic, params): the TopicServer already backs
  off per topic instance, but that shape can't learn. When Finnhub is down,
  500 distinct symbol servers each independently back off and each keeps
  probing — ~100 doomed requests/min forever, every one consuming a
  rate-limit token BEFORE it can discover the vendor is dead, starving the
  bucket for any symbol that would have worked. One breaker keyed on the
  vendor atom (the same atom `classify/1` returns and the RateLimiter
  buckets on) means the FIRST few failures anywhere open the circuit for
  everyone, and one half-open probe closes it for everyone.

  States (classic):
    :closed    — normal; failures are counted in a sliding window
    :open      — all calls short-circuit to {:error, :circuit_open};
                 after cooldown_ms the next caller is elected as the probe
    :half_open — exactly one probe is in flight; success closes, failure
                 re-opens with a doubled cooldown (capped)

  Storage is a supervisor-owned public ETS table (like RateLimiter v2), so a
  crash of the owner process does not silently reset every breaker to a
  fresh table on a hot path — the heir keeps the table alive.

  This is deliberately per-node: a vendor outage is visible from every node,
  so each node's breaker converges within one threshold-window on its own.
  """

  require Logger

  @table :provider_circuit_breakers

  # Open after this many consecutive failures.
  @failure_threshold 5
  # First open period; doubles per consecutive re-open.
  @cooldown_ms 30_000
  @max_cooldown_ms 10 * 60_000

  # Row shape:
  # {vendor, state, consecutive_failures, opened_at_ms, cooldown_ms, probing?}
  #   state :: :closed | :open

  @doc """
  Gate an upstream call. Returns:

    :ok                      — proceed (closed, or you are the half-open probe)
    {:error, :circuit_open}  — short-circuit; serve stale / degrade

  Callers that receive `:ok` MUST report the outcome via `success/1` or
  `failure/1`, or a half-open probe would wedge the breaker open. `call/2`
  wraps that contract for you — prefer it.
  """
  @spec allow(atom()) :: :ok | {:error, :circuit_open}
  def allow(vendor) when is_atom(vendor) do
    ensure_table()
    now = System.monotonic_time(:millisecond)

    case :ets.lookup(@table, vendor) do
      [] ->
        :ok

      [{^vendor, :closed, _fails, _opened, _cd, _probing}] ->
        :ok

      [{^vendor, :open, fails, opened_at, cooldown, probing?}] ->
        cond do
          now - opened_at < cooldown ->
            {:error, :circuit_open}

          probing? ->
            # Someone else is already probing.
            {:error, :circuit_open}

          true ->
            # Elect this caller as the probe. select_replace is atomic, so
            # two racing callers can't both win.
            replaced =
              :ets.select_replace(@table, [
                {{vendor, :open, :"$1", :"$2", :"$3", false},
                 [],
                 [{{{:const, vendor}, :open, :"$1", :"$2", :"$3", true}}]}
              ])

            if replaced == 1 do
              :ok
            else
              {:error, :circuit_open}
            end
        end
    end
  end

  @doc "Record a successful upstream call. Closes the circuit."
  @spec success(atom()) :: :ok
  def success(vendor) when is_atom(vendor) do
    ensure_table()

    case :ets.lookup(@table, vendor) do
      [] ->
        :ok

      [{^vendor, :closed, 0, _, _, _}] ->
        :ok

      [{^vendor, prev_state, _, _, _, _}] ->
        if prev_state == :open do
          Logger.info("CircuitBreaker: #{vendor} recovered — circuit closed")
        end

        :ets.insert(@table, {vendor, :closed, 0, 0, @cooldown_ms, false})
        :ok
    end
  end

  @doc """
  Record a failed upstream call. `opts[:kind]` distinguishes failure classes;
  only vendor-level failures (transport errors, 5xx, timeouts, auth-dead)
  should trip the breaker — a 404 for one symbol is not a vendor outage, so
  callers pass those as `success/1` or simply don't report them.
  """
  @spec failure(atom()) :: :ok
  def failure(vendor) when is_atom(vendor) do
    ensure_table()
    now = System.monotonic_time(:millisecond)

    case :ets.lookup(@table, vendor) do
      [] ->
        :ets.insert(@table, {vendor, :closed, 1, 0, @cooldown_ms, false})
        :ok

      [{^vendor, :closed, fails, _opened, cooldown, _probing}] ->
        fails = fails + 1

        if fails >= @failure_threshold do
          Logger.warning(
            "CircuitBreaker: OPENING circuit for #{vendor} after #{fails} consecutive failures (cooldown #{cooldown}ms)"
          )

          :ets.insert(@table, {vendor, :open, fails, now, cooldown, false})
        else
          :ets.insert(@table, {vendor, :closed, fails, 0, cooldown, false})
        end

        :ok

      [{^vendor, :open, fails, _opened, cooldown, _probing}] ->
        # A failed half-open probe (or a straggler in-flight failure):
        # re-open with doubled cooldown.
        next_cd = min(cooldown * 2, @max_cooldown_ms)
        :ets.insert(@table, {vendor, :open, fails + 1, now, next_cd, false})
        :ok
    end
  end

  @doc """
  Run `fun` under the breaker. `fun` must return `{:ok, _}` / `{:error, _}` /
  any term. What counts as a vendor failure is decided by `vendor_failure?`
  (default: `{:error, _}` and raised exceptions). Non-vendor errors (bad
  params, not-found) should be excluded by passing a narrower predicate.
  """
  @spec call(atom(), (-> result), (result -> boolean())) ::
          result | {:error, :circuit_open}
        when result: term()
  def call(vendor, fun, vendor_failure? \\ &default_failure?/1) do
    case allow(vendor) do
      {:error, :circuit_open} ->
        {:error, :circuit_open}

      :ok ->
        try do
          result = fun.()

          if vendor_failure?.(result) do
            failure(vendor)
          else
            success(vendor)
          end

          result
        rescue
          e ->
            failure(vendor)
            reraise e, __STACKTRACE__
        catch
          kind, reason ->
            failure(vendor)
            :erlang.raise(kind, reason, __STACKTRACE__)
        end
    end
  end

  defp default_failure?({:error, _}), do: true
  defp default_failure?(_), do: false

  # The table is created by Autogenesis.Topics.TableOwner at boot; this
  # fallback covers test/iex contexts where the supervisor isn't up.
  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        try do
          :ets.new(@table, [:set, :public, :named_table, read_concurrency: true, write_concurrency: true])
        rescue
          # Raced another process creating it — fine.
          ArgumentError -> :ok
        end

      _ ->
        :ok
    end

    :ok
  end

end
