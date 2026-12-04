defmodule Autogenesis.Providers.Weather do
  @moduledoc """
  Weather provider. Wraps Open-Meteo's free, keyless forecast API.

  Reuses the normalization logic that used to live in
  `Autogenesis.Adapters.Weather` — same WMO-code → emoji + condition
  mapping. The adapter module is now redundant; this provider replaces it.

  ## Params

      %{"lat" => float, "lon" => float, "name" => "Optional display name"}

  ## Output shape

  Same as the legacy DataResolver weather mock: display fields with units
  plus *_raw fields the LLM can use for thresholds.
  """

  require Logger

  @forecast_url "https://api.open-meteo.com/v1/forecast"

  def fetch(%{"lat" => lat, "lon" => lon} = params) when is_number(lat) and is_number(lon) do
    city_name = Map.get(params, "name", "Location")
    # Units follow the user's locale (injected from their country): metric
    # everywhere except the US (default imperial, so existing behavior is
    # preserved when no locale is known).
    units = if Map.get(params, "units") == "metric", do: :metric, else: :imperial
    {temp_unit, wind_unit} = if units == :metric, do: {"celsius", "kmh"}, else: {"fahrenheit", "mph"}

    # DESK-PLAN §1: the hour-by-hour band, OPT IN. "70% chance of rain" is not
    # a decision; "it rains at 2 and clears by 6, and you start at 5" is — so
    # the forecast sheet asks for `hourly`, which is one query parameter on a
    # call the platform already makes (no new provider, no key, no extra call).
    #
    # OPT IN rather than always, because this same map is the `weather` TOPIC's
    # payload: it lands in a page's state and is persisted with it, and 168
    # hourly entries on every page that shows a forecast is a cost nobody asked
    # for. `Conditions` passes it; the topic does not, and its bytes are
    # unchanged.
    hourly? = Map.get(params, "hourly") in [true, "true"]

    query =
      [
        latitude: lat,
        longitude: lon,
        current:
          "temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m,wind_direction_10m,is_day",
        # sunrise/sunset (CARE-PLAN §2c): the daylight reader compares
        # the event's start/end with sunset at the venue.
        daily: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset",
        # LIVE-DATA-PLAN §1: an event-anchored read asks for Open-Meteo's
        # full 16 days, so "Saturday's forecast" exists as soon as the vendor
        # has one. Everything else keeps the 7 it always had.
        forecast_days: forecast_days(params),
        timezone: "auto",
        temperature_unit: temp_unit,
        wind_speed_unit: wind_unit
      ]
      |> then(fn q ->
        if hourly?,
          do: q ++ [hourly: "precipitation_probability,temperature_2m,weather_code"],
          else: q
      end)

    case Autogenesis.ProviderHTTP.get(
           :openmeteo,
           @forecast_url,
           [
             params: query,
             receive_timeout: 5_000,
             retry: :transient,
             max_retries: 1
           ],
           # The TopicServer poll path already checked out a token for this
           # fetch; don't double-charge.
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: %{"current" => current} = body}} ->
        {:ok,
         current
         |> normalize(units)
         |> Map.put("city", city_name)
         # Open-Meteo already resolves the IANA zone for `timezone: "auto"`.
         # Preserve it instead of throwing it away: the renderer can own a
         # live, per-client clock while the AST remains purely declarative.
         |> Map.put("timezone", body["timezone"])
         |> Map.put("timezone_abbreviation", body["timezone_abbreviation"])
         |> Map.put("utc_offset_seconds", body["utc_offset_seconds"])
         |> Map.put("forecast", normalize_daily(body["daily"]))
         |> then(fn m ->
           if hourly?, do: Map.put(m, "hourly", normalize_hourly(body["hourly"], units)), else: m
         end)}

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("Open-Meteo returned #{status}: #{inspect(body)}")
        {:error, "Open-Meteo returned status #{status}"}

      {:error, :circuit_open} ->
        {:error, "Open-Meteo temporarily unavailable (circuit open)"}

      {:error, exception} ->
        Logger.warning("Open-Meteo fetch failed: #{inspect(exception)}")
        {:error, "Could not reach Open-Meteo"}
    end
  end

  def fetch(_), do: {:error, "INVALID_PARAMETERS: weather requires lat, lon"}

  @doc """
  The longest forecast the vendor gives, in days. An anchored read whose date
  is further out than this has no forecast yet (LIVE-DATA-PLAN §1).
  """
  def horizon_days, do: 16

  defp forecast_days(%{"days" => d}) when is_integer(d) and d >= 1 and d <= 16, do: d
  defp forecast_days(_), do: 7

  @archive_url "https://archive-api.open-meteo.com/v1/archive"

  @doc """
  LIVE-DATA-PLAN §1 — HOW IT WAS. The daily record for one PAST date at a
  place: %{"date", "condition", "icon", "high", "low", "high_raw", "low_raw",
  "precip_sum_raw", "weather_code"}.

  A past day never changes, so the caller caches it for good. The forecast
  endpoint answers for recent days (verified Sep 13 2026 with a week-old
  range); the archive endpoint is the fallback for anything older.
  """
  def fetch_day(lat, lon, %Date{} = date, units) when is_number(lat) and is_number(lon) do
    temp_unit = if units == :metric, do: "celsius", else: "fahrenheit"
    iso = Date.to_iso8601(date)

    query = [
      latitude: lat,
      longitude: lon,
      daily: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum",
      start_date: iso,
      end_date: iso,
      timezone: "auto",
      temperature_unit: temp_unit
    ]

    with {:error, _} <- day_from(@forecast_url, query),
         {:error, _} = err <- day_from(@archive_url, query) do
      err
    end
  end

  def fetch_day(_, _, _, _), do: {:error, "INVALID_PARAMETERS: weather day requires lat, lon, date"}

  defp day_from(url, query) do
    case Autogenesis.ProviderHTTP.get(:openmeteo, url,
           params: query,
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: %{"daily" => %{"time" => [date | _]} = daily}}} ->
        code = first_of(daily["weather_code"])
        high = first_of(daily["temperature_2m_max"])
        low = first_of(daily["temperature_2m_min"])

        if is_number(high) or is_number(code) do
          {:ok,
           %{
             "date" => date,
             "condition" => condition_from_code(code),
             "icon" => icon_from_code(code, true),
             "high" => if(is_number(high), do: "#{round(high)}°", else: "--"),
             "low" => if(is_number(low), do: "#{round(low)}°", else: "--"),
             "high_raw" => high,
             "low_raw" => low,
             "precip_sum_raw" => first_of(daily["precipitation_sum"]),
             "weather_code" => code
           }}
        else
          {:error, :no_record}
        end

      {:ok, %{status: status}} ->
        {:error, {:status, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp first_of([v | _]), do: v
  defp first_of(_), do: nil

  def classify(_params), do: {:openmeteo, :weather}

  # A door onto the hour band's normalization, so the suite can pin the shape
  # the forecast sheet is drawn from without a provider round trip. Same
  # convention as `Notifications.__roster_names_for_test__/1`.
  @doc false
  def __hourly_for_test__(hourly, units), do: normalize_hourly(hourly, units)

  # ====================================================================
  # NORMALIZATION (lifted from Adapters.Weather)
  # ====================================================================

  defp normalize(current, units) do
    temp = current["temperature_2m"]
    feels = current["apparent_temperature"]
    humidity = current["relative_humidity_2m"]
    wind_speed = current["wind_speed_10m"]
    wind_dir_deg = current["wind_direction_10m"]
    code = current["weather_code"]
    is_day? = current["is_day"] == 1
    temp_sym = if units == :metric, do: "°C", else: "°F"
    wind_sym = if units == :metric, do: "km/h", else: "mph"

    # Every field is nil-guarded: Open-Meteo can return null for any current
    # field, and the old unguarded round(temp) raised ArithmeticError —
    # caught only by the TopicServer's rescue and rendered as a generic
    # failure + backoff. (AirQuality wraps the same vendor and always
    # guarded; this brings the two into line.)
    %{
      "temperature" => fmt_round(temp, temp_sym),
      "feels_like" => fmt_round(feels, temp_sym),
      "humidity" => if(is_number(humidity), do: "#{humidity}%", else: "--"),
      "wind_speed" => if(is_number(wind_speed), do: "#{wind_speed} #{wind_sym}", else: "--"),
      "wind_direction" => degrees_to_cardinal(wind_dir_deg),
      "condition" => condition_from_code(code),
      "icon" => icon_from_code(code, is_day?),
      "is_day" => is_day?,
      "temperature_raw" => temp,
      "feels_like_raw" => feels,
      "humidity_raw" => humidity,
      "wind_speed_raw" => wind_speed,
      "wind_direction_raw" => wind_dir_deg,
      "weather_code" => code,
      "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  defp fmt_round(n, sym) when is_number(n), do: "#{round(n)}#{sym}"
  defp fmt_round(_, _), do: "--"

  # 7-day daily forecast → list of day maps the UI can List/Chart over.
  # Open-Meteo "daily" arrays are positional: index i across every key is day i.
  defp normalize_daily(%{"time" => days} = daily) when is_list(days) do
    codes = daily["weather_code"] || []
    highs = daily["temperature_2m_max"] || []
    lows = daily["temperature_2m_min"] || []
    precip = daily["precipitation_probability_max"] || []
    sunrises = daily["sunrise"] || []
    sunsets = daily["sunset"] || []

    days
    |> Enum.with_index()
    |> Enum.map(fn {date, i} ->
      code = Enum.at(codes, i)
      high = Enum.at(highs, i)
      low = Enum.at(lows, i)
      p = Enum.at(precip, i)
      sunrise = Enum.at(sunrises, i)
      sunset = Enum.at(sunsets, i)

      %{
        "date" => date,
        "day_name" => day_name(date, i),
        "condition" => condition_from_code(code),
        "icon" => icon_from_code(code, true),
        "high" => if(is_number(high), do: "#{round(high)}°", else: "--"),
        "low" => if(is_number(low), do: "#{round(low)}°", else: "--"),
        "high_raw" => high,
        "low_raw" => low,
        "precip_chance" => if(is_number(p), do: "#{round(p)}%", else: "--"),
        "precip_chance_raw" => p,
        # Local ISO datetimes (the forecast's own zone), "HH:MM" clocks too.
        "sunrise" => sunrise,
        "sunset" => sunset,
        "sunrise_clock" => clock_of(sunrise),
        "sunset_clock" => clock_of(sunset),
        "weather_code" => code
      }
    end)
  end


  defp normalize_daily(_), do: []

  # DESK-PLAN §1 — the hour band. Open-Meteo's "hourly" arrays are positional
  # across every key, exactly like "daily", and cover the whole forecast
  # window; the reader filters to the day it is drawing.
  #
  # `date` and `clock` are split out here rather than in the reader because
  # every consumer wants them and the local ISO timestamp is the only place
  # they exist. The icon takes a crude day/night from the CLOCK (the hourly
  # feed carries no is_day) — wrong an hour either side at the extremes, and
  # better than drawing a sun at midnight.
  defp normalize_hourly(%{"time" => times} = hourly, units) when is_list(times) do
    temps = hourly["temperature_2m"] || []
    precip = hourly["precipitation_probability"] || []
    codes = hourly["weather_code"] || []
    sym = if units == :metric, do: "°C", else: "°F"

    times
    |> Enum.with_index()
    |> Enum.map(fn {t, i} ->
      temp = Enum.at(temps, i)
      p = Enum.at(precip, i)
      code = Enum.at(codes, i)
      clock = clock_of(t)

      %{
        "time" => t,
        "date" => String.slice(to_string(t), 0, 10),
        "clock" => clock,
        "temp" => fmt_round(temp, sym),
        "temp_raw" => temp,
        "precip" => if(is_number(p), do: "#{round(p)}%", else: "--"),
        "precip_raw" => p,
        "condition" => condition_from_code(code),
        "icon" => icon_from_code(code, daytime?(clock)),
        "weather_code" => code
      }
    end)
  end

  defp normalize_hourly(_, _), do: []

  defp daytime?(<<h::binary-size(2), ":", _::binary>>) do
    case Integer.parse(h) do
      {hh, ""} -> hh >= 6 and hh < 20
      _ -> true
    end
  end

  defp daytime?(_), do: true

  defp clock_of(<<_::binary-size(10), "T", h::binary-size(2), ":", m::binary-size(2), _::binary>>), do: h <> ":" <> m
  defp clock_of(_), do: nil

  defp day_name(_date, 0), do: "Today"
  defp day_name(_date, 1), do: "Tomorrow"

  defp day_name(date, _i) when is_binary(date) do
    case Date.from_iso8601(date) do
      {:ok, d} ->
        Enum.at(~w(Mon Tue Wed Thu Fri Sat Sun), Date.day_of_week(d) - 1)

      _ ->
        date
    end
  end

  defp condition_from_code(0), do: "Clear"
  defp condition_from_code(1), do: "Mainly clear"
  defp condition_from_code(2), do: "Partly cloudy"
  defp condition_from_code(3), do: "Overcast"
  defp condition_from_code(c) when c in [45, 48], do: "Fog"
  defp condition_from_code(c) when c in [51, 53, 55], do: "Drizzle"
  defp condition_from_code(c) when c in [56, 57], do: "Freezing drizzle"
  defp condition_from_code(c) when c in [61, 63, 65], do: "Rain"
  defp condition_from_code(c) when c in [66, 67], do: "Freezing rain"
  defp condition_from_code(c) when c in [71, 73, 75], do: "Snow"
  defp condition_from_code(77), do: "Snow grains"
  defp condition_from_code(c) when c in [80, 81, 82], do: "Rain showers"
  defp condition_from_code(c) when c in [85, 86], do: "Snow showers"
  defp condition_from_code(95), do: "Thunderstorm"
  defp condition_from_code(c) when c in [96, 99], do: "Thunderstorm with hail"
  defp condition_from_code(_), do: "Unknown"

  defp icon_from_code(0, true), do: "☀️"
  defp icon_from_code(0, false), do: "🌙"
  defp icon_from_code(1, true), do: "🌤️"
  defp icon_from_code(1, false), do: "🌙"
  defp icon_from_code(2, _), do: "⛅"
  defp icon_from_code(3, _), do: "☁️"
  defp icon_from_code(c, _) when c in [45, 48], do: "🌫️"
  defp icon_from_code(c, _) when c in [51, 53, 55, 56, 57], do: "🌦️"
  defp icon_from_code(c, _) when c in [61, 63, 65, 66, 67, 80, 81, 82], do: "🌧️"
  defp icon_from_code(c, _) when c in [71, 73, 75, 77, 85, 86], do: "🌨️"
  defp icon_from_code(c, _) when c in [95, 96, 99], do: "⛈️"
  defp icon_from_code(_, _), do: "🌡️"

  defp degrees_to_cardinal(nil), do: "--"

  defp degrees_to_cardinal(deg) when is_number(deg) do
    normalized = deg - Float.floor(deg / 360) * 360
    index = (normalized / 45) |> round() |> rem(8)
    index = if index < 0, do: index + 8, else: index
    Enum.at(~w(N NE E SE S SW W NW), index)
  end

  defp degrees_to_cardinal(_), do: "--"
end
