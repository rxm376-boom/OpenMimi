defmodule Autogenesis.Providers.Sports do
  @moduledoc """
  Sports data via TheSportsDB. Supports the major US + European leagues.

  ## Params shape

      %{
        "league" => "nba" | "nfl" | "mlb" | "nhl" | "epl" | "laliga",
        "home"   => "LAL",  # 3-letter code
        "away"   => "BOS"
      }

  ## Output shape (matches the legacy DataResolver sports mock)

      %{
        "league" => "NBA",
        "home_team" => "Los Angeles Lakers",
        "home_score" => 110,
        "home_logo" => "...url...",
        "away_team" => "Boston Celtics",
        "away_score" => 105,
        "away_logo" => "...url...",
        "status" => "Final" | "In Progress" | "Scheduled",
        "is_live" => false,
        "winner" => "home" | "away" | nil,
        "game_time" => "2026-05-29T01:00:00Z"
      }

  ## Caching strategy

  TheSportsDB updates scores during live games. Topic Server polls fast (20s)
  during `is_live: true`, slow (30min) otherwise. The cadence decision is
  made by the TopicServer based on the returned `is_live` flag.
  """

  require Logger
  alias Autogenesis.Warehouse

  @base "https://www.thesportsdb.com/api/v1/json"
  # Catalog (all leagues) is near-static; cache it for a week.
  @catalog_ttl 7 * 24 * 3600
  # A league's team roster (+ geocoded home coords) changes ~yearly; cache long.
  @teams_ttl 30 * 24 * 3600

  # Country (ISO-2, lowercase) -> the leagues that are LOCAL there, best-first.
  # Drives "scope: local": a Spaniard gets LaLiga, an American the US leagues.
  # Tokens resolve through resolve_league (curated map OR the dynamic catalog),
  # so adding a country is one line. Unmapped countries fall back to
  # @local_default. Values may be curated keys or plain names.
  @country_leagues %{
    "us" => ~w(mlb nba nfl nhl mls),
    "ca" => ~w(nhl mls nba mlb),
    "gb" => ["epl"],
    "es" => ["laliga"],
    "it" => ["seriea"],
    "de" => ["bundesliga"],
    "fr" => ["ligue1"],
    "pt" => ["primeira liga"],
    "nl" => ["eredivisie"],
    "be" => ["jupiler pro league"],
    "br" => ["brasileirao serie a"],
    "mx" => ["liga mx"],
    "ar" => ["primera division argentina"],
    "jp" => ["j1 league"],
    "au" => ["a-league"],
    "sa" => ["saudi pro league"],
    "tr" => ["super lig"],
    "gr" => ["super league greece"],
    "ru" => ["russian premier league"],
    "us_soccer" => ["mls"]
  }

  # Leagues whose teams are spread across a continent (a country has MANY) — for
  # these "local" means the NEAREST team, not the national slate. Single-domestic
  # leagues (EPL, LaLiga, …) are already local at the league level, so they show
  # the slate.
  @team_mode_leagues MapSet.new(~w(mlb nba nfl nhl mls))

  # STANDINGS season format differs by league calendar. Most competitions span
  # two calendar years and TheSportsDB labels their table season "YYYY-YYYY"
  # (soccer, plus NBA/NHL). A few play a single calendar year and are labeled
  # "YYYY": NFL (by kickoff year), MLB, MLS, and single-year tournaments. Any
  # league NOT listed here defaults to split-year — that covers the long tail of
  # world soccer resolved dynamically. When the guessed season has no table yet
  # (off-season / a round-zero new season), the fetch falls back to the previous
  # season, so a table is never empty just because the calendar rolled over.
  @single_year_leagues MapSet.new(~w(nfl mlb mls worldcup fifa fifaworldcup))

  # When we can't tell the country (no reverse-geocode), the broadly-followed
  # default. EPL has the widest global audience.
  @local_default "epl"

  # Sanity bound on venue-proximity localization (see venue_fallback/4). The
  # league is already picked from the viewer's country, so this only rejects a
  # match when that lookup was wrong — it is deliberately continental, NOT a
  # metro radius: the nearest club to a viewer in Montana is hours away and
  # still, correctly, theirs.
  @local_radius_km 800

  # League -> TheSportsDB league_id mapping. The single source of truth for which
  # leagues we support. Keys are in NORMALIZED form (lowercase, alphanumeric
  # only) so they match `normalize_key/1` of whatever the model writes — e.g.
  # "World Cup", "world_cup", and "WorldCup" all resolve to "worldcup".
  # Ids are stable (TheSportsDB doesn't renumber); verified via lookupleague.
  # To add a league: look up its idLeague and add a normalized key here.
  @league_ids %{
    "nba" => "4387",
    "nfl" => "4391",
    "mlb" => "4424",
    "nhl" => "4380",
    "epl" => "4328",
    "laliga" => "4335",
    "seriea" => "4332",
    "bundesliga" => "4331",
    "ligue1" => "4334",
    "mls" => "4346",
    "ucl" => "4480",
    # FIFA World Cup (idLeague 4429). Aliases for the phrasings the model uses.
    "worldcup" => "4429",
    "fifa" => "4429",
    "fifaworldcup" => "4429"
  }

  @doc """
  Resolve a league/tournament name to a TheSportsDB league id.

  Three tiers, fast → slow:
    1. the curated `@league_ids` map (stable, zero-latency);
    2. the curated map after stripping a trailing year, so "World Cup 2026" and
       "Euro 2028" land on their evergreen entry;
    3. a DYNAMIC lookup against TheSportsDB's full league catalog (cached a week
       in the Warehouse, and the resolved name→id cached near-permanently), so a
       league we never curated — Copa America, an obscure cup — still resolves to
       a real id and refreshes through the dedicated provider instead of falling
       back to a slow, fuzzy web crawl.

  Returns `{:ok, id}`, `{:error, :not_found}` (definitively no such league — the
  validator rejects the build), or `{:error, transient}` (an API hiccup — the
  validator must NOT reject on this).
  """
  def resolve_league(league) when is_binary(league) do
    key = normalize_key(league)

    cond do
      (id = Map.get(@league_ids, key)) -> {:ok, id}
      (id = Map.get(@league_ids, strip_year(key))) -> {:ok, id}
      true -> dynamic_resolve(key, league)
    end
  end

  def resolve_league(_), do: {:error, :not_found}

  # Lowercase, strip everything non-alphanumeric, so "World Cup" / "world_cup" /
  # "La Liga" all match their normalized curated key.
  defp normalize_key(s) when is_binary(s), do: s |> String.downcase() |> String.replace(~r/[^a-z0-9]/, "")
  defp normalize_key(_), do: ""

  # Drop a trailing 4-digit year ("worldcup2026" -> "worldcup").
  defp strip_year(key), do: Regex.replace(~r/(19|20)\d{2}$/, key, "")

  # ====================================================================
  # DYNAMIC LEAGUE LOOKUP (uncurated leagues, via TheSportsDB's catalog)
  # ====================================================================

  defp dynamic_resolve(key, raw) do
    case Warehouse.fetch("sportsdb_league", %{"q" => key}) do
      %{"id" => id} when is_binary(id) -> {:ok, id}
      _ -> resolve_from_catalog(key, raw)
    end
  end

  defp resolve_from_catalog(key, raw) do
    case catalog() do
      {:ok, leagues} ->
        case find_league(leagues, key, strip_year(key)) do
          %{"idLeague" => id} = match when is_binary(id) ->
            Warehouse.store("sportsdb_league", %{"q" => key}, %{
              "id" => id,
              "name" => match["strLeague"]
            })

            {:ok, id}

          _ ->
            # Catalog miss — the model often names the COUNTRY ("Cyprus")
            # rather than the league. Try the by-country endpoint before a
            # definitive :not_found (which fails the build's live feature).
            country_fallback(key, raw)
        end

      {:error, reason} ->
        # Transient (rate-limit / network) — don't let it fail an otherwise-valid
        # build; the validator treats anything but :not_found as "leave it".
        {:error, reason}
    end
  end

  # First an EXACT normalized match on the league's name or alternate name; then
  # a year-stripped exact match; then a conservative "contains" (only for keys
  # long enough not to match noise).
  defp find_league(leagues, key, bare) do
    Enum.find(leagues, fn l -> exact_name?(l, key) or exact_name?(l, bare) end) ||
      if String.length(bare) >= 5 do
        Enum.find(leagues, fn l -> contains_name?(l, bare) end) ||
          demonym_match(leagues, bare)
      end
  end

  # "cyprus" → "Cypriot First Division": country vs demonym inflection that
  # exact/contains matching can't catch. Conservative shared-4-prefix rule
  # on raw name TOKENS, ordered after exact and contains.
  defp demonym_match(leagues, bare) when byte_size(bare) >= 5 do
    prefix = String.slice(bare, 0, 4)

    Enum.find(leagues, fn l ->
      [l["strLeague"], l["strLeagueAlternate"]]
      |> Enum.filter(&is_binary/1)
      |> Enum.any?(fn name ->
        name
        |> String.downcase()
        |> String.split(~r/[^a-z0-9]+/, trim: true)
        |> Enum.any?(fn tok -> byte_size(tok) >= 5 and String.starts_with?(tok, prefix) end)
      end)
    end)
  end

  defp demonym_match(_leagues, _bare), do: nil

  # TheSportsDB's by-country endpoint (quirk: the array is keyed "countries").
  # Prefer Soccer; within Soccer prefer a top-flight-looking name. Resolutions
  # cache like every other league lookup. Only a 200-with-no-match returns
  # :not_found — transport errors stay transient so builds aren't failed on a
  # hiccup.
  defp country_fallback(key, raw) do
    country =
      raw
      |> String.trim()
      |> String.split(~r/\s+/)
      |> List.first()
      |> String.capitalize()

    case Autogenesis.Topics.RateLimiter.check_out(:sportsdb) do
      {:error, :rate_limited} ->
        {:error, :rate_limited}

      :ok ->
        case Autogenesis.ProviderHTTP.get(
               :sportsdb,
               "#{@base}/#{sportsdb_key()}/search_all_leagues.php",
               [
               params: [c: country],
               receive_timeout: 6_000,
               retry: :transient,
               max_retries: 1
               ],
               rate_limit?: false
             ) do
          {:ok, %{status: 200, body: body}} when is_map(body) ->
            leagues =
              (body["countries"] || body["leagues"] || [])
              |> Enum.filter(&is_map/1)

            case pick_country_league(leagues) do
              %{"idLeague" => id} = match when is_binary(id) ->
                Warehouse.store("sportsdb_league", %{"q" => key}, %{
                  "id" => id,
                  "name" => match["strLeague"]
                })

                Logger.info(
                  "Sports: resolved '#{raw}' via country lookup → #{match["strLeague"]} (#{id})"
                )

                {:ok, id}

              _ ->
                {:error, :not_found}
            end

          {:ok, %{status: 429}} ->
            {:error, :rate_limited}

          {:ok, %{status: status}} ->
            {:error, {:status, status}}

          {:error, _} ->
            {:error, :unreachable}
        end
    end
  end

  @top_flight_words ~w(first premier super pro 1 a division)

  defp pick_country_league(leagues) do
    soccer = Enum.filter(leagues, &(&1["strSport"] == "Soccer"))
    pool = if soccer == [], do: leagues, else: soccer

    Enum.find(pool, fn l ->
      name = String.downcase(l["strLeague"] || "")
      Enum.any?(@top_flight_words, &String.contains?(name, &1))
    end) || List.first(pool)
  end

  defp exact_name?(l, k), do: Enum.any?(league_names(l), &(&1 == k))
  defp contains_name?(l, k), do: Enum.any?(league_names(l), &String.contains?(&1, k))

  defp league_names(l) do
    [l["strLeague"], l["strLeagueAlternate"]]
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&normalize_key/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp catalog do
    case Warehouse.fetch("sportsdb_catalog", %{"v" => "1"}) do
      %{"leagues" => ls, "fetched_at" => at} when is_list(ls) ->
        if fresh?(at, @catalog_ttl), do: {:ok, ls}, else: fetch_catalog()

      _ ->
        fetch_catalog()
    end
  end

  defp fetch_catalog do
    case Autogenesis.Topics.RateLimiter.check_out(:sportsdb) do
      {:error, :rate_limited} ->
        {:error, :rate_limited}

      :ok ->
        case Autogenesis.ProviderHTTP.get(
               :sportsdb,
               "#{@base}/#{sportsdb_key()}/all_leagues.php",
               [
               receive_timeout: 6_000,
               retry: :transient,
               max_retries: 1
               ],
               rate_limit?: false
             ) do
          {:ok, %{status: 200, body: %{"leagues" => ls}}} when is_list(ls) ->
            slim = Enum.map(ls, &Map.take(&1, ~w(idLeague strLeague strLeagueAlternate strSport)))

            # TheSportsDB's full catalog is many hundreds of leagues. A tiny
            # result means the key/tier is capping the endpoint — dynamic
            # resolution silently degrades to "major leagues only", which is
            # exactly the Cyprus-build failure. Make it loud.
            if length(slim) < 100 do
              Logger.warning(
                "TheSportsDB all_leagues returned only #{length(slim)} leagues — " <>
                  "free-tier cap? Long-tail league resolution will rely on the country fallback."
              )
            end

            Warehouse.store("sportsdb_catalog", %{"v" => "1"}, %{"leagues" => slim, "fetched_at" => now_iso()})
            {:ok, slim}

          {:ok, %{status: 429}} ->
            {:error, :rate_limited}

          {:ok, %{status: status}} ->
            Logger.warning("TheSportsDB all_leagues returned #{status}")
            {:error, {:status, status}}

          {:error, exception} ->
            Logger.warning("TheSportsDB all_leagues failed: #{inspect(exception)}")
            {:error, :unreachable}
        end
    end
  end

  defp now_iso, do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp fresh?(iso, ttl) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> DateTime.diff(DateTime.utc_now(), dt, :second) < ttl
      _ -> false
    end
  end

  defp fresh?(_, _), do: false

  # ====================================================================
  # PUBLIC FETCH
  # ====================================================================

  # LOCAL MODE — the user's coords (injected per-user, like weather) decide what's
  # local: their country's league, and within a continent-spanning league (US big
  # four / MLS) their NEAREST team. Degrades step-by-step so it never breaks:
  # nearest-team → that league's slate → the default league's slate. An optional
  # "league" narrows it to one the user picked.
  def fetch(%{"scope" => "local"} = params) do
    lat = params["lat"]
    lon = params["lon"]

    if is_number(lat) and is_number(lon) do
      league_token = params["league"] || primary_local_league(lat, lon)

      case resolve_league(league_token) do
        {:ok, league_id} ->
          key = String.downcase(to_string(league_token))

          if team_mode?(league_token),
            do: local_team_games(league_id, key, lat, lon),
            else: fetch_scoreboard(league_id, key)

        _ ->
          # Couldn't resolve the local league — fall back to the global default.
          case resolve_league(@local_default) do
            {:ok, id} -> fetch_scoreboard(id, @local_default)
            _ -> {:error, "Could not resolve a local league"}
          end
      end
    else
      {:error, "INVALID_PARAMETERS: local sports needs lat/lon (injected at runtime)"}
    end
  end

  @doc """
  Fetch the most recent (or live, if in progress) game for a matchup.
  """
  def fetch(%{"league" => league, "home" => home, "away" => away} = params)
      when is_binary(league) and is_binary(home) and is_binary(away) do
    cond do
      String.length(home) != 3 or String.length(away) != 3 ->
        {:error, "INVALID_PARAMETERS: Team codes must be 3 uppercase letters"}

      true ->
        case resolve_league(league) do
          {:ok, league_id} ->
            fetch_matchup(league_id, String.downcase(league), String.upcase(home), String.upcase(away), day_of(params))

          {:error, :not_found} ->
            {:error, "Unsupported league: #{league}"}

          {:error, _} ->
            {:error, "Could not resolve league '#{league}' right now"}
        end
    end
  end

  # LEAGUE STANDINGS MODE: `%{"league" => l, "mode" => "standings"}` returns the
  # league TABLE as a LIST of ranked rows. Same league codes as scores; the SEASON
  # is derived server-side (the template can't know it — that's the whole point).
  # Must precede the scoreboard clause below, which also matches league-only params.
  def fetch(%{"league" => league, "mode" => "standings"}) when is_binary(league) do
    case resolve_league(league) do
      {:ok, league_id} -> fetch_standings(league_id, String.downcase(league))
      {:error, :not_found} -> {:error, "Unsupported league: #{league}"}
      {:error, _} -> {:error, "Could not resolve league '#{league}' right now"}
    end
  end

  # LEAGUE SCOREBOARD MODE: league-only params return a LIST of games — today's
  # slate when there are games today, otherwise the next scheduled events.
  # Each item has the same shape as the single-matchup payload.
  def fetch(%{"league" => league} = params) when is_binary(league) and not is_map_key(params, "home") do
    case resolve_league(league) do
      {:ok, league_id} -> fetch_scoreboard(league_id, String.downcase(league), day_of(params))
      {:error, :not_found} -> {:error, "Unsupported league: #{league}"}
      {:error, _} -> {:error, "Could not resolve league '#{league}' right now"}
    end
  end

  def fetch(_),
    do:
      {:error,
       "INVALID_PARAMETERS: sports requires {league, home, away} for a matchup or {league} for a scoreboard"}

  # ====================================================================
  # CLASSIFICATION
  # ====================================================================

  @doc """
  Classify a sports topic for rate limiting + cadence decisions.

  Returns `{provider_atom, league_atom}`.
  """
  def classify(_params), do: {:sportsdb, :sports}

  @doc """
  Decide poll cadence based on last fetch result. TopicServer calls this
  every cycle to decide when to fire next.
  """
  def next_poll_ms(last_result) do
    case last_result do
      %{"is_live" => true} -> 20_000
      # Scoreboard mode returns a list — poll fast while ANY game is live.
      games when is_list(games) ->
        if Enum.any?(games, &(is_map(&1) and &1["is_live"] == true)),
          do: 20_000,
          else: 30 * 60_000

      _ -> 30 * 60_000
    end
  end

  # ====================================================================
  # INTERNAL
  # ====================================================================

  # LIVE-DATA-PLAN §1 — THE EVENT'S DAY, not the server's. `"on"` is the ISO
  # date an event-anchored read carries (DataResolver keys on it); without it
  # a matchup and a slate read today, exactly as they always have. A watch
  # party for Saturday used to say "No game today" until Saturday, and again
  # from Sunday.
  defp day_of(%{"on" => on}) when is_binary(on) do
    case Date.from_iso8601(on) do
      {:ok, d} -> {:on, d}
      _ -> :today
    end
  end

  defp day_of(_), do: :today

  defp query_date(:today), do: Date.utc_today()
  defp query_date({:on, d}), do: d

  defp fetch_matchup(league_id, league_key, home, away, day) do
    # TheSportsDB's "eventsday" endpoint gives all games for a date.
    # We hit it for today, then filter by team codes. This is wasteful
    # versus a direct matchup lookup, but TheSportsDB free tier doesn't
    # expose a "find game by teams" endpoint.
    #
    # Better path long-term: use the dedicated "lastevent/$teamid" and
    # "nextevent/$teamid" endpoints once we cache team_code → team_id.
    # For v1, just filter.
    today = day |> query_date() |> Date.to_iso8601()

    url = "#{@base}/#{sportsdb_key()}/eventsday.php"

    case Autogenesis.ProviderHTTP.get(
           :sportsdb,
           url,
           [
           params: [d: today, l: league_id],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
           ],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: %{"events" => events}}} when is_list(events) ->
        find_and_normalize(events, league_key, home, away, day)

      {:ok, %{status: 200, body: %{"events" => nil}}} ->
        # No games today. Return a "Scheduled" placeholder so the UI has
        # something to render rather than throwing an error.
        {:ok, scheduled_placeholder(league_key, home, away, day)}

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("TheSportsDB returned #{status}: #{inspect(body)}")
        {:error, "TheSportsDB returned status #{status}"}

      {:error, exception} ->
        Logger.warning("TheSportsDB fetch failed: #{inspect(exception)}")
        {:error, "Could not reach TheSportsDB"}
    end
  end

  # League scoreboard: today's games, else the league's next scheduled events.
  defp fetch_scoreboard(league_id, league_key), do: fetch_scoreboard(league_id, league_key, :today)

  defp fetch_scoreboard(league_id, league_key, day) do
    today = day |> query_date() |> Date.to_iso8601()

    case Autogenesis.ProviderHTTP.get(
           :sportsdb,
           "#{@base}/#{sportsdb_key()}/eventsday.php",
           [
           params: [d: today, l: league_id],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
           ],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: %{"events" => events}}} when is_list(events) and events != [] ->
        {:ok, Enum.map(events, &normalize_event(&1, league_key))}

      # An anchored slate is THAT day's games or none: "the league's next
      # fixtures" on a watch party for Saturday would be somebody else's day.
      {:ok, %{status: 200, body: _}} when day != :today ->
        {:ok, []}

      {:ok, %{status: 200, body: _}} ->
        fetch_next_events(league_key, league_id)

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("TheSportsDB scoreboard returned #{status}: #{inspect(body)}")
        {:error, "TheSportsDB returned status #{status}"}

      {:error, exception} ->
        Logger.warning("TheSportsDB scoreboard fetch failed: #{inspect(exception)}")
        {:error, "Could not reach TheSportsDB"}
    end
  end

  @doc """
  LIVE-DATA-PLAN §4 — WHERE THE MATCH WENT. The league's next listed fixture
  between these two teams (normalized like any game), or nil. Asked only when
  the event's own day has no such fixture, which is what a postponed or moved
  match looks like from the event's side.
  """
  def next_matchup(league, home, away) when is_binary(league) and is_binary(home) and is_binary(away) do
    with {:ok, league_id} <- resolve_league(league),
         {:ok, games} when is_list(games) <- fetch_next_events(String.downcase(league), league_id) do
      h = String.upcase(home)
      a = String.upcase(away)

      Enum.find(games, fn g ->
        matches_team?(g["home_team"], h) and matches_team?(g["away_team"], a)
      end)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def next_matchup(_, _, _), do: nil

  defp fetch_next_events(league_key, league_id) do
    case Autogenesis.ProviderHTTP.get(
           :sportsdb,
           "#{@base}/#{sportsdb_key()}/eventsnextleague.php",
           [
           params: [id: league_id],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
           ],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: %{"events" => events}}} when is_list(events) ->
        {:ok, events |> Enum.take(12) |> Enum.map(&normalize_event(&1, league_key))}

      {:ok, _} ->
        # No upcoming events listed either (off-season). An empty list renders
        # the app's EmptyState rather than erroring.
        {:ok, []}

      {:error, exception} ->
        Logger.warning("TheSportsDB next-events fetch failed: #{inspect(exception)}")
        {:error, "Could not reach TheSportsDB"}
    end
  end

  defp find_and_normalize(events, league_key, home, away, day) do
    # Match by team short name. TheSportsDB's "strHomeTeamShort" is sometimes
    # nil, in which case we fall through to a fuzzy match on team name.
    match =
      Enum.find(events, fn event ->
        matches_team?(event["strHomeTeamShort"] || event["strHomeTeam"], home) and
          matches_team?(event["strAwayTeamShort"] || event["strAwayTeam"], away)
      end)

    if match do
      {:ok, normalize_event(match, league_key)}
    else
      # Game not found today. Return placeholder rather than error so the
      # UI doesn't go blank when the user's app is "between games."
      {:ok, scheduled_placeholder(league_key, home, away, day)}
    end
  end

  defp matches_team?(nil, _code), do: false

  defp matches_team?(team_str, code) when is_binary(team_str) do
    team_up = String.upcase(team_str)
    String.contains?(team_up, code) or String.starts_with?(team_up, code)
  end

  # TheSportsDB status codes (verified against the live API: strStatus comes
  # back as raw codes like "NS"/"FT"). {display label, live?}
  @status_codes %{
    "NS" => {"Scheduled", false},
    "TBD" => {"Scheduled", false},
    "FT" => {"Final", false},
    "AET" => {"Final (extra time)", false},
    "PEN" => {"Final (penalties)", false},
    "AOT" => {"Final (OT)", false},
    "MATCH FINISHED" => {"Final", false},
    "FINISHED" => {"Final", false},
    "POST" => {"Postponed", false},
    "POSTPONED" => {"Postponed", false},
    "CANC" => {"Canceled", false},
    "CANCELLED" => {"Canceled", false},
    "SUSP" => {"Suspended", false},
    "ABD" => {"Abandoned", false},
    "AWD" => {"Awarded", false},
    "WO" => {"Walkover", false},
    "HT" => {"Halftime", true},
    "1H" => {"1st half", true},
    "2H" => {"2nd half", true},
    "ET" => {"Extra time", true},
    "BT" => {"Break", true},
    "P" => {"Penalties", true},
    "Q1" => {"Q1", true},
    "Q2" => {"Q2", true},
    "Q3" => {"Q3", true},
    "Q4" => {"Q4", true},
    "OT" => {"Overtime", true},
    "LIVE" => {"Live", true},
    "IN PROGRESS" => {"In progress", true}
  }

  defp decode_status(raw, home_score, away_score) do
    key = raw |> to_string() |> String.trim() |> String.upcase()

    cond do
      key == "" ->
        # No status from the API: infer from scores.
        if is_nil(home_score) or is_nil(away_score),
          do: {"Scheduled", false},
          else: {"Final", false}

      Map.has_key?(@status_codes, key) ->
        Map.fetch!(@status_codes, key)

      # Period-like strings ("Q3 4:22", "Top 7th", "2nd Quarter") → live.
      Regex.match?(~r/\b(q[1-4]|quarter|half|inning|period|top|bot(tom)?|live)\b/i, key) ->
        {raw, true}

      true ->
        {raw, false}
    end
  end

  defp normalize_event(event, league_key) do
    raw_status = event["strStatus"] || event["strProgress"] || "Scheduled"
    home_score = parse_score(event["intHomeScore"])
    away_score = parse_score(event["intAwayScore"])
    {status, is_live} = decode_status(raw_status, home_score, away_score)

    winner =
      cond do
        is_nil(home_score) or is_nil(away_score) -> nil
        home_score > away_score -> "home"
        away_score > home_score -> "away"
        true -> nil
      end

    %{
      "league" => String.upcase(league_key),
      "home_team" => event["strHomeTeam"] || "Home",
      # nil (not 0) for an unplayed/scheduled game — a real 0 belongs only to
      # a game that was actually played 0-0. Keeps a scheduled fixture from
      # rendering as a live 0-0 and from tripping "score == 0" triggers.
      "home_score" => home_score,
      "home_logo" => event["strHomeTeamBadge"] || "",
      "away_team" => event["strAwayTeam"] || "Away",
      "away_score" => away_score,
      "away_logo" => event["strAwayTeamBadge"] || "",
      "status" => status,
      "is_live" => is_live,
      "winner" => winner,
      # The host stadium. Displayable ("at LoanDepot Park") and, more
      # importantly, the anchor that lets local mode place a fixture
      # geographically without trusting team names — see venue_fallback/4.
      "venue" => event["strVenue"] || "",
      "game_time" => event_timestamp(event)
    }
  end

  # TheSportsDB's strTimestamp is UTC but carries NO zone designator — the raw
  # value is "2026-07-24T22:45:00". Every consumer that parses a zone-less
  # string reads it as LOCAL time (Dart's DateTime.parse in the renderer
  # included), so a 22:45 UTC first pitch rendered as "10:45 PM" for a viewer in
  # Miami instead of 6:45 PM — the whole slate shifted by the viewer's offset.
  # Emit an unambiguous RFC3339 instant so local-time conversion is correct
  # everywhere, for every app binding $item.game_time.
  defp event_timestamp(event) do
    cond do
      is_binary(event["strTimestamp"]) and event["strTimestamp"] != "" ->
        as_utc_instant(event["strTimestamp"])

      is_binary(event["dateEvent"]) and event["dateEvent"] != "" ->
        case event["strTime"] do
          t when is_binary(t) and t != "" ->
            as_utc_instant("#{event["dateEvent"]}T#{t}")

          # Date with no time: leave it date-only rather than inventing midnight.
          _ ->
            event["dateEvent"]
        end

      true ->
        ""
    end
  end

  defp as_utc_instant(ts) do
    normalized = String.replace(ts, " ", "T")

    cond do
      # Date-only — nothing to anchor, and "2026-07-24Z" isn't valid RFC3339.
      not String.contains?(normalized, "T") -> normalized
      String.ends_with?(normalized, "Z") -> normalized
      # Already carries an explicit ±HH:MM / ±HHMM offset.
      Regex.match?(~r/[+-]\d{2}:?\d{2}$/, normalized) -> normalized
      true -> normalized <> "Z"
    end
  end

  defp parse_score(nil), do: nil
  defp parse_score(""), do: nil

  defp parse_score(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp parse_score(n) when is_integer(n), do: n
  defp parse_score(_), do: nil


  # nil scores, never 0-0: this placeholder is served both for "no game
  # today" AND for "matchup not found in today's slate" (a team-code typo).
  # A real 0-0 would make a typo indistinguishable from a scheduled game and
  # would fire a "score == 0" trigger. nil renders as "–" and reads falsy.
  defp scheduled_placeholder(league_key, home, away, day) do
    %{
      "league" => String.upcase(league_key),
      "home_team" => home,
      "home_score" => nil,
      "home_logo" => "",
      "away_team" => away,
      "away_score" => nil,
      "away_logo" => "",
      "status" => no_game_status(day),
      "is_live" => false,
      "winner" => nil,
      "game_time" => ""
    }
  end

  defp no_game_status(:today), do: "No game today"

  defp no_game_status({:on, d}) do
    if Date.compare(d, Date.utc_today()) == :gt,
      do: "Not scheduled yet",
      else: "No game that day"
  end

  # ====================================================================
  # STANDINGS (league table)
  # ====================================================================

  # Try each candidate season in turn (current, then previous) and normalize the
  # first non-empty table. TheSportsDB's free tier returns an empty HTML body for
  # leagues its table endpoint doesn't cover — that decodes to a non-map body, so
  # it degrades to [] here (an honest EmptyState) rather than an error. On a paid
  # key those same leagues return a real table and this code path is unchanged.
  defp fetch_standings(league_id, league_key) do
    try_standings_seasons(league_id, league_key, season_candidates(league_key))
  end

  defp try_standings_seasons(_id, _key, []), do: {:ok, []}

  defp try_standings_seasons(league_id, league_key, [season | rest]) do
    case Autogenesis.ProviderHTTP.get(
           :sportsdb,
           "#{@base}/#{sportsdb_key()}/lookuptable.php",
           [
           params: [l: league_id, s: season],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
           ],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: %{"table" => rows}}} when is_list(rows) and rows != [] ->
        {:ok, Enum.map(rows, &normalize_standing(&1, league_key, season))}

      # 200 but no usable table for this season (off-season/rollover, or a league
      # the tier doesn't serve) — try the previous season, else degrade to [].
      {:ok, %{status: 200}} ->
        try_standings_seasons(league_id, league_key, rest)

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("TheSportsDB standings returned #{status}: #{inspect(body)}")
        {:error, "TheSportsDB returned status #{status}"}

      {:error, exception} ->
        Logger.warning("TheSportsDB standings fetch failed: #{inspect(exception)}")
        {:error, "Could not reach TheSportsDB"}
    end
  end

  # The season strings to try, best guess first. TheSportsDB labels two-calendar-
  # year competitions "YYYY-YYYY" (soccer, NBA/NHL) and single-year ones "YYYY"
  # (NFL/MLB/MLS, most of the Americas + Nordic soccer, tournaments). We can't
  # know a DYNAMICALLY-resolved league's calendar, so we produce BOTH formats,
  # ordering by the best guess for the league's class, and let try_standings_seasons
  # walk them — the first populated table wins. Split-year uses an August cutover
  # (the previous-season fallback covers later-starting leagues like the NBA);
  # single-year uses the calendar year (NFL belongs to the prior year until March).
  # A real league resolves on its first or second candidate; only a genuinely
  # unserved league walks the whole (deduped, ≤4) list before degrading to [].
  defp season_candidates(league_key) do
    today = Date.utc_today()
    sy = single_year_season(league_key, today)
    single = [Integer.to_string(sy), Integer.to_string(sy - 1)]

    start_year = if today.month >= 8, do: today.year, else: today.year - 1
    split = [split_season(start_year), split_season(start_year - 1)]

    ordered =
      if MapSet.member?(@single_year_leagues, normalize_key(league_key)),
        do: single ++ split,
        else: split ++ single

    Enum.uniq(ordered)
  end

  defp split_season(y), do: "#{y}-#{y + 1}"

  # NFL labels a season by its kickoff (September) year; Jan/Feb still belong to
  # the prior year's season. MLB/MLS/tournaments are plain calendar-year.
  defp single_year_season(league_key, today) do
    if normalize_key(league_key) == "nfl" and today.month <= 2,
      do: today.year - 1,
      else: today.year
  end

  defp normalize_standing(row, league_key, season) do
    gf = int_field(row["intGoalsFor"])
    ga = int_field(row["intGoalsAgainst"])

    diff =
      case row["intGoalDifference"] do
        d when is_binary(d) and d != "" -> int_field(d)
        _ -> gf - ga
      end

    %{
      "league" => String.upcase(league_key),
      "season" => season,
      "rank" => int_field(row["intRank"]),
      "team" => row["strTeam"] || "",
      "badge" => row["strBadge"] || row["strTeamBadge"] || "",
      "played" => int_field(row["intPlayed"]),
      "win" => int_field(row["intWin"]),
      "draw" => int_field(row["intDraw"]),
      "loss" => int_field(row["intLoss"]),
      "goals_for" => gf,
      "goals_against" => ga,
      "goal_diff" => diff,
      "points" => int_field(row["intPoints"]),
      "form" => row["strForm"] || "",
      "zone" => row["strDescription"] || ""
    }
  end

  # TheSportsDB returns numeric fields as strings ("38", "-5"); coerce to int,
  # defaulting to 0 so display/sort never hit a nil.
  defp int_field(v) when is_integer(v), do: v

  defp int_field(v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {n, _} -> n
      :error -> 0
    end
  end

  defp int_field(_), do: 0

  # ====================================================================
  # LOCAL: country -> league, and nearest team within a continent league
  # ====================================================================

  defp team_mode?(token), do: MapSet.member?(@team_mode_leagues, normalize_key(token))

  # The user's country -> its best local league token (global default if unknown).
  defp primary_local_league(lat, lon) do
    case country_of(lat, lon) do
      cc when is_binary(cc) ->
        case Map.get(@country_leagues, cc) do
          [first | _] -> first
          _ -> @local_default
        end

      _ ->
        @local_default
    end
  end

  defp country_of(lat, lon) do
    case Autogenesis.Geo.reverse(lat, lon) do
      {:ok, %{"country_code" => cc}} when is_binary(cc) and cc != "" -> String.downcase(cc)
      _ -> nil
    end
  end

  # Nearest team's recent + upcoming games.
  #
  # The old version degraded straight to the FULL LEAGUE SLATE whenever anything
  # here came up empty, which quietly broke the promise "local" makes: a viewer
  # in Miami got Yankees/Phillies and Guardians/Rays. The common trigger is
  # `fetch_team_games/3`, which uses eventsnext/eventslast — Patreon-tier
  # endpoints that return nothing on the free key — so the fallback fired on
  # EVERY local fetch, not in some rare edge case.
  #
  # Now the degradation stays local at every step: roster nearest-team -> filter
  # the league's own slate to THAT team (nearest_team_slate/3) -> match the
  # viewer's city against the slate (city_slate/4). The full league slate is the
  # last resort, and every step that takes it says why in the log.
  defp local_team_games(league_id, league_key, lat, lon) do
    case nearest_team(teams_for_league(league_id), lat, lon) do
      %{"id" => team_id, "name" => team_name} ->
        case fetch_team_games(team_id, league_key, team_name) do
          {:ok, games} when games != [] ->
            {:ok, games}

          _ ->
            Logger.info(
              "sports local: per-team feed empty for #{team_name} — filtering the league slate instead"
            )

            nearest_team_slate(league_id, league_key, team_name)
        end

      _ ->
        venue_fallback(league_id, league_key, lat, lon)
    end
  end

  # The roster path needs `lookup_all_teams.php`, which is unreliable — it 404s
  # on the paid key and ignores `id` on the free one — so the roster is often
  # empty and there is no nearest team to compute at all.
  #
  # Localize from the SLATE instead, geographically: every event names its
  # VENUE, a venue geocodes to a point (cached by Geoapify), and whoever HOSTS
  # the fixture played nearest the viewer is their local club. Never match a
  # place against a team NAME — team branding is not geography. The "Golden
  # State Warriors" play in San Francisco, the "Arizona Diamondbacks" in
  # Phoenix, the "Minnesota Twins" in Minneapolis, the "New England Patriots" in
  # Foxborough; a city-to-name comparison is wrong in both directions, matching
  # teams that aren't local and missing the one that is.
  defp venue_fallback(league_id, league_key, lat, lon) do
    today = ok_games(fetch_scoreboard(league_id, league_key))

    # Today's slate first — it's already fetched and usually contains the local
    # club. Only reach for upcoming fixtures (a second round of venue
    # geocoding) when today can't place anyone.
    case nearest_home_team(today, lat, lon) do
      team when is_binary(team) ->
        Logger.info("sports local: placed #{team} by venue proximity in #{league_key}")
        {:ok, filter_team_games(today, team)}

      _ ->
        upcoming = ok_games(fetch_next_events(league_key, league_id))

        case nearest_home_team(upcoming, lat, lon) do
          team when is_binary(team) ->
            Logger.info(
              "sports local: placed #{team} by venue proximity in #{league_key} (upcoming fixtures)"
            )

            {:ok, filter_team_games(today ++ upcoming, team)}

          _ ->
            Logger.warning(
              "sports local: no #{league_key} venue within #{@local_radius_km}km of " <>
                "#{lat},#{lon} — serving the full league slate"
            )

            fetch_scoreboard(league_id, league_key)
        end
    end
  end

  # The HOME side of whichever fixture is played closest to the viewer — home,
  # because a venue locates the host, not the visitor. The radius is a sanity
  # guard, not a metro boundary: the league was already chosen by the viewer's
  # country, so this only rejects a nonsense match when that country lookup was
  # wrong. Nil when nothing geocodes or everything is implausibly far.
  defp nearest_home_team(games, lat, lon) do
    games
    |> Enum.map(fn game -> {game["home_team"], venue_km(game["venue"], lat, lon)} end)
    |> Enum.filter(fn {team, km} -> is_binary(team) and team != "" and is_number(km) end)
    |> Enum.min_by(fn {_team, km} -> km end, fn -> nil end)
    |> case do
      {team, km} when km <= @local_radius_km -> team
      _ -> nil
    end
  end

  defp venue_km(venue, lat, lon) when is_binary(venue) and venue != "" do
    case Autogenesis.Geoapify.geocode(venue) do
      {:ok, %{"lat" => vlat, "lon" => vlon}} when is_number(vlat) and is_number(vlon) ->
        haversine(lat, lon, vlat, vlon)

      _ ->
        nil
    end
  end

  defp venue_km(_venue, _lat, _lon), do: nil

  # One team's games carved out of the league-wide feeds. Today's slate first;
  # if they aren't playing today, look ahead at the league's next events so
  # "your local teams" shows their NEXT game rather than everyone else's. An
  # empty list means they simply have no game scheduled — the app renders its
  # own EmptyState, which beats padding the section with strangers.
  #
  # `team_name` always comes from the ROSTER, so this is TheSportsDB's own name
  # matched against TheSportsDB's own slate — one vocabulary, not a guess.
  defp nearest_team_slate(league_id, league_key, team_name) do
    case filter_team_games(ok_games(fetch_scoreboard(league_id, league_key)), team_name) do
      [] ->
        {:ok, filter_team_games(ok_games(fetch_next_events(league_key, league_id)), team_name)}

      mine ->
        {:ok, mine}
    end
  end

  # "local_team" is stamped from the GAME's own side that matched, so a heading
  # bound to $item.local_team carries the canonical slate spelling.
  defp filter_team_games(games, team_name) do
    games
    |> Enum.filter(&team_in_game?(&1, team_name))
    # Today's slate and the upcoming feed overlap; the same fixture must not
    # render twice.
    |> Enum.uniq_by(&{&1["home_team"], &1["away_team"], &1["game_time"]})
    |> Enum.take(10)
    |> Enum.map(fn game -> Map.put(game, "local_team", matched_team(game, team_name)) end)
  end

  defp matched_team(game, team_name) do
    cond do
      same_team?(game["home_team"], team_name) -> game["home_team"]
      same_team?(game["away_team"], team_name) -> game["away_team"]
      true -> team_name
    end
  end

  defp team_in_game?(game, team_name) when is_map(game) do
    same_team?(game["home_team"], team_name) or same_team?(game["away_team"], team_name)
  end

  defp team_in_game?(_game, _team_name), do: false

  # TheSportsDB is consistent about full team names across its endpoints, but a
  # contains-check both ways absorbs the odd "FC"/"Cf" suffix mismatch.
  defp same_team?(a, b) when is_binary(a) and is_binary(b) do
    a = a |> String.trim() |> String.downcase()
    b = b |> String.trim() |> String.downcase()
    a != "" and b != "" and (a == b or String.contains?(a, b) or String.contains?(b, a))
  end

  defp same_team?(_a, _b), do: false

  defp ok_games({:ok, games}) when is_list(games), do: games
  defp ok_games(_), do: []

  # League roster with geocoded home coords, cached. Built once from TheSportsDB's
  # team list + the Geoapify geocoder (each stadium location resolved & cached).
  defp teams_for_league(league_id) do
    case Warehouse.fetch("sportsdb_teams", %{"l" => league_id}) do
      %{"teams" => t, "fetched_at" => at} when is_list(t) ->
        if fresh?(at, @teams_ttl), do: t, else: build_teams(league_id)

      _ ->
        build_teams(league_id)
    end
  end

  defp build_teams(league_id) do
    case Autogenesis.Topics.RateLimiter.check_out(:sportsdb) do
      {:error, :rate_limited} ->
        []

      :ok ->
        case Autogenesis.ProviderHTTP.get(
               :sportsdb,
               "#{@base}/#{sportsdb_key()}/lookup_all_teams.php",
               [
               params: [id: league_id],
               receive_timeout: 6_000,
               retry: :transient,
               max_retries: 1
               ],
               rate_limit?: false
             ) do
          {:ok, %{status: 200, body: %{"teams" => raw}}} when is_list(raw) ->
            teams = raw |> Enum.map(&team_with_coords/1) |> Enum.reject(&is_nil/1)

            if teams != [] do
              Warehouse.store("sportsdb_teams", %{"l" => league_id}, %{
                "teams" => teams,
                "fetched_at" => now_iso()
              })
            end

            teams

          _ ->
            []
        end
    end
  end

  defp team_with_coords(t) when is_map(t) do
    id = t["idTeam"]
    name = t["strTeam"]
    loc = first_present([t["strStadiumLocation"], t["strLocation"], join_loc(name, t["strCountry"])])

    with true <- is_binary(id) and is_binary(name) and is_binary(loc),
         {:ok, %{"lat" => la, "lon" => lo}} <- Autogenesis.Geoapify.geocode(loc) do
      %{"id" => id, "name" => name, "lat" => la, "lon" => lo}
    else
      _ -> nil
    end
  end

  defp team_with_coords(_), do: nil

  defp join_loc(name, country) when is_binary(name) and is_binary(country), do: "#{name}, #{country}"
  defp join_loc(name, _) when is_binary(name), do: name
  defp join_loc(_, _), do: nil

  defp first_present(list), do: Enum.find(list, &(is_binary(&1) and String.trim(&1) != ""))

  defp nearest_team(teams, lat, lon) do
    teams
    |> Enum.filter(&(is_number(&1["lat"]) and is_number(&1["lon"])))
    |> Enum.min_by(fn t -> haversine(lat, lon, t["lat"], t["lon"]) end, fn -> nil end)
  end

  # Great-circle distance in km (no `**`, to stay version-safe).
  defp haversine(lat1, lon1, lat2, lon2) do
    rad = fn d -> d * :math.pi() / 180 end
    p1 = rad.(lat1)
    p2 = rad.(lat2)
    sdp = :math.sin(rad.(lat2 - lat1) / 2)
    sdl = :math.sin(rad.(lon2 - lon1) / 2)
    a = sdp * sdp + :math.cos(p1) * :math.cos(p2) * sdl * sdl
    2 * 6371.0 * :math.asin(:math.sqrt(a))
  end

  # A team's next + last games, normalized and tagged with the team name so the
  # UI can title the section ("Minnesota Twins").
  defp fetch_team_games(team_id, league_key, team_name) do
    next = team_events("eventsnext.php", id: team_id)
    last = team_events("eventslast.php", id: team_id)

    games =
      (next ++ last)
      |> Enum.take(10)
      |> Enum.map(fn e -> e |> normalize_event(league_key) |> Map.put("local_team", team_name) end)

    {:ok, games}
  end

  defp team_events(path, params) do
    case Autogenesis.ProviderHTTP.get(
           :sportsdb,
           "#{@base}/#{sportsdb_key()}/#{path}",
           [
           params: params,
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
           ],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        case body["events"] || body["results"] do
          list when is_list(list) -> list
          _ -> []
        end

      _ ->
        []
    end
  end

  defp sportsdb_key do
    # Free tier: "3" is the public key.
    # Paid (Patreon) tier issues per-user keys.
    Application.get_env(:autogenesis, :sportsdb_api_key) ||
      System.get_env("SPORTSDB_API_KEY") ||
      "3"
  end
end