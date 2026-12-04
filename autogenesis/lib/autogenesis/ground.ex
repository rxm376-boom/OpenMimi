defmodule Autogenesis.Ground do
  @moduledoc """
  The event's PAGE GROUND — the light in the room the page is standing in.

  MOTION-PLAN §11. The motif is the event's CLOTHING: a flat vector drawing,
  role-named fills, clamped to 0.10 on the background because body text sits on
  it. That clamp is right and it is also why the page ground has always been a
  flat colour. This module is the other half — the depth behind everything,
  which is what a Partiful page has and ours did not.

  ## Three grounds, one order

  `for_build/1` answers with exactly one, and the order is the product decision:

    1. an EXPLICIT `theme.background_image` — the host (or the model, from a URL
       the host supplied) asked for this picture, so nothing outranks it;
    2. the event's own COVER, blurred — one picture in two roles. A cover is the
       event's picture and a ground is the room's light; deriving the second
       from the first is the only arrangement that cannot clash with itself, and
       it makes uploading a cover MORE rewarding instead of starting a fight
       between two photographs;
    3. otherwise ART, composed here from the event's own palette.

  A GIF cover does NOT become a ground. Blurred and full-bleed it is a
  looping video behind every word on the page, which is where battery actually
  goes; it stays the hero and the ground falls through to art.

  ## Two legibility guarantees, because there are two kinds of ground

  An IMAGE is somebody else's pixels, so the platform cannot reason about it and
  the guarantee is a WASH — `DesignTokens.backdrop` floods it toward the page
  colour (0.55 `vivid`, 0.85 `tint`). That is the existing mechanism and this
  module only chooses its inputs.

  ART is ours, so the guarantee is STRUCTURAL and better: every colour composed
  here is forced inside a lightness band around the neutral ramp
  (`@light_band` / `@dark_band`) and its saturation is capped. The bands' lower
  edge is `DesignTokens.surfaceInset` — the extreme end of the ramp, which is
  the surface the renderer's own contrast guarantee is already measured
  against. So an art ground cannot make any text on the page less legible than
  it was on the flat colour, and it needs no wash at all.

  ## Why gradients and nothing else

  No `<filter>`, no `feGaussianBlur`, no `feTurbulence`. Same reason
  `Motif.tile_markup/7` draws repeats instead of a `<pattern>`: flutter_svg
  implements a subset, and an unsupported paint server does not degrade — it
  takes the whole document down. Soft edges here come from radial gradients
  whose last stop is transparent, which every renderer draws.

  ## Not on the share card

  The card, the poster and the email compose their own artwork and are
  unchanged by this module. The ground is the LIVE PAGE only, so there is no
  still-frame question to answer and `frame 0` stays exactly what it is.

  ## Two surfaces, and WHY the rich one is the band

  The ground is pinned to the VIEWPORT — `Positioned.fill`, a ground the page
  moves over, which is what makes it a room rather than a backdrop. That single
  fact decides the whole composition: every line of the event's words passes
  over every part of it as you scroll, so the envelope has to hold EVERYWHERE
  and the ground is necessarily quiet.

  The BAND does not move that way. It scrolls with the content, nothing but the
  event's own display word is ever drawn on it, and it leaves the screen after a
  flick. So richness belongs there, and `band/4` composes the same palette
  outside the envelope — deep at the edges, opening out in the middle where the
  word sits. Rich where it is safe, quiet where it is not, and the two are one
  drawing because they come from one function.
  """

  alias Autogenesis.Motif.Palette

  # A portrait canvas, drawn `cover` into whatever window it lands in. Tall
  # rather than square because the ground's job is to change as you scroll.
  @w 800
  @h 1600

  # THE ENVELOPE. Lower edge = DesignTokens.surfaceInset (0.912 light, 0.19
  # dark), the darkest/lightest neutral the renderer already guarantees text
  # against. Saturation is capped so the ground is a TINT and never a poster.
  @light_band {0.912, 1.0}
  @dark_band {0.05, 0.19}
  @max_sat 0.42

  # THE BAND'S envelope, which is deliberately outside the one above. Nothing
  # but the display word is ever drawn here and it scrolls away, so the only
  # thing the band owes is that word — see `band/4`.
  @light_band_rich {0.55, 0.99}
  @dark_band_rich {0.04, 0.46}
  @rich_sat 0.72

  @treatments ~w(tint vivid none)

  @doc "The treatments a host or the model may declare. `none` is a flat page."
  def treatments, do: @treatments

  # COVER-PLAN §2 (owner, Sep 28 2026): WHAT is behind the page, when the host
  # says. Unset keeps the order below (their own photo, the cover, the drawing).
  # A flat page is still `background_treatment: none`.
  @sources ~w(cover photo art)

  @doc "The background sources a host or the model may declare."
  def sources, do: @sources

  @doc "The composed canvas size, for anyone reasoning about the geometry."
  def canvas, do: {@w, @h}

  @doc """
  The one ground for this build, or nil when the event asked for a flat page.

  Shape: `%{"kind" => "image" | "art", "url" | "svg" => …, "treatment" => …,
  "blur" => bool, "strength" => 0..1 | nil, "blur_level" => 0..1 | nil}`. The
  client draws it under everything and never interprets the choice — the order
  above is settled here so the two engines cannot disagree about which picture
  is the ground.

  COVER-PLAN §2: `strength` (how much of the picture shows, the host's slider)
  and `blur_level` (sharp to very soft) ride along as the host set them; nil is
  the treatment's own strength and the ground's own blur, as before. And the
  host may say WHICH ground (`background_source`): the cover even with a photo
  of their own kept, or the drawing even with a cover.
  """
  def for_build(build) when is_map(build) do
    # ShareCard.theme_of/1 is the ONE implementation of "what theme is this
    # build in" (it falls back through a raw `vibe` token). Calling it rather
    # than re-reading raw_code is deliberate: a second decoder here is a second
    # answer waiting to drift.
    theme = Autogenesis.ShareCard.theme_of(build)
    treatment = declared_treatment(theme)
    photo = if is_binary(theme["background_image"]) and theme["background_image"] != "", do: theme["background_image"]
    source = if theme["background_source"] in @sources, do: theme["background_source"]

    ground =
      cond do
        treatment == "none" ->
          nil

        source == "art" ->
          art_ground(build, theme)

        source == "cover" and still_cover(build) != nil ->
          cover_image(still_cover(build), treatment, theme)

        photo != nil ->
          image(photo, treatment || "vivid", false)

        true ->
          case still_cover(build) do
            nil -> art_ground(build, theme)
            url -> cover_image(url, treatment, theme)
          end
      end

    with_levels(ground, theme)
  end

  def for_build(_), do: nil

  defp image(url, treatment, blur?) do
    %{"kind" => "image", "url" => url, "treatment" => treatment, "blur" => blur?}
  end

  # The cover as the room: blurred, and tinted as the cover is when the host
  # tinted it (COVER-PLAN §5) – one picture in two roles, alike.
  defp cover_image(url, treatment, theme) do
    ground = image(url, treatment || "vivid", true)

    case Autogenesis.CoverTint.colours(theme) do
      %{} = tint -> Map.put(ground, "tint", tint)
      _ -> ground
    end
  end

  # The host's two sliders, when they moved them. A blur level only means
  # something on a picture; strength on either kind.
  defp with_levels(nil, _theme), do: nil

  defp with_levels(ground, theme) do
    ground
    |> Map.put("strength", unit(theme["background_strength"]))
    |> Map.put("blur_level", if(ground["kind"] == "image", do: unit(theme["background_blur"])))
  end

  defp unit(v) when is_number(v), do: v |> max(0) |> min(1) |> Kernel.*(1.0) |> Float.round(2)
  defp unit(_), do: nil

  # The band travels WITH the ground because they are one composition, and it is
  # composed at the box `Motif.hero_geometry/1` declares for this event's
  # variant — the same table the client draws it into. A band composed at
  # proportions the box disagrees with is cropped by BoxFit and nobody can see
  # why; that lesson is already written down beside the hero.
  #
  # NOTHING AT THE TOP MEANS NOTHING AT THE TOP (walk Oct 10 2026, F26): a
  # host who picked None lost the drawing and kept a band ground where it had
  # been – 180 empty pixels on a device before the event card. The room stays
  # (it is the page's own ground); the band goes with the hero.
  defp art_ground(build, theme) do
    seed = seed_of(build)
    variant = Autogenesis.Motif.variant_for(build)
    {bw, bh, _drawn} = Autogenesis.Motif.hero_geometry(variant)

    %{
      "kind" => "art",
      "svg" => art(theme, seed),
      "band" => if(variant == "none", do: nil, else: band(theme, seed, bw, bh)),
      "treatment" => "art"
    }
  end

  defp declared_treatment(theme) do
    case theme["background_treatment"] do
      v when v in @treatments -> v
      _ -> nil
    end
  end

  # A cover that is a STILL. An animated one is a fine hero and a bad room.
  defp still_cover(build) do
    case Autogenesis.Motif.cover_for(build) do
      nil -> nil
      url -> if animated?(url), do: nil, else: url
    end
  end

  @doc """
  Whether this URL is an animated picture.

  Path extension, and GIPHY's host regardless of extension — their renditions
  are served from paths that do not always end in `.gif`, and every one of them
  moves. Query strings are ignored: `…/a.gif?w=400` is still a GIF.
  """
  def animated?(url) when is_binary(url) do
    uri = URI.parse(url)
    path = String.downcase(uri.path || "")
    host = String.downcase(uri.host || "")

    String.ends_with?(path, ".gif") or String.ends_with?(path, ".webp") or
      host == "giphy.com" or String.ends_with?(host, ".giphy.com")
  end

  def animated?(_), do: false

  # Deterministic per event, so a page looks the same every time it is opened
  # and two events on the same vibe are not the same picture.
  defp seed_of(build) do
    case Map.get(build, :id) do
      nil -> 0
      id -> :erlang.phash2(id, 1_000_000)
    end
  end

  @doc """
  Compose the art ground for a theme.

  Public and pure so the contact sheet, the tests and the serializer all run the
  same function. `seed` only moves the blobs; every colour comes from the theme.
  """
  def art(theme, seed \\ 0) when is_map(theme) do
    roles = Palette.resolve(theme)
    dark? = theme["mode"] == "dark"
    {lo, hi} = if dark?, do: @dark_band, else: @light_band

    accent = roles["accent"]
    accent2 = roles["accent2"]
    ground = roles["surface"]

    # The base wash: the page's own surface in the middle, the two accents
    # breathing in at the ends. Never more than a tint of either.
    top = tone(accent2, lerp(lo, hi, if(dark?, do: 0.62, else: 0.34)))
    bottom = tone(accent, lerp(lo, hi, if(dark?, do: 0.48, else: 0.44)))

    blobs =
      seed
      |> blob_specs(dark?)
      |> Enum.with_index()
      |> Enum.map(fn {b, i} -> blob(b, i, roles, lo, hi, dark?) end)

    defs =
      ~s|<defs><linearGradient id="g_base" x1="0" y1="0" x2="0.35" y2="1">| <>
        ~s|<stop offset="0%" stop-color="#{top}"/>| <>
        ~s|<stop offset="46%" stop-color="#{ground}"/>| <>
        ~s|<stop offset="100%" stop-color="#{bottom}"/></linearGradient>| <>
        Enum.map_join(blobs, "", & &1.def) <> "</defs>"

    ~s|<svg xmlns="http://www.w3.org/2000/svg" width="#{@w}" height="#{@h}" | <>
      ~s|viewBox="0 0 #{@w} #{@h}" preserveAspectRatio="xMidYMid slice">| <>
      defs <>
      ~s|<rect width="#{@w}" height="#{@h}" fill="url(#g_base)"/>| <>
      Enum.map_join(blobs, "", & &1.body) <>
      "</svg>"
  end

  @doc """
  The BAND ground: the same palette, composed rich, for the box the page opens
  on.

  Takes the band's own width and height (`Motif.hero_geometry/1` owns those
  numbers, and a composition whose proportions disagree with the box it is drawn
  into is cropped by BoxFit and nobody can see why).

  The core is deliberately opened out toward the page surface. The event's
  display word is drawn over the middle of this box by `Motif.Display`, in the
  event's own accent, and a word is not a thing the platform can re-colour on
  the fly — so the band is composed so that the middle is always the lightest
  part of it. Depth at the edges costs nothing; depth behind the word would cost
  the word.
  """
  def band(theme, seed \\ 0, w \\ 1200, h \\ 360) when is_map(theme) do
    roles = Palette.resolve(theme)
    dark? = theme["mode"] == "dark"
    {lo, hi} = if dark?, do: @dark_band_rich, else: @light_band_rich

    corner = tone(roles["accent2"], lerp(lo, hi, if(dark?, do: 0.72, else: 0.16)), @rich_sat)
    far = tone(roles["accent"], lerp(lo, hi, if(dark?, do: 0.55, else: 0.28)), @rich_sat)
    core = roles["surface"]

    j = jitter(seed, 91)
    cx = clamp(0.5 + j.dx * 0.35, 0.34, 0.66)

    ~s|<svg xmlns="http://www.w3.org/2000/svg" width="#{w}" height="#{h}" | <>
      ~s|viewBox="0 0 #{w} #{h}" preserveAspectRatio="xMidYMid slice">| <>
      ~s|<defs>| <>
      ~s|<linearGradient id="bd_base" x1="0" y1="0" x2="1" y2="1">| <>
      ~s|<stop offset="0%" stop-color="#{corner}"/>| <>
      ~s|<stop offset="52%" stop-color="#{tone(roles["accent2"], lerp(lo, hi, 0.6), @rich_sat)}"/>| <>
      ~s|<stop offset="100%" stop-color="#{far}"/></linearGradient>| <>
      # THE OPENING, and it is a ROW rather than a circle. The display word is
      # set across the middle of the band in the event's own accent, and the
      # band's colours come from that same accent — so a rich core is a pink
      # word on a pink field. A vertical opening gives the word a row of the
      # page's OWN surface colour to sit on, exactly as legible as the pale band
      # it replaces, and leaves the top and bottom edges deep.
      ~s|<linearGradient id="bd_core" x1="#{trim(cx - 0.5)}" y1="0" x2="#{trim(0.5 - cx)}" y2="1">| <>
      ~s|<stop offset="0%" stop-color="#{core}" stop-opacity="0"/>| <>
      ~s|<stop offset="22%" stop-color="#{core}" stop-opacity="0.62"/>| <>
      ~s|<stop offset="50%" stop-color="#{core}" stop-opacity="0.985"/>| <>
      ~s|<stop offset="78%" stop-color="#{core}" stop-opacity="0.62"/>| <>
      ~s|<stop offset="100%" stop-color="#{core}" stop-opacity="0"/></linearGradient>| <>
      "</defs>" <>
      ~s|<rect width="#{w}" height="#{h}" fill="url(#bd_base)"/>| <>
      ~s|<rect width="#{w}" height="#{h}" fill="url(#bd_core)"/>| <>
      "</svg>"
  end

  # Six pools of light. Positions are jittered per event but the COMPOSITION is
  # fixed: two near the top (the band a page opens on), two through the middle,
  # two low. A random walk would put an event's whole ground in one corner.
  @anchors [
    {0.22, 0.10, 0.62, :light},
    {0.78, 0.17, 0.55, :accent2},
    {0.14, 0.40, 0.70, :accent},
    {0.86, 0.52, 0.60, :light},
    {0.30, 0.74, 0.66, :accent2},
    {0.72, 0.92, 0.58, :accent}
  ]

  defp blob_specs(seed, _dark?) do
    @anchors
    |> Enum.with_index()
    |> Enum.map(fn {{fx, fy, fr, role}, i} ->
      j = jitter(seed, i)
      %{
        cx: clamp(fx + j.dx, 0.02, 0.98) * @w,
        cy: clamp(fy + j.dy, 0.02, 0.98) * @h,
        rx: (fr + j.dr) * @w,
        ry: (fr + j.dr) * @w * 0.78,
        role: role
      }
    end)
  end

  # Three small independent numbers out of one hash, so a seed moves a blob
  # rather than rotating the whole composition.
  defp jitter(seed, i) do
    h = :erlang.phash2({seed, i}, 1_000_000)
    %{
      dx: rem(h, 17) / 100.0 - 0.08,
      dy: rem(div(h, 17), 15) / 100.0 - 0.07,
      dr: rem(div(h, 255), 13) / 100.0 - 0.06
    }
  end

  defp blob(b, i, roles, lo, hi, dark?) do
    {color, alpha} =
      case b.role do
        :light -> {tone(roles["surface-alt"], hi), 0.85}
        :accent -> {tone(roles["accent"], lerp(lo, hi, if(dark?, do: 0.55, else: 0.30))), 0.62}
        :accent2 -> {tone(roles["accent2"], lerp(lo, hi, if(dark?, do: 0.60, else: 0.36))), 0.58}
      end

    id = "g_b#{i}"

    def_ =
      ~s|<radialGradient id="#{id}" cx="50%" cy="50%" r="50%">| <>
        ~s|<stop offset="0%" stop-color="#{color}" stop-opacity="#{trim(alpha)}"/>| <>
        ~s|<stop offset="58%" stop-color="#{color}" stop-opacity="#{trim(alpha * 0.45)}"/>| <>
        ~s|<stop offset="100%" stop-color="#{color}" stop-opacity="0"/></radialGradient>|

    body =
      ~s|<ellipse cx="#{trim(b.cx)}" cy="#{trim(b.cy)}" rx="#{trim(b.rx)}" ry="#{trim(b.ry)}" fill="url(##{id})"/>|

    %{def: def_, body: body}
  end

  # THE ENVELOPE, applied. Hue survives, saturation is capped, lightness is
  # replaced outright — which is what makes the guarantee structural rather
  # than a number somebody tuned until it looked all right.
  defp tone(hex, lightness, sat_cap \\ @max_sat) do
    # hue_of/1 answers 0.0 for an unparseable colour rather than nil, so there
    # is nothing to guard here.
    Palette.hsl_hex(Palette.hue_of(hex), min(saturation_of(hex), sat_cap), lightness)
  end

  # `Palette.hex/1` NORMALIZES and returns a hex STRING (its rgb/1 is private),
  # so the channels are parsed here rather than pattern-matched out of it.
  defp saturation_of(color) do
    case Palette.hex(color) do
      "#" <> <<rr::binary-2, gg::binary-2, bb::binary-2>> ->
        [r, g, b] = Enum.map([rr, gg, bb], &(String.to_integer(&1, 16) / 255))
        mx = Enum.max([r, g, b])
        mn = Enum.min([r, g, b])
        l = (mx + mn) / 2

        cond do
          mx == mn -> 0.0
          l > 0.5 -> (mx - mn) / (2.0 - mx - mn)
          true -> (mx - mn) / (mx + mn)
        end

      _ ->
        0.0
    end
  end

  defp lerp(a, b, t), do: a + (b - a) * t

  defp clamp(v, lo, hi), do: v |> max(lo) |> min(hi)

  defp trim(n) when is_float(n) do
    r = Float.round(n, 2)
    if r == Float.round(r, 0), do: Integer.to_string(trunc(r)), else: Float.to_string(r)
  end

  defp trim(n), do: to_string(n)
end
