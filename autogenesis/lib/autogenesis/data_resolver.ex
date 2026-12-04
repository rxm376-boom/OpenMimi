defmodule Autogenesis.DataResolver do
  @moduledoc """
  Resolves a topic + params into a JSON-shaped data map.

  Used by:
    - the `fetch_data` action (runtime, during user interactions)
    - the notification sweeper (background, polling)

  Each topic is a named clause. To add a topic, add a clause and document its
  param shape. Topics that talk to live upstreams should cache via Warehouse.
  """

  require Logger
  alias Autogenesis.Topics

  # ====================================================================
  # TOPIC KEY NORMALIZATION
  # ====================================================================
  # The normalized params each fetch clause passes to Topics.* — i.e. the
  # TopicServer registry key. Exposed so OTHER subscribers (BuildChannel's
  # live-update bridge) land on the SAME server instance DataResolver uses,
  # instead of spawning a duplicate under un-normalized params.
  # Returns nil for topics that aren't TopicServer-managed (web_scrape) or
  # params that don't match the topic's required shape.

  def topic_key_params("markets", %{"symbol" => s}) when is_binary(s),
    do: %{"symbol" => canonical_symbol(s)}

  def topic_key_params("markets", %{"symbols" => symbols}) when is_list(symbols) do
    case normalize_symbols(symbols) do
      [] -> nil
      syms -> %{"symbols" => syms}
    end
  end

  # Lat/lon rounded to 2 decimals (~1.1 km): everyone in the same city shares
  # ONE TopicServer instead of one per raw GPS reading. Units stay in the
  # key when present — metric and imperial genuinely produce different data.
  def topic_key_params("weather", %{"lat" => lat, "lon" => lon} = p)
      when is_number(lat) and is_number(lon) do
    base = %{
      "lat" => Float.round(lat * 1.0, 2),
      "lon" => Float.round(lon * 1.0, 2),
      "name" => p |> Map.get("name", "Location") |> to_string() |> String.trim()
    }

    base =
      case Map.get(p, "units") do
        u when is_binary(u) and u != "" -> Map.put(base, "units", u)
        _ -> base
      end

    # LIVE-DATA-PLAN §1: an event-anchored read asks for the vendor's full
    # horizon. In the key because 16 days and 7 days are different payloads;
    # only the resolver's own anchored clause ever puts it there.
    case Map.get(p, "days") do
      16 -> Map.put(base, "days", 16)
      _ -> base
    end
  end

  # Same city-sharing key as weather; the AQI standard (us vs european) stays in
  # the key because it genuinely produces a different primary number.
  def topic_key_params("air_quality", %{"lat" => lat, "lon" => lon} = p)
      when is_number(lat) and is_number(lon) do
    base = %{
      "lat" => Float.round(lat * 1.0, 2),
      "lon" => Float.round(lon * 1.0, 2),
      "name" => p |> Map.get("name", "Location") |> to_string() |> String.trim()
    }

    case Map.get(p, "standard") do
      s when is_binary(s) and s != "" -> Map.put(base, "standard", s)
      _ -> base
    end
  end

  # LOCAL mode keys on the viewer's position, NOT a league — the provider derives
  # the league from the coords (country -> its leagues; nearest team inside the
  # continent-spanning US ones). Lat/lon rounded to 2 decimals (~1.1 km) so a
  # whole town shares ONE TopicServer, exactly like weather/air_quality. Must
  # precede the league clauses: a local fetch may ALSO carry an explicit league
  # token, and keying that as a league scoreboard would serve the national slate
  # instead of the nearby team's games.
  def topic_key_params("sports", %{"scope" => "local"} = params),
    do: local_sports_key(params)

  def topic_key_params("sports", %{"league" => l, "home" => h, "away" => a} = p)
      when is_binary(l) and is_binary(h) and is_binary(a),
      do:
        with_event_day(
          %{"league" => String.downcase(l), "home" => String.upcase(h), "away" => String.upcase(a)},
          p
        )

  # League standings mode: one server per league table, distinct from that
  # league's scoreboard server. Must precede the scoreboard clause below.
  def topic_key_params("sports", %{"league" => l, "mode" => "standings"}) when is_binary(l),
    do: %{"league" => String.downcase(l), "mode" => "standings"}

  # League scoreboard mode (no matchup): one server per league.
  def topic_key_params("sports", %{"league" => l} = params)
      when is_binary(l) and not is_map_key(params, "home"),
      do: with_event_day(%{"league" => String.downcase(l)}, params)

  def topic_key_params("tv", %{"mode" => "web"}), do: %{"mode" => "web"}

  def topic_key_params("tv", %{"country" => c}) when is_binary(c) and byte_size(c) == 2,
    do: %{"country" => String.upcase(c)}

  # Bare tv params default to the US broadcast schedule.
  def topic_key_params("tv", params) when is_map(params) and map_size(params) == 0,
    do: %{"country" => "US"}

  def topic_key_params("news", params) when is_map(params) do
    case news_key_params(params) do
      nil -> nil
      normalized -> normalized
    end
  end

  def topic_key_params("web_extract", %{"url" => url, "fields" => fields})
      when is_binary(url) and is_list(fields) and fields != [] do
    normalized = Autogenesis.Providers.WebExtract.normalize_fields(fields)
    if normalized == [], do: nil, else: %{"url" => url, "fields" => normalized}
  end

  # Feed sources canonicalize through the SAME pure pattern rewrites the
  # provider uses ("r/foo", a YouTube /channel/ URL, github repo → their
  # feed URLs), so equivalent asks share one TopicServer. Autodiscovery for
  # arbitrary homepages is impure and happens at fetch time, cached.
  def topic_key_params("feed", %{"url" => u}) when is_binary(u) and u != "",
    do: %{"url" => Autogenesis.Providers.Feed.resolve(u)}

  def topic_key_params("feed", %{"source" => u}) when is_binary(u) and u != "",
    do: %{"url" => Autogenesis.Providers.Feed.resolve(u)}

  def topic_key_params("user_activity", %{"build_id" => build_id}) when is_integer(build_id),
    do: %{"build_id" => build_id}

  # HOLIDAYS — keyed by country alone, so every app watching one country
  # shares ONE TopicServer (a nation's holidays are the same for everyone).
  def topic_key_params("holidays", %{"country" => country}) when is_binary(country) do
    case Autogenesis.Providers.Holidays.normalize_country(country) do
      nil -> nil
      cc -> %{"country" => cc}
    end
  end

  # EVENTS — dated-upcoming-list topic (rocket launches first; the contract
  # generalizes). Keyed by kind + optional query filter (a filtered slate is
  # genuinely different data).
  def topic_key_params("events", %{"kind" => kind} = params) when is_binary(kind) do
    case Autogenesis.Providers.Events.normalize_kind(kind) do
      nil ->
        nil

      k ->
        base = %{"kind" => k}

        case Map.get(params, "query") do
          q when is_binary(q) and q != "" ->
            Map.put(base, "query", q |> String.trim() |> String.downcase())

          _ ->
            base
        end
    end
  end

  # platform_stats keys by an ALLOWLISTED time-range so each range is a single
  # shared poll fanned out to everyone viewing that range (never a poller per
  # arbitrary value). Anything outside the allowlist collapses to the default.
  def topic_key_params("platform_stats", %{"range" => r})
      when r in ["7", "21", "90"],
      do: %{"range" => r}

  def topic_key_params("platform_stats", %{"range" => r})
      when r in [7, 21, 90],
      do: %{"range" => to_string(r)}

  def topic_key_params("platform_stats", _params), do: %{"range" => "21"}

  def topic_key_params(_topic, _params), do: nil

  @doc """
  LIVE-DATA-PLAN §2 — the TopicServer key a resolved read ACTUALLY polls, or
  nil when it polls none. Differs from `topic_key_params/2` only for an
  event-anchored weather read: inside the forecast horizon it rides the
  16-day server (projected per read); a past day or one beyond the horizon
  has no live server at all — nothing about it changes while a page is open.
  """
  def live_key_params("weather", %{"__on" => on} = params) when is_binary(on) do
    # MULTIDAY-PLAN §2: the anchor is TODAY while an event that runs several
    # days is on (`__to` is its last day), so the Saturday of a trip is still
    # a live forecast rather than a past day with no server.
    with {:day, _anchor, diff} <- weather_anchor(on, params["__to"], Date.utc_today()),
         true <- diff < Autogenesis.Providers.Weather.horizon_days() do
      topic_key_params("weather", params |> Map.drop(["__on", "__to"]) |> Map.put("days", 16))
    else
      _ -> nil
    end
  end

  def live_key_params(topic, params), do: topic_key_params(topic, params)

  # Shared by topic_key_params/2 and fetch/2 so the subscribe path and the
  # one-shot path land on the SAME TopicServer. nil when coords are missing —
  # location permission off, or an app that hand-wrote {"scope":"local"} into a
  # place the injector doesn't reach.
  # LIVE-DATA-PLAN §1 — the event's day rides the key as "on". `__on` is put
  # on params by the executor ONLY (from `$context.event.date`), never read
  # from the AST, so a page cannot aim a read at a day that is not its own.
  # A different day is a different upstream query, so it is a different
  # server: Saturday's fixture and today's slate never share a poller.
  defp with_event_day(key, %{"__on" => on}) when is_binary(on) do
    case Date.from_iso8601(on) do
      {:ok, _} -> Map.put(key, "on", on)
      _ -> key
    end
  end

  defp with_event_day(key, _params), do: key

  defp local_sports_key(%{"lat" => lat, "lon" => lon} = params)
       when is_number(lat) and is_number(lon) do
    base = %{
      "scope" => "local",
      "lat" => Float.round(lat * 1.0, 2),
      "lon" => Float.round(lon * 1.0, 2)
    }

    # An explicit league token stays in the key: it changes which competition
    # the local slate is drawn from, so it must not collide with the default.
    case Map.get(params, "league") do
      l when is_binary(l) and l != "" -> Map.put(base, "league", String.downcase(l))
      _ -> base
    end
  end

  defp local_sports_key(_params), do: nil

  # Preserve user order (it's their display order); upcase/trim/dedupe/cap to
  # mirror Providers.Markets watchlist normalization so keys collide correctly.
  defp normalize_symbols(symbols) do
    symbols
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&canonical_symbol/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.take(8)
  end

  # The translators are instructed to emit TICKERS, and long-tail names
  # resolve at fetch time via CoinGecko search (Providers.Markets). This
  # tiny map is only the deterministic fast-path for the most common names,
  # so "bitcoin" and "BTC" share one TopicServer even before any fetch.
  @symbol_aliases %{
    "BITCOIN" => "BTC",
    "ETHEREUM" => "ETH",
    "ETHER" => "ETH",
    "SOLANA" => "SOL",
    "DOGECOIN" => "DOGE",
    "CARDANO" => "ADA",
    "RIPPLE" => "XRP",
    "LITECOIN" => "LTC",
    "TETHER" => "USDT",
    "APPLE" => "AAPL",
    "TESLA" => "TSLA",
    "MICROSOFT" => "MSFT",
    "GOOGLE" => "GOOGL",
    "ALPHABET" => "GOOGL",
    "AMAZON" => "AMZN",
    "FACEBOOK" => "META",
    "NVIDIA" => "NVDA",
    "NETFLIX" => "NFLX",
    "S&P 500" => "SPY",
    "S&P500" => "SPY",
    "SP500" => "SPY",
    "NASDAQ" => "QQQ",
    "DOW JONES" => "DIA"
  }

  defp canonical_symbol(s) do
    up = s |> String.trim() |> String.upcase()
    Map.get(@symbol_aliases, up, up)
  end

  defp news_key_params(params) do
    location = params["location"]
    query = params["query"]
    category = params["category"]

    cond do
      # Local mode wins: a place name (usually injected from the device's
      # reverse-geocoded city) routes to the geo headlines feed. Keep the
      # original casing — it's a display-quality place name.
      is_binary(location) and String.trim(location) != "" ->
        %{"location" => String.trim(location)}

      is_binary(query) and query != "" ->
        %{"query" => String.downcase(String.trim(query))}

      is_binary(category) and category != "" ->
        %{"category" => String.downcase(String.trim(category))}

      true ->
        nil
    end
  end

  # ====================================================================
  # HISTORY MODE — any topic's recorded time-series, chart-ready.
  # ====================================================================
  # fetch_data params with "history": true (optional "limit": N, ≤100) return
  # the series DataSnapshots has been recording on every change, OLDEST-FIRST:
  #
  #   map-valued topics (weather/markets single):
  #     [{...topic fields..., "captured_at", "label", "value"}, ...]
  #     where label is a short M/D time label and value is the topic's primary
  #     numeric (markets → price_raw, weather → temperature_raw) — so a Chart
  #     can bind the list DIRECTLY as data_source.
  #
  #   list-valued topics (tv/news/web_extract/scoreboards):
  #     [{"captured_at", "label", "value" (= item count), "items"}, ...]
  #
  # "history_value": "<field>" (optional) names the FIELD whose number is the
  # series metric instead of the topic default. For list-valued topics it reads
  # the FIRST item's field — which is what makes "track a number on any web
  # page over time" work: a web_extract whose schema declares a "price" field
  # charts the price, not the row count (the count of a one-product page is a
  # flat line at 1 that LOOKS like a working chart). A missing/non-numeric
  # field falls back to the topic default rather than fabricating a 0-series.
  #
  # This must be the FIRST fetch clause: it intercepts before topic-specific
  # routing (no TopicServer involved — it's a DB read).
  def fetch(topic, %{"history" => h} = params)
      when is_binary(topic) and (h == true or h == "true") do
    limit =
      case params["limit"] do
        n when is_integer(n) -> n
        _ -> 30
      end

    value_field =
      case params["history_value"] do
        f when is_binary(f) and f != "" -> f
        _ -> nil
      end

    series_params = Map.drop(params, ["history", "limit", "history_value"])

    key_params = topic_key_params(topic, series_params) || series_params

    rows =
      Autogenesis.DataSnapshots.recent(topic, key_params, limit)
      |> Enum.reverse()
      |> Enum.map(&history_entry(topic, &1, value_field))
      |> Enum.reject(&is_nil/1)

    {:ok, rows}
  end

  defp history_entry(topic, %{captured_at: at, data: data}, value_field) do
    iso = at |> DateTime.to_iso8601()
    label = "#{at.month}/#{at.day}"

    case data do
      m when is_map(m) ->
        m
        |> Map.put("captured_at", iso)
        |> Map.put("label", label)
        |> Map.put("value", field_metric(m, value_field) || primary_metric(topic, m))

      l when is_list(l) ->
        list_value =
          case {value_field, list_metric(l, value_field)} do
            # No declared metric: the row count IS the series (news volume etc.).
            {nil, _} -> length(l)
            # Declared metric present: use it.
            {_field, v} when is_number(v) -> v
            # Declared metric MISSING from this snapshot (extraction predates a
            # fix, page temporarily hid the number): drop the point. Falling
            # back to the count would chart a confident flat line of 1s — the
            # wrong-data-that-looks-right failure. Absent beats fabricated.
            {_field, _} -> nil
          end

        case list_value do
          nil ->
            nil

          v ->
            %{
              "captured_at" => iso,
              "label" => label,
              "value" => v,
              "items" => l
            }
        end

      other ->
        %{"captured_at" => iso, "label" => label, "value" => other}
    end
  end

  # The declared history_value field's numeric, or nil (caller falls back).
  defp field_metric(_m, nil), do: nil

  defp field_metric(m, field) when is_map(m) do
    case Map.get(m, field) do
      n when is_number(n) ->
        n

      s when is_binary(s) ->
        case Float.parse(String.replace(s, ~r/[^\d.\-]/, "")) do
          {f, _} -> f
          :error -> nil
        end

      _ ->
        nil
    end
  end

  defp field_metric(_, _), do: nil

  defp list_metric([first | _], field), do: field_metric(first, field)
  defp list_metric(_, _), do: nil

  # ====================================================================
  # FAIL-SOFT TOPIC READS
  # ====================================================================
  # Topics.current_value is a GenServer.call into the TopicServer — and a
  # timeout there is an EXIT, not an {:error}. Uncaught, it unwinds through
  # the ActionExecutor and kills the per-build StateServer mid-update: one
  # slow first fetch (a cold web_extract is scrape + LLM, 10-40s) turned a
  # "Save & check now" tap into a crashed state server and a failed dispatch
  # (build 444). Catch the exit and answer like a cold start ({:ok, nil,
  # false}) — every topic clause already has a nil branch that degrades
  # gracefully (keep prior data / "warming up"), which is exactly the right
  # behavior while the fetch finishes in the background.
  defp safe_current_value(topic, params) do
    Topics.current_value(topic, params)
  catch
    :exit, reason ->
      Logger.warning(
        "Topics.current_value(#{topic}) exited (slow fetch in flight?): #{inspect(reason)}"
      )

      {:ok, nil, false}
  end

  # Cold-start wait, bounded. Replaces the old `:timer.sleep(800)` + one
  # retry, which blocked the calling process a fixed 800ms per cold topic
  # (an app mounting five cold topics stalled ~4s) and still lost to any
  # fetch slower than 800ms. `Topics.await_value` parks on the TopicServer's
  # first-fetch conclusion and returns the moment it lands — typically well
  # under a second, and never longer than the ceiling below (the caller may
  # be inside a per-build StateServer update, so the bound matters).
  @cold_await_ms 5_000

  defp await_current_value(topic, params) do
    case Topics.await_value(topic, params, @cold_await_ms) do
      {:ok, value, stale} -> {:ok, value, stale}
      _ -> {:ok, nil, false}
    end
  catch
    :exit, reason ->
      Logger.warning("Topics.await_value(#{topic}) exited: #{inspect(reason)}")
      {:ok, nil, false}
  end

  defp primary_metric("markets", m), do: m["price_raw"] || 0
  defp primary_metric("weather", m), do: m["temperature_raw"] || 0
  defp primary_metric("air_quality", m), do: m["aqi_raw"] || 0
  defp primary_metric(_topic, m), do: m["value"] || m["price_raw"] || m["temperature_raw"] || 0

  # ====================================================================
  # USER_ACTIVITY — replace existing clause
  # ====================================================================
  # This is now a PushServer-backed topic. current_value semantics are
  # the same; the difference is internal (no poll loop, reacts to PubSub).
  
  # ====================================================================
  # EVENT — the platform's own facts about ONE event (RUNNING-PLAN §2).
  # ====================================================================
  # The topic that lets a host's custom alert watch their own event. Every
  # other topic here reads the world; this one reads the platform, which is
  # exactly the set the rules pipeline could never see: RSVPs, claims, asks,
  # transport, capacity, the outcome and the date all arrive through reserved
  # channel events that write no dispatch_event.
  #
  # Params: {"build_id": <int>, "viewer_id": <int>}. viewer_id is injected by
  # the caller from the rule's owner — never client-supplied — and the read is
  # HOST-GATED (see Autogenesis.EventFacts).
  def fetch("event", %{"build_id" => build_id} = params) when is_integer(build_id) do
    Autogenesis.EventFacts.fetch(build_id, params["viewer_id"])
  end

  def fetch("event", _params) do
    {:error, "event requires build_id (integer)"}
  end

  def fetch("user_activity", %{"build_id" => build_id} = params) when is_integer(build_id) do
    # KEY UNIFICATION: the server key is build_id ONLY — matching
    # topic_key_params/2, which is what the BuildChannel live bridge and the
    # rule canonicalizer subscribe on. The old clause put exclude_user_id /
    # limit into the key under a comment claiming they "don't affect
    # routing", which was false (Registry.key hashes ALL params) — so the
    # one-shot path and the live bridge landed on two different PushServers
    # and live updates went where nobody read them. The optional filters are
    # now applied RESOLVER-SIDE over the shared server's value.
    topic_params = %{"build_id" => build_id}

    case safe_current_value("user_activity", topic_params) do
      {:ok, nil, _} ->
        # PushServer's initial fetch is sync-ish (runs in a send-to-self);
        # fall back to the direct DB read if it hasn't landed. No harm — the
        # PushServer catches up on its init flow.
        case legacy_user_activity_fetch(build_id) do
          {:ok, value} -> {:ok, user_activity_view(value, params)}
          other -> other
        end

      {:ok, value, _} ->
        {:ok, user_activity_view(value, params)}

      {:error, _} ->
        case legacy_user_activity_fetch(build_id) do
          {:ok, value} -> {:ok, user_activity_view(value, params)}
          other -> other
        end
    end
  end

  def fetch("user_activity", _bad_params) do
    {:error, "user_activity requires build_id (integer)"}
  end

  # Legacy fallback: direct DB read. Used only when PushServer is starting
  # up or unavailable.
  defp legacy_user_activity_fetch(build_id) do
    Autogenesis.Providers.UserActivity.fetch(%{"build_id" => build_id})
  end

  # Per-caller view over the SHARED user_activity value: exclude_user_id and
  # limit used to be baked into the server key (splitting one logical
  # subscription into servers per filter combo); they are display filters,
  # so they apply here, after the fetch.
  @user_activity_max_limit 200

  defp user_activity_view(%{"events" => events} = value, params) when is_list(events) do
    events =
      case params["exclude_user_id"] do
        n when is_integer(n) ->
          Enum.reject(events, fn e -> is_map(e) and e["user_id"] == n end)

        _ ->
          events
      end

    limit =
      case params["limit"] do
        n when is_integer(n) and n > 0 -> min(n, @user_activity_max_limit)
        _ -> nil
      end

    events = if limit, do: Enum.take(events, limit), else: events

    value
    |> Map.put("events", events)
    |> Map.put("event_count", length(events))
    |> Map.put("latest_event", List.first(events) || value["latest_event"])
  end

  defp user_activity_view(value, _params), do: value
  
  


  # ====================================================================
  # WEATHER
  # ====================================================================

  # ====================================================================
  # WEATHER, POINTED AT THE EVENT (LIVE-DATA-PLAN §1)
  # ====================================================================
  # `__on` is the event's next date, put on params by the executor when the
  # fetch reads the EVENT's pin (`$context.event.lat/lon`) — never from the
  # AST. Without it this clause never matches and a weather read is "now",
  # byte for byte what it always was. With it, the card is about the day the
  # event is on:
  #
  #   today            the ordinary read, marked as the event's day
  #   1..15 days out   the 16-day read, headlined by THAT day
  #   further out      "Forecast opens Sep 29" – a real state, not `stale`
  #                    (the renderer shimmers stale for ever)
  #   past             how it was: the vendor's record for the day, cached
  #
  # A locked viewer never gets here: their pin resolves nil, so the coordless
  # clause below answers with the gate's sentence as before.
  #
  # MULTIDAY-PLAN §2 — AN EVENT THAT RUNS SEVERAL DAYS. `__to` (its last day,
  # put on by the executor beside `__on`, never from the AST) makes the card
  # about the WHOLE span: while the event is on it reads TODAY live, every
  # event day in the strip carries `is_event_day`, and "how it was" waits for
  # the day after the LAST day. Without `__to` this is the one-day clause it
  # always was.
  def fetch("weather", %{"__on" => on, "lat" => lat, "lon" => lon} = params)
      when is_binary(on) and is_number(lat) and is_number(lon) do
    plain = Map.drop(params, ["__on", "__to"])
    horizon = Autogenesis.Providers.Weather.horizon_days()

    case weather_anchor(on, params["__to"], Date.utc_today()) do
      {:past, first, last} ->
        {:ok, weather_how_it_was(plain, first, last)}

      {:day, date, diff} when diff >= horizon ->
        {:ok, weather_not_yet(plain, date, horizon)}

      {:day, date, diff} ->
        with {:ok, value} <- fetch("weather", Map.put(plain, "days", 16)),
             do: {:ok, weather_for_day(value, date, diff, span_bounds(on, params["__to"]))}

      nil ->
        fetch("weather", plain)
    end
  end

  def fetch("weather", %{"lat" => lat, "lon" => lon} = params) when is_number(lat) and is_number(lon) do
    # KEY UNIFICATION: route through topic_key_params/2 — the SAME normalizer
    # the live bridge and rule canonicalizer use (rounded coords, trimmed
    # name, units-when-present). The old clause passed RAW lat/lon here, so
    # every distinct GPS reading got its own poller AND the bridge's rounded
    # key never matched this one — live weather updates went to a server
    # nobody was reading and the UI only refreshed on the next on_mount.
    topic_params = topic_key_params("weather", params)
  
    case safe_current_value("weather", topic_params) do
      {:ok, nil, _} ->
        case await_current_value("weather", topic_params) do
          {:ok, nil, _} -> {:ok, placeholder_weather(params)}
          {:ok, value, stale} -> {:ok, attach_stale_flag(value, stale)}
        end
  
      {:ok, value, stale} ->
        {:ok, attach_stale_flag(value, stale)}
  
      {:error, reason} ->
        Logger.error("safe_current_value(weather) failed: #{inspect(reason)}")
        {:ok, placeholder_weather(params)}
    end
  end

  # Weather with NO coordinates: location injection found nothing to inject
  # (device location off / permission denied / template cloned without it).
  # Serve the loading-shaped placeholder instead of an error blob so the UI
  # renders cleanly; the next open with location available heals it.
  #
  # EXCEPT WHEN THE COORDINATES ARE BEING WITHHELD, which is DESK-PLAN §0's
  # named consequence. `lat`/`lon` sit behind `GuestPrivacy.allowed?` in
  # `EventContext` (a lat/lon is the address at two decimal places), so a page
  # binding the event's pin resolves nil for a viewer the gate has not
  # admitted — and "Loading…" for ever is honest about where and dishonest
  # about why. The gate's own level rides in on `__locked` (the executor
  # injects it from `$context.event.locked`, exactly as it injects
  # `__caller_build_id` for the app_data topics), so the answer can be a
  # sentence rather than a spinner.
  def fetch("weather", params) when is_map(params) do
    if locked_params?(params) do
      {:ok, locked_weather(params)}
    else
      Logger.warning("weather fetch without coordinates — serving placeholder")
      {:ok, placeholder_weather(params)}
    end
  end

  # ====================================================================
  # AIR QUALITY + POLLEN  (Open-Meteo, mirrors weather)
  # ====================================================================

  def fetch("air_quality", %{"lat" => lat, "lon" => lon} = params) when is_number(lat) and is_number(lon) do
    # KEY UNIFICATION: same normalizer as the live bridge (rounded coords;
    # "standard" in the key only when the AST declares it — the old clause
    # always injected the default here, guaranteeing a key mismatch for any
    # AST that omitted it). The provider itself defaults the standard.
    topic_params = topic_key_params("air_quality", params)

    case safe_current_value("air_quality", topic_params) do
      {:ok, nil, _} ->
        case await_current_value("air_quality", topic_params) do
          {:ok, nil, _} -> {:ok, placeholder_air_quality(params)}
          {:ok, value, stale} -> {:ok, attach_stale_flag(value, stale)}
        end

      {:ok, value, stale} ->
        {:ok, attach_stale_flag(value, stale)}

      {:error, reason} ->
        Logger.error("safe_current_value(air_quality) failed: #{inspect(reason)}")
        {:ok, placeholder_air_quality(params)}
    end
  end

  def fetch("air_quality", params) when is_map(params) do
    if locked_params?(params) do
      {:ok, locked_air_quality(params)}
    else
      Logger.warning("air_quality fetch without coordinates — serving placeholder")
      {:ok, placeholder_air_quality(params)}
    end
  end

  # ====================================================================
  # SPORTS
  # ====================================================================

  # SPORTS — LOCAL mode. params {"scope":"local"} with coords filled in by
  # Builds.inject_location/relocate_action; the provider resolves the viewer's
  # country -> its league and, inside the continent-spanning US leagues, their
  # NEAREST team's recent + upcoming games. Returns a LIST (same per-item shape
  # as scoreboard mode) plus $item.local_team.
  #
  # MUST precede the league clauses below — a local fetch may carry an explicit
  # league token, and the league-only clause would otherwise swallow it and
  # serve the national slate. Without this clause the whole local-sports mode
  # (advertised to the model in ai.ex's LOCAL MODE doctrine and implemented in
  # Providers.Sports) fell through to the unmapped-topic fallback and every
  # local scores section rendered permanently empty.
  def fetch("sports", %{"scope" => "local"} = params) do
    case local_sports_key(params) do
      nil ->
        Logger.warning(
          "sports scope=local without coordinates — serving empty slate (params=#{inspect(params)})"
        )

        {:ok, []}

      normalized ->
        case safe_current_value("sports", normalized) do
          {:ok, nil, _stale} ->
            case await_current_value("sports", normalized) do
              {:ok, nil, _} -> {:ok, []}
              {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
            end

          {:ok, value, stale} ->
            {:ok, attach_stale_list_flag(value, stale)}

          {:error, reason} ->
            Logger.error("safe_current_value(sports local) failed: #{inspect(reason)}")
            {:ok, []}
        end
    end
  end

  def fetch("sports", %{"league" => league, "home" => home, "away" => away} = raw) do
    params =
      with_event_day(
        %{
          "league" => String.downcase(league),
          "home" => String.upcase(home),
          "away" => String.upcase(away)
        },
        raw
      )
  
    case safe_current_value("sports", params) do
      {:ok, nil, _stale} ->
        case await_current_value("sports", params) do
          {:ok, nil, _} -> {:ok, placeholder_sports(league, home, away)}
          {:ok, value, stale} -> {:ok, attach_stale_flag(value, stale)}
        end
  
      {:ok, value, stale} ->
        {:ok, attach_stale_flag(value, stale)}
  
      {:error, reason} ->
        Logger.error("safe_current_value(sports) failed: #{inspect(reason)}")
        {:ok, placeholder_sports(league, home, away)}
    end
  end

  # SPORTS — league standings mode. Returns a LIST of ranked table rows. Must
  # precede the scoreboard clause (which also matches league-only params).
  def fetch("sports", %{"league" => league, "mode" => "standings"}) when is_binary(league) do
    normalized = %{"league" => String.downcase(league), "mode" => "standings"}

    case safe_current_value("sports", normalized) do
      {:ok, nil, _stale} ->
        case await_current_value("sports", normalized) do
          {:ok, nil, _} -> {:ok, []}
          {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
        end

      {:ok, value, stale} ->
        {:ok, attach_stale_list_flag(value, stale)}

      {:error, reason} ->
        Logger.error("safe_current_value(sports standings) failed: #{inspect(reason)}")
        {:ok, []}
    end
  end

  # SPORTS — league scoreboard mode (league only, no matchup). Returns a LIST
  # of games (same per-item shape as the matchup payload).
  def fetch("sports", %{"league" => league} = params)
      when is_binary(league) and not is_map_key(params, "home") do
    normalized = with_event_day(%{"league" => String.downcase(league)}, params)

    case safe_current_value("sports", normalized) do
      {:ok, nil, _stale} ->
        case await_current_value("sports", normalized) do
          {:ok, nil, _} -> {:ok, []}
          {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
        end

      {:ok, value, stale} ->
        {:ok, attach_stale_list_flag(value, stale)}

      {:error, reason} ->
        Logger.error("safe_current_value(sports scoreboard) failed: #{inspect(reason)}")
        {:ok, []}
    end
  end

  # ====================================================================
  # MARKETS
  # ====================================================================

  def fetch("markets", %{"symbol" => symbol} = _params) when is_binary(symbol) do
    # KEY UNIFICATION: canonical_symbol (alias map + upcase), not bare
    # upcase — the live bridge keys on canonical_symbol, so {"symbol":
    # "bitcoin"} used to resolve here as "BITCOIN" while the bridge
    # subscribed to "BTC": two servers, updates to the unread one.
    normalized = %{"symbol" => canonical_symbol(symbol)}
  
    case safe_current_value("markets", normalized) do
      {:ok, nil, _stale} ->
        # First subscriber — TopicServer just started, fetch in progress.
        # Wait briefly for it to land for better UX (avoid a "..." flash
        # when the user opens an app).
        case await_current_value("markets", normalized) do
          {:ok, nil, _} ->
            # Still nothing — provider must be slow/down. Return a placeholder.
            {:ok, placeholder_markets(symbol)}
  
          {:ok, value, stale} ->
            {:ok, attach_stale_flag(value, stale)}
        end
  
      {:ok, value, stale} ->
        {:ok, attach_stale_flag(value, stale)}
  
      {:error, reason} ->
        Logger.error("safe_current_value(markets) failed: #{inspect(reason)}")
        {:ok, placeholder_markets(symbol)}
    end
  end

  # MARKETS — watchlist mode. Returns a LIST of quotes (same per-item shape
  # as single-symbol mode).
  def fetch("markets", %{"symbols" => symbols}) when is_list(symbols) do
    case normalize_symbols(symbols) do
      [] ->
        {:error, "markets watchlist requires a non-empty 'symbols' list"}

      syms ->
        normalized = %{"symbols" => syms}

        case safe_current_value("markets", normalized) do
          {:ok, nil, _stale} ->
            case await_current_value("markets", normalized) do
              {:ok, nil, _} -> {:ok, Enum.map(syms, &placeholder_markets/1)}
              {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
            end

          {:ok, value, stale} ->
            {:ok, attach_stale_list_flag(value, stale)}

          {:error, reason} ->
            Logger.error("safe_current_value(markets watchlist) failed: #{inspect(reason)}")
            {:ok, Enum.map(syms, &placeholder_markets/1)}
        end
    end
  end


  # ====================================================================
  # TV — broadcast/streaming schedules (TVMaze). LIST-shaped.
  # ====================================================================

  def fetch("tv", params) when is_map(params) do
    case topic_key_params("tv", params) do
      nil ->
        {:error, "tv requires {\"country\":\"US\"} (broadcast) or {\"mode\":\"web\"} (streaming)"}

      normalized ->
        case safe_current_value("tv", normalized) do
          {:ok, nil, _stale} ->
            case await_current_value("tv", normalized) do
              {:ok, nil, _} -> {:ok, []}
              {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
            end

          {:ok, value, stale} ->
            {:ok, attach_stale_list_flag(value, stale)}

          {:error, reason} ->
            Logger.error("safe_current_value(tv) failed: #{inspect(reason)}")
            {:ok, []}
        end
    end
  end

  # ====================================================================
  # EVENTS — dated upcoming happenings (rocket launches, …). LIST-shaped:
  # [{id, title, starts_at, ends_at, location, status, url, image_url,
  #   detail, tags}]. Backed by a dedicated per-kind provider (Launch
  # Library 2 for rocket_launches) — the first-class home for "tracker"
  # asks that used to fall through to brittle single-page extraction.
  # ====================================================================

  def fetch("events", %{"kind" => _kind} = params) do
    case topic_key_params("events", params) do
      nil ->
        {:error,
         "events requires a supported \"kind\" (#{Enum.join(Autogenesis.Providers.Events.kinds(), ", ")})"}

      normalized ->
        case safe_current_value("events", normalized) do
          {:ok, nil, _stale} ->
            case await_current_value("events", normalized) do
              {:ok, nil, _} -> {:ok, []}
              {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
            end

          {:ok, value, stale} ->
            {:ok, attach_stale_list_flag(value, stale)}

          {:error, reason} ->
            Logger.error("safe_current_value(events) failed: #{inspect(reason)}")
            {:ok, []}
        end
    end
  end

  def fetch("events", _params) do
    {:error, "events requires {\"kind\": \"rocket_launches\"}"}
  end

  # ====================================================================
  # HOLIDAYS — next-365-days public holidays per country. LIST-shaped
  # (soonest-first, same convention as events): [{id, date, name,
  # local_name, weekday, days_until, is_today, country, nationwide}].
  # TopicServer-managed (6h poll keeps days_until honest); this clause is
  # the one-shot on_mount path, mirroring events.
  # ====================================================================

  def fetch("holidays", %{"country" => _} = params) do
    case topic_key_params("holidays", params) do
      nil ->
        {:error, "holidays requires a 2-letter ISO country code (e.g. {\"country\": \"US\"})"}

      normalized ->
        case safe_current_value("holidays", normalized) do
          {:ok, nil, _stale} ->
            case await_current_value("holidays", normalized) do
              {:ok, nil, _} -> {:ok, []}
              {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
            end

          {:ok, value, stale} ->
            {:ok, attach_stale_list_flag(value, stale)}

          {:error, reason} ->
            Logger.error("safe_current_value(holidays) failed: #{inspect(reason)}")
            {:ok, []}
        end
    end
  end

  def fetch("holidays", _params) do
    {:error, "holidays requires {\"country\": \"US\"} (2-letter ISO code)"}
  end

  # ====================================================================
  # DICTIONARY — one-shot word lookup (Free Dictionary API). MAP-shaped;
  # a miss is {"found": false}, never an error (gate the card on it).
  # Definitions are immutable, so this is a direct cached fetch like
  # geocode — no TopicServer, no subscription.
  # ====================================================================

  def fetch("dictionary", %{"word" => _} = params) do
    Autogenesis.Providers.Dictionary.fetch(params)
  end

  def fetch("dictionary", _params) do
    {:error, "INVALID_PARAMETERS: dictionary requires {\"word\": \"...\"}"}
  end

  # ====================================================================
  # BOOKS — one-shot title/author/ISBN metadata lookup (Open Library).
  # MAP-shaped with a results list + `first` convenience row. Direct
  # cached fetch like geocode/images.
  # ====================================================================

  def fetch("books", %{"query" => _} = params) do
    Autogenesis.Providers.Books.fetch(params)
  end

  def fetch("books", %{"isbn" => _} = params) do
    Autogenesis.Providers.Books.fetch(params)
  end

  def fetch("books", _params) do
    {:error, "INVALID_PARAMETERS: books requires {\"query\": \"...\"} or {\"isbn\": \"...\"}"}
  end

  # ====================================================================
  # WEB EXTRACT — structured rows from any page (scrape + LLM). LIST-shaped.
  # ====================================================================

  def fetch("web_extract", %{"url" => _url, "fields" => _fields} = params) do
    case topic_key_params("web_extract", params) do
      nil ->
        {:error, "web_extract requires a non-empty \"fields\" list"}

      normalized ->
        case safe_current_value("web_extract", normalized) do
          {:ok, nil, _stale} ->
            # Cold start: scrape + extraction can take 10-40s — far beyond the
            # warm wait. Surface an ERROR (not []) so the executor's graceful-
            # degradation guard keeps previously-persisted rows; the live
            # bridge delivers fresh rows to open clients when the fetch lands.
            case await_current_value("web_extract", normalized) do
              {:ok, nil, _} -> {:error, "extraction warming up"}
              {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
            end

          {:ok, value, stale} ->
            {:ok, attach_stale_list_flag(value, stale)}

          {:error, reason} ->
            Logger.error("safe_current_value(web_extract) failed: #{inspect(reason)}")
            {:ok, []}
        end
    end
  end

  # ====================================================================
  # WEB SCRAPE
  # ====================================================================
  # Calls ScraperProxy (which goes through Firecrawl, cached via Warehouse).
  # Returns a stable shape regardless of what the page actually contains, so
  # the LLM's notification rule can reliably reference $state.web_scrape.content_hash.

  def fetch("web_scrape", %{"url" => url}) when is_binary(url) do
    case Autogenesis.ScraperProxy.scrape_url(url) do
      {:ok, markdown} ->
        # Hash NORMALIZED text, not the raw markdown: rotating CDN/utm URLs
        # and whitespace churn otherwise refire "changed" rules on pages
        # whose actual content never moved. Anchor text is kept — a headline
        # change still counts.
        hash =
          markdown
          |> normalize_scrape_text()
          |> then(&:crypto.hash(:sha256, &1))
          |> Base.encode16(case: :lower)
 
        data = %{
          "url" => url,
          "content" => markdown,
          "content_hash" => hash
        }
 
        # History: record ONLY on change. Compare against the latest snapshot's
        # content_hash; record a lightweight entry when the page actually changed
        # (or when there's no prior snapshot). This mirrors the GenServer
        # broadcast_change semantics ("record on change") for the pull path.
        maybe_record_web_scrape(url, hash, markdown)
 
        {:ok, data}
 
      {:error, reason} ->
        Logger.warning("web_scrape failed for #{url}: #{inspect(reason)}")
        {:error, "WEB_SCRAPE_FAILED: #{inspect(reason)}"}
    end
  end
 
  # ====================================================================
  # IMAGES
  # ====================================================================
  # One-shot stock-photo search (Pexels). Static once resolved, so this is a
  # direct fetch like web_scrape — no TopicServer / subscription / polling.
  # Returns {url, thumbnail, photographer, source_url, query}; url is "" when
  # nothing matched (the renderer shows its gradient placeholder).
  def fetch("images", %{"query" => _q} = params) do
    Autogenesis.Providers.Images.fetch(params)
  end

  def fetch("images", _params) do
    {:error, "INVALID_PARAMETERS: images requires a query"}
  end

  # ====================================================================
  # GEOCODE
  # ====================================================================
  # Forward geocode (place/address → coords) for the Map. One-shot, cached in the
  # Warehouse near-permanently. The classic use is "user adds a stop by address →
  # geocode → collection_insert with the resolved lat/lng so it lands on the map".
  # Returns {lat, lon, formatted}; an error on miss leaves the caller's coords
  # unset (the Map drops + notes that marker).
  def fetch("geocode", %{"query" => q}) when is_binary(q) do
    case Autogenesis.Geoapify.geocode(q) do
      {:ok, place} -> {:ok, place}
      {:error, reason} -> {:error, "GEOCODE_FAILED: #{inspect(reason)}"}
    end
  end

  def fetch("geocode", _params) do
    {:error, "INVALID_PARAMETERS: geocode requires a query"}
  end

  # ====================================================================
  # PLACES — "things to do / nearby" POIs (Geoapify Places)
  # ====================================================================
  def fetch("places", params) when is_map(params) do
    Autogenesis.Providers.Places.fetch(params)
  end

  # First-party platform metrics. Normally served live via the TopicServer (one
  # shared poll for all viewers); this one-shot clause covers the on_mount fetch
  # path. Params are ignored — aggregates only.
  def fetch("platform_stats", params) do
    Autogenesis.Providers.PlatformStats.fetch(params)
  end

  # owner_events: the owner's OTHER upcoming public events. The caller build id
  # is injected server-side (ActionExecutor, from $context) and cannot be
  # forged, and there are no user params at all. This is a public
  # LISTING, never records: no event may read another event's data.
  def fetch("owner_events", %{"__caller_build_id" => caller_build_id}) do
    case Autogenesis.Sandbox.get_build(build_id_int(caller_build_id) || -1) do
      %{owner_id: _, id: self_id} = build ->
        # TEAMS-PLAN §2: the HOST's other events – the team's, on a team event.
        {:ok, Autogenesis.Sandbox.list_owner_upcoming_events(Autogenesis.Teams.host_id(build), exclude_build_id: self_id)}

      _ ->
        {:error, "owner_events: caller build not found"}
    end
  end

  def fetch("owner_events", _params) do
    {:error, "owner_events is only available from inside a running event (missing caller context)"}
  end

  defp build_id_int(v) when is_integer(v), do: v
  defp build_id_int(v) when is_float(v), do: trunc(v)

  defp build_id_int(v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp build_id_int(_), do: nil

  # Record a lightweight snapshot only when the content_hash differs from the
  # most recent snapshot for this URL (or there is none yet). Fire-and-forget.
  # Strip the volatile cladding before hashing: markdown link/image targets
  # (rotating signatures, utm params), bare URLs, and whitespace runs.
  defp normalize_scrape_text(markdown) do
    markdown
    # ![alt](url) / [text](url) → keep the alt/anchor text, drop the target
    |> String.replace(~r/\]\([^)]*\)/, "]")
    |> String.replace(~r/https?:\/\/\S+/, "")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp maybe_record_web_scrape(url, hash, markdown) do
    params = %{"url" => url}
 
    last_hash =
      case Autogenesis.DataSnapshots.recent("web_scrape", params) do
        [%{data: %{"content_hash" => h}} | _] -> h
        _ -> nil
      end
 
    if hash != last_hash do
      preview = String.slice(markdown, 0, 500)
 
      Autogenesis.DataSnapshots.record("web_scrape", params, %{
        "url" => url,
        "content_hash" => hash,
        "preview" => preview
      })
    end
 
    :ok
  end

  # NOTE: the legacy duplicate fetch("user_activity", ...) clauses that lived
  # here were dead code — the PushServer-backed clause at the top of this
  # module always matched first. Removed.

  # ====================================================================
  # NEWS
  # ====================================================================
  # TopicServer-managed, polled from Google News RSS (keyless). Returns the
  # documented news list shape: [{headline, summary, source, url,
  # published_at, category, image_url}].

  def fetch("news", params) when is_map(params) do
    case news_key_params(params) do
      nil ->
        {:error, "news requires a non-empty \"query\" or \"category\" param"}

      normalized ->
        case safe_current_value("news", normalized) do
          {:ok, nil, _stale} ->
            case await_current_value("news", normalized) do
              {:ok, nil, _} -> {:ok, placeholder_news(normalized)}
              {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
            end

          {:ok, value, stale} ->
            {:ok, attach_stale_list_flag(value, stale)}

          {:error, reason} ->
            Logger.error("safe_current_value(news) failed: #{inspect(reason)}")
            {:ok, placeholder_news(normalized)}
        end
    end
  end

  def fetch("feed", params) when is_map(params) do
    case topic_key_params("feed", params) do
      nil ->
        {:error, "feed requires a \"url\" param (site, channel, subreddit, or feed URL)"}

      normalized ->
        case safe_current_value("feed", normalized) do
          {:ok, nil, _stale} ->
            case await_current_value("feed", normalized) do
              {:ok, nil, _} -> {:ok, placeholder_feed(normalized)}
              {:ok, value, stale} -> {:ok, attach_stale_list_flag(value, stale)}
            end

          {:ok, value, stale} ->
            {:ok, attach_stale_list_flag(value, stale)}

          {:error, reason} ->
            Logger.error("safe_current_value(feed) failed: #{inspect(reason)}")
            {:ok, placeholder_feed(normalized)}
        end
    end
  end

  defp placeholder_feed(normalized) do
    host =
      case URI.parse(normalized["url"] || "") do
        %URI{host: h} when is_binary(h) -> h
        _ -> "feed"
      end

    [
      %{
        "title" => "Loading the latest from #{host}…",
        "summary" => "",
        "author" => "",
        "source" => host,
        "url" => "",
        "published_at" => "",
        "image_url" => "",
        "id" => "placeholder",
        "stale" => true
      }
    ]
  end

  defp placeholder_news(normalized) do
    label = normalized["location"] || normalized["query"] || normalized["category"] || "news"

    [
      %{
        "headline" => "Loading #{label} headlines…",
        "summary" => "",
        "source" => "",
        "url" => "",
        "published_at" => "",
        "category" => normalized["category"] || "",
        "image_url" => "",
        "stale" => true
      }
    ]
  end

  # News values are LISTS of articles; the map-shaped stale flag doesn't apply.
  defp attach_stale_list_flag(value, true) when is_list(value),
    do: Enum.map(value, fn a -> if is_map(a), do: Map.put(a, "stale", true), else: a end)

  defp attach_stale_list_flag(value, _), do: value

  defp attach_stale_flag(value, true) when is_map(value), do: Map.put(value, "stale", true)
  defp attach_stale_flag(value, _), do: value
  
  # HONEST PLACEHOLDERS. Every numeric is nil, never 0 — this follows
  # placeholder_air_quality (the one that always had it right). The old
  # price_raw: 0.0 was NUMERICALLY LIVE: a threshold rule (price_raw < X)
  # fired on a failed fetch, and a Chart printed a real-looking $0.00.
  # nil degrades cleanly everywhere: gates read it falsy, formatters render
  # "--", derivations skip it.
  defp placeholder_markets(symbol) do
    %{
      "symbol" => String.upcase(symbol),
      "name" => String.upcase(symbol),
      "price" => "—",
      "price_raw" => nil,
      "change" => "—",
      "change_pct" => "—",
      "change_raw" => nil,
      "change_pct_raw" => nil,
      "direction" => "flat",
      "currency" => "USD",
      "market_state" => "unknown",
      "stale" => true,
      "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  # nil scores, not 0-0: the loading state must never look like a real
  # scheduled game (and a "score == 0" trigger must not fire on it).
  defp placeholder_sports(league, home, away) do
    %{
      "league" => String.upcase(league),
      "home_team" => home,
      "home_score" => nil,
      "home_logo" => "",
      "away_team" => away,
      "away_score" => nil,
      "away_logo" => "",
      "status" => "Loading…",
      "is_live" => false,
      "winner" => nil,
      "game_time" => "",
      "stale" => true
    }
  end

  # ── the anchored weather payloads (LIVE-DATA-PLAN §1) ──────────────────
  #
  # Every one keeps the ordinary weather SHAPE, so an old renderer and any
  # page binding `$state.weather.temperature` still draw something true. The
  # headline fields become the event day's; the "now" fields (feels like,
  # humidity, wind) go to "--" rather than describe an afternoon the event is
  # not on. New fields: `for_date`, `for_label`, `observed`, `opens_on`, and
  # `is_event_day` on the forecast strip.

  @week_days ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)

  # How long an open waits for "how it was" before drawing without it.
  @past_days_deadline_ms 4_000

  @now_fields_blank %{
    "feels_like" => "--",
    "feels_like_raw" => nil,
    "humidity" => "--",
    "humidity_raw" => nil,
    "wind_speed" => "--",
    "wind_speed_raw" => nil,
    "wind_direction" => "--",
    "wind_direction_raw" => nil
  }

  @doc false
  def __weather_for_day__(value, date, diff), do: weather_for_day(value, date, diff)
  @doc false
  def __weather_for_day__(value, date, diff, span), do: weather_for_day(value, date, diff, span)
  @doc false
  def __weather_not_yet__(params, date), do: weather_not_yet(params, date, Autogenesis.Providers.Weather.horizon_days())

  @doc """
  MULTIDAY-PLAN §2 — the day an event-anchored weather read is about, from
  `__on` (the first day) and `__to` (the last day, or nil on one day):

    * `{:day, today, 0}`        while the event is on (every day of the span)
    * `{:day, first, diff}`     before it starts
    * `{:past, first, last}`    after its LAST day – "how it was"
    * nil                       `__on` is not a date

  A one-day event is the span `{d, d}`, which is exactly the rule it had.
  """
  def weather_anchor(on, to, %Date{} = today) when is_binary(on) do
    case span_bounds(on, to) do
      {first, last} ->
        cond do
          Date.compare(today, last) == :gt -> {:past, first, last}
          Date.compare(today, first) != :lt -> {:day, today, 0}
          true -> {:day, first, Date.diff(first, today)}
        end

      nil ->
        nil
    end
  end

  def weather_anchor(_on, _to, _today), do: nil

  # `{first, last}` from the anchor params; the last day only when it is a
  # date after the first (the executor puts it on only then, and a page can
  # never put it on at all).
  defp span_bounds(on, to) when is_binary(on) do
    case Date.from_iso8601(on) do
      {:ok, first} ->
        last =
          with true <- is_binary(to),
               {:ok, l} <- Date.from_iso8601(String.slice(to, 0, 10)),
               :gt <- Date.compare(l, first) do
            l
          else
            _ -> first
          end

        {first, last}

      _ ->
        nil
    end
  end

  defp span_bounds(_on, _to), do: nil

  defp weather_for_day(value, date, diff, span \\ nil)

  defp weather_for_day(%{"stale" => true} = value, _date, _diff, _span), do: value
  defp weather_for_day(%{"error" => true} = value, _date, _diff, _span), do: value

  defp weather_for_day(value, date, diff, span) when is_map(value) do
    iso = Date.to_iso8601(date)
    days = value |> Map.get("forecast") |> List.wrap()
    idx = Enum.find_index(days, &(is_map(&1) and &1["date"] == iso))

    # Every day of the event is its day – on a Fri–Sun trip, all three.
    event_day? =
      case span do
        {%Date{} = first, %Date{} = last} ->
          fn d ->
            case is_binary(d) && Date.from_iso8601(d) do
              {:ok, day} -> Date.compare(day, first) != :lt and Date.compare(day, last) != :gt
              _ -> false
            end
          end

        _ ->
          &(&1 == iso)
      end

    strip =
      case idx do
        nil ->
          Enum.take(days, 7)

        i ->
          start = (i - 3) |> max(0) |> min(max(length(days) - 7, 0))

          days
          |> Enum.slice(start, 7)
          |> Enum.map(fn
            %{} = d -> Map.put(d, "is_event_day", event_day?.(d["date"]))
            d -> d
          end)
      end

    base = Map.merge(value, %{"forecast" => strip, "for_date" => iso})

    case {diff, idx && Enum.at(days, idx)} do
      {0, _} ->
        Map.put(base, "for_label", "Today")

      {_, %{} = day} ->
        base
        |> Map.merge(%{
          "for_label" => forecast_label(date, diff),
          "temperature" => with_unit(day["high"], value["temperature"]),
          "temperature_raw" => day["high_raw"],
          "high" => day["high"],
          "low" => day["low"],
          "precip_chance" => day["precip_chance"],
          "precip_chance_raw" => day["precip_chance_raw"],
          "condition" => day_condition(day),
          "icon" => day["icon"] || value["icon"],
          "weather_code" => day["weather_code"],
          "is_day" => true
        })
        |> Map.merge(@now_fields_blank)

      # The vendor's strip does not reach the day (inside the horizon it
      # should): say which day it is rather than pass today off as it.
      _ ->
        base
        |> Map.merge(%{
          "for_label" => forecast_label(date, diff),
          "temperature" => "--",
          "temperature_raw" => nil,
          "condition" => "Forecast coming soon",
          "icon" => "🗓️"
        })
        |> Map.merge(@now_fields_blank)
    end
  end

  defp weather_for_day(value, _date, _diff, _span), do: value

  defp weather_not_yet(params, date, horizon) do
    opens = Date.add(date, -(horizon - 1))

    %{
      "city" => Map.get(params, "name", "Location"),
      "temperature" => "--",
      "temperature_raw" => nil,
      "condition" => "Forecast opens #{Calendar.strftime(opens, "%b %-d")}",
      "icon" => "🗓️",
      "is_day" => true,
      "forecast" => [],
      "for_date" => Date.to_iso8601(date),
      "for_label" => "#{week_day(date)}, #{Calendar.strftime(date, "%b %-d")}",
      "opens_on" => Date.to_iso8601(opens),
      "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
    |> Map.merge(@now_fields_blank)
  end

  # A past day never changes, so it is read once per place/day/units and kept.
  # A vendor failure answers with the loading placeholder, which the executor
  # treats as WORSE than what the page already holds and does not write.
  #
  # MULTIDAY: after an event that ran several days, the strip is each of its
  # days (the first seven), every one `is_event_day`, headlined by the first
  # day's record. One day reads exactly as before.
  defp weather_how_it_was(%{"lat" => lat, "lon" => lon} = params, first, last) do
    units = if Map.get(params, "units") == "metric", do: :metric, else: :imperial

    # The days are read side by side under one deadline, never one after
    # another: this runs while an event is being opened, and a slow vendor
    # times each day out in turn (walk, Journey 34 – a three-day trip's past
    # page waited past the app's join timeout). A day that misses the
    # deadline is left out this time and read on the next open.
    days =
      Date.range(first, last)
      |> Enum.take(7)
      |> Task.async_stream(
        fn date ->
          case past_day(lat, lon, date, units) do
            %{} = day ->
              Map.merge(day, %{"day_name" => date |> week_day() |> String.slice(0, 3), "is_event_day" => true})

            _ ->
              nil
          end
        end,
        max_concurrency: 7,
        timeout: @past_days_deadline_ms,
        on_timeout: :kill_task
      )
      |> Enum.flat_map(fn
        {:ok, %{} = day} -> [day]
        _ -> []
      end)

    case days do
      [day | _] ->
        %{
          "city" => Map.get(params, "name", "Location"),
          "temperature" => with_unit(day["high"], if(units == :metric, do: "°C", else: "°F")),
          "temperature_raw" => day["high_raw"],
          "high" => day["high"],
          "low" => day["low"],
          "condition" => day["condition"],
          "icon" => day["icon"],
          "weather_code" => day["weather_code"],
          "is_day" => true,
          "forecast" => days,
          "for_date" => Date.to_iso8601(first),
          "for_label" => "How it was",
          "observed" => true,
          "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
        }
        |> Map.merge(@now_fields_blank)

      _ ->
        placeholder_weather(params)
    end
  end

  defp past_day(lat, lon, date, units) do
    iso = Date.to_iso8601(date)
    key = {:weather_day, Float.round(lat * 1.0, 2), Float.round(lon * 1.0, 2), iso, units}

    case Autogenesis.BoundedCache.get(:live_data_past_days, key) do
      {:ok, %{} = cached} ->
        cached

      _ ->
        case Autogenesis.Providers.Weather.fetch_day(lat, lon, date, units) do
          {:ok, fresh} ->
            Autogenesis.BoundedCache.put(:live_data_past_days, key, fresh, 7 * 24 * 3_600_000, 5_000)
            fresh

          {:error, reason} ->
            Logger.warning("weather past day #{iso} failed: #{inspect(reason)}")
            nil
        end
    end
  end

  defp week_day(date), do: Enum.at(@week_days, Date.day_of_week(date) - 1)

  # "25°" + the unit "now" is written in ("18°C") → "25°C". The headline says
  # its unit everywhere else, and the live bridge reads the unit to tell two
  # viewers' reads apart (see BuildChannel's resolved bridge).
  defp with_unit(high, now) when is_binary(high) and is_binary(now) do
    case Regex.run(~r/°[CF]$/, now) do
      [unit] -> if String.ends_with?(high, "°"), do: String.trim_trailing(high, "°") <> unit, else: high
      _ -> high
    end
  end

  defp with_unit(high, _now), do: high || "--"

  defp forecast_label(_date, 1), do: "Tomorrow's forecast"
  defp forecast_label(date, _diff), do: "#{week_day(date)}'s forecast"

  defp day_condition(%{"condition" => c, "precip_chance_raw" => p})
       when is_binary(c) and is_number(p) and p >= 20 do
    if Regex.match?(~r/rain|drizzle|shower|thunder/i, c),
      do: "#{c} – #{round(p)}% chance",
      else: "#{c} – #{round(p)}% chance of rain"
  end

  defp day_condition(%{"condition" => c}) when is_binary(c), do: c
  defp day_condition(_), do: "--"

  # THE GATE, said out loud. No "stale" flag: this is not warming up and it
  # will not heal on the next open — the renderer treats a stale map as a
  # source still loading and shimmers it, which is the same permanent
  # spinner in another costume.
  defp locked_weather(params) do
    %{
      "city" => Map.get(params, "name", "The venue"),
      "temperature" => "--",
      "feels_like" => "--",
      "humidity" => "--",
      "wind_speed" => "--",
      "wind_direction" => "--",
      "condition" => "Opens with the address",
      "icon" => "🔒",
      "is_day" => true,
      "forecast" => [],
      "locked" => true,
      "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  # The same sentence for the air topic, which reads the same withheld pin.
  defp locked_air_quality(params) do
    params
    |> placeholder_air_quality()
    |> Map.merge(%{"category" => "Opens with the address", "uv_level" => "--", "locked" => true})
    |> Map.delete("stale")
  end

  # Is the caller's pin being WITHHELD (as opposed to simply absent)?
  defp locked_params?(params) do
    params |> Map.get("__locked") |> to_string() |> String.trim() != ""
  end

  defp placeholder_weather(params) do
    %{
      "city" => Map.get(params, "name", "Location"),
      "temperature" => "--",
      "feels_like" => "--",
      "humidity" => "--",
      "wind_speed" => "--",
      "wind_direction" => "--",
      "condition" => "Loading…",
      "icon" => "🌡️",
      "is_day" => true,
      "forecast" => [],
      "stale" => true,
      "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  # Loading-shaped air-quality blob (no coords yet, or the cache is warming). All
  # numbers nil so the UI shows a clean "loading" state, not fake readings.
  defp placeholder_air_quality(params) do
    %{
      "city" => Map.get(params, "name", "Location"),
      "aqi" => "--",
      "aqi_raw" => nil,
      "category" => "Loading…",
      "standard" => Map.get(params, "standard", "us"),
      "us_aqi" => nil,
      "european_aqi" => nil,
      "dominant" => nil,
      "pm2_5" => "--",
      "pm2_5_raw" => nil,
      "pm10" => "--",
      "pm10_raw" => nil,
      "ozone_raw" => nil,
      "no2_raw" => nil,
      "so2_raw" => nil,
      "co_raw" => nil,
      "uv_index" => "--",
      "uv_index_raw" => nil,
      "uv_level" => "--",
      "pollen_available" => false,
      "grass_pollen_raw" => nil,
      "tree_pollen_raw" => nil,
      "ragweed_pollen_raw" => nil,
      "weed_pollen_raw" => nil,
      "pollen_level" => nil,
      "stale" => true
    }
  end
 

  # ====================================================================
  # FALLBACK
  # ====================================================================

  def fetch(topic, params) do
    Logger.error("Resolver: unmapped topic=#{inspect(topic)} params=#{inspect(params)}")
    {:error, "BAD_INPUT_SPECIFICATION"}
  end
end
