defmodule Autogenesis.Providers do
  @moduledoc """
  Central dispatch for topic-class → provider module + cadence + server kind.

  Adds three new configurations from the original (markets + sports):
    - weather (poll-based, Open-Meteo)
    - user_activity (push-based, internal DB)

  The :server_kind discriminator tells Topics.ensure_started which
  TopicServer variant to spawn:
    :poll → Autogenesis.Topics.Server (poll loop + RateLimiter)
    :push → Autogenesis.Topics.PushServer (PubSub-driven, hibernates)
  """

  alias Autogenesis.Providers.{
    AirQuality,
    Events,
    Feed,
    Holidays,
    Markets,
    News,
    Sports,
    Tv,
    Weather,
    WebExtract,
    UserActivity,
    PlatformStats
  }

  @doc """
  Topic-class configuration. Returns a map with:

      %{
        server_kind:    :poll | :push,
        provider:       :finnhub | :coingecko | :sportsdb | :openmeteo | :none,
        fetch_mod:      module(),
        fetch_fun:      :fetch,
        default_poll_ms: integer() | nil,
        adaptive_poll?: boolean(),
        push_opts:      %{...} | nil
      }

  or nil for topics still on the legacy pull path (web_scrape).
  """
  def topic_config("markets", params) do
    {provider, _asset_class} = Markets.classify(params)

    %{
      server_kind: :poll,
      provider: provider,
      fetch_mod: Markets,
      fetch_fun: :fetch,
      # One watchlist poll fans into one upstream call PER SYMBOL — the
      # bucket must be charged accordingly (v1 charged 1 token for up to
      # 8-24 calls, quietly blowing the Finnhub/CoinGecko budgets).
      poll_cost: Markets.poll_cost(params),
      default_poll_ms:
        case provider do
          :finnhub -> 60_000
          :coingecko -> 30_000
          # ECB reference rates update once per business day.
          :frankfurter -> 60 * 60_000
        end,
      # Markets.next_poll_ms/1: crypto 30s (24/7), stocks 60s while open but
      # 5m pre/post and 15m closed — nights + weekends are ~70% of the week,
      # so this is the single biggest Finnhub budget saver.
      adaptive_poll?: true,
      push_opts: nil
    }
  end

  def topic_config("sports", _params) do
    %{
      server_kind: :poll,
      provider: :sportsdb,
      fetch_mod: Sports,
      fetch_fun: :fetch,
      # A slate/local poll can fan into several SportsDB calls (events +
      # standings + team lookups); charge a representative cost instead of 1.
      poll_cost: 3,
      default_poll_ms: 30 * 60_000,
      adaptive_poll?: true,
      push_opts: nil
    }
  end

  # EVENTS — dated-upcoming-list topic (rocket launches first). Keyless
  # upstream (Launch Library 2) with a tight free tier; the provider caches
  # via the Warehouse read-through, so the poll is usually a cache hit.
  def topic_config("events", %{"kind" => kind}) when is_binary(kind) do
    case Events.normalize_kind(kind) do
      nil ->
        nil

      _k ->
        %{
          server_kind: :poll,
          provider: :launch_library,
          fetch_mod: Events,
          fetch_fun: :fetch,
          default_poll_ms: 60 * 60_000,
          # Events.next_poll_ms/1: hourly at rest, 5 min when the next event
          # is inside two hours (launch nets slip minute-to-minute near T-0).
          adaptive_poll?: true,
          push_opts: nil
        }
    end
  end

  def topic_config("events", _params), do: nil

  # HOLIDAYS — next-365-days public holidays per country (Nager.Date,
  # keyless). The DATA moves a few times a year and the Warehouse
  # read-through caches the upstream a day; the 6h poll exists to keep the
  # computed days_until/is_today fields honest, not to chase the vendor.
  def topic_config("holidays", %{"country" => country}) when is_binary(country) do
    case Holidays.normalize_country(country) do
      nil ->
        nil

      _cc ->
        %{
          server_kind: :poll,
          provider: :nager,
          fetch_mod: Holidays,
          fetch_fun: :fetch,
          default_poll_ms: 6 * 60 * 60_000,
          adaptive_poll?: false,
          push_opts: nil
        }
    end
  end

  def topic_config("holidays", _params), do: nil

  def topic_config("weather", _params) do
    %{
      server_kind: :poll,
      provider: :openmeteo,
      fetch_mod: Weather,
      fetch_fun: :fetch,
      # 5 minutes — weather changes slowly, and Open-Meteo's free tier
      # is generous (10k requests/day per IP). With one TopicServer per
      # distinct lat/lon, even popular cities are well within budget.
      default_poll_ms: 5 * 60_000,
      adaptive_poll?: false,
      push_opts: nil
    }
  end

  def topic_config("air_quality", _params) do
    %{
      server_kind: :poll,
      provider: :openmeteo,
      fetch_mod: AirQuality,
      fetch_fun: :fetch,
      # Air quality + pollen update hourly at most; 30 min stays fresh and is
      # well within Open-Meteo's free budget (one server per distinct lat/lon).
      default_poll_ms: 30 * 60_000,
      adaptive_poll?: false,
      push_opts: nil
    }
  end

  def topic_config("news", _params) do
    %{
      server_kind: :poll,
      provider: :gnews_rss,
      fetch_mod: News,
      fetch_fun: :fetch,
      # Google News RSS is keyless; 10 minutes is plenty fresh for headlines
      # and keeps us a polite consumer.
      default_poll_ms: 10 * 60_000,
      adaptive_poll?: false,
      push_opts: nil
    }
  end

  # Generic RSS/Atom: one topic covers YouTube channels, subreddits, blogs,
  # podcasts, GitHub releases — anything that publishes a feed. Conditional
  # GETs make unchanged polls near-free, so 15 min stays polite AND fresh.
  def topic_config("feed", %{"url" => url}) when is_binary(url) and url != "" do
    %{
      server_kind: :poll,
      provider: :feed,
      fetch_mod: Feed,
      fetch_fun: :fetch,
      default_poll_ms: 15 * 60_000,
      adaptive_poll?: false,
      push_opts: nil
    }
  end

  def topic_config("feed", _params), do: nil

  def topic_config("tv", _params) do
    %{
      server_kind: :poll,
      provider: :tvmaze,
      fetch_mod: Tv,
      fetch_fun: :fetch,
      # Schedules barely change intraday; the date-rollover at midnight is the
      # main "update". Hourly is plenty and very polite to the free API.
      default_poll_ms: 60 * 60_000,
      adaptive_poll?: false,
      push_opts: nil
    }
  end

  def topic_config("web_extract", %{"url" => url, "fields" => fields})
      when is_binary(url) and is_list(fields) and fields != [] do
    %{
      server_kind: :poll,
      provider: :web_extract_llm,
      fetch_mod: WebExtract,
      fetch_fun: :fetch,
      # Scrape is cached 15 min and the LLM only runs on content change, so a
      # 30-minute poll keeps cost negligible while staying fresh.
      default_poll_ms: 30 * 60_000,
      adaptive_poll?: false,
      push_opts: nil
    }
  end

  # web_extract WITHOUT a schema stays on the legacy pull path (raw markdown
  # via DataResolver's web_scrape-style clause is not TopicServer-managed).
  def topic_config("web_extract", _params), do: nil

  def topic_config("user_activity", %{"build_id" => raw_build_id} = _params) do
    # build_id is injected by Notifications.translate_prompt_to_rule, but after
    # a round-trip through JSONB / the LLM tool-call / the Flutter wire it can
    # come back as a string ("42") rather than an integer (42). Coerce here so
    # a string-typed id doesn't make the whole topic read as unmanaged (which
    # silently skips RuleEvaluator startup and produces no logs at all).
    case coerce_build_id(raw_build_id) do
      nil ->
        nil

      build_id when is_integer(build_id) ->
        %{
          server_kind: :push,
          provider: :none,
          fetch_mod: UserActivity,
          fetch_fun: :fetch,
          default_poll_ms: nil,
          adaptive_poll?: false,
          push_opts: %{
            pubsub_topic: UserActivity.pubsub_topic_for(build_id),
            # Coalesce rapid bursts (e.g. user marks 10 items done quickly)
            # into one refetch.
            coalesce_ms: 250
          }
        }
    end
  end

  # First-party platform metrics. Global (no params), so ALL viewers of the
  # public showcase build share ONE TopicServer — one query batch per poll
  # regardless of audience size. One poll is ~24 separate queries (several
  # full count(*) scans), so the old 60s cadence was ~34k queries/day for
  # metrics that move on a daily scale; 5 minutes is indistinguishable in
  # the UI and 5x cheaper. The real fix (a rollup table) is noted in the
  # provider's moduledoc.
  def topic_config("platform_stats", _params) do
    %{
      server_kind: :poll,
      provider: :none,
      fetch_mod: PlatformStats,
      fetch_fun: :fetch,
      default_poll_ms: 5 * 60_000,
      adaptive_poll?: false,
      push_opts: nil
    }
  end

  # Unmanaged — falls through to legacy DataResolver pull path.
  def topic_config(_topic, _params), do: nil

  # Accept an integer build_id as-is; parse a numeric string ("42") into an
  # integer; reject anything else (nil, non-numeric strings, floats with a
  # fractional part) by returning nil so the topic reads as unmanaged.
  defp coerce_build_id(id) when is_integer(id), do: id

  defp coerce_build_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp coerce_build_id(_), do: nil

  @doc """
  True if a topic class is TopicServer-managed.
  """
  def managed?(topic, params), do: topic_config(topic, params) != nil

  @doc """
  True if a topic uses the push-based PushServer (vs the poll-based Server).
  """
  def push_based?(topic, params) do
    case topic_config(topic, params) do
      %{server_kind: :push} -> true
      _ -> false
    end
  end

  @doc """
  Add 'weather' and 'user_activity' to the list of managed topics that
  the NotificationSweeper should skip. Keep in sync with topic_config/2
  clauses above.
  """
  def managed_topic_list,
    do: [
      "markets",
      "sports",
      "weather",
      "air_quality",
      "news",
      "tv",
      "web_extract",
      "user_activity",
      # Was missing: platform_stats IS managed (topic_config above), so the
      # sweeper was double-evaluating its rules alongside the RuleEvaluator.
      "platform_stats",
      "feed",
      "events",
      "holidays"
    ]
end
