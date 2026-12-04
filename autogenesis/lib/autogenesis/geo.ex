defmodule Autogenesis.Geo do
  @moduledoc """
  Reverse geocoding: device coordinates → human place names, so "local"
  features (local news, weather display names, local-team hints) can work
  from the lat/lon the client already provides.

  Backed by BigDataCloud's reverse-geocode-client endpoint — keyless, free,
  and explicitly intended for client-grade lookups. Results are cached in
  the Warehouse keyed on coords rounded to 2 decimals (~1.1 km), so repeated
  lookups for the same neighborhood never re-hit the network.

  `reverse/2` returns `{:ok, %{"city" => ..., "region" => ..., "country" => ...}}`
  or `{:error, reason}`. City falls back through locality → principal
  subdivision so rural coords still produce something usable.
  """

  require Logger
  alias Autogenesis.Warehouse

  @endpoint "https://api.bigdatacloud.net/data/reverse-geocode-client"
  @timeout_ms 6_000
  # Cache entries younger than this are served without a network call.
  @ttl_seconds 30 * 24 * 3600

  def reverse(lat, lon) when is_number(lat) and is_number(lon) do
    key = %{"lat" => round2(lat), "lon" => round2(lon)}

    case Warehouse.fetch("reverse_geocode", key) do
      %{"city" => _} = cached ->
        if fresh?(cached["fetched_at"]) do
          {:ok, Map.drop(cached, ["fetched_at"])}
        else
          lookup_and_cache(lat, lon, key)
        end

      _ ->
        lookup_and_cache(lat, lon, key)
    end
  end

  def reverse(_, _), do: {:error, "lat/lon must be numbers"}

  @doc """
  Convenience: city name string or nil. For callers that just need a label.
  """
  def city_name(lat, lon) do
    case reverse(lat, lon) do
      {:ok, %{"city" => city}} when is_binary(city) and city != "" -> city
      _ -> nil
    end
  end

  # --------------------------------------------------------------------------

  defp lookup_and_cache(lat, lon, key) do
    case Req.get(@endpoint,
           params: [latitude: lat, longitude: lon, localityLanguage: "en"],
           receive_timeout: @timeout_ms,
           retry: false
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        place = normalize(body)

        if place["city"] == "" do
          {:error, "no locality resolved for #{lat},#{lon}"}
        else
          Warehouse.store(
            "reverse_geocode",
            key,
            Map.put(place, "fetched_at", DateTime.utc_now() |> DateTime.to_iso8601())
          )

          {:ok, place}
        end

      {:ok, %{status: status}} ->
        Logger.warning("Geo.reverse returned HTTP #{status} for #{lat},#{lon}")
        {:error, "reverse geocode returned status #{status}"}

      {:error, exception} ->
        Logger.warning("Geo.reverse failed: #{inspect(exception)}")
        {:error, "could not reach reverse geocoder"}
    end
  end

  defp normalize(body) do
    city =
      first_present([
        body["city"],
        body["locality"],
        body["principalSubdivision"]
      ])

    %{
      "city" => city,
      "region" => body["principalSubdivision"] || "",
      "region_code" => body["principalSubdivisionCode"] || "",
      "country" => body["countryName"] || "",
      "country_code" => body["countryCode"] || ""
    }
  end

  defp first_present(candidates) do
    Enum.find(candidates, "", fn v -> is_binary(v) and String.trim(v) != "" end)
  end

  defp round2(n), do: Float.round(n * 1.0, 2)

  defp fresh?(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> DateTime.diff(DateTime.utc_now(), dt, :second) < @ttl_seconds
      _ -> false
    end
  end

  defp fresh?(_), do: false
end
