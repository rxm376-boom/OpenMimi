defmodule AutogenesisWeb.MapTileController do
  @moduledoc """
  Public tile proxy for the Maps feature. The Flutter client's tile layer points
  at `/maps/tiles/:style/:z/:x/:y`; this fetches the matching Geoapify tile with
  the API key injected SERVER-side (never shipped to clients) and returns the PNG
  with a long, immutable Cache-Control so a CDN/browser caches it — collapsing
  repeat loads to ~zero upstream calls at 10k users.

  Failure is graceful by contract: when Geoapify is rate-limited, over quota,
  unconfigured, or unreachable, we return 5xx and the client keeps the
  already-loaded (cached) tiles on screen plus a "temporarily unavailable" note,
  rather than swapping to a different map.
  """

  use AutogenesisWeb, :controller

  alias Autogenesis.Geoapify

  # Tiles for a given z/x/y/style are immutable — cache hard.
  @cache_seconds 7 * 24 * 3600

  def tile(conn, %{"style" => style, "z" => z, "x" => x, "y" => y}) do
    with {zi, ""} <- Integer.parse(strip_ext(z)),
         {xi, ""} <- Integer.parse(strip_ext(x)),
         {yi, ""} <- Integer.parse(strip_ext(y)),
         {:ok, png} <- Geoapify.fetch_tile(style, zi, xi, yi) do
      conn
      |> put_resp_content_type("image/png")
      |> put_resp_header("cache-control", "public, max-age=#{@cache_seconds}, immutable")
      |> send_resp(200, png)
    else
      {:error, :rate_limited} ->
        conn
        |> put_resp_header("retry-after", "30")
        |> send_resp(503, "maps temporarily unavailable")

      {:error, :not_configured} ->
        send_resp(conn, 503, "maps not configured")

      _ ->
        send_resp(conn, 502, "tile unavailable")
    end
  end

  # The client may or may not append ".png"; tolerate both.
  defp strip_ext(s), do: String.replace_suffix(s, ".png", "")
end
