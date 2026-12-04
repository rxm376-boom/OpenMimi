defmodule Autogenesis.Providers.Images do
  @moduledoc """
  Image-search provider, and the ONE seam every register is dispatched from:
  Pexels stock by default, the catalog resolvers for a named album/film/show/
  book/logo, and `Providers.Gifs` (GIPHY) for `kind: "gif"`. A search query in,
  one clean URL out, whichever answered.

  This is a ONE-SHOT provider (a photo for "leather watch" doesn't change minute
  to minute), so `DataResolver` calls it directly — no live TopicServer, no
  subscription, no polling. Same rail as `web_scrape`.

  ## Params

      %{"query" => "leather watch", "orientation" => "landscape" | "portrait" | "square"}

  `orientation` is optional. `query` is required and must be non-empty.

  ## Output shape

      %{
        "url"          => "https://images.pexels.com/.../large.jpg",
        "thumbnail"    => "https://images.pexels.com/.../medium.jpg",
        "photographer" => "Jane Doe",
        "source_url"   => "https://www.pexels.com/photo/...",
        "query"        => "leather watch"
      }

  When nothing matches, returns `{:ok, %{... "url" => ""}}` rather than an error,
  so the caller stores an empty url and the renderer falls back to its built-in
  gradient placeholder (never a broken/grey box).
  """

  require Logger

  @search_url "https://api.pexels.com/v1/search"


  # GIFS go to GIPHY. Dispatched here rather than from every caller so
  # `cover_url/1`, the DataResolver and the AST's own image path all reach the
  # register the same way — one seam, and it is the one that already existed.
  def fetch(%{"kind" => "gif", "query" => query}) when is_binary(query) do
    Autogenesis.Providers.Gifs.search(query)
  end

  # Category resolvers (REAL album/movie/tv/book art + logos) dispatched by the
  # "kind" param. Falls through to Pexels stock for kind:"photo" or no kind.
  def fetch(%{"kind" => kind, "query" => query})
      when is_binary(query) and kind in ["music", "movie", "tv", "book", "logo"] do
    url = Autogenesis.Providers.Media.resolve_one(query, kind)

    {:ok,
     %{
       "url" => url,
       "thumbnail" => url,
       "photographer" => "",
       "source_url" => url,
       "query" => query,
       "kind" => kind
     }}
  end

  def fetch(%{"query" => query} = params) when is_binary(query) do
    case String.trim(query) do
      "" ->
        {:error, "INVALID_PARAMETERS: images requires a non-empty query"}

      q ->
        if System.get_env("PEXELS_API_KEY") in [nil, ""], do: {:ok, empty(q)}, else: do_search(q, params)
    end
  end

  def fetch(_), do: {:error, "INVALID_PARAMETERS: images requires a query"}

  defp do_search(query, params) do
    base = [query: query, per_page: 1]

    req_params =
      case params["orientation"] do
        o when o in ["landscape", "portrait", "square"] -> base ++ [orientation: o]
        _ -> base
      end

    case Req.get(@search_url,
           headers: [{"authorization", System.fetch_env!("PEXELS_API_KEY")}],
           params: req_params,
           receive_timeout: 5_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: %{"photos" => [photo | _]}}} ->
        {:ok, normalize(photo, query)}

      {:ok, %{status: 200, body: _no_results}} ->
        # No match — empty url, caller falls back to the placeholder.
        {:ok, empty(query)}

      {:ok, %{status: 401}} ->
        Logger.warning("Pexels auth failed — check PEXELS_API_KEY")
        {:error, "IMAGE_AUTH_FAILED"}

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status, body: body}} ->
        Logger.warning("Pexels returned #{status}: #{inspect(body)}")
        {:error, "Pexels returned status #{status}"}

      {:error, exception} ->
        Logger.warning("Pexels fetch failed: #{inspect(exception)}")
        {:error, "Could not reach Pexels"}
    end
  end

  defp normalize(photo, query) do
    src = photo["src"] || %{}

    %{
      # large2x: sharp on a wide screen (Cover.sharp/1 says why).
      "url" => src["large2x"] || src["large"] || src["original"] || src["medium"] || "",
      "thumbnail" => src["medium"] || src["small"] || src["tiny"] || "",
      "photographer" => photo["photographer"] || "",
      "source_url" => photo["url"] || "",
      "width" => photo["width"],
      "height" => photo["height"],
      "query" => query
    }
  end

  defp empty(query) do
    %{
      "url" => "",
      "thumbnail" => "",
      "photographer" => "",
      "source_url" => "",
      "query" => query
    }
  end
end
