defmodule Autogenesis.WikipediaProxy do
  @moduledoc """
  Two-step Wikipedia lookup used by build-time research: search for the
  closest title, then fetch that page's structured summary.

  Hardened from the original bare `Req.get`s: explicit timeout + transient
  retry, a descriptive User-Agent (Wikimedia's policy 403s anonymous
  high-volume clients), per-vendor rate limiting + circuit breaker via
  ProviderHTTP, and a Warehouse cache (summaries are near-static).
  """

  require Logger

  @api "https://en.wikipedia.org/w/api.php"
  @summary_base "https://en.wikipedia.org/api/rest_v1/page/summary/"
  @ua "Mimi/1.0 (research)"
  @cache_ttl_seconds 7 * 24 * 3600

  def fetch(query) when is_binary(query) do
    Autogenesis.Warehouse.get_or_fetch(
      "wikipedia",
      %{"q" => query |> String.trim() |> String.downcase()},
      @cache_ttl_seconds,
      fn -> do_fetch(query) end
    )
  end

  def fetch(_), do: {:error, "query must be a string"}

  defp do_fetch(query) do
    params = [action: "query", list: "search", srsearch: query, format: "json", srlimit: 1]

    case Autogenesis.ProviderHTTP.get(:wikipedia, @api,
           params: params,
           headers: [{"user-agent", @ua}],
           receive_timeout: 8_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: %{"query" => %{"search" => [%{"title" => title} | _]}}}} ->
        fetch_summary(title)

      {:error, :circuit_open} ->
        {:error, "Wikipedia temporarily unavailable."}

      _ ->
        Logger.warning("Wikipedia search failed or found no results for: #{query}")
        {:error, "No Wikipedia article found."}
    end
  end

  defp fetch_summary(title) do
    url = @summary_base <> URI.encode(title, &URI.char_unreserved?/1)

    case Autogenesis.ProviderHTTP.get(:wikipedia, url,
           headers: [{"user-agent", @ua}],
           receive_timeout: 8_000,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: body}} when is_map(body) ->
        {:ok,
         %{
           "title" => body["title"],
           "extract" => body["extract"] || body["description"] || "No summary available.",
           "thumbnail" => get_in(body, ["thumbnail", "source"]) || "",
           "url" => get_in(body, ["content_urls", "desktop", "page"]) || ""
         }}

      {:error, :circuit_open} ->
        {:error, "Wikipedia temporarily unavailable."}

      _ ->
        Logger.warning("Wikipedia summary fetch failed for title: #{title}")
        {:error, "Failed to retrieve Wikipedia article."}
    end
  end
end
