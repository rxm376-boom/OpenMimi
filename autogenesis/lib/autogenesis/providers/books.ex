defmodule Autogenesis.Providers.Books do
  @moduledoc """
  Book metadata provider. Wraps Open Library search (keyless) — the
  metadata twin of Media's cover-art lookup, sharing its :media_lookup
  rate bucket (same host, same politeness budget).

  One-shot like geocode/images: a title/author/ISBN lookup is a lookup,
  not a live feed — direct fetch with a week-long Warehouse read-through.

  ## Params

      %{"query" => "the midnight library"}      # title / author free text
      %{"isbn" => "9780525559474"}              # exact ISBN-10/13
      optional "limit" (default 5, max 10)

  ## Output shape — a MAP with a results LIST plus a `first` convenience:

      %{"query", "found", "count",
        "results" => [%{"title", "author", "year", "pages", "isbn",
                        "cover_url", "subjects", "url"}],
        "first" => %{...same row shape...}}

  `first` exists because the dominant use is "user types a title, the app
  fills the card" (book-club's edit-book modal, reading trackers) — one
  bind, no list plumbing. cover_url is a real covers.openlibrary.org URL
  or "" (never invented — Media's contract).
  """

  require Logger

  alias Autogenesis.ProviderHTTP

  @search "https://openlibrary.org/search.json"
  @cache_ttl_seconds 7 * 24 * 60 * 60
  @fields "title,author_name,first_publish_year,isbn,cover_i,number_of_pages_median,subject,key"
  @default_limit 5
  @max_limit 10

  def fetch(%{"isbn" => isbn} = params) when is_binary(isbn) do
    digits = String.replace(isbn, ~r/[^0-9Xx]/, "")

    if digits == "" do
      {:error, "INVALID_PARAMETERS: books isbn is empty"}
    else
      run("isbn:#{digits}", digits, limit(params))
    end
  end

  def fetch(%{"query" => query} = params) when is_binary(query) do
    q = String.trim(query)

    if q == "" do
      {:error, "INVALID_PARAMETERS: books requires a non-empty query"}
    else
      run(q, q, limit(params))
    end
  end

  def fetch(_),
    do: {:error, "INVALID_PARAMETERS: books requires {\"query\": \"...\"} or {\"isbn\": \"...\"}"}

  def classify(_params), do: {:media_lookup, :books}

  defp limit(params) do
    case params["limit"] do
      n when is_integer(n) and n > 0 ->
        min(n, @max_limit)

      n when is_binary(n) ->
        case Integer.parse(n) do
          {v, _} when v > 0 -> min(v, @max_limit)
          _ -> @default_limit
        end

      _ ->
        @default_limit
    end
  end

  defp run(upstream_q, display_q, limit) do
    Autogenesis.Warehouse.get_or_fetch(
      "books_upstream",
      %{"q" => upstream_q, "limit" => limit},
      @cache_ttl_seconds,
      fn -> fetch_upstream(upstream_q, limit) end
    )
    |> case do
      {:ok, %{"rows" => rows}} -> {:ok, shape(display_q, rows)}
      {:error, _} = err -> err
    end
  end

  defp fetch_upstream(q, limit) do
    case ProviderHTTP.get(
           :media_lookup,
           @search,
           [
             params: [q: q, fields: @fields, limit: limit],
             receive_timeout: 8_000
           ]
         ) do
      {:ok, %{status: 200, body: %{"docs" => docs}}} when is_list(docs) ->
        {:ok, %{"rows" => docs |> Enum.map(&normalize_doc/1) |> Enum.reject(&is_nil/1)}}

      {:ok, %{status: status}} ->
        {:error, "books upstream returned HTTP #{status}"}

      {:error, :circuit_open} ->
        {:error, "books provider temporarily unavailable"}

      {:error, limited} when limited in [:rate_limited, :budget_exhausted] ->
        {:error, :provider_rate_limited}

      {:error, exception} ->
        Logger.warning("Open Library fetch failed: #{inspect(exception)}")
        {:error, "could not reach the books provider"}
    end
  end

  defp shape(query, rows) do
    %{
      "query" => query,
      "found" => rows != [],
      "count" => length(rows),
      "results" => rows,
      "first" => List.first(rows) || %{}
    }
  end

  defp normalize_doc(%{"title" => title} = doc) when is_binary(title) do
    cover =
      case doc["cover_i"] do
        id when is_integer(id) -> "https://covers.openlibrary.org/b/id/#{id}-M.jpg"
        _ -> ""
      end

    %{
      "title" => title,
      "author" => doc["author_name"] |> List.wrap() |> Enum.filter(&is_binary/1) |> Enum.join(", "),
      "year" => doc["first_publish_year"],
      "pages" => doc["number_of_pages_median"],
      "isbn" => doc["isbn"] |> List.wrap() |> List.first() |> to_string(),
      "cover_url" => cover,
      "subjects" => doc["subject"] |> List.wrap() |> Enum.filter(&is_binary/1) |> Enum.take(5),
      "url" =>
        case doc["key"] do
          key when is_binary(key) -> "https://openlibrary.org" <> key
          _ -> ""
        end
    }
  end

  defp normalize_doc(_), do: nil
end
