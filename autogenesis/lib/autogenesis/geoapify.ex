defmodule Autogenesis.Geoapify do
  @moduledoc """
  Server-side Geoapify client for the Maps feature. Two jobs:

    * `fetch_tile/4` — fetch a raster map tile with the API key injected
      SERVER-side, so the key never ships to the (10k) clients. The tile-proxy
      controller calls this and serves the bytes with long Cache-Control so a
      CDN/browser collapses repeats to ~zero upstream calls.
    * `geocode/1` — forward geocode (place/address → coords), cached in the
      Warehouse near-permanently (coordinates don't change), so the build-time
      marker repair and any runtime use rarely re-hit the network.

  Scalability/cost guards: every upstream call passes the `:geoapify`
  RateLimiter bucket, and a non-200 (incl. Geoapify's 429 daily-quota signal)
  returns `{:error, _}` so callers degrade gracefully — the client keeps showing
  the last cached map and a "temporarily unavailable" note rather than erroring.

  The key is read from config/env ONLY (no hardcoded fallback). Set
  `:geoapify_api_key` in config or `GEOAPIFY_API_KEY` in the environment.
  """

  require Logger
  alias Autogenesis.Warehouse

  @tile_base "https://maps.geoapify.com/v1/tile"
  @geocode_url "https://api.geoapify.com/v1/geocode/search"
  @default_style "osm-bright"
  @geocode_ttl 90 * 24 * 3600

  # Valid Geoapify raster styles — guard the path segment so the proxy can't be
  # pointed at an arbitrary upstream URL.
  @styles ~w(osm-bright osm-bright-grey osm-bright-smooth klokantech-basic
             osm-liberty maptiler-3d toner toner-grey positron positron-blue
             positron-red dark-matter dark-matter-brown dark-matter-dark-grey
             dark-matter-purple-roads dark-matter-yellow-roads)

  def configured?, do: is_binary(key()) and key() != ""

  def default_style, do: @default_style

  # ====================================================================
  # TILES
  # ====================================================================

  def fetch_tile(style, z, x, y) when is_integer(z) and is_integer(x) and is_integer(y) do
    cond do
      not configured?() ->
        {:error, :not_configured}

      match?({:error, _}, Autogenesis.Topics.RateLimiter.check_out(:geoapify)) ->
        {:error, :rate_limited}

      true ->
        url = "#{@tile_base}/#{safe_style(style)}/#{z}/#{x}/#{y}.png"

        case Req.get(url,
               params: [apiKey: key()],
               receive_timeout: 8_000,
               retry: false,
               decode_body: false
             ) do
          {:ok, %{status: 200, body: body}} when is_binary(body) ->
            {:ok, body}

          {:ok, %{status: status}} ->
            Logger.warning("Geoapify tile returned HTTP #{status}")
            {:error, {:status, status}}

          {:error, exception} ->
            Logger.warning("Geoapify tile failed: #{inspect(exception)}")
            {:error, :unreachable}
        end
    end
  end

  def fetch_tile(_, _, _, _), do: {:error, :bad_request}

  defp safe_style(s) when is_binary(s), do: if(s in @styles, do: s, else: @default_style)
  defp safe_style(_), do: @default_style

  # ====================================================================
  # FORWARD GEOCODE
  # ====================================================================

  @doc "Place/address string → {:ok, %{\"lat\",\"lon\",\"formatted\", optional \"timezone\"}} | {:error, _}."
  def geocode(text) when is_binary(text) do
    q = String.trim(text)

    if q == "" do
      {:error, :empty}
    else
      params = %{"q" => String.downcase(q)}

      case Warehouse.fetch("geoapify_geocode", params) do
        %{"lat" => _} = cached ->
          if fresh?(cached["fetched_at"]),
            do: {:ok, Map.drop(cached, ["fetched_at"])},
            else: do_geocode(q, params)

        _ ->
          do_geocode(q, params)
      end
    end
  end

  def geocode(_), do: {:error, :invalid}

  defp do_geocode(q, params) do
    cond do
      not configured?() ->
        {:error, :not_configured}

      match?({:error, _}, Autogenesis.Topics.RateLimiter.check_out(:geoapify)) ->
        {:error, :rate_limited}

      true ->
        case Autogenesis.ProviderHTTP.get(
               :geoapify,
               @geocode_url,
               [
                 params: [text: q, format: "json", limit: 1, apiKey: key()],
                 receive_timeout: 8_000,
                 retry: false
               ],
               rate_limit?: false
             ) do
          {:error, :circuit_open} ->
            {:error, :unreachable}

          {:ok, %{status: 200, body: %{"results" => [first | _]}}} when is_map(first) ->
            lat = first["lat"]
            lon = first["lon"]

            if is_number(lat) and is_number(lon) do
              place =
                %{"lat" => lat, "lon" => lon, "formatted" => first["formatted"] || q}
                |> maybe_put_timezone(first)

              Warehouse.store("geoapify_geocode", params, Map.put(place, "fetched_at", now_iso()))
              {:ok, place}
            else
              {:error, :no_result}
            end

          {:ok, %{status: 200}} ->
            {:error, :no_result}

          {:ok, %{status: status}} ->
            Logger.warning("Geoapify geocode returned HTTP #{status}")
            {:error, {:status, status}}

          {:error, exception} ->
            Logger.warning("Geoapify geocode failed: #{inspect(exception)}")
            {:error, :unreachable}
        end
    end
  end

  defp maybe_put_timezone(place, %{"timezone" => %{"name" => timezone}})
       when is_binary(timezone) and timezone != "",
       do: Map.put(place, "timezone", timezone)

  defp maybe_put_timezone(place, _result), do: place

  # ====================================================================
  # AUTOCOMPLETE (typed text → ranked place suggestions)
  # ====================================================================

  @autocomplete_url "https://api.geoapify.com/v1/geocode/autocomplete"
  @autocomplete_ttl 7 * 24 * 3600
  @autocomplete_min_chars 3
  @autocomplete_limit 5

  @doc """
  Typed text → up to #{@autocomplete_limit} place suggestions, for a
  type-and-pick field.

  Distinct from `geocode/1`, which is hardcoded to `limit: 1` and answers "what
  are the coordinates of this exact string". Autocomplete answers "what might
  the user be typing", which needs a ranked LIST and a different endpoint.

  `bias` is an optional `{lat, lon}` that pulls results toward the viewer, so
  "driftwood" surfaces the cafe two blocks away before the one in another
  country. Absent, results are global and ranked by Geoapify alone.

  Returns `{:ok, [%{"name","address","formatted","lat","lon"}]}` | `{:error, _}`.

  Queries shorter than #{@autocomplete_min_chars} characters return `{:ok, []}`
  without a request: the first two keystrokes match nearly everything, so they
  cost a call, blow the cache (prefix hit rates are near zero there), and return
  noise. The client debounces on top of this; both guards matter, because a
  paste is not a keystroke and skips the debounce entirely.
  """
  def autocomplete(text, bias \\ nil)

  def autocomplete(text, bias) when is_binary(text) do
    q = String.trim(text)

    if String.length(q) < @autocomplete_min_chars do
      {:ok, []}
    else
      # Cache on the normalized prefix + coarse bias. Rounding the bias to 2dp
      # (~1km) keeps a walking user on one cache entry instead of minting a new
      # one per GPS jitter.
      params =
        %{"q" => String.downcase(q)}
        |> then(fn p ->
          case bias do
            {lat, lon} when is_number(lat) and is_number(lon) ->
              Map.put(p, "bias", "#{Float.round(lat / 1, 2)},#{Float.round(lon / 1, 2)}")

            _ ->
              p
          end
        end)

      case Warehouse.fetch("geoapify_autocomplete", params) do
        %{"results" => cached, "fetched_at" => at} when is_list(cached) ->
          if fresh_within?(at, @autocomplete_ttl),
            do: {:ok, cached},
            else: do_autocomplete(q, bias, params)

        _ ->
          do_autocomplete(q, bias, params)
      end
    end
  end

  def autocomplete(_, _), do: {:error, :invalid}

  defp do_autocomplete(q, bias, params) do
    cond do
      not configured?() ->
        {:error, :not_configured}

      match?({:error, _}, Autogenesis.Topics.RateLimiter.check_out(:geoapify)) ->
        {:error, :rate_limited}

      true ->
        query =
          [text: q, format: "json", limit: @autocomplete_limit, apiKey: key()] ++
            case bias do
              {lat, lon} when is_number(lat) and is_number(lon) ->
                [bias: "proximity:#{lon},#{lat}"]

              _ ->
                []
            end

        case Autogenesis.ProviderHTTP.get(
               :geoapify,
               @autocomplete_url,
               # 8s, matching geocode/1. 5s was chosen for "feels live" and was
               # simply wrong: observed Geoapify latency for a full street
               # address runs 1.2-2.4s with a fat tail, so the most specific
               # query -- the one the user actually wants -- was the one most
               # likely to time out.
               [params: query, receive_timeout: 8_000, retry: false],
               rate_limit?: false
             ) do
          {:error, :circuit_open} ->
            {:error, :unreachable}

          {:ok, %{status: 200, body: %{"results" => results}}} when is_list(results) ->
            suggestions = results |> Enum.map(&suggestion/1) |> Enum.reject(&is_nil/1)

            Warehouse.store(
              "geoapify_autocomplete",
              params,
              %{"results" => suggestions, "fetched_at" => now_iso()}
            )

            {:ok, suggestions}

          {:ok, %{status: 200}} ->
            {:ok, []}

          {:ok, %{status: status}} ->
            Logger.warning("Geoapify autocomplete #{status}")
            {:error, :upstream}

          {:error, reason} ->
            Logger.warning("Geoapify autocomplete failed: #{inspect(reason)}")
            {:error, :unreachable}
        end
    end
  end

  # A suggestion needs a name the user recognizes and an address that
  # disambiguates it. Geoapify returns POIs (name set) and bare addresses (name
  # absent) from the same endpoint; for an address the street line IS the name,
  # so fall back rather than render a blank row.
  defp suggestion(%{"lat" => lat, "lon" => lon} = r) when is_number(lat) and is_number(lon) do
    formatted = r["formatted"] || ""

    name =
      [r["name"], r["street"], r["address_line1"], formatted]
      |> Enum.find("", fn v -> is_binary(v) and String.trim(v) != "" end)

    # When name and address_line1 are the same string (a bare address), the
    # second line would just repeat the first — drop it instead.
    address =
      case r["address_line2"] || formatted do
        a when is_binary(a) -> if String.trim(a) == String.trim(name), do: "", else: a
        _ -> ""
      end

    %{
      "name" => name,
      "address" => address,
      "formatted" => formatted,
      "lat" => lat,
      "lon" => lon,
      # A named place (a cafe, a park), not a bare street address whose
      # street line stands in for a name – the Where editor copies only a
      # real name into the place field (WALK-LOG Journey 31: the address
      # went into the place's name).
      "poi" => is_binary(r["name"]) and String.trim(r["name"]) != ""
    }
  end

  defp suggestion(_), do: nil

  # ====================================================================
  # PLACES (POIs near coords) — "things to do nearby"
  # ====================================================================

  @places_url "https://api.geoapify.com/v2/places"
  @places_ttl 7 * 24 * 3600

  @doc """
  POIs near coords for the given Geoapify category codes (comma-separated).
  Returns `{:ok, [%{name,category,address,lat,lon,distance}]}` | `{:error, _}`.
  Cached a week — nearby points of interest are fairly static.
  """
  def places(lat, lon, categories, opts \\ [])

  def places(lat, lon, categories, opts) when is_number(lat) and is_number(lon) and is_binary(categories) do
    radius = Keyword.get(opts, :radius, 6000)
    limit = Keyword.get(opts, :limit, 20)

    cache_key = %{
      "c" => categories,
      "r" => radius,
      "ll" => "#{Float.round(lat * 1.0, 3)},#{Float.round(lon * 1.0, 3)}"
    }

    case Warehouse.fetch("geoapify_places", cache_key) do
      %{"items" => items, "fetched_at" => at} when is_list(items) ->
        if fresh_within?(at, @places_ttl),
          do: {:ok, items},
          else: do_places(lat, lon, categories, radius, limit, cache_key)

      _ ->
        do_places(lat, lon, categories, radius, limit, cache_key)
    end
  end

  def places(_, _, _, _), do: {:error, :invalid}

  defp do_places(lat, lon, categories, radius, limit, cache_key) do
    cond do
      not configured?() ->
        {:error, :not_configured}

      match?({:error, _}, Autogenesis.Topics.RateLimiter.check_out(:geoapify)) ->
        {:error, :rate_limited}

      true ->
        params = [
          categories: categories,
          filter: "circle:#{lon},#{lat},#{radius}",
          bias: "proximity:#{lon},#{lat}",
          limit: limit,
          apiKey: key()
        ]

        case Autogenesis.ProviderHTTP.get(
               :geoapify,
               @places_url,
               [params: params, receive_timeout: 8_000, retry: false],
               rate_limit?: false
             ) do
          {:error, :circuit_open} ->
            {:error, :unreachable}

          {:ok, %{status: 200, body: %{"features" => feats}}} when is_list(feats) ->
            items = feats |> Enum.map(&place_item/1) |> Enum.reject(&is_nil/1)
            Warehouse.store("geoapify_places", cache_key, %{"items" => items, "fetched_at" => now_iso()})
            {:ok, items}

          {:ok, %{status: status}} ->
            Logger.warning("Geoapify places returned HTTP #{status}")
            {:error, {:status, status}}

          {:error, exception} ->
            Logger.warning("Geoapify places failed: #{inspect(exception)}")
            {:error, :unreachable}
        end
    end
  end

  defp place_item(%{"properties" => p}) when is_map(p) do
    name = p["name"]

    if is_binary(name) and name != "" do
      %{
        "name" => name,
        "category" => primary_category(p["categories"]),
        "address" => p["address_line2"] || p["formatted"] || "",
        "lat" => p["lat"],
        "lon" => p["lon"],
        "distance" => p["distance"]
      }
    else
      nil
    end
  end

  defp place_item(_), do: nil

  # "catering.restaurant" -> "Restaurant".
  defp primary_category(cats) when is_list(cats) do
    case Enum.find(cats, &(is_binary(&1) and String.contains?(&1, "."))) do
      nil -> ""
      c -> c |> String.split(".") |> List.last() |> String.replace("_", " ") |> String.capitalize()
    end
  end

  defp primary_category(_), do: ""

  defp fresh_within?(iso, ttl) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> DateTime.diff(DateTime.utc_now(), dt, :second) < ttl
      _ -> false
    end
  end

  defp fresh_within?(_, _), do: false

  # ====================================================================

  defp key, do: Application.get_env(:autogenesis, :geoapify_api_key) || System.get_env("GEOAPIFY_API_KEY")

  defp now_iso, do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp fresh?(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> DateTime.diff(DateTime.utc_now(), dt, :second) < @geocode_ttl
      _ -> false
    end
  end

  defp fresh?(_), do: false
end
