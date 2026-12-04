defmodule Autogenesis.Conditions do
  @moduledoc """
  CARE-PLAN §2c — WORLD READERS: what the day itself will throw at the
  event, read from the providers the platform already has and pointed at
  the lifecycle. Each reader is `(build, today) -> fact | nil`, pure over
  its inputs, and degrades to nil on any provider error — conditions are a
  courtesy, never load-bearing.

    weather/2     the venue's daily forecast for the event's date, when it
                  is inside the provider's 7-day window — plus (DESK-PLAN §1)
                  the surrounding week as a strip, each day carrying its own
                  hours, off the same fetch, for the desk's forecast sheet
    daylight/2    sunset at the venue on the date vs. the start/end time
    air/2         day-of AQI + UV at the venue (the day itself only)
    collisions/2  a public holiday on the date (country from the venue)
    match/3       LIVE-DATA-PLAN §4 — the fixture a watch party is built
                  around, read BY CONVENTION off the page's own sports
                  matchup fetch (no field, no pointer): on the event's day,
                  its kickoff at the venue's clock, or where it went

  Everything keys on the build's `location` lat/lon (Sandbox geocodes an
  address once at save) and `lifecycle_next`; `setting` (outdoor | indoor |
  mixed | unknown) decides whether the weather-shaped facts are RELEVANT —
  they are still read (the host may ask), but only the watchers for an
  outdoor/mixed event speak up about them.

  `refresh/2` computes the set once and caches it in the `conditions` Store
  row keyed by the day it was computed for (the sweeper runs it daily inside
  the window); `for_build/1` reads the cache so the desk and the assistant
  never hit a provider on open.

  MULTIDAY-PLAN §2 — AN EVENT THAT RUNS SEVERAL DAYS. The window is "the
  event's days overlap today .. today + 7", so a Fri–Sun trip keeps
  refreshing through Sunday. The single-day facts (`weather`, `daylight`)
  describe `focus_day/2` – today while the event is on, else its first day –
  and keep their one-day shape. Alongside them, a several-day event's set
  carries `"span"`: one entry per event day inside the forecast horizon
  (`span_entries/5`), read through `days/2`, which answers the same list
  shape for a one-day event too. A one-day event's cached set is exactly what
  it was.
  """

  require Logger

  alias Autogenesis.{Occurrence, Sandbox}

  @window_days 7
  @store_key "conditions"

  # ── the cached set ─────────────────────────────────────────────────────────

  @doc "The cached conditions for a build (%{} when never computed / stale)."
  def for_build(%{id: id}) when is_integer(id) do
    case Sandbox.Store.get_raw(id, @store_key, nil) do
      %{"facts" => %{} = facts} -> facts
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  def for_build(_), do: %{}

  @doc """
  Compute and cache every reader for the build's next date. Returns the
  facts map (possibly empty). Called by the LifecycleSweeper inside the
  window and by the desk when the cache is for another day.
  """
  def refresh(build, today \\ Date.utc_today()) do
    facts = compute(build, today)

    Sandbox.Store.put_quiet(build.id, @store_key, %{
      "for" => Date.to_iso8601(today),
      "date" => date_key(build, today),
      # WHAT THIS SET DESCRIBES, not just when it was computed. See `fresh?/2`.
      "pin" => pin_string(build),
      "facts" => facts
    })

    facts
  rescue
    _ -> %{}
  end

  @doc """
  Is the cached set still ABOUT this event — the same day, the same date and
  the same place?

  IT USED TO ASK ONLY THE DAY, and that is a forecast for somewhere the event
  no longer is. Everything in here is read at the venue's lat/lon for the
  event's date (`weather/2`, `daylight/2`, `air/2` and the holiday's country
  all key on one or the other), so moving the venue on Tuesday left the desk
  reading Monday's forecast for the old city until Wednesday's sweep — and
  moving the DATE did the same, while `refresh/2` had been storing that date
  all along and nothing compared it.

  A row written before this existed carries no `pin`, so it reads as stale
  once and heals on the next read. An event with no location compares nil to
  nil and is unaffected.
  """
  def fresh?(build, today \\ Date.utc_today()) do
    case Sandbox.Store.get_raw(build.id, @store_key, nil) do
      %{"for" => for_day} = row ->
        for_day == Date.to_iso8601(today) and
          Map.get(row, "date") == date_key(build, today) and
          Map.get(row, "pin") == pin_string(build)

      _ ->
        false
    end
  rescue
    _ -> false
  end

  @doc """
  All readers, uncached: %{weather, daylight, air, collisions, match, span}
  minus the nils. `span` only on an event that runs several days.

  ONE forecast read and ONE holiday read feed every reader (the daylight
  reader used to fetch the forecast a second time through `weather/2`).
  """
  def compute(build, today \\ Date.utc_today()) do
    raw = forecast(build, today)
    wx = weather_from(build, today, raw)
    air = air(build, today)
    hol = holidays(build)

    # Only when some day has something to say: a list of bare dates (no pin,
    # nothing forecast yet) is not a condition.
    span =
      case span_entries(build, today, raw, hol, air) do
        [] -> nil
        list -> if Enum.any?(list, &(map_size(&1) > 4)), do: list
      end

    [
      weather: wx,
      daylight: daylight_from(wx, build),
      air: air,
      collisions: first_holiday(build, today, hol),
      match: match(build, today, wx && wx["utc_offset"]),
      span: span
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new(fn {k, v} -> {Atom.to_string(k), v} end)
  end

  # ── relevance ──────────────────────────────────────────────────────────────

  @doc "Do the weather-shaped readers matter for this event?"
  # VIRTUAL-PLAN §1: a virtual event is never outdoors, whatever `setting` says
  # — nobody is standing anywhere. A HYBRID one still is: there is a room, and
  # the people going to it care about the rain. The allow-list already failed
  # closed for an unknown setting; this is the other direction.
  def outdoors?(build) do
    not Autogenesis.Channel.virtual?(build) and
      Map.get(build, :setting) in ["outdoor", "mixed"]
  end

  @doc "Days until the event's next date; nil without one."
  def days_to_go(build, today \\ Date.utc_today()) do
    case event_date(build, today) do
      %Date{} = d -> Date.diff(d, today)
      _ -> nil
    end
  end

  @doc """
  Inside the readers' window: the event's days overlap today .. today + 7.
  For a one-day event that is its date in that range, as it always was; a
  Fri–Sun trip stays inside until Sunday has passed, so the forecast keeps
  refreshing while the group is out in it.
  """
  def in_window?(build, today \\ Date.utc_today()) do
    case span_of(build, today) do
      {first, last} -> Date.compare(last, today) != :lt and Date.diff(first, today) <= @window_days
      _ -> false
    end
  end

  @doc """
  The event's days as `{first, last}` Dates for these readers (`{d, d}` on
  one day), or nil without a date. The last day is `Occurrence.last_day/1`,
  which only a dated event has.
  """
  def span_of(build, today \\ Date.utc_today()) do
    case event_date(build, today) do
      %Date{} = first ->
        case Occurrence.last_day(build) do
          %Date{} = last -> {first, last}
          _ -> {first, first}
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  @doc """
  The day the single-day readers (`weather/2`, `daylight/2`) describe: TODAY
  while the event is on – the Saturday of a Fri–Sun trip reads Saturday's
  forecast – else its (next) first day. A one-day event is always its date.
  """
  def focus_day(build, today \\ Date.utc_today()) do
    case span_of(build, today) do
      {first, last} ->
        if Date.compare(today, first) != :lt and Date.compare(today, last) != :gt, do: today, else: first

      _ ->
        nil
    end
  end

  defp today_in_span?(build, today) do
    case span_of(build, today) do
      {first, last} -> Date.compare(today, first) != :lt and Date.compare(today, last) != :gt
      _ -> false
    end
  end

  # ── readers ────────────────────────────────────────────────────────────────

  @doc """
  The daily forecast for the event's day (`focus_day/2`) at the venue:
  %{date, precip_chance (0-100), high, low, unit, condition, icon,
    sunrise, sunset, label} — nil outside the window or without a pin.
  """
  def weather(build, today \\ Date.utc_today()), do: weather_from(build, today, forecast(build, today))

  # One read of the forecast for every reader, or nil (no pin, outside the
  # window, a provider error).
  defp forecast(build, today) do
    with {lat, lon} <- pin(build),
         true <- in_window?(build, today),
         {:ok, %{"forecast" => days} = wx} when is_list(days) <- weather_fetch(lat, lon, build, fetch_days(build, today)) do
      wx
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  How many forecast days the read asks for: nil (the provider's default
  week) unless the event's LAST day lies past it, then up to the vendor's
  horizon (`Providers.Weather.horizon_days/0`, 16), so a trip starting in
  five days and running ten has a forecast for every day the vendor knows.
  """
  def fetch_days(build, today \\ Date.utc_today()) do
    case span_of(build, today) do
      # One day reads the week it always read – even the day a week out,
      # which that read has never reached.
      {d, d} ->
        nil

      {_first, last} ->
        need = Date.diff(last, today) + 1
        if need > 7, do: min(need, Autogenesis.Providers.Weather.horizon_days()), else: nil

      _ ->
        nil
    end
  end

  defp weather_from(build, today, %{"forecast" => days} = wx) when is_list(days) do
    with %Date{} = date <- focus_day(build, today),
         %{} = day <- find_day(days, date) do
      build
      |> day_weather(day)
      |> Map.merge(%{
        # THE VENUE'S CLOCK, as an OFFSET rather than an instant. A cached
        # "now" is stale the moment it is written and this set is refreshed
        # once a day; an offset is not, so the client adds it to the current
        # UTC time and gets the hour it is where the event is. That is the
        # whole point of carrying it: the host reading this is not always
        # standing in the same timezone as the party.
        #
        # NEVER used to re-read the forecast's own clocks, which are already
        # local. Across a DST boundary a week out this number can be an hour
        # wrong, and it is only ever asked about TODAY.
        "utc_offset" => num(Map.get(wx, "utc_offset_seconds")),
        # DESK-PLAN §1 — WHAT THE SENTENCE CANNOT HOLD. The daily summary is
        # the host's headline; this is what the decision needs: the surrounding
        # week, EACH DAY CARRYING ITS OWN HOURS, so "it rains at 2 and clears
        # by 6, and you start at 5" is readable for the day the event is on AND
        # for any day the host is thinking of moving to.
        #
        # EVERY DAY, not just the event's — because the plan's own argument
        # ("70% chance of rain is not a decision") is just as true of the day
        # being moved TO, and a move decided on one daily number is the thing
        # this sheet exists to stop. Paid for by compaction rather than by a
        # second fetch: see `hours_on/3`.
        #
        # Cached with everything else, so the sheet opens on the cache.
        #
        # MULTIDAY: the strip is every day the read fetched – the week, or up
        # to sixteen when the event's last day needs them (`fetch_days/2`).
        "days" => strip(days, Map.get(wx, "hourly"), build)
      })
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp weather_from(_build, _today, _wx), do: nil

  # One forecast row as the single-day weather fact (without the venue's
  # clock and the strip, which only the headline carries).
  defp day_weather(build, day) do
    unit = if metric?(build), do: "°C", else: "°F"
    p = num(day["precip_chance_raw"])
    high = num(day["high_raw"])
    low = num(day["low_raw"])

    %{
      "date" => day["date"],
      "precip_chance" => p,
      "high" => high,
      "low" => low,
      "unit" => unit,
      "condition" => day["condition"],
      "icon" => day["icon"],
      "code" => day["weather_code"],
      "sunrise" => day["sunrise_clock"],
      "sunset" => day["sunset_clock"],
      "label" => weather_label(day["condition"], p, high, unit)
    }
  end

  defp find_day(days, %Date{} = date) do
    iso = Date.to_iso8601(date)
    Enum.find(days, &(is_map(&1) and &1["date"] == iso))
  end

  @doc """
  Sunset at the venue on the date against the declared start/end:
  %{sunset, start_time, end_time, dark_at_start, dark_before_end,
    minutes_of_light_at_start} — nil without a time or outside the window.
  """
  def daylight(build, today \\ Date.utc_today()), do: daylight_from(weather(build, today), build)

  # The daylight fact for one day's weather fact. Every day of a span is read
  # against the same declared start/end – the only times the event has.
  defp daylight_from(weather, build) do
    with %{"sunset" => sunset} when is_binary(sunset) <- weather,
         start when is_binary(start) <- Map.get(build, :start_time),
         {:ok, s} <- clock(start),
         {:ok, dusk} <- clock(sunset) do
      light = Time.diff(dusk, s, :minute)

      end_t =
        case Map.get(build, :end_time) do
          e when is_binary(e) ->
            case clock(e) do
              {:ok, t} -> t
              _ -> nil
            end

          _ ->
            nil
        end

      %{
        "sunset" => sunset,
        "start_time" => start,
        "end_time" => Map.get(build, :end_time),
        "minutes_of_light_at_start" => light,
        "dark_at_start" => light <= 0,
        "dark_before_end" => (end_t && Time.compare(end_t, dusk) == :gt) || false
      }
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  Day-of air quality at the venue: %{aqi, category, uv_index, uv_level} – the
  day itself only, which on an event that runs several days is each of them.
  """
  def air(build, today \\ Date.utc_today()) do
    with {lat, lon} <- pin(build),
         true <- today_in_span?(build, today),
         {:ok, %{} = a} <- Autogenesis.Providers.AirQuality.fetch(%{"lat" => lat, "lon" => lon}) do
      %{
        "aqi" => num(a["aqi_raw"]),
        "category" => a["category"],
        "uv_index" => num(a["uv_index_raw"]),
        "uv_level" => a["uv_level"]
      }
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  A public holiday on the event's date (country from the venue): %{kind, name,
  local_name, country, date} – nil otherwise. On an event that runs several
  days, the first holiday on any of its days still ahead (from `focus_day/2`
  on); every one of them is in `span_entries/5`.
  """
  def collisions(build, today \\ Date.utc_today()), do: first_holiday(build, today, holidays(build))

  # The venue's country and its public holidays for the next year (the
  # provider crosses the year boundary itself, so Dec 30 – Jan 2 is one read).
  defp holidays(build) do
    with {lat, lon} <- pin(build),
         {:ok, %{"country_code" => cc}} when is_binary(cc) and cc != "" <- Autogenesis.Geo.reverse(lat, lon),
         {:ok, list} when is_list(list) <- Autogenesis.Providers.Holidays.fetch(%{"country" => cc}) do
      {cc, list}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp first_holiday(build, today, {cc, list}) do
    with {_first, last} <- span_of(build, today),
         %Date{} = from <- focus_day(build, today) do
      Enum.find_value(Date.range(from, last), &holiday_on(list, cc, &1))
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp first_holiday(_build, _today, _), do: nil

  defp holiday_on(list, cc, %Date{} = d) do
    iso = Date.to_iso8601(d)

    case Enum.find(list, &(is_map(&1) and &1["date"] == iso)) do
      %{} = h -> %{"kind" => "holiday", "name" => h["name"], "local_name" => h["local_name"], "country" => cc, "date" => h["date"]}
      _ -> nil
    end
  end

  # ── every day of the event (MULTIDAY-PLAN §2) ──────────────────────────────

  @doc """
  THE PER-DAY CONDITIONS of an event that runs several days: one entry per
  event day from today (or the first day, if later) to the last day, capped
  at the forecast horizon (today + 15), in date order. [] for a one-day
  event, an event with no date, or one whose days have all passed.

      %{"date" => "2026-10-03", "day" => 2, "of" => 3, "today" => false,
        "weather"  => %{date, precip_chance, high, low, unit, condition,
                        icon, code, sunrise, sunset, label},   # absent: no forecast yet
        "daylight" => %{sunset, start_time, end_time,
                        minutes_of_light_at_start, dark_at_start,
                        dark_before_end},                      # absent: no start time / forecast
        "air"      => %{aqi, category, uv_index, uv_level},    # today's entry only
        "holiday"  => %{kind, name, local_name, country, date}} # absent: not a holiday

  Each value has the SAME shape as the single-day fact of the same name
  (`weather/2` minus `utc_offset` and the `days` strip; `collisions/2` is
  `holiday`). Pure over its inputs: `wx` is the provider's weather payload
  (`%{"forecast" => [...]}`) or nil, `holidays` is `{country, list}` or nil,
  `air` today's air fact or nil – so the suite runs it with no provider.
  """
  def span_entries(build, today, wx, holidays, air \\ nil)

  def span_entries(build, %Date{} = today, wx, holidays, air) do
    case span_of(build, today) do
      {first, last} when first != last ->
        of = Date.diff(last, first) + 1
        from = if Date.compare(today, first) == :gt, do: today, else: first
        horizon_end = Date.add(today, Autogenesis.Providers.Weather.horizon_days() - 1)
        to = if Date.compare(last, horizon_end) == :gt, do: horizon_end, else: last

        rows =
          case wx do
            %{"forecast" => d} when is_list(d) -> d
            _ -> []
          end

        if Date.compare(from, to) == :gt do
          []
        else
          for d <- Date.range(from, to) do
            w =
              case find_day(rows, d) do
                %{} = row -> day_weather(build, row)
                _ -> nil
              end

            %{
              "date" => Date.to_iso8601(d),
              "day" => Date.diff(d, first) + 1,
              "of" => of,
              "today" => d == today
            }
            |> put_some("weather", w)
            |> put_some("daylight", daylight_from(w, build))
            |> put_some("air", if(d == today, do: air))
            |> put_some("holiday", holiday_for(holidays, d))
          end
        end

      _ ->
        []
    end
  rescue
    _ -> []
  end

  def span_entries(_build, _today, _wx, _holidays, _air), do: []

  defp holiday_for({cc, list}, d) when is_list(list), do: holiday_on(list, cc, d)
  defp holiday_for(_, _d), do: nil

  defp put_some(map, _k, nil), do: map
  defp put_some(map, k, v), do: Map.put(map, k, v)

  @doc """
  THE ONE WAY TO READ CONDITIONS PER DAY, for any event: the cached set's
  `"span"` list on an event that runs several days, else a list of ONE entry
  in the same shape built from the single-day facts (`weather` without its
  strip, `daylight`, `air`, `collisions` as `holiday`), else []. So a
  reader written against this never branches on the event's length.
  """
  def days(facts, today \\ Date.utc_today())

  def days(%{"span" => [_ | _] = list}, _today), do: list

  def days(%{} = facts, today) do
    w = facts["weather"]
    h = facts["collisions"]

    date =
      cond do
        is_map(w) and is_binary(w["date"]) -> w["date"]
        is_map(h) and is_binary(h["date"]) -> h["date"]
        true -> nil
      end

    if date do
      [
        %{"date" => date, "day" => 1, "of" => 1, "today" => date == Date.to_iso8601(today)}
        |> put_some("weather", if(is_map(w), do: Map.drop(w, ["days", "utc_offset"])))
        |> put_some("daylight", facts["daylight"])
        |> put_some("air", facts["air"])
        |> put_some("holiday", h)
      ]
    else
      []
    end
  end

  def days(_, _), do: []

  # ── lines (for the brief / the assistant) ──────────────────────────────────

  @doc "One line per fact, host-facing, for the brief and the assistant."
  def lines(facts, build) when is_map(facts) do
    # MULTIDAY: a forecast line for EACH day of the event the forecast
    # reaches, and the holiday named with its day. One day reads as before.
    {weather_lines, several?} =
      case facts["span"] do
        [_ | _] = span -> {Enum.map(span, &weather_line(&1["weather"], build)), true}
        _ -> {[weather_line(facts["weather"], build)], false}
      end

    (weather_lines ++
       [
         daylight_line(facts["daylight"], build),
         air_line(facts["air"], build),
         collision_line(facts["collisions"], several?),
         match_line(facts["match"])
       ])
    |> Enum.reject(&is_nil/1)
  end

  def lines(_, _), do: []

  defp weather_line(%{"label" => label, "date" => date}, _build) when is_binary(label) do
    "Forecast for #{short_day(date)}: #{label}"
  end

  defp weather_line(_, _), do: nil

  defp daylight_line(%{"dark_at_start" => true, "sunset" => sunset}, build) do
    if outdoors?(build), do: "Sunset is #{clock_phrase(sunset)} – it will be dark by the start", else: nil
  end

  defp daylight_line(%{"dark_before_end" => true, "sunset" => sunset}, build) do
    if outdoors?(build), do: "Sunset is #{clock_phrase(sunset)} – dark before it ends", else: nil
  end

  defp daylight_line(%{"minutes_of_light_at_start" => m, "sunset" => sunset}, build)
       when is_integer(m) and m <= 60 do
    if outdoors?(build), do: "Sunset is #{clock_phrase(sunset)}, about #{m} minutes after the start", else: nil
  end

  defp daylight_line(_, _), do: nil

  defp air_line(%{"aqi" => aqi, "category" => cat}, build) when is_number(aqi) and aqi >= 100 do
    if outdoors?(build), do: "Air quality today: #{cat} (AQI #{round(aqi)})", else: nil
  end

  defp air_line(%{"uv_index" => uv, "uv_level" => lvl}, build) when is_number(uv) and uv >= 8 do
    if outdoors?(build), do: "UV today: #{lvl} (#{uv})", else: nil
  end

  defp air_line(_, _), do: nil

  defp collision_line(%{"kind" => "holiday", "name" => name, "date" => d}, true) when is_binary(d),
    do: "It's #{name} on #{short_day(d)}"

  defp collision_line(%{"kind" => "holiday", "name" => name}, _several?), do: "It's #{name} that day"
  defp collision_line(_, _), do: nil

  defp match_line(%{"on_event_day" => true, "kickoff" => k} = m) when is_binary(k),
    do: "#{matchup(m)} kicks off at #{Autogenesis.ShareCopy.time_phrase(k) || k}"

  defp match_line(%{"moved_to" => %{"date" => d}} = m) when is_binary(d),
    do: "#{matchup(m)} is listed for #{short_day(d)}, not the event's day"

  defp match_line(_), do: nil

  @doc false
  def matchup(%{"home_team" => h, "away_team" => a}) when is_binary(h) and is_binary(a), do: "#{h} vs #{a}"
  def matchup(_), do: "The match"

  # ── the match (LIVE-DATA-PLAN §4) ───────────────────────────────────────────

  @doc """
  The fixture a watch party is built around, or nil.

  BY CONVENTION: the page's first sports MATCHUP fetch (league + home + away,
  literal or read from the page's shared state). Most events have no match
  and pay nothing — no fetch is declared, nothing is read. Only a dated or
  recurring event has a day to hold the match against.

      %{"league", "home_team", "away_team", "status", "game_time",
        "on_event_day", "kickoff" ("HH:MM" at the venue, when the venue's
        clock is known), "moved_to" (%{"date", "kickoff", "game_time"} when the
        event's day has no such fixture and the league lists one elsewhere)}

  The venue's clock is the event's declared zone, else the forecast's
  `utc_offset` (passed in by `compute/2` off the same read).
  """
  def match(build, today \\ Date.utc_today(), utc_offset \\ nil) do
    with lc when lc in ["dated", "recurring"] <- Map.get(build, :lifecycle),
         %{} = spec <- match_spec(build),
         %Date{} = date <- event_date(build, today),
         {:ok, %{} = game} <-
           Autogenesis.Providers.Sports.fetch(Map.put(spec, "on", Date.to_iso8601(date))) do
      on_day? = game["status"] not in ["Not scheduled yet", "No game that day"]

      base = %{
        "league" => game["league"],
        "home_team" => game["home_team"],
        "away_team" => game["away_team"],
        "status" => game["status"],
        "game_time" => game["game_time"],
        "date" => Date.to_iso8601(date),
        "on_event_day" => on_day?
      }

      if on_day? do
        base |> put_kickoff(game["game_time"], build, utc_offset) |> Map.delete("local_date")
      else
        case Autogenesis.Providers.Sports.next_matchup(spec["league"], spec["home"], spec["away"]) do
          %{"game_time" => gt} = next when is_binary(gt) and gt != "" ->
            moved =
              %{"game_time" => gt, "status" => next["status"]}
              |> put_kickoff(gt, build, utc_offset)
              |> then(fn m -> Map.put(m, "date", m["local_date"] || String.slice(gt, 0, 10)) end)
              |> Map.delete("local_date")

            Map.merge(base, %{"moved_to" => moved, "home_team" => next["home_team"], "away_team" => next["away_team"]})

          _ ->
            base
        end
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  The page's matchup fetch as literal params, or nil. Reads the base tree's
  `fetch_data` and `fetch_bundle` sources; a `$state.<key>` value is read off
  the page's stored shared state.
  """
  def match_spec(build) do
    with raw when is_binary(raw) <- Map.get(build, :raw_code),
         {:ok, %{} = ast} <- Jason.decode(raw) do
      state = fn ->
        case Map.get(build, :id) do
          id when is_integer(id) -> Sandbox.Store.get_raw(id, "app_state", %{}) || %{}
          _ -> %{}
        end
      end

      ast
      |> Autogenesis.Audiences.base()
      |> Map.get("actions", %{})
      |> Map.values()
      |> Enum.flat_map(&sports_fetches/1)
      |> Enum.find_value(fn params ->
        resolved = Map.new(params, fn {k, v} -> {k, from_state(v, state)} end)

        case resolved do
          %{"league" => l, "home" => h, "away" => a}
          when is_binary(l) and is_binary(h) and is_binary(a) and l != "" and h != "" and a != "" ->
            Map.take(resolved, ["league", "home", "away"])

          _ ->
            nil
        end
      end)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp sports_fetches(%{"type" => "fetch_data", "topic" => "sports", "params" => %{} = p}), do: [p]

  defp sports_fetches(%{"type" => "fetch_bundle", "sources" => sources}) when is_list(sources) do
    for %{"topic" => "sports", "params" => %{} = p} <- sources, do: p
  end

  defp sports_fetches(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.flat_map(steps, &sports_fetches/1)

  defp sports_fetches(%{"type" => "conditional"} = a),
    do: Enum.flat_map(List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]), &sports_fetches/1)

  defp sports_fetches(_), do: []

  defp from_state("$state." <> path, state) do
    case get_in(state.(), String.split(path, ".")) do
      v when is_binary(v) -> v
      _ -> nil
    end
  end

  defp from_state(v, _state), do: v

  # "HH:MM" and the local date of a UTC instant at the venue: the event's zone
  # when it declares one, else the forecast's offset, else nothing — a kickoff
  # in the wrong zone is worse than no kickoff.
  defp put_kickoff(map, game_time, build, utc_offset) when is_binary(game_time) do
    with {:ok, utc, _} <- DateTime.from_iso8601(game_time),
         %DateTime{} = local <- local_clock(utc, Autogenesis.Zone.of(build), utc_offset) do
      map
      |> Map.put("kickoff", local |> DateTime.to_time() |> Time.to_string() |> String.slice(0, 5))
      |> Map.put("local_date", local |> DateTime.to_date() |> Date.to_iso8601())
    else
      _ -> map
    end
  end

  defp put_kickoff(map, _gt, _build, _off), do: map

  defp local_clock(utc, zone, _off) when is_binary(zone) do
    case DateTime.shift_zone(utc, zone) do
      {:ok, dt} -> dt
      _ -> nil
    end
  end

  defp local_clock(utc, nil, off) when is_number(off), do: DateTime.add(utc, round(off), :second)
  defp local_clock(_, _, _), do: nil

  # ── helpers ────────────────────────────────────────────────────────────────

  defp pin(build) do
    case Map.get(build, :location) do
      %{"lat" => lat, "lon" => lon} when is_number(lat) and is_number(lon) -> {lat, lon}
      _ -> nil
    end
  end

  # The pin as one comparable string, for the cache key. Rounded to ~100m: a
  # geocoder returning a hair more precision for the same address must not
  # spend a provider call, and no forecast changes inside a city block.
  defp pin_string(build) do
    case pin(build) do
      {lat, lon} -> "#{Float.round(lat / 1, 3)},#{Float.round(lon / 1, 3)}"
      _ -> nil
    end
  end

  @doc "The date the readers look at: the stored date, or the next occurrence."
  def event_date(%{lifecycle: "dated", lifecycle_param: p}, _today) when is_binary(p) do
    case Date.from_iso8601(String.slice(p, 0, 10)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  def event_date(%{lifecycle: "recurring", lifecycle_param: p} = build, today) when is_binary(p),
    do: Autogenesis.Occurrence.next(build, today)

  # A `goal` clause WAS HERE, reading the deadline out of lifecycle_param, and
  # went with the shape (UX-AUDIT-9, Sep 20 2026). A fundraiser's day is now
  # an ordinary dated event's day and falls to the `dated` clause above.
  def event_date(_, _), do: nil

  # WHAT THE CACHED SET IS ABOUT, for `fresh?/2`: the date, as it always was
  # for one day; "first/last" for an event that runs several days, so moving
  # only the last day also reads the set as stale.
  defp date_key(build, today) do
    case span_of(build, today) do
      {d, d} -> Date.to_iso8601(d)
      {first, last} -> "#{Date.to_iso8601(first)}/#{Date.to_iso8601(last)}"
      _ -> nil
    end
  end

  defp weather_fetch(lat, lon, build, days) do
    %{
      "lat" => lat,
      "lon" => lon,
      "units" => if(metric?(build), do: "metric", else: "imperial"),
      # DESK-PLAN §1: the hour band and the week strip ride this one call —
      # `hourly` is a query parameter, not a second read, and the cache below
      # carries both so the forecast sheet opens instantly and costs nothing.
      "hourly" => true
    }
    # MULTIDAY: more than the default week only when the event's last day
    # needs it (`fetch_days/2`); a one-day event's read is unchanged.
    |> then(fn p -> if is_integer(days), do: Map.put(p, "days", days), else: p end)
    |> Autogenesis.Providers.Weather.fetch()
  end

  # The organizer's locale decides the unit; US-shaped otherwise.
  defp metric?(build) do
    case Map.get(build, :owner_id) do
      id when is_integer(id) ->
        case Autogenesis.Repo.get(Autogenesis.Accounts.User, id) do
          %{locale: l} when is_binary(l) -> not String.ends_with?(String.upcase(l), "US")
          _ -> false
        end

      _ ->
        false
    end
  rescue
    _ -> false
  end

  # THE HOURS FOR ONE DAY, compacted hard, because this now ships for SEVEN
  # days rather than one and the desk payload goes over the wire on every host
  # visit. Three economies, none of which cost the band anything it draws:
  #
  #   * SHORT KEYS and no display strings — the client already knows the unit
  #     from the view and formats "61°" and "70%" itself
  #   * ONE number each: the temperature rounded, the precipitation chance
  #   * A WAKING WINDOW: 06:00-23:00, widened to cover the event's own hours,
  #     because nobody moves an event on the strength of 3am
  #
  # Seven days in this shape are smaller than one day was in the last.
  #
  # Public because both halves are worth pinning and neither can be reached
  # through `weather/2` without a provider: what gets DROPPED is the whole
  # economy, and a trim that silently stopped trimming would show up as a
  # payload nobody measures rather than as a failure.
  @doc "The hour rows for one day, compacted and trimmed to `window`."
  def hours_on(hours, date, window)

  def hours_on(hours, date, {lo, hi}) when is_list(hours) and is_binary(date) do
    for h <- hours,
        is_map(h),
        h["date"] == date,
        hh = hour_of(h["clock"]),
        is_integer(hh),
        hh >= lo and hh <= hi do
      %{
        "at" => h["clock"],
        "t" => round_or_nil(h["temp_raw"]),
        "p" => round_or_nil(h["precip_raw"]),
        "icon" => h["icon"]
      }
    end
  end

  def hours_on(_, _, _), do: []

  # The waking window, widened to whatever the event itself declared: a 5am
  # sunrise hike and a party that ends at 1am both have to be inside the band
  # they are being planned with.
  @doc "The hours of the day this event is planned inside: {first, last}."
  def hour_window(build) do
    lo = 6
    hi = 23

    lo = case hour_of(Map.get(build, :start_time)) do
      h when is_integer(h) -> min(lo, max(h - 1, 0))
      _ -> lo
    end

    hi = case hour_of(Map.get(build, :end_time)) || hour_of(Map.get(build, :start_time)) do
      h when is_integer(h) -> max(hi, min(h + 1, 23))
      _ -> hi
    end

    {lo, hi}
  end

  defp hour_of(<<h::binary-size(2), ":", _::binary>>) do
    case Integer.parse(h) do
      {hh, ""} -> hh
      _ -> nil
    end
  end

  defp hour_of(_), do: nil

  defp round_or_nil(n) when is_number(n), do: round(n)
  defp round_or_nil(_), do: nil

  # The week as a strip: the same day maps the provider already normalized,
  # minus the fields only the daily reader wants, plus that day's own hours.
  # Kept as DISPLAY strings plus their raws, because the strip prints one and
  # compares on the other; the sun times ride along because the band shades
  # the dark hours and a different day sets at a different time.
  defp strip(days, hourly, build) when is_list(days) do
    window = hour_window(build)

    Enum.map(days, fn day ->
      day
      |> Map.take(~w(date day_name icon condition high low high_raw low_raw precip_chance precip_chance_raw))
      |> Map.put("sunrise", day["sunrise_clock"])
      |> Map.put("sunset", day["sunset_clock"])
      |> Map.put("hours", hours_on(hourly, day["date"], window))
    end)
  end

  defp strip(_, _, _), do: []

  defp num(n) when is_number(n), do: n
  defp num(_), do: nil

  defp clock(<<h::binary-size(2), ":", m::binary-size(2), _::binary>>) do
    with {hh, ""} <- Integer.parse(h), {mm, ""} <- Integer.parse(m) do
      Time.new(hh, mm, 0)
    else
      _ -> :error
    end
  end

  defp clock(_), do: :error

  defp clock_phrase(<<h::binary-size(2), ":", m::binary-size(2), _::binary>>) do
    hh = String.to_integer(h)
    suffix = if hh >= 12, do: "PM", else: "AM"
    h12 = rem(hh, 12)
    h12 = if h12 == 0, do: 12, else: h12
    if m == "00", do: "#{h12} #{suffix}", else: "#{h12}:#{m} #{suffix}"
  end

  defp clock_phrase(other), do: to_string(other)

  defp short_day(date) when is_binary(date) do
    case Date.from_iso8601(date) do
      {:ok, d} -> Enum.at(~w(Mon Tue Wed Thu Fri Sat Sun), Date.day_of_week(d) - 1)
      _ -> date
    end
  end

  defp weather_label(condition, p, high, unit) do
    [
      condition,
      if(is_number(p) and p >= 30, do: "#{round(p)}% chance of rain"),
      if(is_number(high), do: "high #{round(high)}#{unit}")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end
end
