defmodule Autogenesis.Providers.Places do
  @moduledoc """
  "Things to do / what's nearby" — POIs around a location, via Geoapify Places.
  The declarative primitive for the recommendations request that used to force
  the model into a fragile web crawl ("say a location, tell me what I can do
  there"). Two ways in:

      %{"query" => "Lisbon", "category" => "food"}  → geocode the place, then POIs
      %{"lat" => .., "lon" => .., "category" => ..}  → POIs around coords (the
                                                       user's, when injected)

  `category` is a friendly word mapped to Geoapify category codes; omit it for a
  general "things to do" mix. Returns a LIST of
  %{name, category, address, lat, lon, distance} — bind to a List (or a Map,
  since each carries lat/lon).
  """

  alias Autogenesis.Geoapify

  # Friendly category -> Geoapify category codes (comma-separated = union).
  @categories %{
    "food" => "catering.restaurant",
    "restaurants" => "catering.restaurant",
    "dining" => "catering.restaurant",
    "cafe" => "catering.cafe",
    "coffee" => "catering.cafe",
    "bars" => "catering.bar,catering.pub",
    "nightlife" => "catering.bar,adult.nightclub",
    "attractions" => "tourism.attraction,tourism.sights",
    "sights" => "tourism.sights",
    "entertainment" => "entertainment",
    "museums" => "entertainment.museum",
    "parks" => "leisure.park,national_park",
    "outdoors" => "leisure.park,natural",
    "shopping" => "commercial.shopping_mall,commercial.marketplace",
    "hotels" => "accommodation.hotel",
    "things to do" => "tourism.attraction,tourism.sights,entertainment,leisure.park"
  }

  @default_categories "tourism.attraction,tourism.sights,entertainment,leisure.park"

  def fetch(%{"lat" => lat, "lon" => lon} = params) when is_number(lat) and is_number(lon) do
    case Geoapify.places(lat, lon, categories(params["category"])) do
      {:ok, items} -> {:ok, items}
      {:error, reason} -> {:error, "PLACES_FAILED: #{inspect(reason)}"}
    end
  end

  def fetch(%{"query" => q} = params) when is_binary(q) and q != "" do
    case Geoapify.geocode(q) do
      {:ok, %{"lat" => lat, "lon" => lon}} ->
        fetch(params |> Map.put("lat", lat) |> Map.put("lon", lon))

      _ ->
        {:error, "Could not find \"#{q}\""}
    end
  end

  def fetch(_),
    do:
      {:error,
       "INVALID_PARAMETERS: places needs a \"query\" (place name) or lat/lon, with an optional \"category\""}

  defp categories(nil), do: @default_categories

  defp categories(cat) when is_binary(cat),
    do: Map.get(@categories, cat |> String.downcase() |> String.trim(), @default_categories)

  defp categories(_), do: @default_categories
end
