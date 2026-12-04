defmodule Autogenesis.Providers.AirQuality do
  @moduledoc """
  Air-quality + pollen provider. Wraps Open-Meteo's free, keyless air-quality
  API (https://air-quality-api.open-meteo.com) — the SAME vendor as Weather, so
  it inherits the same lat/lon + follow_device location model handled upstream in
  `Builds`.

  ## Params

      %{"lat" => float, "lon" => float, "name" => "Optional display name",
        "standard" => "us" | "european"}

  `standard` selects which AQI scale is the primary one (US 0-500 vs European
  0-100); it's filled from the viewer's country by locale injection.

  ## Output shape

  Display fields + `*_raw` numeric fields for thresholds/charts. Pollen is only
  reported by Open-Meteo's European (CAMS) model — elsewhere the `*_pollen_raw`
  fields are nil and `pollen_available` is false, so the UI can HONESTLY hide the
  pollen section rather than show fake zeros.
  """

  require Logger

  @url "https://air-quality-api.open-meteo.com/v1/air-quality"

  @current_fields "european_aqi,us_aqi,pm10,pm2_5,carbon_monoxide,nitrogen_dioxide," <>
                    "sulphur_dioxide,ozone,uv_index,alder_pollen,birch_pollen," <>
                    "grass_pollen,mugwort_pollen,olive_pollen,ragweed_pollen"

  def fetch(%{"lat" => lat, "lon" => lon} = params) when is_number(lat) and is_number(lon) do
    city_name = Map.get(params, "name", "Location")
    standard = if Map.get(params, "standard") == "european", do: :european, else: :us

    case Autogenesis.ProviderHTTP.get(
           :openmeteo,
           @url,
           [
             params: [
               latitude: lat,
               longitude: lon,
               current: @current_fields,
               timezone: "auto"
             ],
             receive_timeout: 5_000,
             retry: :transient,
             max_retries: 1
           ],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: %{"current" => current}}} when is_map(current) ->
        {:ok, current |> normalize(standard) |> Map.put("city", city_name)}

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:error, :circuit_open} ->
        {:error, "Open-Meteo temporarily unavailable (circuit open)"}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("Open-Meteo air-quality returned #{status}: #{inspect(body)}")
        {:error, "Open-Meteo returned status #{status}"}

      {:error, exception} ->
        Logger.warning("Open-Meteo air-quality fetch failed: #{inspect(exception)}")
        {:error, "Could not reach Open-Meteo"}
    end
  end

  def fetch(_), do: {:error, "INVALID_PARAMETERS: air_quality requires lat, lon"}

  def classify(_params), do: {:openmeteo, :air_quality}

  # ====================================================================
  # NORMALIZATION
  # ====================================================================

  defp normalize(c, standard) do
    us = num(c["us_aqi"])
    eu = num(c["european_aqi"])
    {aqi, aqi_std} = if standard == :european, do: {eu, "european"}, else: {us, "us"}

    pm25 = num(c["pm2_5"])
    pm10 = num(c["pm10"])
    o3 = num(c["ozone"])
    no2 = num(c["nitrogen_dioxide"])
    so2 = num(c["sulphur_dioxide"])
    co = num(c["carbon_monoxide"])
    uv = num(c["uv_index"])

    # Pollen (grains/m3) — European model only; nil elsewhere. "tree" folds the
    # tree species Open-Meteo reports; "weed" folds mugwort + ragweed.
    grass = num(c["grass_pollen"])
    tree = max_present([c["alder_pollen"], c["birch_pollen"], c["olive_pollen"]])
    ragweed = num(c["ragweed_pollen"])
    weed = max_present([c["mugwort_pollen"], c["ragweed_pollen"]])
    pollen_vals = Enum.reject([grass, tree, ragweed, weed], &is_nil/1)
    pollen_available = pollen_vals != []
    pollen_peak = if pollen_available, do: Enum.max(pollen_vals), else: nil

    %{
      "aqi" => disp_int(aqi),
      "aqi_raw" => aqi,
      "standard" => aqi_std,
      "category" => aqi_category(aqi, standard),
      "us_aqi" => us,
      "european_aqi" => eu,
      "dominant" => dominant(pm25, pm10, o3, no2),
      "pm2_5" => disp_conc(pm25),
      "pm2_5_raw" => pm25,
      "pm10" => disp_conc(pm10),
      "pm10_raw" => pm10,
      "ozone_raw" => o3,
      "no2_raw" => no2,
      "so2_raw" => so2,
      "co_raw" => co,
      "uv_index" => disp_one(uv),
      "uv_index_raw" => uv,
      "uv_level" => uv_level(uv),
      "pollen_available" => pollen_available,
      "grass_pollen_raw" => grass,
      "tree_pollen_raw" => tree,
      "ragweed_pollen_raw" => ragweed,
      "weed_pollen_raw" => weed,
      "pollen_level" => pollen_level(pollen_peak),
      "as_of" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  defp num(v) when is_number(v), do: v
  defp num(_), do: nil

  defp max_present(list) do
    case Enum.filter(list, &is_number/1) do
      [] -> nil
      nums -> Enum.max(nums)
    end
  end

  defp disp_int(nil), do: "--"
  defp disp_int(v) when is_number(v), do: "#{round(v)}"

  defp disp_conc(nil), do: "--"
  defp disp_conc(v) when is_number(v), do: "#{round(v)} µg/m³"

  defp disp_one(nil), do: "--"
  defp disp_one(v) when is_number(v), do: :erlang.float_to_binary(v * 1.0, decimals: 1)

  # US AQI bands (0-500), EPA labels.
  defp aqi_category(nil, _), do: "Unknown"

  defp aqi_category(v, :us) do
    cond do
      v <= 50 -> "Good"
      v <= 100 -> "Moderate"
      v <= 150 -> "Unhealthy for sensitive groups"
      v <= 200 -> "Unhealthy"
      v <= 300 -> "Very unhealthy"
      true -> "Hazardous"
    end
  end

  # European AQI bands (0-100+).
  defp aqi_category(v, :european) do
    cond do
      v <= 20 -> "Good"
      v <= 40 -> "Fair"
      v <= 60 -> "Moderate"
      v <= 80 -> "Poor"
      v <= 100 -> "Very poor"
      true -> "Extremely poor"
    end
  end

  defp uv_level(nil), do: "--"

  defp uv_level(v) do
    cond do
      v < 3 -> "Low"
      v < 6 -> "Moderate"
      v < 8 -> "High"
      v < 11 -> "Very high"
      true -> "Extreme"
    end
  end

  # Overall pollen level from the peak grains/m3 across types. Generic thresholds
  # (species differ, but honest enough for a daily "should I worry" read).
  defp pollen_level(nil), do: nil

  defp pollen_level(v) do
    cond do
      v <= 0 -> "None"
      v < 20 -> "Low"
      v < 50 -> "Moderate"
      v < 200 -> "High"
      true -> "Very high"
    end
  end

  # Which pollutant is worst, by a rough share of its typical "unhealthy" level.
  defp dominant(pm25, pm10, o3, no2) do
    scored =
      [
        {"PM2.5", ratio(pm25, 35)},
        {"PM10", ratio(pm10, 50)},
        {"Ozone", ratio(o3, 100)},
        {"NO2", ratio(no2, 40)}
      ]
      |> Enum.reject(fn {_n, r} -> is_nil(r) end)

    case scored do
      [] -> nil
      list -> list |> Enum.max_by(fn {_n, r} -> r end) |> elem(0)
    end
  end

  defp ratio(nil, _), do: nil
  defp ratio(v, base) when is_number(v), do: v / base
end
