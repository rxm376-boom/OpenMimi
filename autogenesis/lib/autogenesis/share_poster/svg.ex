defmodule Autogenesis.SharePoster.Svg do
  alias Autogenesis.Motif.Palette
  alias Autogenesis.Motif.Display
  alias Autogenesis.ShareCard.Svg, as: Card

  @moduledoc """
  Pure builder for the event POSTER: a 1080×1920 story frame.

  The share card answers "what does this event look like in a message". This
  answers "what does it look like on a story", and the two are the same
  identity at two crops with two different jobs — which is why the poster is
  its own composition rather than the card scaled.

  ## The poster is bottom-up, always

  A card can centre its block because it owns the whole face. A 9:16 frame
  cannot: the top of it is where the artwork lives and the bottom is where a
  thumb and every platform's own chrome sit. So the poster is laid out the way
  a photo card is (EVENT-IMAGE-PLAN §4) — the drawing owns the upper face, and
  everything the platform draws is stacked on an opaque PLATE against the
  bottom edge, with a short gradient where the two meet.

  That also settles legibility with no estimate involved: the words are
  measured against a colour the platform chose, never against the artwork's
  pixels. `Frame.photo/0` already returns exactly that frame, so the poster
  uses it whether the face is a photograph or generated artwork.

  ## What the model does not do

  The model draws; the platform sets type. Nothing here comes from the motif
  except the drawing itself: the title, the date, the place and the link are
  read from the build at render time, so a poster reprints itself correctly
  after a rename or a moved date rather than carrying a stale name baked into
  an image. The one string the model may place is the declared `display`
  glyph, and even that is a host-editable field drawn by this module.

  Pure: fully-resolved inputs in, an SVG string out. No network, no resvg.
  """

  @w 1080
  @h 1920

  # Text column.
  @px 88
  @budget @w - @px * 2

  # Average glyph advance as a fraction of the em for a bold sans face. Same
  # basis as the card's @char_w, a touch tighter because poster titles are set
  # large and the generous figure over-wraps them.
  @char_w 0.58
  @title_sizes [112, 96, 84, 74, 66, 58, 52]
  @title_max_lines 3

  # The figure is composed into its own SQUARE box and placed in the upper
  # face. A focal drawing cover-fitted to 9:16 is a 19× blow-up of one corner —
  # the same reason the hero has a `figure_wide` rather than stretching the
  # square one.
  @figure_top 150

  # The square box the figure is COMPOSED at; the caller passes the same number.
  @figure_box 1080

  # The link is set at this size and MEASURED at it; see url_pill/5.
  @url_size 30
  @icon_size 128

  @doc """
  Render the poster.

  Assigns: `:title`, `:title_family`, `:kicker`, `:details` (list of lines),
  `:pulse`, `:url`, `:accent`, `:icon_spec`, `:frame`, `:ground`, `:figure`,
  `:display`, `:cover`, and – MEDIA-AUDIT U3 – `:qr` (the address the code
  opens; nil draws none) and `:width` / `:height` for a canvas other than the
  story frame (the printable flyer, A4 or US Letter).
  """
  def render(assigns) do
    w = assigns[:width] || @w
    h = assigns[:height] || @h
    budget = w - @px * 2
    title = to_string(assigns[:title] || "")
    family = assigns[:title_family] || "sans-serif"
    kicker = blank_to_nil(assigns[:kicker])
    details = (assigns[:details] || []) |> Enum.map(&blank_to_nil/1) |> Enum.reject(&is_nil/1)
    pulse = blank_to_nil(assigns[:pulse])
    url = blank_to_nil(assigns[:url])
    accent = Card.valid_hex(assigns[:accent]) || "#2E9BC9"
    icon_spec = assigns[:icon_spec]

    frame = assigns[:frame] || Autogenesis.Motif.Frame.photo()
    plate = frame[:panel] || frame[:base] || "#0B1220"
    # The FACE is the event's own ground; the PLATE is what the platform put
    # behind its own words. Frame.photo/0's base is the plate, so taking the
    # canvas fill from it painted every light-vibe event onto black - caught by
    # rendering, invisible to any assertion about the markup.
    base = Card.valid_hex(assigns[:base]) || frame[:base] || plate
    ink = frame[:ink] || Palette.ink_on(plate)
    ink_soft = frame[:ink_soft] || Palette.mix(ink, plate, 0.35)

    # An accent that will not read on the plate falls back to the softened ink.
    # A kicker nobody can see is worse than a kicker in grey — the card's own
    # rule, applied to the one surface where the plate is always dark.
    fact = if legible?(accent, plate), do: accent, else: ink_soft

    {size, lines} = fit_title(title, budget)
    lh = size * 1.06

    # ── the block, measured bottom-up ────────────────────────────────────────
    icon_h = if icon_spec, do: @icon_size + 46, else: 0
    kicker_h = if kicker, do: 62, else: 0
    title_h = length(lines) * lh
    details_h = length(details) * 52 + if(details == [], do: 0, else: 14)
    pulse_h = if pulse, do: 62, else: 0
    # THE CODE (MEDIA-AUDIT U3): a printed flyer's code is the thing people
    # use, so it is large; on a story frame it sits beside the link, smaller.
    qr = blank_to_nil(assigns[:qr])
    qr_size = if assigns[:print], do: 300, else: 216
    url_h = cond do
      qr -> qr_size + 40
      url -> 122
      true -> 0
    end

    content_h = icon_h + kicker_h + title_h + details_h + pulse_h + url_h
    plate_top = max(h - 104 - content_h - 56, round(h * 0.323))

    y = plate_top + 56

    {icon_markup, y} =
      if icon_spec do
        {Card.icon_markup(icon_spec, @px + div(@icon_size, 2), y + div(@icon_size, 2), @icon_size,
           family, {Card.mix(plate, ink, 0.12), fact}), y + icon_h}
      else
        {"", y}
      end

    {kicker_markup, y} =
      if kicker do
        {~s|<text x="#{@px}" y="#{round(y + 40)}" font-family="#{Card.esc(family)}" | <>
           ~s|font-weight="800" font-size="36" letter-spacing="4" fill="#{fact}">| <>
           ~s|#{Card.esc(String.upcase(kicker))}</text>|, y + kicker_h}
      else
        {"", y}
      end

    title_markup =
      lines
      |> Enum.with_index()
      |> Enum.map_join("\n  ", fn {line, i} ->
        ~s|<text x="#{@px}" y="#{round(y + (i + 0.82) * lh)}" font-family="#{Card.esc(family)}" | <>
          ~s|font-weight="bold" font-size="#{size}" fill="#{ink}">#{Card.esc(line)}</text>|
      end)

    y = y + title_h + if(details == [], do: 0, else: 14)

    details_markup =
      details
      |> Enum.with_index()
      |> Enum.map_join("\n  ", fn {line, i} ->
        ~s|<text x="#{@px}" y="#{round(y + i * 52 + 38)}" font-family="#{Card.esc(family)}" | <>
          ~s|font-size="38" fill="#{ink_soft}">#{Card.esc(line)}</text>|
      end)

    y = y + details_h

    {pulse_markup, y} =
      if pulse do
        {~s|<text x="#{@px}" y="#{round(y + 42)}" font-family="#{Card.esc(family)}" | <>
           ~s|font-weight="bold" font-size="40" fill="#{fact}">#{Card.esc(pulse)}</text>|,
         y + pulse_h}
      else
        {"", y}
      end

    url_markup =
      if qr,
        do: qr_row(qr, url, y, qr_size, accent, plate, ink_soft, family, budget),
        else: url_pill(url, y, accent, plate, family, budget)

    """
    <svg xmlns="http://www.w3.org/2000/svg" width="#{w}" height="#{h}" viewBox="0 0 #{w} #{h}">
      <defs>
        <linearGradient id="poplate" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stop-color="#{plate}" stop-opacity="0"/>
          <stop offset="1" stop-color="#{plate}" stop-opacity="1"/>
        </linearGradient>
      </defs>
      <rect width="#{w}" height="#{h}" fill="#{base}"/>
      #{Autogenesis.ShareCard.Svg.tinted(cover_markup(assigns[:cover], assigns[:cover_place], w, h), assigns[:cover_tint])}
      #{ground_markup(assigns[:ground])}
      #{figure_markup(assigns[:figure], plate_top, w)}
      #{display_markup(assigns[:display], family, plate_top, w)}
      <rect x="0" y="#{round(plate_top - 150)}" width="#{w}" height="150" fill="url(#poplate)"/>
      <rect x="0" y="#{round(plate_top)}" width="#{w}" height="#{round(h - plate_top)}" fill="#{plate}"/>
      #{icon_markup}
      #{kicker_markup}
      #{title_markup}
      #{details_markup}
      #{pulse_markup}
      #{url_markup}
      #{attribution_markup(assigns[:attribution], family, w)}
    </svg>
    """
  end

  # ── pieces ─────────────────────────────────────────────────────────────────

  # The link, drawn as a pill so it reads as the thing to type rather than as
  # another line of detail. It is the only call to action a story frame has.
  defp url_pill(nil, _y, _accent, _plate, _family, _budget), do: ""

  defp url_pill(url, y, accent, plate, family, budget), do: pill_at(url, @px, y, accent, plate, family, budget)

  # The pill at (x, y), no wider than `room`. A link too long for the room is
  # set smaller rather than run out of its pill (floor 20).
  defp pill_at(url, x, y, accent, plate, family, room) do
    text =
      url
      |> String.replace(~r{^https?://}, "")
      |> String.replace_suffix("/", "")
    fill = if legible?(accent, plate), do: accent, else: Palette.ink_on(plate)
    label = if legible?("#ffffff", fill), do: "#ffffff", else: Palette.ink_on(fill)
    # Measured at the size it is DRAWN at. The first version measured 24 and
    # drew 30, so a long link ran straight out of its pill.
    size = min(@url_size, max(20, trunc((room - 72) / max(String.length(text) * 0.58, 1))))
    w = min(round(String.length(text) * size * 0.58 + 72), room)

    ~s|<rect x="#{x}" y="#{round(y + 14)}" width="#{w}" height="76" rx="38" fill="#{fill}"/>| <>
      ~s|<text x="#{x + 38}" y="#{round(y + 52 + size * 0.36)}" font-family="#{Card.esc(family)}" | <>
      ~s|font-weight="bold" font-size="#{size}" fill="#{label}">#{Card.esc(text)}</text>|
  end

  # MEDIA-AUDIT U3 – the code on a light tile at the left, and beside it what
  # to do with it and the link to type. Both open the same address.
  defp qr_row(qr, url, y, qr_size, accent, plate, ink_soft, family, budget) do
    code = Autogenesis.QrCode.markup(qr, @px, y + 14, qr_size, radius: 18) || ""
    x = @px + qr_size + 36
    room = budget - qr_size - 36
    mid = y + 14 + qr_size / 2

    label =
      ~s|<text x="#{x}" y="#{round(mid - 30)}" font-family="#{Card.esc(family)}" | <>
        ~s|font-weight="bold" font-size="34" fill="#{ink_soft}">Scan to open</text>|

    code <> label <> if(url, do: pill_at(url, x, mid - 14, accent, plate, family, room), else: "")
  end

  defp ground_markup(m) when is_binary(m) and m != "", do: m
  defp ground_markup(_), do: ""

  # Placed and FITTED, never cover-fitted: the figure is composed square and
  # then scaled to whatever face is left above the plate.
  #
  # A fixed offset was the first version and rendering showed why it is wrong -
  # the plate's height depends on how much the event has to say, so an event
  # with a date, a place, a headline number and a link hid a third of its own
  # drawing under the words.
  defp figure_markup(m, plate_top, w) when is_binary(m) and m != "" do
    avail = max(plate_top - @figure_top - 40, 120)
    scale = min(1.0, avail / @figure_box)
    tx = (w - @figure_box * scale) / 2

    ~s|<g transform="translate(#{trim(tx)},#{@figure_top}) scale(#{trim(scale)})">#{m}</g>|
  end

  defp figure_markup(_, _, _), do: ""

  # THE PHOTO'S POINT (owner, Sep 27 2026) – placed by hand, as on the card.
  defp cover_markup({:image_cover, href}, %{} = place, cw, ch) when is_binary(href) do
    {x, y, w, h} = Autogenesis.CoverFocus.cover_rect(place, cw, ch)

    ~s|<image x="#{Float.round(x * 1.0, 2)}" y="#{Float.round(y * 1.0, 2)}" width="#{Float.round(w * 1.0, 2)}" | <>
      ~s|height="#{Float.round(h * 1.0, 2)}" href="#{Card.esc(href)}" preserveAspectRatio="none"/>|
  end

  defp cover_markup({:image_cover, href}, _, cw, ch) when is_binary(href) do
    ~s|<image x="0" y="0" width="#{cw}" height="#{ch}" href="#{Card.esc(href)}" | <>
      ~s|preserveAspectRatio="xMidYMid slice"/>|
  end

  defp cover_markup(_, _, _, _), do: ""

  # The provider's mark, from `Cover.mark_svg/2` — the poster only says WHERE.
  #
  # TOP RIGHT, and unlike the card this corner needs no arithmetic to defend:
  # `plate_top` is floored at 620, so the top third of a poster is ALWAYS the
  # picture, and a photo poster draws no display glyph over it (see
  # `SharePoster.visual/3`, which sets `display: nil` for a cover). Bigger than
  # the card's because the poster is, and a credit nobody can read is not one.
  defp attribution_markup(nil, _family, _w), do: ""

  defp attribution_markup(provider, family, w) do
    Autogenesis.Cover.mark_svg(provider, right: w - 40, y: 40, font: 24, family: family)
  end

  # The declared glyph, drawn by the platform over the artwork and always ABOVE
  # the plate — the poster's whole upper face is free, so unlike the card there
  # is no slot to solve for.
  defp display_markup(%{"text" => text} = display, family, plate_top, w)
       when is_binary(text) and text != "" do
    # ONE `<text>` PER LINE — SVG text does not break on a newline. Same shape
    # as the card's, and for the same reason.
    #
    # Casing comes from `Display.shown_lines/1` rather than a local helper: two
    # renderers casing the same string two ways is exactly what `MotifDisplay`
    # was written to prevent. That retired this module's own `cased/2`, whose
    # "lower" branch was already dead — `Display.parse/2` normalizes `case` to
    # upper or none, so nothing could ever reach it.
    lines = Display.shown_lines(display)
    count = max(length(lines), 1)
    free = plate_top - 120

    color = display["color"] || "#ffffff"
    size = round(Display.fit_size(lines, w * pct(display["size"], 26) / 100, w * 0.86, free * 0.6))
    x = round(w * pct(display["x"], 74) / 100)
    centre = round(free * pct(display["y"], 26) / 100)
    lead = size * Display.line_height()
    top = centre - (count - 1) * lead / 2
    rotate = pct(display["rotate"], 0)
    weight = if display["weight"] == "regular", do: "400", else: "800"

    body =
      lines
      |> Enum.with_index()
      |> Enum.map(fn {line, i} ->
        ~s|<text x="#{x}" y="#{round(top + i * lead + size * 0.34)}" | <>
          ~s|font-family="#{Card.esc(family)}" font-weight="#{weight}" | <>
          ~s|font-size="#{size}" fill="#{color}" text-anchor="middle" opacity="0.78">| <>
          ~s|#{Card.esc(line)}</text>|
      end)
      |> Enum.join()

    if rotate == 0.0,
      do: body,
      else: ~s|<g transform="rotate(#{trim(rotate)} #{x} #{centre})">#{body}</g>|
  end

  defp display_markup(_, _, _, _), do: ""

  # ── title fitting ──────────────────────────────────────────────────────────

  @doc """
  Pick the largest size at which the title fits in at most #{@title_max_lines}
  lines, and return `{size, lines}`.

  Its own fitter rather than the card's: the card wraps to two lines in a
  734px column, the poster to three in 904, and a poster title set at the
  card's ceiling reads as a caption.
  """
  def fit_title(title, budget \\ @budget) do
    words = title |> String.trim() |> String.split(~r/\s+/, trim: true)

    if words == [] do
      {hd(@title_sizes), [""]}
    else
      Enum.find_value(@title_sizes, fallback(words, budget), fn size ->
        lines = wrap(words, cap(size, budget))
        if length(lines) <= @title_max_lines, do: {size, lines}
      end)
    end
  end

  defp fallback(words, budget) do
    size = List.last(@title_sizes)
    c = cap(size, budget)
    all = wrap(words, c)
    kept = Enum.take(all, @title_max_lines)

    # DROPPED words get an ellipsis. The first version only ellipsized a line
    # that was itself too long, so a title that needed five lines simply lost
    # two of them and looked like a shorter title - caught by running the
    # guard, not by reading it.
    {size, ellipsize_last(kept, c, length(all) > @title_max_lines)}
  end

  defp cap(size, budget), do: max(1, trunc(budget / (@char_w * size)))

  defp wrap(words, c), do: do_wrap(words, c, [""]) |> Enum.reverse()

  defp do_wrap([], _c, lines), do: lines

  defp do_wrap([w | rest], c, [cur | done] = lines) do
    cond do
      cur == "" -> do_wrap(rest, c, [w | done])
      String.length(cur) + 1 + String.length(w) <= c -> do_wrap(rest, c, ["#{cur} #{w}" | done])
      true -> do_wrap(rest, c, [w | lines])
    end
  end

  defp ellipsize_last([], _c, _truncated?), do: [""]

  defp ellipsize_last(lines, c, truncated?) do
    {init, [last]} = Enum.split(lines, length(lines) - 1)
    over? = String.length(last) > c - 1

    trimmed =
      if truncated? or over? do
        last
        |> String.slice(0, max(c - 1, 1))
        |> String.trim_trailing()
        |> Kernel.<>("…")
      else
        last
      end

    init ++ [trimmed]
  end

  # ── small helpers ──────────────────────────────────────────────────────────

  # Applies Palette's public luminance primitive; the RULE about what may sit
  # behind the words lives in Frame, which is what chose the plate.
  defp legible?(color, background) do
    a = Palette.relative_luminance(color)
    b = Palette.relative_luminance(background)
    {hi, lo} = if a >= b, do: {a, b}, else: {b, a}
    (hi + 0.05) / (lo + 0.05) >= 3.0
  end

  defp pct(v, _default) when is_number(v), do: v / 1
  defp pct(_, default), do: default / 1

  defp trim(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 2)
  defp trim(n), do: to_string(n)

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(v) do
    s = to_string(v) |> String.trim()
    if s == "", do: nil, else: s
  end
end
