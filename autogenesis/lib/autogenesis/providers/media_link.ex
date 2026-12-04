defmodule Autogenesis.Providers.MediaLink do
  @moduledoc """
  Resolves a pasted media LINK (or a bare search phrase) into one canonical,
  finite media reference the renderer completely understands.

  This is the honest answer to "let me connect my music": the owner pastes
  whatever link they already have — Spotify, Apple Music, YouTube, SoundCloud,
  Vimeo, or a direct file — and the SERVER decides what that is, what can
  actually play, and what to fall back to. The renderer never sniffs a URL and
  the generated AST never learns a provider name.

  Keyless by design. Every vendor here publishes an unauthenticated oEmbed
  endpoint, and Apple's iTunes Search/Lookup is open:

    * spotify    → open.spotify.com/oembed  (title + art; NO CORS header, so it
                   MUST be called server-side — which is here)
    * youtube    → youtube.com/oembed       (title + channel + thumbnail)
    * soundcloud → soundcloud.com/oembed
    * vimeo      → vimeo.com/api/oembed.json
    * apple      → itunes.apple.com/lookup  (title, artist, art, 30s preview)
    * <query>    → itunes.apple.com/search  (same, for "song title artist")

  WHY APPLE IS ALWAYS CONSULTED FOR MUSIC: Spotify removed `preview_url` from
  the Web API for new applications (Nov 2024) — it returns null, so there is no
  Spotify clip to play and no Spotify audio at all outside their own embed.
  Apple still serves a free 30-second `previewUrl` m4a. So for a Spotify track
  we resolve identity from Spotify and BORROW Apple's preview, giving native
  clients real audio where the Spotify iframe would give them nothing.

  PLAYBACK, HONESTLY (this is why `embed_url` and `preview_url` are separate):
    * `embed_url` is an iframe-able player. Spotify's plays the FULL track only
      when the viewer is signed into Spotify Premium in that same browser;
      otherwise it degrades to a 30s preview. That's fine on web and useless in
      a mobile WebView, where nobody is signed in.
    * `preview_url` is a bare 30s audio file we can play ourselves, anywhere.
    * `url` is always the canonical open-out — the escape hatch that always
      works, on every device, signed in or not.
  The renderer picks per platform; see MediaCard.

  CONTRACT: `resolve/1` returns `{:ok, ref}` for anything it can make sense of,
  where every key is always present and unknown values are "" / 0 — never nil,
  never a missing key, so a binding can't resolve to the string "null". It
  returns `{:error, reason}` only for input that is unusable or unsafe. Like
  `Providers.Media`, it NEVER invents a URL: a lookup miss leaves "" and the
  renderer shows its designed placeholder.
  """

  require Logger

  alias Autogenesis.ProviderHTTP
  alias Autogenesis.UrlGuard

  @itunes_search "https://itunes.apple.com/search"
  @itunes_lookup "https://itunes.apple.com/lookup"

  @spotify_oembed "https://open.spotify.com/oembed"
  @youtube_oembed "https://www.youtube.com/oembed"
  @soundcloud_oembed "https://soundcloud.com/oembed"
  @vimeo_oembed "https://vimeo.com/api/oembed.json"

  @timeout 5_000

  # Direct-file extensions we can hand straight to a player element.
  @audio_exts ~w(.mp3 .m4a .aac .ogg .opus .wav .flac .webm)
  @video_exts ~w(.mp4 .mov .m4v .webm)

  # The shape. Every resolved ref is this map with these exact keys — the
  # renderer and the validators both rely on that totality.
  @empty %{
    "provider" => "",
    "kind" => "",
    "url" => "",
    "embed_url" => "",
    "preview_url" => "",
    "title" => "",
    "subtitle" => "",
    "artwork" => "",
    "duration_ms" => 0,
    "resolved_at" => ""
  }

  @providers ~w(spotify apple youtube soundcloud vimeo file link)
  @kinds ~w(track album playlist episode video audio link)

  @doc "Providers this module can name."
  def providers, do: @providers

  @doc "Kinds this module can name."
  def kinds, do: @kinds

  @doc """
  Resolve a pasted link or a search phrase into a media ref.

  `hint` narrows an ambiguous bare query: `"music"` (default) searches songs,
  `"video"` skips the iTunes search entirely (a phrase is not a video link).

      {:ok, %{"provider" => "spotify", "title" => "Rope", ...}}
      {:error, :unsafe}         # failed the SSRF guard
      {:error, :unrecognized}   # empty, or a phrase with no music match
  """
  def resolve(input, hint \\ "music")

  def resolve(input, hint) when is_binary(input) do
    trimmed = String.trim(input)

    cond do
      trimmed == "" ->
        {:error, :unrecognized}

      looks_like_url?(trimmed) ->
        resolve_url(trimmed, hint)

      hint == "video" ->
        {:error, :unrecognized}

      true ->
        resolve_query(trimmed)
    end
  rescue
    e ->
      Logger.warning("MediaLink.resolve crashed: #{Exception.message(e)}")
      {:error, :unrecognized}
  end

  def resolve(_, _), do: {:error, :unrecognized}

  # ====================================================================
  # URL PATH
  # ====================================================================

  defp resolve_url(raw, hint) do
    url = normalize_scheme(raw)

    # The SSRF guard runs on EVERY pasted URL before we fetch anything and
    # before we hand it to a client to embed. This module is the first caller
    # UrlGuard ever had; without it a pasted file:// or 127.0.0.1 link would be
    # stored in shared state and served to every visitor.
    case UrlGuard.check(url) do
      {:error, :unsafe} ->
        {:error, :unsafe}

      {:ok, url} ->
        uri = URI.parse(url)
        host = String.downcase(uri.host || "")

        cond do
          host =~ ~r/(^|\.)spotify\.com$/ -> spotify(url, uri)
          host =~ ~r/(^|\.)music\.apple\.com$/ -> apple(url, uri)
          host =~ ~r/(^|\.)youtube\.com$/ or host == "youtu.be" -> youtube(url, uri)
          host =~ ~r/(^|\.)soundcloud\.com$/ -> soundcloud(url)
          host =~ ~r/(^|\.)vimeo\.com$/ -> vimeo(url, uri)
          direct_file_kind(uri) != nil -> direct_file(url, uri)
          true -> bare_link(url, hint)
        end
    end
  end

  # A pasted link with no scheme ("open.spotify.com/track/…") is the common
  # copy-paste shape. Assume https rather than rejecting it.
  defp normalize_scheme(url) do
    if String.contains?(url, "://"), do: url, else: "https://" <> url
  end

  defp looks_like_url?(s) do
    String.contains?(s, "://") or
      (not String.contains?(s, " ") and String.contains?(s, ".") and
         String.match?(s, ~r/^[\w.-]+\.[a-z]{2,}([\/?]|$)/i))
  end

  # ====================================================================
  # SPOTIFY — identity from Spotify, playable audio borrowed from Apple
  # ====================================================================

  defp spotify(url, uri) do
    {type, id} = spotify_type_id(uri)

    if id == "" do
      {:ok, put(@empty, provider: "spotify", kind: "link", url: url)}
    else
      canonical = "https://open.spotify.com/#{type}/#{id}"
      embed = "https://open.spotify.com/embed/#{type}/#{id}"
      meta = oembed(@spotify_oembed, url: canonical)

      title = str(meta["title"])
      # Spotify's oEmbed title is the track name; the artist lives only in the
      # thumbnail-less description on some shapes, so we let Apple supply the
      # artist when it can match.
      base =
        put(@empty,
          provider: "spotify",
          kind: spotify_kind(type),
          url: canonical,
          embed_url: embed,
          title: title,
          artwork: str(meta["thumbnail_url"])
        )

      {:ok, borrow_apple_preview(base)}
    end
  end

  defp spotify_type_id(uri) do
    # /track/<id>, /album/<id>, /playlist/<id>, /episode/<id>, and the
    # locale-prefixed /intl-xx/track/<id> shape Spotify now shares by default.
    segs = Enum.reject(uri.path |> to_string() |> String.split("/"), &(&1 == ""))
    segs = Enum.reject(segs, &String.starts_with?(&1, "intl-"))

    case segs do
      [type, id | _] when type in ~w(track album playlist episode show artist) ->
        {type, String.slice(id, 0, 64)}

      _ ->
        {"track", ""}
    end
  end

  defp spotify_kind("track"), do: "track"
  defp spotify_kind("album"), do: "album"
  defp spotify_kind("playlist"), do: "playlist"
  defp spotify_kind("episode"), do: "episode"
  defp spotify_kind(_), do: "link"

  # Spotify gives us no playable audio (preview_url is dead for new apps), so
  # match the title against Apple and borrow their 30s clip. Best-effort: a
  # miss just leaves preview_url "" and the card still plays via the iframe on
  # web and opens out everywhere else.
  # TRACKS ONLY. The match is a SONG search on the title, so for a playlist or
  # an album it found whichever song shared the name and wrote that song's
  # artist, art and 30-second clip onto the card — "Summer Vibes" the playlist
  # arriving as somebody's single called "Summer Vibes".
  defp borrow_apple_preview(%{"title" => title, "kind" => "track"} = ref)
       when is_binary(title) and title != "" do
    case itunes_search(title, "song") do
      nil ->
        ref

      row ->
        ref
        |> maybe_put("preview_url", str(row["previewUrl"]))
        |> maybe_put("subtitle", str(row["artistName"]))
        |> maybe_put("artwork", itunes_art(row))
        |> maybe_put_int("duration_ms", row["trackTimeMillis"])
    end
  end

  defp borrow_apple_preview(ref), do: ref

  # ====================================================================
  # APPLE MUSIC — the one provider that gives everything in one call
  # ====================================================================

  defp apple(url, uri) do
    # music.apple.com/us/album/<slug>/<albumId>?i=<trackId> — the ?i is the
    # track; without it the link is the album.
    track_id = uri.query |> to_string() |> URI.decode_query() |> Map.get("i")

    id =
      track_id ||
        (uri.path
         |> to_string()
         |> String.split("/")
         |> Enum.reverse()
         |> Enum.find("", &String.match?(&1, ~r/^\d+$/)))

    base =
      put(@empty,
        provider: "apple",
        kind: if(track_id, do: "track", else: "album"),
        url: url,
        embed_url: String.replace(url, "music.apple.com", "embed.music.apple.com")
      )

    case itunes_lookup(id) do
      nil ->
        {:ok, base}

      row ->
        {:ok,
         base
         |> maybe_put("title", str(row["trackName"] || row["collectionName"]))
         |> maybe_put("subtitle", str(row["artistName"]))
         |> maybe_put("artwork", itunes_art(row))
         |> maybe_put("preview_url", str(row["previewUrl"]))
         |> maybe_put_int("duration_ms", row["trackTimeMillis"])}
    end
  end

  # ====================================================================
  # YOUTUBE — a real embeddable player on every platform
  # ====================================================================

  defp youtube(url, uri) do
    id = youtube_id(uri)

    if id == "" do
      {:ok, put(@empty, provider: "youtube", kind: "link", url: url)}
    else
      start = youtube_start(uri)
      canonical = "https://www.youtube.com/watch?v=#{id}"

      embed =
        "https://www.youtube.com/embed/#{id}" <> if start > 0, do: "?start=#{start}", else: ""

      meta = oembed(@youtube_oembed, url: canonical, format: "json")

      {:ok,
       put(@empty,
         provider: "youtube",
         kind: "video",
         url: canonical,
         embed_url: embed,
         title: str(meta["title"]),
         subtitle: str(meta["author_name"]),
         artwork: str(meta["thumbnail_url"])
       )}
    end
  end

  @doc """
  Extract a YouTube video id from every shape YouTube shares: watch?v=,
  youtu.be/<id>, /embed/<id>, /shorts/<id>, /live/<id>.

  Public because the renderer's embed normalizers must agree with this exactly;
  they historically drifted (the web one matched a bare `?v=` on ANY host, so a
  Vimeo link carrying a `v` param was rewritten into a broken YouTube embed).
  """
  def youtube_id(%URI{} = uri) do
    host = String.downcase(uri.host || "")
    segs = Enum.reject(uri.path |> to_string() |> String.split("/"), &(&1 == ""))
    q = uri.query |> to_string() |> URI.decode_query()

    cond do
      host == "youtu.be" -> List.first(segs) || ""
      is_binary(q["v"]) and q["v"] != "" -> q["v"]
      true -> path_id_after(segs, ~w(embed shorts live v))
    end
    |> to_string()
    |> String.slice(0, 24)
  end

  def youtube_id(url) when is_binary(url), do: youtube_id(URI.parse(url))

  defp path_id_after(segs, markers) do
    case Enum.find_index(segs, &(&1 in markers)) do
      nil -> ""
      i -> Enum.at(segs, i + 1, "")
    end
  end

  # ?t=90 / ?t=1m30s / ?start=90 — keep the owner's timestamp.
  defp youtube_start(uri) do
    q = uri.query |> to_string() |> URI.decode_query()
    raw = q["start"] || q["t"] || ""

    cond do
      String.match?(raw, ~r/^\d+$/) ->
        String.to_integer(raw)

      String.match?(raw, ~r/^(\d+h)?(\d+m)?(\d+s)?$/) and raw != "" ->
        [{"h", 3600}, {"m", 60}, {"s", 1}]
        |> Enum.reduce(0, fn {unit, mult}, acc ->
          case Regex.run(~r/(\d+)#{unit}/, raw) do
            [_, n] -> acc + String.to_integer(n) * mult
            _ -> acc
          end
        end)

      true ->
        0
    end
  end

  # ====================================================================
  # SOUNDCLOUD / VIMEO — oEmbed, iframe src pulled out of the html blob
  # ====================================================================

  defp soundcloud(url) do
    meta = oembed(@soundcloud_oembed, url: url, format: "json")

    {:ok,
     put(@empty,
       provider: "soundcloud",
       kind: "track",
       url: url,
       embed_url: iframe_src(meta["html"]),
       title: str(meta["title"]),
       subtitle: str(meta["author_name"]),
       artwork: str(meta["thumbnail_url"])
     )}
  end

  defp vimeo(url, uri) do
    meta = oembed(@vimeo_oembed, url: url)

    id =
      uri.path
      |> to_string()
      |> String.split("/")
      |> Enum.find("", &String.match?(&1, ~r/^\d+$/))

    embed = if id != "", do: "https://player.vimeo.com/video/#{id}", else: iframe_src(meta["html"])

    {:ok,
     put(@empty,
       provider: "vimeo",
       kind: "video",
       url: url,
       embed_url: embed,
       title: str(meta["title"]),
       subtitle: str(meta["author_name"]),
       artwork: str(meta["thumbnail_url"]),
       duration_ms: int(meta["duration"]) * 1000
     )}
  end

  defp iframe_src(html) when is_binary(html) do
    case Regex.run(~r/src="([^"]+)"/, html) do
      [_, src] -> src
      _ -> ""
    end
  end

  defp iframe_src(_), do: ""

  # ====================================================================
  # DIRECT FILE / UNKNOWN LINK
  # ====================================================================

  defp direct_file(url, uri) do
    kind = direct_file_kind(uri)

    {:ok,
     put(@empty,
       provider: "file",
       kind: kind,
       url: url,
       # An audio file IS its own preview — the renderer can play it directly
       # on every platform, which is what the old upload path relied on.
       preview_url: if(kind == "audio", do: url, else: ""),
       embed_url: if(kind == "video", do: url, else: ""),
       title: pretty_filename(uri)
     )}
  end

  defp direct_file_kind(uri) do
    path = uri.path |> to_string() |> String.downcase()

    cond do
      String.ends_with?(path, @audio_exts) -> "audio"
      String.ends_with?(path, @video_exts) -> "video"
      true -> nil
    end
  end

  defp pretty_filename(uri) do
    uri.path
    |> to_string()
    |> String.split("/")
    |> List.last()
    |> to_string()
    |> String.replace(~r/\.[a-z0-9]+$/i, "")
    |> String.replace(~r/[_-]+/, " ")
    |> String.trim()
  end

  # A link we don't recognize is still a link. We keep it as an open-out rather
  # than guessing an embed — iframing an arbitrary page mostly yields an
  # X-Frame-Options refusal rendered as a silent blank box.
  defp bare_link(url, _hint) do
    {:ok, put(@empty, provider: "link", kind: "link", url: url, title: URI.parse(url).host || "")}
  end

  # ====================================================================
  # SEARCH PHRASE — "song title artist"
  # ====================================================================

  defp resolve_query(q) do
    case itunes_search(q, "song") do
      nil ->
        {:error, :unrecognized}

      row ->
        {:ok,
         put(@empty,
           provider: "apple",
           kind: "track",
           url: str(row["trackViewUrl"]),
           embed_url: "",
           preview_url: str(row["previewUrl"]),
           title: str(row["trackName"]),
           subtitle: str(row["artistName"]),
           artwork: itunes_art(row),
           duration_ms: int(row["trackTimeMillis"])
         )}
    end
  end

  # ====================================================================
  # VENDOR CALLS
  # ====================================================================

  defp oembed(endpoint, params) do
    case ProviderHTTP.get(:media_lookup, endpoint,
           params: params,
           receive_timeout: @timeout,
           retry: :transient,
           max_retries: 1
         ) do
      {:ok, %{status: 200, body: body}} ->
        decode_body(body)

      {:ok, %{status: status}} ->
        # Spotify's oEmbed 500s intermittently and 404s for regional tracks.
        # A miss is normal, not an error: we still return a usable ref built
        # from the URL alone.
        Logger.info("MediaLink.oembed(#{endpoint}) → HTTP #{status}")
        %{}

      _ ->
        %{}
    end
  end

  defp itunes_search(term, entity) do
    ProviderHTTP.get(:media_lookup, @itunes_search,
      params: [term: term, entity: entity, limit: 1, country: "US"],
      receive_timeout: @timeout,
      retry: :transient,
      max_retries: 1
    )
    |> first_result()
  end

  defp itunes_lookup(""), do: nil

  defp itunes_lookup(id) when is_binary(id) do
    ProviderHTTP.get(:media_lookup, @itunes_lookup,
      params: [id: id, country: "US"],
      receive_timeout: @timeout,
      retry: :transient,
      max_retries: 1
    )
    |> first_result()
  end

  defp itunes_lookup(_), do: nil

  defp first_result({:ok, %{status: 200, body: body}}) do
    case decode_body(body) do
      %{"results" => [first | _]} when is_map(first) -> first
      _ -> nil
    end
  end

  defp first_result(_), do: nil

  # iTunes replies with content-type "text/javascript", which Req does NOT
  # auto-decode — the body arrives as a raw string. Same trap Providers.Media
  # documents at itunes_results/1; accept both shapes.
  defp decode_body(body) when is_map(body), do: body

  defp decode_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, map} when is_map(map) -> map
      _ -> %{}
    end
  end

  defp decode_body(_), do: %{}

  defp itunes_art(row) do
    case row["artworkUrl100"] do
      art when is_binary(art) and art != "" -> String.replace(art, "100x100bb", "600x600bb")
      _ -> ""
    end
  end

  # ====================================================================
  # SHAPE HELPERS — every ref is total; unknown is "" or 0, never nil
  # ====================================================================

  defp put(ref, fields) do
    Enum.reduce(fields, ref, fn {k, v}, acc ->
      key = Atom.to_string(k)
      Map.put(acc, key, if(key == "duration_ms", do: int(v), else: str(v)))
    end)
    |> Map.put("resolved_at", DateTime.utc_now() |> DateTime.to_iso8601())
  end

  # Only fill a key we don't already have a better value for.
  defp maybe_put(ref, key, value) do
    cur = Map.get(ref, key)
    if is_binary(value) and value != "" and (cur == nil or cur == ""), do: Map.put(ref, key, value), else: ref
  end

  defp maybe_put_int(ref, key, value) do
    n = int(value)
    if n > 0 and int(Map.get(ref, key)) == 0, do: Map.put(ref, key, n), else: ref
  end

  defp str(v) when is_binary(v), do: String.trim(v)
  defp str(nil), do: ""
  defp str(v), do: to_string(v)

  defp int(v) when is_integer(v), do: v
  defp int(v) when is_float(v), do: trunc(v)

  defp int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      _ -> 0
    end
  end

  defp int(_), do: 0
end
