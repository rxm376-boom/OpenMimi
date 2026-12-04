defmodule Autogenesis.Providers.News do
  @moduledoc """
  News provider backed by Google News RSS — keyless, no quota registration.

  Params (normalized by DataResolver.topic_key_params/2 before they reach the
  TopicServer, so exactly ONE of these is present, lowercased/trimmed):

      %{"query" => "ai regulation"}      → RSS search feed
      %{"category" => "sports"}          → RSS section feed (mapped below);
                                           unknown categories fall back to a
                                           search on the category text

  Returns `{:ok, articles}` where articles is a LIST (the documented news
  shape the prompt/TopicValidator teach):

      [%{"headline", "summary", "source", "url", "published_at",
         "category", "image_url"}, ...]

  published_at is ISO-8601 so the `| relative_time` formatter renders
  "2 hr ago" client-side. image_url is always "" — the RSS feed doesn't
  carry usable images; the UI's MediaRow tolerates an empty image.
  """

  require Logger

  @max_articles 15
  @timeout_ms 10_000

  # Google News RSS section topics.
  @categories %{
    "world" => "WORLD",
    "nation" => "NATION",
    "national" => "NATION",
    "business" => "BUSINESS",
    "finance" => "BUSINESS",
    "technology" => "TECHNOLOGY",
    "tech" => "TECHNOLOGY",
    "entertainment" => "ENTERTAINMENT",
    "science" => "SCIENCE",
    "sports" => "SPORTS",
    "sport" => "SPORTS",
    "health" => "HEALTH"
  }

  def fetch(params) when is_map(params) do
    case feed_url(params) do
      nil ->
        {:error, "news requires a \"query\" or \"category\" param"}

      url ->
        case fetch_google(url, params) do
          {:ok, articles} -> {:ok, articles}
          {:error, _} = err -> fallback_or(err, params)
        end
    end
  end

  defp fetch_google(url, params) do
    case Autogenesis.ProviderHTTP.get(
           :gnews_rss,
           url,
           [receive_timeout: @timeout_ms, retry: :transient, max_retries: 1],
           rate_limit?: false
         ) do
      {:ok, %{status: 200, body: body}} when is_binary(body) ->
        articles = parse_rss(body, params["category"] || "")

        if articles == [] do
          {:error, "no articles parsed from feed"}
        else
          {:ok, articles}
        end

      {:ok, %{status: 429}} ->
        {:error, :provider_rate_limited}

      {:ok, %{status: status}} ->
        {:error, "news feed returned HTTP #{status}"}

      {:error, reason} ->
        {:error, "news feed request failed: #{inspect(reason)}"}
    end
  end

  # --------------------------------------------------------------------------
  # FALLBACK — Google News RSS is an UNDOCUMENTED endpoint family with no
  # SLA; it was the only source, so its outage was the whole topic's outage.
  # Category headlines now degrade to a curated publisher feed (parsed by
  # the generic Feed provider) and are reshaped to the news contract. Search
  # queries have no equivalent keyless fallback and keep their error (the
  # TopicServer serves last-good marked stale).
  # --------------------------------------------------------------------------

  @fallback_feeds %{
    "WORLD" => "https://feeds.bbci.co.uk/news/world/rss.xml",
    "NATION" => "https://feeds.bbci.co.uk/news/rss.xml",
    "BUSINESS" => "https://feeds.bbci.co.uk/news/business/rss.xml",
    "TECHNOLOGY" => "https://feeds.bbci.co.uk/news/technology/rss.xml",
    "ENTERTAINMENT" => "https://feeds.bbci.co.uk/news/entertainment_and_arts/rss.xml",
    "SCIENCE" => "https://feeds.bbci.co.uk/news/science_and_environment/rss.xml",
    "SPORTS" => "https://feeds.bbci.co.uk/sport/rss.xml",
    "HEALTH" => "https://feeds.bbci.co.uk/news/health/rss.xml"
  }

  defp fallback_or(err, %{"category" => c}) when is_binary(c) and c != "" do
    with section when is_binary(section) <- Map.get(@categories, String.downcase(c)),
         feed_url when is_binary(feed_url) <- Map.get(@fallback_feeds, section),
         {:ok, items} when is_list(items) and items != [] <-
           Autogenesis.Providers.Feed.fetch(%{"url" => feed_url}) do
      Logger.warning("news: Google RSS failed; served #{section} from fallback feed")
      {:ok, Enum.map(items, &feed_item_to_article(&1, c))}
    else
      _ -> err
    end
  end

  defp fallback_or(err, _params), do: err

  defp feed_item_to_article(item, category) do
    %{
      "headline" => item["title"] || "",
      "summary" => item["summary"] || "",
      "source" => item["source"] || "",
      "url" => item["url"] || "",
      "published_at" => item["published_at"] || "",
      "category" => category,
      "image_url" => item["image_url"] || ""
    }
  end

  @doc "Adaptive polling is off for news; Providers config uses default_poll_ms."
  def next_poll_ms(_value), do: 10 * 60_000

  # --------------------------------------------------------------------------
  # URL building
  # --------------------------------------------------------------------------

  # Default to the US/English edition only when the user's locale is unknown; the
  # runtime injects hl/gl/ceid from the user's country so a reader in France gets
  # the French edition, a German reader the German one, etc.
  @default_locale "hl=en-US&gl=US&ceid=US:en"

  defp locale(%{"hl" => hl, "gl" => gl, "ceid" => ceid})
       when is_binary(hl) and is_binary(gl) and is_binary(ceid),
       do: "hl=#{hl}&gl=#{gl}&ceid=#{ceid}"

  defp locale(_), do: @default_locale

  # LOCAL MODE: a place name maps to Google News' geo section feed —
  # headlines about/around that locality. Used by "local news" apps; the
  # location is usually injected from the device's reverse-geocoded city.
  defp feed_url(%{"location" => loc} = params) when is_binary(loc) and loc != "" do
    "https://news.google.com/rss/headlines/section/geo/#{URI.encode_www_form(loc)}?#{locale(params)}"
  end

  defp feed_url(%{"query" => q} = params) when is_binary(q) and q != "" do
    "https://news.google.com/rss/search?q=#{URI.encode_www_form(q)}&#{locale(params)}"
  end

  defp feed_url(%{"category" => c} = params) when is_binary(c) and c != "" do
    case Map.get(@categories, String.downcase(c)) do
      nil ->
        # Unknown category — treat the text as a search query.
        "https://news.google.com/rss/search?q=#{URI.encode_www_form(c)}&#{locale(params)}"

      section ->
        "https://news.google.com/rss/headlines/section/topic/#{section}?#{locale(params)}"
    end
  end

  defp feed_url(_), do: nil

  # --------------------------------------------------------------------------
  # RSS parsing (regex-based; the feed is machine-generated and stable in
  # practice, and every extraction is individually defensive)
  # --------------------------------------------------------------------------

  defp parse_rss(xml, category) do
    # take AFTER reject — taking first meant any nil (item without a title)
    # shrank the article count below @max_articles.
    Regex.scan(~r/<item>(.*?)<\/item>/s, xml)
    |> Enum.map(fn [_, item] -> parse_item(item, category) end)
    |> Enum.reject(&is_nil/1)
    |> Enum.take(@max_articles)
  end

  defp parse_item(item, category) do
    raw_title = extract(item, "title")
    link = extract(item, "link")
    source = extract(item, "source")
    pub_date = extract(item, "pubDate")
    description = extract(item, "description")

    if raw_title == "" do
      nil
    else
      # Google News titles are usually "Headline - Source"; strip the
      # trailing source when it matches the <source> tag.
      headline =
        if source != "" and String.ends_with?(raw_title, "- #{source}") do
          raw_title
          |> String.slice(0, String.length(raw_title) - String.length(source) - 2)
          |> String.trim()
        else
          raw_title
        end

      %{
        "headline" => headline,
        "summary" => description |> strip_tags() |> String.slice(0, 280),
        "source" => source,
        "url" => link,
        "published_at" => to_iso8601(pub_date),
        "category" => category,
        "image_url" => ""
      }
    end
  end

  defp extract(item, tag) do
    cdata = Regex.run(~r/<#{tag}[^>]*><!\[CDATA\[(.*?)\]\]><\/#{tag}>/s, item)
    plain = cdata || Regex.run(~r/<#{tag}[^>]*>(.*?)<\/#{tag}>/s, item)

    case plain do
      [_, content] -> content |> decode_entities() |> String.trim()
      _ -> ""
    end
  end

  defp strip_tags(html) do
    html
    |> String.replace(~r/<[^>]*>/, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp decode_entities(s) do
    s
    |> String.replace("&amp;", "&")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&apos;", "'")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&nbsp;", " ")
  end

  # RFC-822 ("Wed, 11 Jun 2026 14:02:00 GMT") → ISO-8601. Falls back to the
  # raw string if the shape is unexpected — formatters tolerate that.
  @months %{
    "Jan" => 1, "Feb" => 2, "Mar" => 3, "Apr" => 4, "May" => 5, "Jun" => 6,
    "Jul" => 7, "Aug" => 8, "Sep" => 9, "Oct" => 10, "Nov" => 11, "Dec" => 12
  }

  defp to_iso8601(rfc822) when is_binary(rfc822) do
    with [_, d, mon, y, hh, mm, ss] <-
           Regex.run(~r/(\d{1,2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2})/, rfc822),
         month when is_integer(month) <- Map.get(@months, mon),
         {:ok, naive} <-
           NaiveDateTime.new(
             String.to_integer(y),
             month,
             String.to_integer(d),
             String.to_integer(hh),
             String.to_integer(mm),
             String.to_integer(ss)
           ),
         {:ok, dt} <- DateTime.from_naive(naive, "Etc/UTC") do
      DateTime.to_iso8601(dt)
    else
      _ -> rfc822
    end
  end

  defp to_iso8601(other), do: to_string(other)
end
