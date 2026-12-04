defmodule Autogenesis.Providers.Gifs do
  @moduledoc """
  GIF search. Wraps the GIPHY search API: a query in, one gif URL out.

  The GIF half of a cover a host NAMES (`Cover.set/2` with `"kind" => "gif"`,
  Ask Mimi's artwork card) – same output shape as `Autogenesis.Providers.Images`,
  so `Cover.set/2` reads a gif exactly as it reads a stock photo. (The picker's
  GIF tab searches through `PicturePicker`, not here.)

  ## Why this caches

  A new GIPHY key is rate limited to **100 searches an hour**. The cache is
  keyed on the QUERY and not on the event, so the same words asked twice cost
  one call. (It was built for the automatic cover, which searched on behalf of
  every host who did nothing; that path is gone – owner, Sep 27 2026 – and the
  cache stays because it costs nothing and a named thing repeats too.)

  ## The size preference, which is not the obvious one

  `original` is the wrong pick. `ShareCard.Assets` fetches a cover with an 8 MB
  cap and a full-size GIPHY original routinely exceeds it — the cover would look
  fine on the page (the client loads it directly) and then silently fall back to
  the motif on the card and the invite email, which is the exact class of bug
  this pass just closed for gifs. `downsized_medium` is GIPHY's own ~5 MB
  rendition, so it fits by construction.

  ## Attribution

  GIPHY requires "Powered By GIPHY" displayed conspicuously wherever the API is
  used. The result carries `"provider" => "giphy"` so the surface drawing it
  knows it owes the mark — the platform cannot leave that to whoever remembers.
  """

  require Logger

  alias Autogenesis.BoundedCache

  @search_url "https://api.giphy.com/v1/gifs/search"


  # PINNED, and it is a product decision rather than a default: a host never
  # sees these results before the platform picks one on their behalf, so the
  # rating is the only thing standing between an auto-retrieved cover and an
  # invite going out to forty people. "g" is stricter than the register wants
  # for a 30th birthday; "pg" is the line.
  @rating "pg"

  @cache :giphy_search
  # Twelve hours. The best gif for "birthday" does not change minute to minute,
  # and the cap is what the rate limit is really about.
  @ttl_ms 12 * 60 * 60 * 1000
  @max_entries 2_000

  @doc """
  One gif for `query`, or an empty result.

  Returns `{:ok, map}` with the same keys `Providers.Images` returns, so a
  caller does not care which register answered. A miss is `{:ok, …, "url" =>
  ""}` and never an error, matching Images: the caller stores an empty url and
  the surface falls back to what it would have drawn anyway.
  """
  def search(query) when is_binary(query) do
    case String.trim(query) do
      "" -> {:error, "INVALID_PARAMETERS: gifs requires a non-empty query"}
      q -> if System.get_env("GIPHY_API_KEY") in [nil, ""], do: {:ok, empty(q)}, else: cached(q)
    end
  end

  def search(_), do: {:error, "INVALID_PARAMETERS: gifs requires a query"}

  defp cached(query) do
    key = String.downcase(query)

    case BoundedCache.get(@cache, key) do
      {:ok, hit} ->
        {:ok, hit}

      _ ->
        case do_search(query) do
          {:ok, result} = ok ->
            # ONLY a result worth serving again. Caching a miss for twelve hours
            # would mean one bad minute at GIPHY silences a query for the rest
            # of the day, and the whole point of the gate is that the platform
            # says nothing rather than something wrong — not that it says
            # nothing for ever.
            if result["url"] != "", do: BoundedCache.put(@cache, key, result, @ttl_ms, @max_entries)
            ok

          other ->
            other
        end
    end
  end

  defp do_search(query) do
    case Req.get(@search_url,
           params: [
             api_key: System.fetch_env!("GIPHY_API_KEY"),
             q: query,
             limit: 1,
             rating: @rating,
             lang: "en"
           ],
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: %{"data" => [gif | _]}}} ->
        {:ok, normalize(gif, query)}

      {:ok, %{status: 200, body: _no_results}} ->
        {:ok, empty(query)}

      {:ok, %{status: status}} when status in [401, 403] ->
        Logger.warning("GIPHY auth failed — check GIPHY_API_KEY")
        {:error, "GIF_AUTH_FAILED"}

      {:ok, %{status: 429}} ->
        # The 100/hour beta ceiling. Not an error worth showing anybody: the
        # caller falls back to the artwork, which is what it would have drawn.
        Logger.warning("GIPHY rate limited")
        {:error, :provider_rate_limited}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("GIPHY returned #{status}: #{inspect(body)}")
        {:error, "GIPHY returned status #{status}"}

      {:error, exception} ->
        Logger.warning("GIPHY fetch failed: #{inspect(exception)}")
        {:error, "Could not reach GIPHY"}
    end
  end

  defp normalize(gif, query) do
    images = gif["images"] || %{}

    %{
      "url" => pick(images, ~w(downsized_medium downsized original)),
      # The STILL, for anywhere that cannot animate. Not used yet — resvg draws
      # frame 1 of the gif itself — but it costs nothing to carry and it is the
      # answer if a surface ever needs a guaranteed static frame.
      "thumbnail" => pick(images, ~w(fixed_width_still original_still)),
      "photographer" => gif["username"] || "",
      "source_url" => gif["url"] || "",
      "width" => size(images, "downsized_medium", "width"),
      "height" => size(images, "downsized_medium", "height"),
      "query" => query,
      "kind" => "gif",
      # The surface drawing this owes GIPHY a visible mark.
      "provider" => "giphy"
    }
  end

  defp pick(images, keys) do
    Enum.find_value(keys, "", fn key ->
      case images[key] do
        %{"url" => url} when is_binary(url) and url != "" -> url
        _ -> nil
      end
    end)
  end

  defp size(images, key, dim) do
    case images[key] do
      %{^dim => v} when is_binary(v) -> String.to_integer(v)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp empty(query) do
    %{
      "url" => "",
      "thumbnail" => "",
      "photographer" => "",
      "source_url" => "",
      "query" => query,
      "kind" => "gif",
      "provider" => "giphy"
    }
  end
end
