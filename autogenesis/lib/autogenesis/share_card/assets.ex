defmodule Autogenesis.ShareCard.Assets do
  @moduledoc """
  Impure side of the share card: makes sure the fonts the card references are
  available to resvg, and turns an app icon (emoji or `hero-*`) into an
  `icon_spec` the SVG builder can draw.

  FONTS. resvg matches `font-family` against the font's own internal family
  name, so all we have to do is drop the right TTF into a directory resvg
  scans (`fonts_dir/0`). Google Fonts serves a different format per User-Agent,
  and hands out TTF only to a UA it does NOT recognize as a modern browser — we
  fetch once and cache on disk keyed by family. The
  cache is content-stable (a family's TTF never changes), so a warm box never
  refetches.

  EMOJI. We inline Twemoji's vector so the emoji looks identical on every
  platform and doesn't depend on resvg carrying a colour-emoji font. The
  Twemoji SVG is fetched once, cached, and its inner markup is spliced into the
  card via a `{:svg_inner, ...}` spec.

  ICONS. `hero-*` names render from a bundled heroicon SVG when present
  (`priv/share_card/heroicons/<name>.svg`), with a verified inline default for
  `hero-cube`; anything unknown degrades to a tinted initial tile. Nothing here
  ever raises — every path returns a usable spec or a nil the caller can treat
  as "use the default."
  """

  require Logger

  # Google Fonts serves a DIFFERENT font format per User-Agent, and resvg's
  # backend reads TrueType/OpenType only (see valid_font?/1) — woff2 is useless
  # to us. This used to send an IE 6 UA on the theory that "legacy UA → TTF";
  # verified against the live endpoint, that returns 200 with NO font URL in the
  # CSS at all, so the .ttf scrape found nothing and EVERY per-app title_font
  # and signature_font silently fell back to a system face.
  #
  # The reliable ask is a UA Google can't match to a modern browser: it then
  # serves the most compatible format, TTF. Tried in order, because this is
  # undocumented behavior that has already shifted once. Verified 2026-07-24:
  # nil/"Mozilla/5.0"/old-WebKit all yield .ttf; MSIE 6.0 yields nothing.
  @font_uas [
    # nil = send no override, i.e. Req's own default UA (unrecognized → TTF).
    nil,
    "Mozilla/5.0 (Macintosh; U; Intel Mac OS X 10_6_8; en-us) AppleWebKit/533.21.1 (KHTML, like Gecko) Version/5.0.5 Safari/533.21.1",
    "Mozilla/5.0"
  ]

  # Twemoji vectors (jdecked's maintained fork).
  @twemoji_base "https://cdn.jsdelivr.net/gh/jdecked/twemoji@latest/assets/svg"

  # heroicons v2 "cube" (outline, 24×24) — the schema default icon, inlined so
  # the common no-emoji case still shows a real mark.
  @hero_cube "m21 7.5-9-5.25L3 7.5m18 0-9 5.25m9-5.25v9l-9 5.25M3 7.5l9 5.25M3 7.5v9l9 5.25m0-9v9"

  # ── public API ─────────────────────────────────────────────────────────────

  @doc "Directory resvg should scan for downloaded fonts (created on demand)."
  def fonts_dir do
    dir =
      Application.get_env(:autogenesis, Autogenesis.ShareCard, [])
      |> Keyword.get(:fonts_dir) ||
        Path.join(System.tmp_dir!(), "mimi_share_card_fonts")

    File.mkdir_p(dir)
    dir
  end

  @doc "Optional bundled fonts/heroicons shipped in priv (may not exist)."
  def priv_dir do
    case :code.priv_dir(:autogenesis) do
      dir when is_list(dir) -> Path.join(to_string(dir), "share_card")
      _ -> nil
    end
  end

  @doc """
  Ensure `family` (a Google Fonts family name) has a TTF in the fonts dir.
  Returns the family name to use in the SVG, or `nil` if it couldn't be made
  available (caller then falls back to a system/default face — never a crash).
  """
  def ensure_font(nil, default), do: ensure_font(default, default)
  def ensure_font("", default), do: ensure_font(default, default)

  def ensure_font(family, _default) when is_binary(family) do
    with :ok <- validate_family(family),
         :ok <- fetch_font_if_missing(family) do
      family
    else
      _ -> nil
    end
  end

  def ensure_font(_family, _default), do: nil

  @doc """
  Turn a build icon into an `icon_spec` for `Svg.render/1`.
  Emoji → inlined Twemoji; `hero-*` → heroicon/tile; else → initial tile.
  `title` seeds the initial fallback.
  """
  def icon_spec(icon, title) do
    icon = to_string(icon || "")

    cond do
      hero?(icon) -> hero_spec(icon, title)
      emoji?(icon) -> emoji_spec(icon) || {:initial, initial(title)}
      true -> {:initial, initial(title)}
    end
  end

  @doc """
  Build an avatar `icon_spec` from a profile photo URL: fetch the image, cache
  it, and return `{:image_circle, data_uri}` for the SVG to circle-crop. `nil`
  when there's no usable image (caller falls back to emoji/initial).
  """
  def avatar_spec(url) when is_binary(url) and url != "" do
    case fetch_avatar(absolute(url)) do
      {:ok, mime, bytes} ->
        {:image_circle, "data:#{mime};base64,#{Base.encode64(bytes)}"}

      _ ->
        nil
    end
  end

  def avatar_spec(_), do: nil

  # Byte caps. Defined ABOVE their first use: a module attribute read before it
  # is set compiles to nil, and `byte_size(bytes) <= nil` is always true, so the
  # cover cap silently did not apply.
  @avatar_bytes 3_000_000
  @cover_bytes 8_000_000

  @doc """
  Build a `{:image_cover, data_uri}` spec from the event's own picture
  (EVENT-IMAGE-PLAN §4), or nil when there is no usable image.

  Same fetch, cache and format check as an avatar, with a larger cap: an
  avatar is a thumbnail and a cover is a photograph somebody took on a device.
  """
  def cover_spec(url) when is_binary(url) and url != "" do
    case fetch_image(absolute(url), @cover_bytes, "cover") do
      {:ok, mime, bytes} -> {:image_cover, "data:#{mime};base64,#{Base.encode64(bytes)}"}
      _ -> nil
    end
  end

  def cover_spec(_), do: nil

  @doc """
  The cover's own bytes – the same fetch, cache and cap the card uses – for
  another reader of the same picture (`Autogenesis.CoverFocus`).
  `{:ok, bytes}` | `:error`.
  """
  def cover_bytes(url) when is_binary(url) and url != "" do
    case fetch_image(absolute(url), @cover_bytes, "cover") do
      {:ok, _mime, bytes} -> {:ok, bytes}
      _ -> :error
    end
  end

  def cover_bytes(_), do: :error

  # Our own /files/<key> avatars are stored as absolute URLs already, but be
  # defensive about a stored relative path.
  defp absolute("http" <> _ = url), do: url
  defp absolute("/" <> _ = path), do: AutogenesisWeb.Endpoint.url() <> path
  defp absolute(other), do: other

  # Fetch + validate + cache an image (PNG/JPEG/WebP/GIF only, with a byte cap
  # so a card render can't pull an unbounded asset). Cached by URL hash.
  defp fetch_avatar(url), do: fetch_image(url, @avatar_bytes, "avatar")

  defp fetch_image(url, cap, prefix) do
    key = :crypto.hash(:sha256, url) |> Base.url_encode64(padding: false) |> binary_part(0, 24)
    cache = Path.join(fonts_dir(), "#{prefix}-#{key}")

    source =
      case Autogenesis.TemplatePhotos.for_cover(url) do
        %{path: path} -> File.read(path)
        nil -> read_or_get(cache, url, cap)
      end

    with {:ok, bytes} when byte_size(bytes) <= cap <- source,
         {:ok, mime} <- image_mime(bytes) do
      {:ok, mime, bytes}
    else
      _ -> :error
    end
  rescue
    e ->
      Logger.warning("ShareCard image fetch crashed: #{inspect(e)}")
      :error
  end

  defp read_or_get(cache, url, cap) do
    case File.read(cache) do
      {:ok, bytes} when byte_size(bytes) > 0 ->
        {:ok, bytes}

      _ ->
        case req_get(url, []) do
          {:ok, %{status: 200, body: bytes}}
          when is_binary(bytes) and byte_size(bytes) > 0 ->
            if byte_size(bytes) <= cap do
              File.write(cache, bytes)
              {:ok, bytes}
            else
              {:error, :too_large}
            end

          other ->
            {:error, other}
        end
    end
  end

  defp image_mime(<<0x89, "PNG", _::binary>>), do: {:ok, "image/png"}
  defp image_mime(<<0xFF, 0xD8, 0xFF, _::binary>>), do: {:ok, "image/jpeg"}
  defp image_mime(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: {:ok, "image/webp"}

  # GIF, because a host's cover can be one and Partiful's can too.
  #
  # NOTHING IS EXTRACTED AND NOTHING IS CONVERTED. resvg is a STATIC renderer
  # and its default feature set turns raster GIF decoding on
  # (`raster-images = ["gif", "image-webp", "dep:zune-jpeg"]`), so it draws the
  # first frame — which is exactly what the card, the poster and the email
  # header want. Every server-rendered surface is a `.png` route, so the still
  # is baked in on the way out and only the PAGE animates.
  #
  # Both signatures: GIF87a and GIF89a.
  defp image_mime(<<"GIF8", _::binary>>), do: {:ok, "image/gif"}

  defp image_mime(_), do: {:error, :unsupported}

  # ── fonts ───────────────────────────────────────────────────────────────────

  # Google font names are letters/digits/spaces. Reject anything else so a
  # stored family can never smuggle a path or a URL.
  defp validate_family(family) do
    if Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9 ]{0,59}$/, family),
      do: :ok,
      else: {:error, :bad_family}
  end

  defp fetch_font_if_missing(family) do
    if font_present?(family), do: :ok, else: fetch_font(family)
  end

  # A family is "present" if any TTF whose name starts with the family slug is
  # in a search dir. Runtime fetches write "<slug>.ttf" exactly; the bundled
  # `mix share_card.assets` task may write "<slug>-900-italic.ttf" etc. — the
  # prefix match covers both so we never refetch a family we already have.
  defp font_present?(family) do
    prefix = slug(family)

    Enum.any?(font_search_dirs(), fn dir ->
      case File.ls(dir) do
        {:ok, files} ->
          Enum.any?(files, fn f ->
            String.ends_with?(f, ".ttf") and String.starts_with?(f, prefix)
          end)

        _ ->
          false
      end
    end)
  end

  @doc "Every directory resvg should scan for fonts (downloaded + bundled)."
  def font_search_dirs do
    [fonts_dir(), priv_dir() && Path.join(priv_dir(), "fonts")]
    |> Enum.filter(&is_binary/1)
    |> Enum.filter(&File.dir?/1)
  end

  # Ask Google Fonts for the family (bold), scrape the TTF URL out of the CSS,
  # download it, and cache it.
  defp fetch_font(family) do
    css_url =
      "https://fonts.googleapis.com/css2?family=" <>
        URI.encode(family) <> ":wght@700&display=swap"

    with {:ok, ttf_url} <- scrape_ttf_url(css_url, @font_uas, "no UA tried"),
         {:ok, %{status: 200, body: bytes}} when is_binary(bytes) <-
           req_get(ttf_url, []),
         true <- valid_font?(bytes) do
      path = Path.join(fonts_dir(), slug(family) <> ".ttf")
      File.write(path, bytes)
    else
      # Name the STEP that broke. The old version inspected a bare `with`
      # failure, which logged an unadorned `nil` for a regex miss — indis-
      # tinguishable from a network error, and the reason this bug survived.
      # Guarded on is_binary: req_get/2 also returns {:error, exception}, and
      # interpolating a struct into a message raises Protocol.UndefinedError —
      # which the rescue below would then report as a "crash". Structs fall
      # through to the inspect/1 clause instead.
      {:error, step} when is_binary(step) ->
        Logger.warning("ShareCard font fetch failed for #{family}: #{step}")
        {:error, :fetch_failed}

      false ->
        Logger.warning(
          "ShareCard font fetch failed for #{family}: downloaded bytes are not a TTF/OTF"
        )

        {:error, :fetch_failed}

      other ->
        Logger.warning(
          "ShareCard font fetch failed for #{family}: TTF download -> #{inspect(other)}"
        )

        {:error, :fetch_failed}
    end
  rescue
    e ->
      Logger.warning("ShareCard font fetch crashed for #{family}: #{inspect(e)}")
      {:error, :crashed}
  end

  # Walk the UA list until Google returns CSS carrying a .ttf URL. Reports the
  # LAST failure reason when every UA is exhausted.
  defp scrape_ttf_url(_css_url, [], last_reason), do: {:error, last_reason}

  defp scrape_ttf_url(css_url, [ua | rest], _last_reason) do
    headers = if is_binary(ua), do: [{"user-agent", ua}], else: []

    case req_get(css_url, headers) do
      {:ok, %{status: 200, body: css}} ->
        case Regex.run(~r/src:\s*url\(([^)]+\.ttf)\)/i, css) do
          [_, ttf_url] ->
            {:ok, ttf_url}

          _ ->
            scrape_ttf_url(css_url, rest, "CSS carried no .ttf URL (UA #{inspect(ua)})")
        end

      {:ok, %{status: status}} ->
        scrape_ttf_url(css_url, rest, "CSS request returned HTTP #{status} (UA #{inspect(ua)})")

      {:error, reason} ->
        scrape_ttf_url(css_url, rest, "CSS request failed: #{inspect(reason)}")
    end
  end

  # ── emoji ───────────────────────────────────────────────────────────────────

  # Mirrors ShareController.emoji?/1: a real emoji is non-blank, not a hero-*
  # name, and not pure ASCII.
  defp emoji?(icon) do
    icon != "" and not hero?(icon) and not Regex.match?(~r/^[\x00-\x7F]+$/, icon)
  end

  defp hero?(icon), do: String.starts_with?(icon, "hero-")

  defp emoji_spec(emoji) do
    code = twemoji_code(emoji)

    with {:ok, svg} <- fetch_twemoji(code),
         {inner, w, h} <- parse_svg_inner(svg) do
      {:svg_inner, inner, w, h}
    else
      _ -> nil
    end
  end

  # Twemoji filename rules: codepoints joined by '-', and (for non-ZWJ
  # sequences) the FE0F variation selector is stripped.
  defp twemoji_code(emoji) do
    points = String.to_charlist(emoji)
    zwj? = Enum.member?(points, 0x200D)

    points
    |> Enum.reject(fn cp -> cp == 0xFE0F and not zwj? end)
    |> Enum.map(&Integer.to_string(&1, 16))
    |> Enum.map(&String.downcase/1)
    |> Enum.join("-")
  end

  defp fetch_twemoji(code) do
    cache = Path.join(fonts_dir(), "twemoji-#{code}.svg")

    cond do
      File.exists?(cache) ->
        File.read(cache)

      true ->
        case req_get("#{@twemoji_base}/#{code}.svg", []) do
          {:ok, %{status: 200, body: svg}} when is_binary(svg) ->
            File.write(cache, svg)
            {:ok, svg}

          other ->
            {:error, other}
        end
    end
  rescue
    e -> {:error, e}
  end

  # Strip the outer <svg> wrapper, keep its inner markup, and read the viewBox
  # so the caller can scale it into the icon box.
  defp parse_svg_inner(svg) do
    {w, h} =
      case Regex.run(~r/viewBox="[\d.]+\s+[\d.]+\s+([\d.]+)\s+([\d.]+)"/, svg) do
        [_, w, h] -> {parse_num(w, 36), parse_num(h, 36)}
        _ -> {36, 36}
      end

    inner =
      svg
      |> String.replace(~r/^.*?<svg[^>]*>/s, "")
      |> String.replace(~r/<\/svg>\s*$/s, "")
      |> String.trim()

    if inner == "", do: nil, else: {inner, w, h}
  end

  # ── hero / fallback ─────────────────────────────────────────────────────────

  defp hero_spec(icon, title) do
    name = String.replace_prefix(icon, "hero-", "")

    cond do
      name == "cube" -> {:hero, @hero_cube}
      (p = bundled_hero_path(name)) != nil -> {:hero, p}
      true -> {:initial, initial(title)}
    end
  end

  # Optional: a heroicon shipped as priv/share_card/heroicons/<name>.svg.
  defp bundled_hero_path(name) do
    with dir when is_binary(dir) <- priv_dir(),
         path = Path.join([dir, "heroicons", safe_name(name) <> ".svg"]),
         true <- File.exists?(path),
         {:ok, svg} <- File.read(path),
         [_, d] <- Regex.run(~r/<path[^>]*\sd="([^"]+)"/, svg) do
      d
    else
      _ -> nil
    end
  end

  # ── helpers ─────────────────────────────────────────────────────────────────

  defp req_get(url, headers) do
    Req.get(url,
      headers: headers,
      max_redirects: 3,
      receive_timeout: 8_000,
      retry: false,
      decode_body: false
    )
  end

  defp initial(title) do
    case String.trim(to_string(title)) do
      "" -> "M"
      t -> t |> String.first() |> String.upcase()
    end
  end

  # Font-file magic numbers: TrueType (0x00010000 / "true"), OpenType-CFF
  # ("OTTO"), and TrueType collections ("ttcf"). Guards against caching a
  # Google error page as a ".ttf".
  defp valid_font?(<<0, 1, 0, 0, _::binary>>), do: true
  defp valid_font?(<<"true", _::binary>>), do: true
  defp valid_font?(<<"OTTO", _::binary>>), do: true
  defp valid_font?(<<"ttcf", _::binary>>), do: true
  defp valid_font?(_), do: false

  defp slug(family), do: family |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-")

  defp safe_name(name), do: String.replace(name, ~r/[^a-z0-9\-]/, "")

  defp parse_num(s, default) do
    case Float.parse(s) do
      {n, _} -> n
      :error -> default
    end
  end
end
