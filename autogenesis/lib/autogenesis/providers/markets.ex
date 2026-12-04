defmodule Autogenesis.Providers.Markets do
  @moduledoc """
  Markets data provider. Routes by asset class:

    - "stock" symbols  → Finnhub
    - "crypto" symbols → CoinGecko

  Returns a uniform shape regardless of provider, so downstream notification
  rules and AST renderers don't need to special-case.

  Rate limiting is enforced via Topics.RateLimiter at the topic_server level.
  This module does NOT check_out tokens itself — that's the topic server's
  job. Keeps this module pure (easier to test).

  ## Output shape (same as the legacy DataResolver markets mock)

      %{
        "symbol"         => "AAPL",
        "name"           => "Apple Inc.",
        "price"          => "$182.50",
        "price_raw"      => 182.50,
        "change"         => "+$1.50",
        "change_pct"     => "+0.83%",
        "change_raw"     => 1.50,
        "change_pct_raw" => 0.83,
        "direction"      => "up" | "down" | "flat",
        "currency"       => "USD",
        "market_state"   => "open" | "closed" | "pre" | "post",
        "as_of"          => "2026-06-01T19:30:00Z"
      }
  """

  require Logger

  @finnhub_quote_url "https://finnhub.io/api/v1/quote"
  @coingecko_url "https://api.coingecko.com/api/v3/simple/price"

  # Crypto symbol -> CoinGecko id mapping. Top assets by market cap.
  # Long-tail: fall through to fetching the symbols list, but for the
  # MVP this static map covers ~99% of user demand.
  @crypto_ids %{
    "BTC" => "bitcoin",
    "ETH" => "ethereum",
    "USDT" => "tether",
    "BNB" => "binancecoin",
    "SOL" => "solana",
    "XRP" => "ripple",
    "USDC" => "usd-coin",
    "DOGE" => "dogecoin",
    "ADA" => "cardano",
    "AVAX" => "avalanche-2",
    "TRX" => "tron",
    "DOT" => "polkadot",
    # MATIC migrated to POL (2024); keep the legacy mapping for old apps and
    # route POL to the successor token.
    "MATIC" => "matic-network",
    "POL" => "polygon-ecosystem-token",
    "LINK" => "chainlink",
    "TON" => "the-open-network",
    "SHIB" => "shiba-inu",
    "LTC" => "litecoin",
    "BCH" => "bitcoin-cash",
    "UNI" => "uniswap",
    "ATOM" => "cosmos"
  }

  # ====================================================================
  # PUBLIC FETCH
  # ====================================================================

  @doc """
  Fetch market data for a symbol.

  Routes by symbol: crypto if it's in @crypto_ids, otherwise stock.

  Returns {:ok, map} on success or {:error, reason} on failure.
  """
  def fetch(%{"symbol" => symbol}) when is_binary(symbol) do
    sym = String.upcase(String.trim(symbol))

    cond do
      Map.has_key?(@crypto_ids, sym) -> fetch_crypto(sym)
      forex_pair?(sym) -> fetch_forex(sym)
      true -> fetch_stock_or_longtail_crypto(sym)
    end
  end

  # Long-tail crypto ("PEPE") or a coin NAME the translator let through
  # ("BITCOIN"): if Finnhub doesn't know the symbol as a stock, resolve it
  # against CoinGecko's search endpoint (cached process-wide, one lookup per
  # symbol ever) before giving up. Scales without growing any hand-written
  # alias list.
  defp fetch_stock_or_longtail_crypto(sym) do
    case fetch_stock(sym) do
      {:error, "Unknown symbol: " <> _} = err ->
        case lookup_gecko_id(sym) do
          nil -> err
          gecko_id -> fetch_crypto_by_id(sym, gecko_id)
        end

      other ->
        other
    end
  end

  # Bounded ETS cache (was :persistent_term — unbounded, permanent, and a
  # global-GC trigger on every put, keyed by arbitrary user symbols). Hits
  # cache for a week; misses for 6 hours, so a coin listed tomorrow is
  # findable tomorrow instead of never.
  @gecko_cache :markets_gecko_ids
  @gecko_hit_ttl_ms 7 * 24 * 3_600_000
  @gecko_miss_ttl_ms 6 * 3_600_000

  defp lookup_gecko_id(sym) do
    case Autogenesis.BoundedCache.get(@gecko_cache, sym) do
      {:ok, :none} ->
        nil

      {:ok, id} ->
        id

      :miss ->
        id = search_gecko_id(sym)
        ttl = if id, do: @gecko_hit_ttl_ms, else: @gecko_miss_ttl_ms
        Autogenesis.BoundedCache.put(@gecko_cache, sym, id || :none, ttl)
        id
    end
  end

  defp search_gecko_id(sym) do
    case Autogenesis.ProviderHTTP.get(
           :coingecko,
           "https://api.coingecko.com/api/v3/search",
           params: [query: sym],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: %{"coins" => coins}}} when is_list(coins) ->
        match =
          Enum.find(coins, fn c -> is_map(c) and String.upcase(c["symbol"] || "") == sym end) ||
            Enum.find(coins, fn c -> is_map(c) and String.upcase(c["name"] || "") == sym end)

        case match do
          %{"id" => id} when is_binary(id) -> id
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  @watchlist_cap 8

  # WATCHLIST MODE: %{"symbols" => ["AAPL", "BTC", ...]} returns a LIST of
  # quotes (same shape per item as single-symbol mode). Capped at
  # @watchlist_cap symbols. Symbols that fail upstream come back as
  # placeholder rows (price "—", "error" => true) so the watchlist UI keeps
  # its row count; if EVERY symbol fails, returns an error so the TopicServer
  # serves stale.
  #
  # Rate-limit accounting: Providers.topic_config charges poll_cost/1 tokens
  # per poll (one per symbol), so the bucket math matches the real upstream
  # call count.
  def fetch(%{"symbols" => symbols}) when is_list(symbols) do
    syms =
      symbols
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.upcase(String.trim(&1)))
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()
      |> Enum.take(@watchlist_cap)

    if syms == [] do
      {:error, "INVALID_PARAMETERS: markets watchlist requires a non-empty 'symbols' list"}
    else
      # CONCURRENT: the old sequential loop made up to 8 legs of 5s + 1
      # retry each — worst case brushed the TopicServer's 120s fetch
      # deadline. Bounded concurrency keeps wall-clock at ~one leg.
      quotes =
        syms
        |> Task.async_stream(
          fn sym ->
            case fetch(%{"symbol" => sym}) do
              {:ok, q} -> q
              {:error, _reason} -> failed_quote(sym)
            end
          end,
          max_concurrency: 4,
          timeout: 15_000,
          on_timeout: :kill_task,
          ordered: true
        )
        |> Enum.zip(syms)
        |> Enum.map(fn
          {{:ok, q}, _sym} -> q
          {{:exit, _}, sym} -> failed_quote(sym)
        end)

      if Enum.all?(quotes, & &1["error"]) do
        {:error, "all watchlist symbols failed to fetch"}
      else
        {:ok, quotes}
      end
    end
  end

  def fetch(_),
    do: {:error, "INVALID_PARAMETERS: markets requires 'symbol' (or 'symbols' for a watchlist)"}

  @doc """
  Rate-limit token cost of one poll for these params — the real upstream
  call count (one per watchlist symbol; long-tail crypto occasionally costs
  an extra search leg, charged separately at lookup time).
  """
  def poll_cost(%{"symbols" => symbols}) when is_list(symbols),
    do: symbols |> length() |> max(1) |> min(@watchlist_cap)

  def poll_cost(_params), do: 1

  # HONEST FAILURE ROW: every numeric is nil, never 0.0 — the old zeros were
  # numerically live, so a threshold rule (price_raw < X) fired on a failed
  # fetch and a Chart printed a real-looking $0.00. nil reads falsy in
  # gates, renders "--" through formatters, and is skipped by derivations.
  defp failed_quote(sym) do
    %{
      "symbol" => sym,
      "name" => sym,
      "price" => "—",
      "price_raw" => nil,
      "change" => "—",
      "change_pct" => "—",
      "change_raw" => nil,
      "change_pct_raw" => nil,
      "direction" => "flat",
      "currency" => "USD",
      "market_state" => "unknown",
      "as_of" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "error" => true
    }
  end

  # ====================================================================
  # FINNHUB (stocks)
  # ====================================================================

  defp fetch_stock(symbol) do
    case Autogenesis.ProviderHTTP.get(
           :finnhub,
           @finnhub_quote_url,
           [
             params: [symbol: symbol, token: finnhub_key()],
             receive_timeout: 5_000,
             retry: :transient,
             max_retries: 1
           ],
           # The TopicServer poll already charged poll_cost tokens.
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: body}} ->
        normalize_finnhub(symbol, body)

      {:ok, %{status: 429}} ->
        # Provider-side rate limit despite our bucket. Bubble up so the
        # TopicServer can serve stale data with a `stale: true` flag.
        {:error, :provider_rate_limited}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("Finnhub returned #{status} for #{symbol}: #{inspect(body)}")
        {:error, "Finnhub returned status #{status}"}

      {:error, exception} ->
        Logger.warning("Finnhub fetch failed for #{symbol}: #{inspect(exception)}")
        {:error, "Could not reach Finnhub"}
    end
  end

  # Finnhub /quote returns:
  # {"c": current, "d": delta, "dp": delta_pct, "h": high, "l": low, "o": open, "pc": prev_close, "t": timestamp}
  defp normalize_finnhub(symbol, %{"c" => current} = body) when is_number(current) do
    if current == 0 do
      # Finnhub returns all zeros for unknown symbols. Don't store garbage.
      {:error, "Unknown symbol: #{symbol}"}
    else
      change_raw = (body["d"] || 0) * 1.0
      change_pct_raw = (body["dp"] || 0) * 1.0

      direction =
        cond do
          change_raw > 0 -> "up"
          change_raw < 0 -> "down"
          true -> "flat"
        end

      {:ok,
       %{
         "symbol" => symbol,
         "name" => symbol, # company name comes from /profile2 — fetched lazily; cheap enough to omit for v1
         "price" => format_price(current, "USD"),
         "price_raw" => current * 1.0,
         "change" => format_change(change_raw, "USD"),
         "change_pct" => format_pct(change_pct_raw),
         "change_raw" => change_raw,
         "change_pct_raw" => change_pct_raw,
         "direction" => direction,
         "currency" => "USD",
         "market_state" => market_state(),
         "asset_class" => "stock",
         "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
       }}
    end
  end

  defp normalize_finnhub(symbol, _body) do
    {:error, "Unexpected Finnhub response shape for #{symbol}"}
  end

  # ====================================================================
  # FRANKFURTER (forex) — keyless ECB reference rates
  # ====================================================================
  # The prompt has advertised forex pairs ("EUR/USD") since v1, but they
  # were routed to Finnhub's STOCK quote endpoint, which returns zeros for
  # pairs — every forex app got the placeholder. Frankfurter.app serves ECB
  # reference rates keyless. Rates update once per business day (~16:00 CET),
  # so change/percent comes from the last two business days in one
  # time-series call.

  @frankfurter_url "https://api.frankfurter.app"

  defp forex_pair?(sym) do
    case String.split(sym, "/") do
      [base, quote_c] -> byte_size(base) == 3 and byte_size(quote_c) == 3
      _ -> false
    end
  end

  defp fetch_forex(sym) do
    [base, quote_c] = String.split(sym, "/")
    start_date = Date.utc_today() |> Date.add(-7) |> Date.to_iso8601()

    case Autogenesis.ProviderHTTP.get(
           :frankfurter,
           "#{@frankfurter_url}/#{start_date}..",
           [
             params: [from: base, to: quote_c],
             receive_timeout: 5_000,
             retry: :transient,
             max_retries: 1
           ],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: %{"rates" => rates}}} when map_size(rates) > 0 ->
        normalize_forex(sym, base, quote_c, rates)

      {:ok, %{status: 404}} ->
        {:error, "Unknown forex pair: #{sym}"}

      {:ok, %{status: status}} ->
        {:error, "Frankfurter returned status #{status}"}

      {:error, exception} ->
        Logger.warning("Frankfurter fetch failed for #{sym}: #{inspect(exception)}")
        {:error, "Could not reach the forex provider"}
    end
  end

  defp normalize_forex(sym, base, quote_c, rates) do
    points =
      rates
      |> Enum.sort_by(fn {date, _} -> date end)
      |> Enum.map(fn {_date, day_rates} -> day_rates[quote_c] end)
      |> Enum.filter(&is_number/1)

    case points do
      [] ->
        {:error, "No rate data for #{sym}"}

      _ ->
        current = List.last(points)
        previous = Enum.at(points, -2) || current
        change_raw = current - previous
        change_pct_raw = if previous == 0, do: 0.0, else: change_raw / previous * 100

        direction =
          cond do
            change_raw > 0 -> "up"
            change_raw < 0 -> "down"
            true -> "flat"
          end

        {:ok,
         %{
           "symbol" => sym,
           "name" => "#{base}/#{quote_c}",
           # FX convention: 4 decimals, no currency symbol on the rate itself.
           "price" => :erlang.float_to_binary(current * 1.0, decimals: 4),
           "price_raw" => current * 1.0,
           "change" => format_signed(change_raw, 4),
           "change_pct" => format_pct(change_pct_raw),
           "change_raw" => change_raw,
           "change_pct_raw" => change_pct_raw,
           "direction" => direction,
           "currency" => quote_c,
           "market_state" => forex_market_state(),
           "asset_class" => "forex",
           "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
         }}
    end
  end

  defp format_signed(amount, decimals) do
    sign = if amount >= 0, do: "+", else: ""
    sign <> :erlang.float_to_binary(amount * 1.0, decimals: decimals)
  end

  # FX trades ~24/5; ECB reference rates pause on weekends.
  defp forex_market_state do
    if Date.day_of_week(Date.utc_today()) > 5, do: "closed", else: "open"
  end

  # ====================================================================
  # COINGECKO (crypto)
  # ====================================================================

  defp fetch_crypto(symbol) do
    fetch_crypto_by_id(symbol, Map.fetch!(@crypto_ids, symbol))
  end

  defp fetch_crypto_by_id(symbol, gecko_id) do
    case Autogenesis.ProviderHTTP.get(
           :coingecko,
           @coingecko_url,
           [
             params: [
               ids: gecko_id,
               vs_currencies: "usd",
               include_24hr_change: "true",
               include_market_cap: "false",
               include_24hr_vol: "false"
             ],
             receive_timeout: 5_000,
             retry: :transient,
             max_retries: 1
           ],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: body}} ->
        normalize_coingecko(symbol, gecko_id, body)

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("CoinGecko returned #{status} for #{symbol}: #{inspect(body)}")
        {:error, "CoinGecko returned status #{status}"}

      {:error, exception} ->
        Logger.warning("CoinGecko fetch failed for #{symbol}: #{inspect(exception)}")
        {:error, "Could not reach CoinGecko"}
    end
  end

  defp normalize_coingecko(symbol, gecko_id, body) do
    case Map.get(body, gecko_id) do
      %{"usd" => price} = data when is_number(price) ->
        change_pct = (data["usd_24h_change"] || 0) * 1.0
        # CoinGecko's free endpoint doesn't return absolute USD change; we derive it.
        change_raw = price * change_pct / 100.0

        direction =
          cond do
            change_pct > 0 -> "up"
            change_pct < 0 -> "down"
            true -> "flat"
          end

        {:ok,
         %{
           "symbol" => symbol,
           "name" => symbol,
           "price" => format_price(price, "USD"),
           "price_raw" => price * 1.0,
           "change" => format_change(change_raw, "USD"),
           "change_pct" => format_pct(change_pct),
           "change_raw" => change_raw,
           "change_pct_raw" => change_pct,
           "direction" => direction,
           "currency" => "USD",
           # Crypto is 24/7
           "market_state" => "open",
           "asset_class" => "crypto",
           "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
         }}

      _ ->
        {:error, "Unknown crypto symbol: #{symbol}"}
    end
  end

  # ====================================================================
  # ADAPTIVE CADENCE (Providers.topic_config markets adaptive_poll?: true)
  # ====================================================================
  # Crypto trades 24/7 → 30s. Stocks only matter while the market is open
  # (60s); pre/post 5m; nights + weekends 15m. Forex reference rates update
  # once a business day → 1h. Watchlists poll at the fastest member.

  def next_poll_ms(value) when is_list(value) do
    value |> Enum.map(&next_poll_ms/1) |> Enum.min(fn -> 60_000 end)
  end

  def next_poll_ms(%{"asset_class" => "crypto"}), do: 30_000
  def next_poll_ms(%{"asset_class" => "forex"}), do: 60 * 60_000

  def next_poll_ms(%{"market_state" => state}) do
    case state do
      "open" -> 60_000
      "pre" -> 5 * 60_000
      "post" -> 5 * 60_000
      _ -> 15 * 60_000
    end
  end

  def next_poll_ms(_), do: 60_000

  # ====================================================================
  # CLASSIFICATION HELPERS (used by Providers dispatcher)
  # ====================================================================

  @doc """
  Returns the upstream provider key for rate limiting and which polling
  cadence applies. Called by the Topics.Server before kicking off a fetch.
  """
  def classify(%{"symbol" => symbol}) when is_binary(symbol) do
    sym = String.upcase(symbol)

    cond do
      Map.has_key?(@crypto_ids, sym) -> {:coingecko, :crypto}
      forex_pair?(sym) -> {:frankfurter, :forex}
      true -> {:finnhub, :stock}
    end
  end

  def classify(%{"symbols" => symbols}) when is_list(symbols) do
    # Watchlist: rate-limit under finnhub unless EVERY symbol is crypto.
    all_crypto =
      symbols != [] and
        Enum.all?(symbols, fn s ->
          is_binary(s) and Map.has_key?(@crypto_ids, String.upcase(String.trim(s)))
        end)

    if all_crypto, do: {:coingecko, :crypto}, else: {:finnhub, :stock}
  end

  def classify(_), do: {:finnhub, :stock}

  # ====================================================================
  # FORMATTERS
  # ====================================================================

  defp format_price(amount, "USD") when is_number(amount) do
    "$" <> :erlang.float_to_binary(amount * 1.0, decimals: 2)
  end

  # Non-USD (or unknown) currency: ISO-code prefix instead of a symbol —
  # the old USD-only clause was a FunctionClauseError waiting for the first
  # non-USD quote.
  defp format_price(amount, currency) when is_number(amount) do
    "#{currency} " <> :erlang.float_to_binary(amount * 1.0, decimals: 2)
  end

  defp format_price(_, _), do: "—"

  defp format_change(amount, "USD") when is_number(amount) do
    sign = if amount >= 0, do: "+", else: ""
    sign <> "$" <> :erlang.float_to_binary(amount * 1.0, decimals: 2)
  end

  defp format_change(amount, currency) when is_number(amount) do
    sign = if amount >= 0, do: "+", else: ""
    sign <> "#{currency} " <> :erlang.float_to_binary(amount * 1.0, decimals: 2)
  end

  defp format_change(_, _), do: "—"

  defp format_pct(pct) when is_number(pct) do
    sign = if pct >= 0, do: "+", else: ""
    sign <> :erlang.float_to_binary(pct * 1.0, decimals: 2) <> "%"
  end

  # Market state heuristic. NYSE: 9:30am-4pm ET, weekdays.
  # Crude US-only check; fine for v1. Refine later for international markets.
  defp market_state do
    now = DateTime.utc_now()
    # ET is UTC-5 in EST, UTC-4 in EDT. We approximate at UTC-5; off by an hour
    # half the year but doesn't change the "market open?" decision meaningfully.
    et_hour = rem(now.hour - 5 + 24, 24)
    weekday = Date.day_of_week(DateTime.to_date(now))

    cond do
      weekday > 5 -> "closed"
      et_hour < 9 -> "pre"
      et_hour == 9 and now.minute < 30 -> "pre"
      et_hour < 16 -> "open"
      et_hour < 20 -> "post"
      true -> "closed"
    end
  end

  defp finnhub_key do
    Application.get_env(:autogenesis, :finnhub_api_key) ||
      System.get_env("FINNHUB_API_KEY") ||
      raise "FINNHUB_API_KEY not configured"
  end
end
