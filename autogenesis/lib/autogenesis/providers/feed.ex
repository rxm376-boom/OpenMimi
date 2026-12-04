defmodule Autogenesis.Providers.Feed do
  @moduledoc """
  Generic RSS/Atom feed topic — ONE protocol that covers YouTube channels,
  subreddits, Substack/Medium blogs, GitHub releases, podcasts, and any site
  that publishes a feed. Thousands of possible sources, one implementation.

  ## Params

      %{"url" => <source>}

  where <source> is anything a user might say: a direct feed URL, a website
  homepage, "r/smallbusiness", a YouTube channel/handle URL, a GitHub repo.
  `resolve/1` (pure, used by DataResolver.topic_key_params) rewrites the
  KNOWN shapes to canonical feed URLs so equivalent asks share one
  TopicServer. Anything else is autodiscovered at fetch time (the page's
  <link rel="alternate"> tag / YouTube's embedded channel id), cached
  process-wide so discovery costs one page fetch per source, ever.

  ## Output shape (LIST, newest first as published)

      [%{"title", "summary", "author", "source", "url", "published_at",
         "image_url", "id"}, ...]

  `id` is the feed's guid/entry id (else a content hash) — stable across
  polls, so "changed" rules stay calm while the feed is quiet.

  ## Cost

  Conditional GET (ETag / Last-Modified, cached per feed): an unchanged feed
  poll is a 304 with near-zero bytes. This is the cheapest topic we run.
  """

  require Logger

  @max_items 20
  @max_summary 280
  @timeout_ms 10_000
  @max_body_bytes 2_000_000
  @discovery_body_bytes 600_000

  # Bounded ETS caches (created at boot by Topics.TableOwner). These
  # replaced :persistent_term — see resolve_to_feed_url/get_feed comments.
  @discovery_cache :feed_discovery_cache
  @discovery_hit_ttl_ms 7 * 24 * 3_600_000
  @discovery_miss_ttl_ms 6 * 3_600_000
  @http_cache :feed_http_cache
  @http_cache_ttl_ms 24 * 3_600_000
  @max_cached_feeds 5_000

  # ====================================================================
  # PUBLIC FETCH
  # ====================================================================

  def fetch(%{"url" => source}) when is_binary(source) do
    with {:ok, url} <- resolve_to_feed_url(source) do
      get_feed(url)
    end
  end

  def fetch(_), do: {:error, "INVALID_PARAMETERS: feed requires \"url\""}

  def classify(_params), do: {:feed, :feed}

  @doc "Feeds move slowly and 304s are near-free; 15 minutes is plenty fresh."
  def next_poll_ms(_value), do: 15 * 60_000

  # ====================================================================
  # RESOLUTION — pure pattern rewrites (shared with topic_key_params)
  # ====================================================================

  @doc """
  Rewrite the KNOWN source shapes to their canonical feed URL — pure string
  work, safe to run in key normalization. Unknown shapes come back as a
  normalized page URL; fetch-time autodiscovery takes it from there.
  """
  def resolve(source) when is_binary(source) do
    s = String.trim(source)

    cond do
      # "r/foo" / "/r/foo" shorthand
      (m = Regex.run(~r{^/?r/([\w\-]+)/?$}, s)) != nil ->
        "https://www.reddit.com/r/#{Enum.at(m, 1)}/.rss"

      true ->
        s |> ensure_scheme() |> normalize_url() |> rewrite_known()
    end
  end

  def resolve(other), do: to_string(other)

  defp ensure_scheme("http://" <> _ = s), do: s
  defp ensure_scheme("https://" <> _ = s), do: s
  defp ensure_scheme(s), do: "https://" <> s

  # Downcase host, strip fragment + tracking params + trailing slash.
  defp normalize_url(url) do
    case URI.parse(url) do
      %URI{host: host} = uri when is_binary(host) and host != "" ->
        query =
          case uri.query do
            q when is_binary(q) and q != "" ->
              q
              |> URI.decode_query()
              |> Enum.reject(fn {k, _} -> String.starts_with?(k, "utm_") end)
              |> case do
                [] -> nil
                kept -> URI.encode_query(Map.new(kept))
              end

            _ ->
              nil
          end

        %{uri | host: String.downcase(host), fragment: nil, query: query}
        |> URI.to_string()
        |> String.trim_trailing("/")

      _ ->
        url
    end
  end

  # The curated PATTERNS (not sources): each rule covers an entire platform.
  defp rewrite_known(url) do
    uri = URI.parse(url)
    host = uri.host || ""
    path = uri.path || ""

    cond do
      # Already a feed by shape — pass through.
      feed_shaped?(path) ->
        url

      # reddit.com/r/foo → /r/foo/.rss
      String.ends_with?(host, "reddit.com") ->
        case Regex.run(~r{^/r/([\w\-]+)}, path) do
          [_, sub] -> "https://www.reddit.com/r/#{sub}/.rss"
          _ -> url
        end

      # youtube.com/channel/UC… → the channel's video feed. Handle/@name and
      # /c/name pages need the embedded channel id — autodiscovery handles those.
      String.ends_with?(host, "youtube.com") ->
        case Regex.run(~r{^/channel/(UC[\w\-]+)}, path) do
          [_, cid] -> "https://www.youtube.com/feeds/videos.xml?channel_id=#{cid}"
          _ -> url
        end

      # github.com/owner/repo → releases.atom
      host == "github.com" ->
        case Regex.run(~r{^/([\w\.\-]+)/([\w\.\-]+)/?$}, path) do
          [_, owner, repo] -> "https://github.com/#{owner}/#{repo}/releases.atom"
          _ -> url
        end

      # *.substack.com → /feed
      String.ends_with?(host, ".substack.com") and path in ["", "/"] ->
        "https://#{host}/feed"

      # medium.com/@user → /feed/@user
      String.ends_with?(host, "medium.com") ->
        case Regex.run(~r{^/(@[\w\.\-]+)/?$}, path) do
          [_, user] -> "https://medium.com/feed/#{user}"
          _ -> url
        end

      true ->
        url
    end
  end

  defp feed_shaped?(path) do
    down = String.downcase(path)

    String.ends_with?(down, [".rss", ".atom", ".xml"]) or
      String.ends_with?(down, "/feed") or
      String.contains?(down, "/feeds/") or
      String.contains?(down, "/feed/") or
      String.ends_with?(down, "/rss")
  end

  # ====================================================================
  # AUTODISCOVERY — impure, cached process-wide (one page fetch per source)
  # ====================================================================

  defp resolve_to_feed_url(source) do
    url = resolve(source)

    if feed_shaped?(URI.parse(url).path || "") or String.contains?(url, "feeds/videos.xml") do
      check_safe(url)
    else
      with :ok <- elem(check_safe(url), 0) |> safe_ok(url) do
        # Bounded ETS cache (was :persistent_term — unbounded, permanent,
        # global-GC on every put, keyed by arbitrary user URLs). Positive
        # discoveries live 7 days; NEGATIVE results only 6 hours — the old
        # permanent :none meant one transient timeout during discovery
        # poisoned that source for the life of the node.
        case Autogenesis.BoundedCache.get(@discovery_cache, url) do
          {:ok, :none} ->
            {:error, no_feed_msg()}

          {:ok, found} ->
            {:ok, found}

          :miss ->
            found = discover(url)
            ttl = if found, do: @discovery_hit_ttl_ms, else: @discovery_miss_ttl_ms
            Autogenesis.BoundedCache.put(@discovery_cache, url, found || :none, ttl)
            discovered_or_error(found)
        end
      end
    end
  end

  defp safe_ok(:ok, _url), do: :ok
  defp safe_ok(:error, _url), do: {:error, unsafe_msg()}

  defp discovered_or_error(nil), do: {:error, no_feed_msg()}
  defp discovered_or_error(found), do: {:ok, found}

  defp no_feed_msg,
    do: "NO_FEED: that site doesn't publish a feed I can watch — I can watch the page for changes instead."

  defp unsafe_msg, do: "INVALID_PARAMETERS: that address can't be watched."

  # Fetch the page and look for (in order): a declared alternate feed link,
  # a YouTube channel id, a same-site /feed guess.
  defp discover(page_url) do
    case http_get(page_url, [], @discovery_body_bytes) do
      {:ok, _status, _headers, html} when is_binary(html) ->
        base = URI.parse(page_url)

        cond do
          # The page IS a feed.
          feed_document?(html) ->
            page_url

          (href = alternate_link(html)) != nil ->
            base |> URI.merge(href) |> confirm_feed()

          (cid = youtube_channel_id(html)) != nil ->
            "https://www.youtube.com/feeds/videos.xml?channel_id=#{cid}"

          true ->
            guess_feed(base)
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  defp feed_document?(body) do
    head = body |> String.slice(0, 512) |> String.downcase()
    String.contains?(head, "<rss") or String.contains?(head, "<feed")
  end

  # <link rel="alternate" type="application/rss+xml" href="…"> — both
  # attribute orders.
  defp alternate_link(html) do
    r1 =
      ~r/<link[^>]*rel=["']alternate["'][^>]*type=["']application\/(?:rss|atom)\+xml["'][^>]*href=["']([^"']+)["']/i

    r2 =
      ~r/<link[^>]*type=["']application\/(?:rss|atom)\+xml["'][^>]*href=["']([^"']+)["']/i

    r3 =
      ~r/<link[^>]*href=["']([^"']+)["'][^>]*type=["']application\/(?:rss|atom)\+xml["']/i

    Enum.find_value([r1, r2, r3], fn r ->
      case Regex.run(r, html) do
        [_, href] -> href
        _ -> nil
      end
    end)
  end

  defp youtube_channel_id(html) do
    case Regex.run(~r/"channelId":"(UC[\w\-]{10,})"/, html) ||
           Regex.run(~r/feeds\/videos\.xml\?channel_id=(UC[\w\-]{10,})/, html) do
      [_, cid] -> cid
      _ -> nil
    end
  end

  # Last resort: /feed at the site root (WordPress et al).
  defp guess_feed(%URI{scheme: scheme, host: host}) when is_binary(host) do
    confirm_feed("#{scheme}://#{host}/feed")
  end

  defp guess_feed(_), do: nil

  # Only accept a candidate that actually serves a feed document.
  defp confirm_feed(candidate) do
    url = to_string(candidate)

    case check_safe(url) do
      {:ok, ^url} ->
        case http_get(url, [], 65_536) do
          {:ok, 200, _headers, body} -> if feed_document?(body), do: url, else: nil
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  # ====================================================================
  # FEED FETCH — conditional GET, cached validators
  # ====================================================================

  defp get_feed(url) do
    cached =
      case Autogenesis.BoundedCache.get(@http_cache, url) do
        {:ok, v} -> v
        :miss -> nil
      end

    cond_headers =
      case cached do
        %{etag: etag, last_modified: lm} ->
          []
          |> then(fn h -> if etag, do: [{"if-none-match", etag} | h], else: h end)
          |> then(fn h -> if lm, do: [{"if-modified-since", lm} | h], else: h end)

        _ ->
          []
      end

    case http_get(url, cond_headers, @max_body_bytes) do
      {:ok, 304, _headers, _} when is_map(cached) ->
        {:ok, cached.items}

      {:ok, 200, headers, body} when is_binary(body) ->
        case parse(body, url) do
          [] ->
            {:error, "no entries parsed from feed"}

          items ->
            Autogenesis.BoundedCache.put(
              @http_cache,
              url,
              %{
                etag: header(headers, "etag"),
                last_modified: header(headers, "last-modified"),
                items: items
              },
              @http_cache_ttl_ms,
              @max_cached_feeds
            )

            {:ok, items}
        end

      {:ok, 429, _headers, _} ->
        {:error, :provider_rate_limited}

      {:ok, status, _headers, _} ->
        {:error, "feed returned HTTP #{status}"}

      {:error, reason} ->
        {:error, "feed request failed: #{inspect(reason)}"}
    end
  end

  defp header(headers, name) do
    Enum.find_value(headers, fn
      {k, v} when is_binary(k) ->
        if String.downcase(k) == name, do: first_val(v), else: nil

      _ ->
        nil
    end)
  end

  defp first_val([v | _]), do: v
  defp first_val(v) when is_binary(v), do: v
  defp first_val(_), do: nil

  # Redirects are followed MANUALLY so check_safe/1 runs on EVERY hop — Req's
  # max_redirects re-checked nothing, so a public URL that 302'd to
  # http://169.254.169.254/ was followed and its body returned. The body is
  # STREAMED with a hard byte ceiling — the old binary_part cap ran after Req
  # had already buffered the entire response, bounding what was parsed but
  # not what was allocated.
  @max_redirect_hops 3

  defp http_get(url, headers, max_bytes), do: http_get(url, headers, max_bytes, @max_redirect_hops)

  defp http_get(url, headers, max_bytes, hops_left) do
    # Stream chunks into resp.body, halting once the ceiling is hit — the
    # transfer stops mid-flight instead of buffering an arbitrarily large
    # response and truncating afterwards.
    into = fn {:data, data}, {req, resp} ->
      current = if is_binary(resp.body), do: resp.body, else: ""
      size = byte_size(current)

      if size >= max_bytes do
        {:halt, {req, resp}}
      else
        keep = binary_part(data, 0, min(byte_size(data), max_bytes - size))
        {:cont, {req, %{resp | body: current <> keep}}}
      end
    end

    case Req.request(
           method: :get,
           url: url,
           headers: [{"user-agent", "Mimi/1.0 (feed watcher)"} | headers],
           receive_timeout: @timeout_ms,
           retry: false,
           decode_body: false,
           redirect: false,
           into: into
         ) do
      {:ok, %Req.Response{status: status, headers: resp_headers}}
      when status in [301, 302, 303, 307, 308] ->
        location =
          Enum.find_value(Enum.to_list(resp_headers), fn
            {k, v} when is_binary(k) ->
              if String.downcase(k) == "location", do: first_val(v), else: nil

            _ ->
              nil
          end)

        cond do
          hops_left <= 0 or not is_binary(location) ->
            {:ok, status, Enum.to_list(resp_headers), ""}

          true ->
            next = url |> URI.merge(location) |> to_string()

            case check_safe(next) do
              {:ok, safe_next} -> http_get(safe_next, headers, max_bytes, hops_left - 1)
              _ -> {:error, :unsafe_redirect}
            end
        end

      {:ok, %Req.Response{status: status, headers: resp_headers, body: body}} ->
        body = if is_binary(body), do: body, else: ""
        {:ok, status, Enum.to_list(resp_headers), body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ====================================================================
  # SSRF GUARD — shared via Autogenesis.UrlGuard, re-applied on every
  # redirect hop in http_get/4.
  # ====================================================================

  # Moved to Autogenesis.UrlGuard so ScraperProxy (web_scrape / web_extract)
  # shares the exact same policy; this wrapper keeps the local call sites.
  defp check_safe(url), do: Autogenesis.UrlGuard.check(url)

  # ====================================================================
  # PARSING — regex-based, same defensive style as Providers.News.
  # Handles RSS 2.0 <item> and Atom <entry>.
  # ====================================================================

  defp parse(xml, url) do
    source = feed_title(xml, url)

    rss = Regex.scan(~r/<item[\s>](.*?)<\/item>/s, xml)
    atom = if rss == [], do: Regex.scan(~r/<entry[\s>](.*?)<\/entry>/s, xml), else: []

    items =
      cond do
        rss != [] -> Enum.map(rss, fn [_, i] -> parse_rss_item(i, source) end)
        atom != [] -> Enum.map(atom, fn [_, e] -> parse_atom_entry(e, source) end)
        true -> []
      end

    items
    |> Enum.reject(&is_nil/1)
    |> Enum.take(@max_items)
  end

  defp feed_title(xml, url) do
    # First <title> before any item/entry is the feed's own title.
    head =
      xml
      |> String.split(~r/<item[\s>]|<entry[\s>]/, parts: 2)
      |> List.first()

    case extract(head || "", "title") do
      "" -> URI.parse(url).host || "feed"
      t -> t
    end
  end

  defp parse_rss_item(item, source) do
    title = extract(item, "title")

    if title == "" do
      nil
    else
      %{
        "title" => title,
        "summary" => item |> extract("description") |> strip_tags() |> String.slice(0, @max_summary),
        "author" => first_nonempty([extract(item, "dc:creator"), extract(item, "author")]),
        "source" => source,
        "url" => first_nonempty([extract(item, "link"), guid_link(item)]),
        "published_at" => to_iso8601(extract(item, "pubDate")),
        "image_url" => rss_image(item),
        "id" => stable_id([extract(item, "guid"), extract(item, "link"), title])
      }
    end
  end

  defp parse_atom_entry(entry, source) do
    title = extract(entry, "title")

    if title == "" do
      nil
    else
      %{
        "title" => title,
        "summary" =>
          first_nonempty([extract(entry, "summary"), extract(entry, "content"), extract(entry, "media:description")])
          |> strip_tags()
          |> String.slice(0, @max_summary),
        "author" => extract_nested(entry, "author", "name"),
        "source" => source,
        "url" => atom_link(entry),
        "published_at" => to_iso8601(first_nonempty([extract(entry, "published"), extract(entry, "updated")])),
        "image_url" => atom_image(entry),
        "id" => stable_id([extract(entry, "id"), atom_link(entry), title])
      }
    end
  end

  # Atom links are attributes: <link rel="alternate" href="…"/> (rel optional).
  defp atom_link(entry) do
    case Regex.run(~r/<link[^>]*rel=["']alternate["'][^>]*href=["']([^"']+)["']/, entry) ||
           Regex.run(~r/<link(?![^>]*rel=["'](?:self|hub|replies)["'])[^>]*href=["']([^"']+)["']/, entry) do
      [_, href] -> decode_entities(href)
      _ -> ""
    end
  end

  # <guid isPermaLink="true">https://…</guid> doubles as the link.
  defp guid_link(item) do
    g = extract(item, "guid")
    if String.starts_with?(g, "http"), do: g, else: ""
  end

  defp rss_image(item) do
    case Regex.run(~r/<(?:media:thumbnail|media:content|enclosure)[^>]*url=["']([^"']+)["']/, item) do
      [_, u] -> decode_entities(u)
      _ -> ""
    end
  end

  defp atom_image(entry), do: rss_image(entry)

  defp extract_nested(xml, outer, inner) do
    case Regex.run(~r/<#{outer}[^>]*>(.*?)<\/#{outer}>/s, xml) do
      [_, block] -> extract(block, inner)
      _ -> ""
    end
  end

  defp extract(xml, tag) do
    cdata = Regex.run(~r/<#{tag}[^>]*><!\[CDATA\[(.*?)\]\]><\/#{tag}>/s, xml)
    plain = cdata || Regex.run(~r/<#{tag}[^>]*>(.*?)<\/#{tag}>/s, xml)

    case plain do
      [_, content] -> content |> decode_entities() |> String.trim()
      _ -> ""
    end
  end

  defp first_nonempty(list), do: Enum.find(list, "", &(is_binary(&1) and &1 != ""))

  defp stable_id(candidates) do
    base = first_nonempty(candidates)

    :crypto.hash(:sha256, base)
    |> Base.encode16(case: :lower)
    |> String.slice(0, 16)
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

  # Feeds carry either RFC-822 (RSS) or ISO-8601 (Atom). Pass ISO through;
  # convert RFC-822; fall back to the raw string (formatters tolerate it).
  @months %{
    "Jan" => 1, "Feb" => 2, "Mar" => 3, "Apr" => 4, "May" => 5, "Jun" => 6,
    "Jul" => 7, "Aug" => 8, "Sep" => 9, "Oct" => 10, "Nov" => 11, "Dec" => 12
  }

  defp to_iso8601(raw) when is_binary(raw) do
    case DateTime.from_iso8601(raw) do
      {:ok, dt, _} ->
        DateTime.to_iso8601(dt)

      _ ->
        with [_, d, mon, y, hh, mm, ss] <-
               Regex.run(~r/(\d{1,2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2})/, raw),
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
          _ -> raw
        end
    end
  end

  defp to_iso8601(other), do: to_string(other)
end
