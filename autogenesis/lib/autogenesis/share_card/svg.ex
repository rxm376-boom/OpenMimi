defmodule Autogenesis.ShareCard.Svg do
  alias Autogenesis.Motif.{Display, Frame, Palette}

  @moduledoc """
  Pure builder for the personalized OpenGraph share card (Option A layout):
  a white rounded card floating on Mimi's sky-blue, carrying the `mimi`
  wordmark, the app's icon, the app title (in the app's `title_font`), and the
  owner's signature (their username in their `signature_font`).

  This module is deliberately pure — it takes fully-resolved inputs (family
  names already chosen, the icon already fetched into an `icon_spec`) and
  returns an SVG string. All impure work (fetching Google-Font TTFs, fetching
  Twemoji, rasterizing) lives in sibling modules. Keeping the template pure
  makes the layout unit-testable without a network or the resvg binary.

  Canvas is the OG standard 1200×630. Coordinates below were tuned and
  eyeballed against short, medium, wrapping, and ellipsized titles so nothing
  ever overflows the white card.
  """

  # Brand palette.
  #
  # VISUAL-PLAN: EVENT cards carry NO Mimi branding. The point of a shared
  # event is the event — a link preview that looks like a product ad converts
  # worse than one that looks like an invitation from a friend, and someone who
  # sees the preview and never clicks was never going to be the next host
  # anyway. Attribution lives in the event's own footer, where a person is
  # already engaged. `wordmark: true` is still passed by the PROFILE card,
  # which stands in for a person's Mimi page rather than for an occasion, and
  # by the generic fallback card, which stands in for Mimi itself.
  #
  # The WASH behind the card and the event facts take the page's own accent
  # when one is passed (GAP-PLAN A3) — the accent is part of the cache key, so
  # a restyle simply lands on a new key.
  @sky "#87CEEB"
  @ink "#12374a"
  @brand "#2E9BC9"

  @w 1200
  @h 630

  # White card geometry.
  @card_x 84
  @card_y 70
  @card_w 1032
  @card_h 491

  # The baseline of the bottom row (pulse, goal bar, chip). Declared up here
  # rather than beside `bottom_row/4` because the display placement needs it
  # too, and a module attribute read before its definition is nil.
  @row_base 512

  # Text column: left edge and the right boundary inside the card.
  @tx 342
  @text_right 1076
  @budget @text_right - @tx

  # Average glyph advance as a fraction of the em, for a bold sans face. Used
  # to fit/wrap the title WITHOUT real font metrics (we don't have the TTF
  # loaded here). Slightly generous (0.62) so we under-fill rather than clip.
  @char_w 0.62

  @doc """
  Build the card SVG.

  `assigns`:
    * `:title`        — app title (required, string)
    * `:signature`    — signature line, e.g. "— myria" (required, string)
    * `:title_family` — font-family for the title (must be loaded into resvg)
    * `:sig_family`   — font-family for the signature
    * `:icon_spec`    — one of:
        `{:svg_inner, inner_svg, vb_w, vb_h}` — inlined vector icon (Twemoji)
        `{:hero, path_d}`                     — a heroicon path, drawn in a tile
        `{:initial, letter}`                  — fallback tile with an initial
    * `:kicker`       — (events) the line above the title, e.g. "SAT · NOV 20"
    * `:chip`         — (events) the pill bottom-right, e.g. "3 days to go"
    * `:pulse`        — (events) the headline stat bottom-left
    * `:progress`     — (events) `{current, target}` → a goal bar
    * `:accent`       — (events) "#rrggbb" — tints the wash, kicker, chip, bar
    * `:wordmark`     — draw the "mimi" wordmark (default FALSE; profiles pass true)
    * `:motif`        — (events) composed, PAINTED motif markup for the ground,
                        already sized to the card. See `Autogenesis.Motif`.
  """
  def render(assigns) do
    title = to_string(assigns[:title] || "")
    signature = to_string(assigns[:signature] || "")
    title_family = assigns[:title_family] || "sans-serif"
    sig_family = assigns[:sig_family] || "serif"
    icon_spec = assigns[:icon_spec] || {:initial, initial(title)}
    kicker = blank_to_nil(assigns[:kicker])
    chip = blank_to_nil(assigns[:chip])
    pulse = blank_to_nil(assigns[:pulse])
    progress = assigns[:progress]
    accent = valid_hex(assigns[:accent]) || @brand
    wordmark? = assigns[:wordmark] == true
    motif = assigns[:motif]
    display = assigns[:display]
    cover = assigns[:cover]
    attribution = assigns[:attribution]

    # THE FRAME. `card` is the white panel this card shipped with and is what
    # every event without an opinion still gets; `band` puts a strip behind the
    # words and gives the artwork the rest of the face; `none` is full bleed.
    #
    # In every variant the INK is chosen by measured contrast against the color
    # the platform put behind the words — never against the artwork's pixels,
    # which is what makes `none` safe to offer at all.
    # GAP-PLAN A3's wash: the page's own accent blended toward white, falling
    # back to the brand sky when there is no usable accent. This is the card's
    # ground whenever a motif has not named one of its own.
    wash = wash(assigns[:accent])
    frame = assigns[:frame] || Frame.resolve(Frame.default(), %{}, wash)
    panel = frame[:panel]
    base = frame[:base] || wash
    ink = frame[:ink] || @ink
    ink_soft = frame[:ink_soft] || ink
    shadow = mix(base, "#000000", 0.45)

    # The signature is the only place the wordmark's blue was load-bearing.
    # Without the wordmark it takes the event's own accent — unless the accent
    # would not read against what is behind it, in which case the softened ink
    # wins. A signature nobody can see is worse than a signature in grey.
    sig_fill =
      cond do
        wordmark? -> @brand
        legible?(accent, panel || base) -> accent
        true -> ink_soft
      end

    # Same question for the facts row and the kicker, which are accent-tinted.
    fact_fill = if legible?(accent, panel || base), do: accent, else: ink_soft

    # THE ICON TILE follows the frame too. It used to be a fixed pale blue with
    # a brand-blue glyph, which was the last piece of Mimi on an event card and
    # became plainly wrong the moment the card could be a deep full-bleed
    # ground: a pale blue blob floating on navy. The tile is now a quiet lift
    # off whatever is behind it, and the glyph takes the same legibility-checked
    # accent as the facts.
    behind_icon = panel || base
    tile_fill = mix(behind_icon, ink, 0.12)
    glyph_fill = fact_fill

    {size, lines} = fit_title(title)
    cy = @card_y + @card_h / 2

    lh = size * 1.12
    n = length(lines)
    kicker_h = if kicker, do: 46, else: 0
    bottom? = chip != nil or pulse != nil or progress != nil
    block_h = kicker_h + n * lh + 78

    # A PHOTO card is laid out bottom-up (EVENT-IMAGE-PLAN §4): the picture
    # takes the top of the face and everything the platform draws is stacked
    # against the bottom edge on its plate. Rendering the centred layout with a
    # plate showed why — the words start a fifth of the way down, so the
    # picture got a sliver, which is not what a host who chose one wants.
    #
    # Everything else keeps the centred block it has always had, lifted when a
    # bottom row exists so the two never collide.
    top =
      if frame[:variant] == "plate" do
        # Solve for the SIGNATURE landing just above the bottom row: it is the
        # lowest thing in the block, and the first attempt at this put it
        # straight through the pulse line.
        max(@row_base - 148 - (n - 1 + 0.8) * lh, @card_y + 40)
      else
        max(cy - (if bottom?, do: 34, else: 0) - block_h / 2, @card_y + 56) + kicker_h
      end

    title_texts =
      lines
      |> Enum.with_index()
      |> Enum.map_join("\n  ", fn {line, i} ->
        base = top + (i + 0.8) * lh

        ~s|<text x="#{@tx}" y="#{round(base)}" font-family="#{esc(title_family)}" | <>
          ~s|font-weight="bold" font-size="#{size}" fill="#{ink}">#{esc(line)}</text>|
      end)

    last_base = top + (n - 1 + 0.8) * lh
    sig_base = last_base + 66

    icon_cy =
      cond do
        frame[:variant] == "plate" -> last_base - lh * 0.34
        bottom? -> cy - 34
        true -> cy
      end

    kicker_text =
      if kicker do
        ~s|<text x="#{@tx}" y="#{round(top - 14)}" font-family="#{esc(wordmark_family())}" | <>
          ~s|font-weight="800" font-size="30" letter-spacing="3" fill="#{fact_fill}">#{esc(kicker)}</text>|
      else
        ""
      end

    """
    <svg xmlns="http://www.w3.org/2000/svg" width="#{@w}" height="#{@h}" viewBox="0 0 #{@w} #{@h}">
      <rect width="#{@w}" height="#{@h}" fill="#{base}"/>
      #{tinted(cover_markup(cover, assigns[:cover_place]), assigns[:cover_tint])}
      #{motif_markup(motif)}
      #{display_markup(display, base, ink_soft, title_family, frame, top - kicker_h, words_bottom(sig_base, bottom?))}
      #{panel_markup(frame, panel, base, shadow, top - kicker_h, sig_base)}
      #{wordmark_markup(wordmark?)}
      #{attribution_markup(attribution)}
      #{icon_markup(icon_spec, 226, icon_cy, 132, title_family, {tile_fill, glyph_fill})}
      #{kicker_text}
      #{title_texts}
      <text x="#{@tx}" y="#{round(sig_base)}" font-family="#{esc(sig_family)}" font-style="italic" font-size="54" fill="#{sig_fill}">#{esc(signature)}</text>
      #{bottom_row(pulse, chip, progress, fact_fill, ink)}
    </svg>
    """
  end

  @doc """
  The card's default ground for an accent: the accent blended toward white, or
  the brand sky when there is none.

  Public so `ShareCard` resolves a frame against the SAME value this would draw
  — the ink is measured against the ground, so the two must not disagree.
  """
  def wash(accent) do
    case valid_hex(accent) do
      nil -> @sky
      hex -> mix(hex, "#ffffff", 0.82)
    end
  end

  # The motif is the GROUND: it paints the full canvas and the white card sits
  # on top of it, so the artwork reads as a frame around the content and can
  # never come between a reader and the title. Already painted and already
  # sized by the caller; nil when the event has no motif, which is the ordinary
  # case for every event created before this shipped.
  defp motif_markup(markup) when is_binary(markup) and markup != "", do: markup
  defp motif_markup(_), do: ""

  # EVENT-IMAGE-PLAN §4 — the host's own picture, full bleed, where the
  # generated figure would have gone. `slice` is cover-fit: the card's shape is
  # fixed and a photograph's is not, so it fills and crops rather than letterboxing
  # into bars that look like a broken render.
  #
  # The frame that comes with it is always the full-bleed one with a dark
  # scrim, chosen by `ShareCard` rather than by the motif — the platform cannot
  # measure contrast against a photograph, so it puts a surface it DID choose
  # between the picture and the words.
  # THE PHOTO'S POINT (owner, Sep 27 2026): with one, the picture is placed
  # by hand so the crop keeps the part the event page keeps – `slice` can only
  # anchor to nine fixed spots. The canvas clips what overflows.
  defp cover_markup({:image_cover, href}, %{} = place) when is_binary(href) do
    {x, y, w, h} = Autogenesis.CoverFocus.cover_rect(place, @w, @h)

    ~s|<image x="#{Float.round(x * 1.0, 2)}" y="#{Float.round(y * 1.0, 2)}" width="#{Float.round(w * 1.0, 2)}" | <>
      ~s|height="#{Float.round(h * 1.0, 2)}" preserveAspectRatio="none" href="#{href}"/>|
  end

  defp cover_markup({:image_cover, href}, _) when is_binary(href) do
    ~s|<image x="0" y="0" width="#{@w}" height="#{@h}" | <>
      ~s|preserveAspectRatio="xMidYMid slice" href="#{href}"/>|
  end

  defp cover_markup(_, _), do: ""

  # TINT (COVER-PLAN §5): the cover in the event's colours, the same colour
  # matrix the app draws with (`Autogenesis.CoverTint`). The server's own
  # renderer (resvg) draws feColorMatrix; nothing the app renders gets it.
  @doc false
  def tinted("", _tint), do: ""

  def tinted(markup, %{} = tint) do
    Autogenesis.CoverTint.svg_filter(tint, "cover_tint") <> ~s|<g filter="url(#cover_tint)">| <> markup <> "</g>"
  end

  def tinted(markup, _), do: markup

  # The provider's mark, when the picture on this card came from one that
  # requires it (`Cover.attribution/1` decides; today that is GIPHY, whose
  # terms make the mark a condition of the free tier rather than a courtesy).
  # The mark itself is `Cover.mark_svg/2` — the card only says WHERE.
  #
  # TOP RIGHT, and drawn after the wordmark so nothing lands on top of it.
  #
  # The y is not a taste decision. This card only ever has a photograph on it
  # with the PLATE frame, whose opaque surface starts at `text_top - 62` and
  # runs to the bottom edge — and that top edge MOVES: a three-line title
  # pushes it up to about y=45, where a mark at y=40 would sit on the plate
  # beside the kicker instead of on the picture it credits. The kicker is the
  # highest thing the card ever draws (baseline `top - 14`, and `top` is floored
  # at `@card_y + 40`), so its ascender cannot start above y=66. The mark is
  # 37 tall from y=14 and is clear of it at every title length — rendered and
  # looked at at one line and at three.
  defp attribution_markup(nil), do: ""

  defp attribution_markup(provider) do
    Autogenesis.Cover.mark_svg(provider,
      right: @w - 44,
      y: 14,
      font: 17,
      family: wordmark_family()
    )
  end

  # EVENT-IMAGE-PLAN §1 — the one glyph the artwork is allowed, drawn by the
  # PLATFORM in the event's own display face rather than by the model in a
  # fragment. It sits between the artwork and the panel, so it can decorate the
  # face and can never land on top of the words: the card guarantees legibility
  # by measuring ink against what it put behind the text, and it cannot make
  # that promise about a glyph over the artwork.
  #
  # Its colour is a name the motif declared, already substituted — but a name
  # can resolve to something the ground swallows, so it falls back to the
  # softened ink exactly as the kicker and the facts row do.
  defp display_markup(display, base, ink_soft, family, frame, text_top, text_bottom)
       when is_map(display) do
    lines = Display.shown_lines(display)
    slot = free_slot(frame, pct(display["y"], 48), text_top, text_bottom)

    cond do
      lines == [] ->
        ""

      slot == nil ->
        ""

      true ->
        {y0, y1} = slot
        strip = y1 - y0

        color =
          case display["color"] do
            hex when is_binary(hex) -> if legible?(hex, base), do: hex, else: ink_soft
            _ -> ink_soft
          end

        # The model's size is an intent; the strip is the fact. A glyph that
        # overflowed its strip would run into the words, which is the one thing
        # the card guarantees never happens. `Display.resolve/2` has already
        # shrunk the per-line size so the BLOCK fits the surface; this shrinks
        # it again so the block fits this card's free strip, which is smaller
        # and is the fact.
        count = length(lines)

        # Height AND width. The strip is the height fact; @w * 0.9 is the width
        # one, and it was missing entirely until a contact sheet showed a
        # twelve-letter word hanging off both edges of the card.
        size =
          Display.fit_size(lines, @h * pct(display["size"], 54) / 100, @w * 0.9, strip * 0.86)
        x = @w * pct(display["x"], 50) / 100
        y = y0 + strip / 2
        rotate = pct(display["rotate"], 0)
        weight = if display["weight"] == "bold", do: "bold", else: "900"

        # ONE `<text>` PER LINE: SVG text does not break on a newline, so a
        # multi-line display drawn as one element renders as one run with the
        # breaks silently swallowed. They ride inside a single rotated `<g>`
        # rather than each carrying its own transform, so the block turns as one
        # object — rotating each line about the block's centre individually is
        # how a tilted two-liner comes apart.
        lead = size * Display.line_height()
        top = y - (count - 1) * lead / 2

        body =
          lines
          |> Enum.with_index()
          |> Enum.map(fn {line, i} ->
            ~s|<text x="#{fmt(x)}" y="#{fmt(top + i * lead + size * 0.35)}" text-anchor="middle" | <>
              ~s|font-family="#{esc(family)}" font-weight="#{weight}" font-size="#{fmt(size)}" | <>
              ~s|fill="#{color}">#{esc(line)}</text>|
          end)
          |> Enum.join()

        ~s|<g transform="rotate(#{fmt(rotate)} #{fmt(x)} #{fmt(y)})">| <> body <> "</g>"
    end
  end

  defp display_markup(_, _, _, _, _, _, _), do: ""

  # A strip of the card with nothing of the platform's in it.
  #
  # The model declares WHERE it would like the display; the platform decides
  # where it actually goes, because only the platform knows where it put the
  # words. Rendering the first version of this made the point better than any
  # review could: a display at the model's obvious choice of dead centre landed
  # squarely behind the panel and was invisible — a declaration that silently
  # did nothing, which is the exact failure this whole pattern exists to avoid.
  #
  # So the glyph goes in a clear strip, on the side the model leaned toward,
  # and it is not drawn at all rather than drawn where it cannot be seen.
  # Below this a glyph on a 1200-wide card is not ornament, it is a smudge in
  # the margin. The safe card leaves 70px above its panel; that is not a place
  # to put anything, so a display simply is not drawn there.
  @min_slot 96
  @comfortable 140

  # How far down the platform's own content actually reaches. The BAND is drawn
  # around the text block only, but the pulse, the goal bar and the chip sit
  # below it and are just as much the card's own — rendering the first version
  # of this put a 190px numeral straight through the chip row.
  defp words_bottom(sig_base, true), do: max(sig_base, @row_base + 20)
  defp words_bottom(sig_base, false), do: sig_base

  defp free_slot(frame, want_y, text_top, text_bottom) do
    {y0, y1} =
      case frame[:variant] do
        "card" -> {@card_y * 1.0, (@card_y + @card_h) * 1.0}
        "band" -> {max(text_top - 54, 0) * 1.0, min(text_bottom + 54, @h) * 1.0}
        # The plate runs to the bottom edge, so the only clear strip is above
        # it — which is where the picture is.
        "plate" -> {max(text_top - 62, 0) * 1.0, @h * 1.0}
        _ -> {max(text_top - 40, 0) * 1.0, min(text_bottom + 40, @h) * 1.0}
      end

    above = {0.0, y0}
    below = {y1, @h * 1.0}
    wanted = if @h * want_y / 100 < y0, do: above, else: below
    other = if wanted == above, do: below, else: above

    # The model's side, when there is room there to be worth having; otherwise
    # the bigger strip. A cramped glyph on the side that was asked for is worse
    # than a comfortable one on the other.
    cond do
      height(wanted) >= @comfortable -> wanted
      height(other) > height(wanted) and height(other) >= @min_slot -> other
      height(wanted) >= @min_slot -> wanted
      true -> nil
    end
  end

  defp height({a, b}), do: b - a

  defp pct(v, _default) when is_number(v), do: v / 1
  defp pct(_, default), do: default / 1

  # THE FRAME, drawn. Geometry is unchanged from the card this shipped with —
  # only which of it appears varies, so a title that fitted still fits.
  #
  #   card  the rounded panel (and its drop shadow), full stop
  #   band  a full-bleed strip behind the words, letting the artwork own the
  #         rest of the face
  #   none  no panel at all; a vertical scrim in the base color settles the
  #         middle of the canvas so the words have a measured ground while the
  #         artwork breathes at the top and bottom edges
  defp panel_markup(frame, panel, base, shadow, text_top, text_bottom) do
    case frame[:variant] do
      # EVENT-IMAGE-PLAN §4 — the plate under a photograph. The picture keeps
      # the top of the face at FULL strength and everything the platform draws
      # sits below it on an opaque surface, which is both a better picture and
      # a stronger contrast guarantee than a scrim over an unknown image.
      # The short gradient at its top edge is so the plate settles onto the
      # photo instead of cutting it; no words are drawn in that band.
      "plate" ->
        top = max(text_top - 62, 0)
        fade = 46

        ~s|<defs><linearGradient id="plate" x1="0" y1="0" x2="0" y2="1">| <>
          ~s|<stop offset="0" stop-color="#{base}" stop-opacity="0"/>| <>
          ~s|<stop offset="1" stop-color="#{base}" stop-opacity="1"/>| <>
          ~s|</linearGradient></defs>| <>
          ~s|<rect x="0" y="#{round(top - fade)}" width="#{@w}" height="#{fade}" fill="url(#plate)"/>| <>
          ~s|<rect x="0" y="#{round(top)}" width="#{@w}" height="#{@h - round(top)}" fill="#{panel}"/>|

      "none" ->
        ~s|<defs><linearGradient id="scrim" x1="0" y1="0" x2="0" y2="1">| <>
          ~s|<stop offset="0" stop-color="#{base}" stop-opacity="0.32"/>| <>
          ~s|<stop offset="0.3" stop-color="#{base}" stop-opacity="0.88"/>| <>
          ~s|<stop offset="0.72" stop-color="#{base}" stop-opacity="0.88"/>| <>
          ~s|<stop offset="1" stop-color="#{base}" stop-opacity="0.32"/>| <>
          ~s|</linearGradient></defs>| <>
          ~s|<rect x="0" y="0" width="#{@w}" height="#{@h}" fill="url(#scrim)"/>|

      "band" ->
        pad = 54
        y = max(text_top - pad, 0)
        h = min(text_bottom + pad, @h) - y

        ~s|<rect x="0" y="#{round(y)}" width="#{@w}" height="#{round(h)}" fill="#{panel}"/>|

      _ ->
        ~s|<rect x="#{@card_x + 6}" y="#{@card_y + 10}" width="#{@card_w}" height="#{@card_h}" | <>
          ~s|rx="30" fill="#{shadow}" opacity="0.16"/>| <>
          ~s|<rect x="#{@card_x}" y="#{@card_y}" width="#{@card_w}" height="#{@card_h}" | <>
          ~s|rx="30" fill="#{panel}"/>|
    end
  end

  # Is this tint readable against what is behind it? The accent is the event's
  # own color and worth keeping wherever it works, but on a deep ground a
  # mid-tone accent becomes a stain rather than a highlight.
  defp legible?(color, background) do
    Palette.relative_luminance(color)
    |> then(fn l1 ->
      l2 = Palette.relative_luminance(background)
      {hi, lo} = if l1 >= l2, do: {l1, l2}, else: {l2, l1}
      (hi + 0.05) / (lo + 0.05) >= 3.0
    end)
  end

  defp wordmark_markup(false), do: ""

  defp wordmark_markup(true) do
    ~s|<text x="132" y="152" font-family="#{esc(wordmark_family())}" font-weight="900" | <>
      ~s|font-style="italic" font-size="40" fill="#{@brand}" letter-spacing="-1">mimi</text>|
  end

  # ── events bottom row ─────────────────────────────────────────────────────

  # Pulse (and/or goal bar) on the left, the chip pill on the right, along the
  # card's bottom edge. Everything is measured with the same glyph estimate
  # the title uses, so nothing can spill past the card.
  @chip_h 54
  @chip_font 26

  defp bottom_row(nil, nil, nil, _accent, _ink), do: ""

  defp bottom_row(pulse, chip, progress, accent, ink) do
    {chip_svg, chip_w} = chip_markup(chip, accent)
    # Room left of the chip for the pulse / bar (a gap of 28 between them).
    avail = @text_right - @tx - (if chip, do: chip_w + 28, else: 0)

    left =
      case progress do
        {cur, tgt} when is_number(cur) and is_number(tgt) and tgt > 0 ->
          bar_w = min(520, avail)
          frac = min(1.0, max(0.0, cur / tgt))
          y = @row_base - 40

          bar =
            ~s|<rect x="#{@tx}" y="#{y}" width="#{bar_w}" height="16" rx="8" fill="#{accent}" opacity="0.18"/>| <>
              ~s|<rect x="#{@tx}" y="#{y}" width="#{fmt(max(16.0, bar_w * frac))}" height="16" rx="8" fill="#{accent}"/>|

          bar <> pulse_text(pulse, avail, @row_base + 8, 26, ink)

        _ ->
          pulse_text(pulse, avail, @row_base, 30, ink)
      end

    left <> chip_svg
  end

  defp pulse_text(nil, _avail, _y, _size, _ink), do: ""

  # The ink is the FRAME's, not the module's. It was `@ink` — the old brand
  # navy — which was invisible the moment a card could be a deep full-bleed
  # ground: the headline stat, the one number on the card, drawn in dark blue
  # on near-black. Found by rendering a real neon card, not by review.
  defp pulse_text(text, avail, y, size, ink) do
    c = max(1, trunc(avail / (@char_w * size)))

    ~s|<text x="#{@tx}" y="#{y}" font-family="#{esc(wordmark_family())}" font-weight="600" | <>
      ~s|font-size="#{size}" fill="#{ink}" opacity="0.78">#{esc(ellipsize_to(text, c))}</text>|
  end

  defp chip_markup(nil, _accent), do: {"", 0}

  defp chip_markup(chip, accent) do
    text = ellipsize_to(chip, 22)
    w = round(String.length(text) * @char_w * @chip_font + 44)
    x = @text_right - w
    y = @row_base - @chip_h + 12

    svg =
      ~s|<rect x="#{x}" y="#{y}" width="#{w}" height="#{@chip_h}" rx="#{div(@chip_h, 2)}" fill="#{accent}"/>| <>
        ~s|<text x="#{x + div(w, 2)}" y="#{y + 36}" text-anchor="middle" font-family="#{esc(wordmark_family())}" | <>
        ~s|font-weight="700" font-size="#{@chip_font}" fill="#ffffff">#{esc(text)}</text>|

    {svg, w}
  end

  # ── icon rendering ────────────────────────────────────────────────────────

  # A real emoji: inline the Twemoji vector centered in a `size`×`size` box.
  @doc """
  The icon tile and its glyph, centred on `{cx, cy}` at `size`.

  Public because the POSTER draws the same tile at a different place on a
  different canvas. Pure geometry - it takes an already-resolved `icon_spec`
  and the two colours the frame chose, and returns markup.
  """
  def icon_markup(spec, cx, cy, size, title_family, colors)

  def icon_markup({:svg_inner, inner, vb_w, vb_h}, cx, cy, size, _tf, _colors) do
    vb_w = if is_number(vb_w) and vb_w > 0, do: vb_w, else: 36
    vb_h = if is_number(vb_h) and vb_h > 0, do: vb_h, else: 36
    scale = size / max(vb_w, vb_h)
    x = cx - vb_w * scale / 2
    y = cy - vb_h * scale / 2
    ~s|<g transform="translate(#{fmt(x)},#{fmt(y)}) scale(#{fmt(scale)})">#{inner}</g>|
  end

  # A profile avatar: the owner's photo, circle-cropped (cover), with a thin
  # white ring. `href` is a data: URI (embedded raster).
  def icon_markup({:image_circle, href}, cx, cy, size, _tf, _colors) do
    r = size / 2

    ~s|<defs><clipPath id="sc_avatar_clip"><circle cx="#{fmt(cx)}" cy="#{fmt(cy)}" r="#{fmt(r)}"/></clipPath></defs>| <>
      ~s|<image x="#{fmt(cx - r)}" y="#{fmt(cy - r)}" width="#{size}" height="#{size}" | <>
      ~s|preserveAspectRatio="xMidYMid slice" clip-path="url(#sc_avatar_clip)" href="#{href}"/>| <>
      ~s|<circle cx="#{fmt(cx)}" cy="#{fmt(cy)}" r="#{fmt(r)}" fill="none" stroke="#ffffff" stroke-width="4"/>|
  end

  # A heroicon (or any brand mark): tinted path inside a soft rounded tile.
  def icon_markup({:hero, path_d}, cx, cy, size, _tf, {tile_fill, glyph}) do
    tile = tile_rect(cx, cy, size, tile_fill)
    # Heroicons author on a 24×24 grid; scale into ~62% of the tile.
    inner = size * 0.6
    scale = inner / 24
    x = cx - inner / 2
    y = cy - inner / 2

    tile <>
      ~s|<g transform="translate(#{fmt(x)},#{fmt(y)}) scale(#{fmt(scale)})">| <>
      ~s|<path d="#{esc(path_d)}" fill="none" stroke="#{glyph}" stroke-width="1.6" | <>
      ~s|stroke-linecap="round" stroke-linejoin="round"/></g>|
  end

  # Last-resort fallback: the title's initial in the app's own title face.
  def icon_markup({:initial, letter}, cx, cy, size, tf, {tile_fill, glyph}) do
    tile = tile_rect(cx, cy, size, tile_fill)

    tile <>
      ~s|<text x="#{fmt(cx)}" y="#{fmt(cy + size * 0.28)}" text-anchor="middle" | <>
      ~s|font-family="#{esc(tf)}" font-weight="bold" font-size="#{round(size * 0.62)}" | <>
      ~s|fill="#{glyph}">#{esc(letter)}</text>|
  end

  defp tile_rect(cx, cy, size, fill) do
    x = cx - size / 2
    y = cy - size / 2
    ~s|<rect x="#{fmt(x)}" y="#{fmt(y)}" width="#{size}" height="#{size}" rx="30" fill="#{fill}"/>|
  end

  # ── title fitting ─────────────────────────────────────────────────────────

  @doc false
  # Choose the largest single-line size that fits; otherwise drop to 48px and
  # wrap into (at most) two lines, ellipsizing anything past the second line.
  def fit_title(title) do
    title = String.trim(title)

    cond do
      title == "" -> {76, [" "]}
      fits?(title, 76) -> {76, [title]}
      fits?(title, 64) -> {64, [title]}
      fits?(title, 54) -> {54, [title]}
      true -> {48, wrap2(String.split(title, ~r/\s+/), cap(48))}
    end
  end

  defp fits?(s, size), do: String.length(s) * @char_w * size <= @budget

  defp cap(size), do: max(1, trunc(@budget / (@char_w * size)))

  # Greedy wrap into ≤2 lines. Words that would spill a 3rd line are folded
  # into the 2nd with an ellipsis so the title never runs past the card.
  defp wrap2(words, c), do: do_wrap2(words, c, [""]) |> Enum.take(2)

  defp do_wrap2([], _c, lines), do: Enum.reverse(lines)

  defp do_wrap2([w | rest], c, [cur | done] = lines) do
    cand = String.trim("#{cur} #{w}")

    cond do
      String.length(cand) <= c or cur == "" ->
        do_wrap2(rest, c, [cand | done])

      length(lines) < 2 ->
        do_wrap2(rest, c, [w, cur | done])

      true ->
        # Already on the 2nd line and it's full — append the rest, ellipsized.
        folded = ellipsize_to(String.trim("#{cur} #{Enum.join([w | rest], " ")}"), c)
        Enum.reverse([folded | done])
    end
  end

  defp ellipsize_to(s, c) do
    if String.length(s) <= c,
      do: s,
      else: (s |> String.slice(0, max(1, c - 1)) |> String.trim_trailing()) <> "…"
  end

  defp initial(title) do
    case String.trim(title) do
      "" -> "M"
      t -> t |> String.first() |> String.upcase()
    end
  end

  # Mimi wordmark uses the same Montserrat black-italic voice as the emails;
  # falls back to a heavy system sans if that face isn't loaded.
  defp wordmark_family, do: "Montserrat"

  # ── helpers ───────────────────────────────────────────────────────────────

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(v) do
    case String.trim(to_string(v)) do
      "" -> nil
      t -> t
    end
  end

  # "#rgb" / "#rrggbb" → normalized "#rrggbb"; anything else → nil.
  @doc false
  def valid_hex("#" <> hex) when byte_size(hex) == 6 do
    if Regex.match?(~r/^[0-9a-fA-F]{6}$/, hex), do: "#" <> String.downcase(hex), else: nil
  end

  def valid_hex("#" <> <<r, g, b>>) do
    valid_hex(<<?#, r, r, g, g, b, b>>)
  end

  def valid_hex(_), do: nil

  # Linear blend: t = 0 → a, t = 1 → b. Both "#rrggbb".
  @doc false
  def mix("#" <> a, "#" <> b, t) do
    [ar, ag, ab] = for <<h::binary-size(2) <- a>>, do: String.to_integer(h, 16)
    [br, bg, bb] = for <<h::binary-size(2) <- b>>, do: String.to_integer(h, 16)
    ch = fn x, y -> round(x + (y - x) * t) |> max(0) |> min(255) end

    "#" <>
      Enum.map_join([ch.(ar, br), ch.(ag, bg), ch.(ab, bb)], fn v ->
        v |> Integer.to_string(16) |> String.pad_leading(2, "0") |> String.downcase()
      end)
  end

  @doc false
  def esc(s) do
    s
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end

  defp fmt(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 2)
  defp fmt(n), do: to_string(n)
end
