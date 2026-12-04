defmodule Autogenesis.Providers.Dictionary do
  @moduledoc """
  Word definitions provider. Wraps the Free Dictionary API
  (https://dictionaryapi.dev) — keyless, English.

  One-shot like geocode/images: definitions never change, so there is no
  TopicServer, no polling, no subscription — a direct fetch with a
  long-lived Warehouse read-through (a word looked up once is a local read
  for a month).

  ## Params

      %{"word" => "serendipity"}

  ## Output shape — a MAP (one word, one card):

      %{"word", "found", "phonetic", "part_of_speech", "definition",
        "example", "definitions" => [%{"part_of_speech", "definition",
        "example"}], "synonyms" => [...], "antonyms" => [...]}

  A miss is NOT an error: {"found": false} with empty fields, so a
  study/word-game app can gate on `found` and render its designed empty
  state instead of a crash toast. The flat `part_of_speech`/`definition`/
  `example` mirror the FIRST entry for one-line binds; the `definitions`
  list carries the rest for a List.
  """

  require Logger

  alias Autogenesis.ProviderHTTP

  @base "https://api.dictionaryapi.dev/api/v2/entries/en"
  # Definitions are effectively immutable; 30 days.
  @cache_ttl_seconds 30 * 24 * 60 * 60
  @max_definitions 6
  @max_word_len 60

  def fetch(%{"word" => word}) when is_binary(word) do
    w = word |> String.trim() |> String.downcase()

    cond do
      w == "" ->
        {:error, "INVALID_PARAMETERS: dictionary requires a non-empty word"}

      String.length(w) > @max_word_len ->
        {:error, "dictionary: word too long"}

      true ->
        Autogenesis.Warehouse.get_or_fetch(
          "dictionary_upstream",
          %{"word" => w},
          @cache_ttl_seconds,
          fn -> fetch_upstream(w) end
        )
    end
  end

  def fetch(_), do: {:error, "INVALID_PARAMETERS: dictionary requires {\"word\": \"...\"}"}

  def classify(_params), do: {:dictionary_api, :dictionary}

  defp fetch_upstream(word) do
    case ProviderHTTP.get(
           :dictionary_api,
           "#{@base}/#{URI.encode(word)}",
           receive_timeout: 8_000
         ) do
      {:ok, %{status: 200, body: [entry | _] = entries}} when is_map(entry) ->
        {:ok, normalize(word, entries)}

      # The API answers 404 for an unknown word — an honest miss, not a
      # failure. found:false keeps the app rendering its designed empty.
      {:ok, %{status: 404}} ->
        {:ok, miss(word)}

      {:ok, %{status: status}} ->
        {:error, "dictionary upstream returned HTTP #{status}"}

      {:error, :circuit_open} ->
        {:error, "dictionary provider temporarily unavailable"}

      {:error, limited} when limited in [:rate_limited, :budget_exhausted] ->
        {:error, :provider_rate_limited}

      {:error, exception} ->
        Logger.warning("Dictionary fetch failed: #{inspect(exception)}")
        {:error, "could not reach the dictionary provider"}
    end
  end

  defp normalize(word, entries) do
    meanings = entries |> Enum.flat_map(&List.wrap(&1["meanings"])) |> Enum.filter(&is_map/1)

    definitions =
      meanings
      |> Enum.flat_map(fn m ->
        pos = to_string(m["partOfSpeech"] || "")

        m["definitions"]
        |> List.wrap()
        |> Enum.filter(&is_map/1)
        |> Enum.map(fn d ->
          %{
            "part_of_speech" => pos,
            "definition" => to_string(d["definition"] || ""),
            "example" => to_string(d["example"] || "")
          }
        end)
      end)
      |> Enum.reject(&(&1["definition"] == ""))
      |> Enum.take(@max_definitions)

    first = List.first(definitions) || %{}

    gather = fn key ->
      meanings
      |> Enum.flat_map(&List.wrap(&1[key]))
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()
      |> Enum.take(8)
    end

    %{
      "word" => word,
      "found" => definitions != [],
      "phonetic" => first_phonetic(entries),
      "part_of_speech" => first["part_of_speech"] || "",
      "definition" => first["definition"] || "",
      "example" => first["example"] || "",
      "definitions" => definitions,
      "synonyms" => gather.("synonyms"),
      "antonyms" => gather.("antonyms")
    }
  end

  defp miss(word) do
    %{
      "word" => word,
      "found" => false,
      "phonetic" => "",
      "part_of_speech" => "",
      "definition" => "",
      "example" => "",
      "definitions" => [],
      "synonyms" => [],
      "antonyms" => []
    }
  end

  defp first_phonetic(entries) do
    entries
    |> Enum.flat_map(fn e ->
      texts =
        e["phonetics"]
        |> List.wrap()
        |> Enum.map(fn p -> if is_map(p), do: p["text"], else: nil end)

      [e["phonetic"] | texts]
    end)
    |> Enum.find("", &(is_binary(&1) and &1 != ""))
  end
end
