defmodule Autogenesis.ProviderHTTP do
  @moduledoc """
  The one HTTP wrapper for upstream data-provider calls.

  Before this module, every provider hand-rolled its own Req call with its
  own timeout (5s-20s-unset), its own retry policy (`:transient`, `false`,
  custom, unset), its own 429 handling (mapped, unmapped, missing), no
  telemetry, and no circuit breaking. This wrapper owns, in order:

    1. RATE LIMIT   — `RateLimiter.check_out(vendor, cost)`; `cost` is the
                      real upstream call count for this request
    2. BREAKER      — `CircuitBreaker.allow(vendor)`; short-circuits a dead
                      vendor instead of paying tokens to probe it per topic
    3. THE CALL     — Req with a sane default timeout + retry
    4. ACCOUNTING   — breaker success/failure (5xx, 401/403, transport =
                      vendor failure; 4xx otherwise = vendor alive),
                      Retry-After honored by pausing the vendor's bucket,
                      telemetry on every outcome

  Return shape is deliberately Req-compatible so adoption is surgical:

      {:ok, %Req.Response{}}        — any HTTP response (providers keep
                                      their own status handling)
      {:error, :rate_limited}       — bucket empty; serve stale this tick
      {:error, :budget_exhausted}   — daily spend ceiling hit
      {:error, :circuit_open}       — vendor is down; don't bother
      {:error, exception}           — transport error (same as Req)

  Telemetry: `[:autogenesis, :provider, :request]` with measurements
  `%{duration_ms}` and metadata `%{vendor, host, status, outcome}`.
  Outcome ∈ :ok | :http_error | :auth_failed | :rate_limited_upstream |
  :transport_error | :rate_limited_local | :budget_exhausted | :circuit_open.
  """

  alias Autogenesis.CircuitBreaker
  alias Autogenesis.Topics.RateLimiter

  require Logger

  @default_timeout_ms 8_000

  @doc "GET through the wrapper. `req_opts` are passed to Req."
  def get(vendor, url, req_opts \\ [], opts \\ []) do
    request(vendor, :get, url, req_opts, opts)
  end

  @doc "POST through the wrapper."
  def post(vendor, url, req_opts \\ [], opts \\ []) do
    request(vendor, :post, url, req_opts, opts)
  end

  @doc """
  `opts`:
    * `:cost` — rate-limit tokens this request represents (default 1)
    * `:rate_limit?` — set false when the caller already checked out
      (TopicServer poll path does its own checkout)
  """
  def request(vendor, method, url, req_opts \\ [], opts \\ []) do
    cost = Keyword.get(opts, :cost, 1)
    rate_limit? = Keyword.get(opts, :rate_limit?, true)

    with :ok <- maybe_check_out(vendor, cost, rate_limit?),
         :ok <- breaker_allow(vendor, url) do
      do_request(vendor, method, url, req_opts)
    else
      {:error, :rate_limited} = err ->
        emit(vendor, url, 0, nil, :rate_limited_local)
        err

      {:error, :budget_exhausted} = err ->
        emit(vendor, url, 0, nil, :budget_exhausted)
        err

      {:error, :circuit_open} = err ->
        err
    end
  end

  defp maybe_check_out(_vendor, _cost, false), do: :ok
  defp maybe_check_out(vendor, cost, true), do: RateLimiter.check_out(vendor, cost)

  defp breaker_allow(vendor, url) do
    case CircuitBreaker.allow(vendor) do
      :ok ->
        :ok

      {:error, :circuit_open} = err ->
        emit(vendor, url, 0, nil, :circuit_open)
        err
    end
  end

  defp do_request(vendor, method, url, req_opts) do
    started = System.monotonic_time(:millisecond)

    req_opts =
      req_opts
      |> Keyword.put_new(:receive_timeout, @default_timeout_ms)
      |> Keyword.put_new(:retry, :transient)
      |> Keyword.put_new(:max_retries, 1)
      |> Keyword.update!(:retry, fn
        :transient -> &transient_not_rate_limited?/2
        other -> other
      end)

    result =
      try do
        Req.request([method: method, url: url] ++ req_opts)
      rescue
        e -> {:error, e}
      catch
        :exit, reason -> {:error, {:exit, reason}}
      end

    duration = System.monotonic_time(:millisecond) - started

    case result do
      {:ok, %{status: status} = resp} when status in 200..399 ->
        CircuitBreaker.success(vendor)
        emit(vendor, url, duration, status, :ok)
        {:ok, resp}

      {:ok, %{status: 429} = resp} ->
        # The vendor is alive (it answered); don't trip the breaker — pause
        # the local bucket for as long as it asked instead, so every
        # TopicServer on this vendor stops hammering in lockstep.
        CircuitBreaker.success(vendor)
        pause_for_retry_after(vendor, resp)
        emit(vendor, url, duration, 429, :rate_limited_upstream)
        {:ok, resp}

      {:ok, %{status: status} = resp} when status in [401, 403] ->
        # Auth-dead is a vendor-level failure: every call on this key will
        # fail identically, which is exactly what the breaker is for. The
        # distinct outcome tag is what lets a dashboard tell "key revoked"
        # from "vendor down".
        CircuitBreaker.failure(vendor)
        emit(vendor, url, duration, status, :auth_failed)
        {:ok, resp}

      {:ok, %{status: status} = resp} when status >= 500 ->
        CircuitBreaker.failure(vendor)
        emit(vendor, url, duration, status, :http_error)
        {:ok, resp}

      {:ok, %{status: status} = resp} ->
        # Other 4xx: the vendor is fine, the request was wrong (bad symbol,
        # missing page). Never trips the breaker.
        CircuitBreaker.success(vendor)
        emit(vendor, url, duration, status, :http_error)
        {:ok, resp}

      {:error, reason} ->
        CircuitBreaker.failure(vendor)
        emit(vendor, url, duration, nil, :transport_error)
        {:error, reason}
    end
  end

  # Req's `:transient`, less the 429. Req answers a 429 by SLEEPING through the
  # vendor's Retry-After (or its own backoff) and asking again, inside the
  # caller – and the caller is often an event being opened: walk, Journey 34
  # (Oct 3 2026), a past trip's page waited 14 s on a rate-limited weather
  # day and the app gave up on the join. A 429 is the vendor saying "not now"
  # to every caller, so it pauses the vendor's bucket (below) and every call
  # after it answers `:rate_limited` at once; the page keeps what it holds.
  defp transient_not_rate_limited?(_request, %Req.Response{status: status}),
    do: status in [408, 500, 502, 503, 504]

  defp transient_not_rate_limited?(_request, %Req.TransportError{reason: reason}),
    do: reason in [:timeout, :econnrefused, :closed]

  defp transient_not_rate_limited?(_request, %Req.HTTPError{protocol: :http2, reason: reason}),
    do: reason in [:unprocessed, :pool_not_available]

  defp transient_not_rate_limited?(_request, _other), do: false

  # A 429 without a Retry-After still means "not now": the vendor is paused
  # for a short default rather than asked again by the next caller in line.
  @default_rate_limit_pause_ms 30_000

  defp pause_for_retry_after(vendor, resp) do
    with [val | _] <- header_values(resp, "retry-after"),
         {secs, _} <- Integer.parse(to_string(val)),
         true <- secs > 0 do
      pause_vendor(vendor, min(secs, 300) * 1000)
    else
      _ -> pause_vendor(vendor, @default_rate_limit_pause_ms)
    end
  end

  # Drain the bucket and push its refill anchor into the future — with the
  # drip refill, a future last_refill accrues nothing until it arrives.
  defp pause_vendor(vendor, ms) do
    table = :topics_rate_limiter

    case :ets.lookup(table, vendor) do
      [{^vendor, _tokens, capacity, period_ms, _last}] ->
        :ets.insert(table, {vendor, 0, capacity, period_ms, System.system_time(:millisecond) + ms})
        Logger.info("ProviderHTTP: #{vendor} asked for Retry-After — bucket paused #{ms}ms")
        :ok

      _ ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  defp header_values(%{headers: headers}, name) do
    Enum.find_value(headers, [], fn
      {k, v} when is_binary(k) ->
        if String.downcase(k) == name, do: List.wrap(v), else: nil

      _ ->
        nil
    end)
  end

  defp emit(vendor, url, duration_ms, status, outcome) do
    host =
      case URI.parse(to_string(url)) do
        %URI{host: h} when is_binary(h) -> h
        _ -> nil
      end

    :telemetry.execute(
      [:autogenesis, :provider, :request],
      %{duration_ms: duration_ms},
      %{vendor: vendor, host: host, status: status, outcome: outcome}
    )
  rescue
    _ -> :ok
  end
end
