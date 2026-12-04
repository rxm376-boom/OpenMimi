defmodule Autogenesis.Motif.Display do
  @moduledoc """
  The one glyph a motif is allowed to put on a surface — declared, never drawn.

  EVENT-IMAGE-PLAN §1. Held next to Partiful, the thing a Mimi event page was
  missing most was a picture with the joke in it: a giant `26` on a 26th
  birthday, an initial, one word. The motif could not draw that, and the reason
  was a rule we wrote ourselves — `Motif.Validator` rejects text content
  outright, so there is no route from a generated fragment to a letterform.

  That rule stays. Text inside the artwork bypasses the font pipeline, is
  invisible to `page_text`, is not translated by the locale system, is not
  accessible, and — the part that matters most here — stops being editable
  without a regeneration. So the display uses the pattern the rest of this
  codebase already uses everywhere: THE MODEL DECLARES, THE PLATFORM DRAWS.

      %{"text" => "26", "role" => "accent", "x" => 50, "y" => 44,
        "size" => 62, "rotate" => -4, "weight" => "black", "case" => "upper"}

  `x`/`y`/`size` are percentages of the surface, so one declaration composes at
  every size and on every crop. The platform renders the string with its own
  font stack — resvg with the event's own title face on the server, the same
  family through `GoogleFonts` on the client — and the fragment itself still
  contains no text at all.

  ## Who owns what

  The MODEL owns where it sits: position, size, rotation and which colour name
  it takes are composition, and composition belongs to the artwork.

  The HOST owns what it says. The string lives on the BUILD (`motif_display`),
  not in the spec, so typing `40th` over `26` is a write through a free-edit
  channel event — the same argument that made palette slots beat literal hex —
  and so the words survive swapping to a different look, which is the whole
  reason a host typed them.

  ## Never

  Do not "simplify" this by injecting the string into a fragment as `<text>`
  before validation, or by relaxing the validator to allow it. The moment a
  glyph lives inside the artwork, every guarantee above is gone and the
  validator has been defeated from the inside.
  """

  alias Autogenesis.Motif.Palette

  # ARTWORK-PLAN: a POSTER LINE, not a word and not a paragraph.
  #
  # This was twelve characters on one line, and the reasoning was that a
  # thirteenth is a sentence trying to get onto the artwork. That was right for
  # an ornament and wrong for the thing half of a good invite actually is: "DO I
  # LOOK LIKE I CARE" is twenty-one characters and it IS the design. So the cap
  # moved from "one word" to "three short lines", which is still nothing like a
  # paragraph — the event's own title is drawn by the platform already, in its
  # own place, at its own size, and this is not a second one.
  @max_lines 3
  @max_line 18
  @max_length 42

  # THE MODEL'S CAP, and it is ENFORCED, not advertised.
  #
  # `Generator`'s tool schema says 18 and a schema is advisory — the model can
  # exceed it and nothing bounces. Until `parse/2` held the same number this was
  # a gate with nothing behind it, which is the shape this codebase keeps paying
  # for. It is exactly `@max_line`, which gives the distinction a clean edge:
  # THE MODEL'S DISPLAY IS ALWAYS ONE LINE. It is decorating artwork with a word
  # or a number; three lines is a thing a HOST types over their own event.
  @max_declared @max_line

  # Line spacing, as a multiple of the font size. The ONE place it is written:
  # the card, the poster and the client all lay lines out at this lead, and a
  # renderer that spaced them differently would put the same words in different
  # places on two surfaces.
  @line_height 1.04

  # Average glyph advance as a fraction of the font size, uppercase, for the
  # heavy display faces this draws in.
  #
  # AN ESTIMATE ON PURPOSE: the SERVER renders through resvg, which offers no
  # text metrics before the fact, so predicting a line's width is the only way
  # to keep it inside the frame. The CLIENT does not use this — Flutter can
  # measure, so it measures.
  #
  # MEASURED, not guessed, and the first guess (0.62) was wrong: canvas
  # `measureText` over the real strings this draws, at 100px, across Montserrat
  # 800/900/900-italic, Archivo Black, Anton, Inter 900 and the system heavy
  # face. Montserrat 900 italic on "HOUSEWARMING" is 0.693; the worst realistic
  # string across every face is 0.794. Rounded UP to 0.80, because a display
  # that comes out slightly small is a cost and one running off both edges of
  # the share card is a defect — which is exactly what a contact sheet showed
  # 0.62 doing, twice, the second time after I had already "fixed" the width.
  #
  # A pathological all-caps string of wide letters can still exceed it (WWWW…
  # measures 1.0-1.1); the 0.86-0.90 margin each renderer puts on its own box
  # is what absorbs that.
  @advance 0.80

  # The share of the surface's height a whole block of lines may occupy.
  #
  # THE MODEL OWNS PLACEMENT AND THE HOST OWNS THE WORDS, so a host adding a
  # second line must not push the artwork's composition off the frame. `size`
  # stays what the model declared — the per-line height — and the platform
  # shrinks it only as far as fitting the block requires. One line is therefore
  # PIXEL-IDENTICAL to what this drew before multi-line existed, which is the
  # rule every change to this pipeline has followed: nothing moves until
  # somebody asks for it.
  @block_cap 90.0
  @weights ~w(black bold)
  @cases ~w(upper none)

  @default %{
    "role" => "accent",
    "x" => 50.0,
    "y" => 48.0,
    "size" => 54.0,
    "rotate" => -3.0,
    "weight" => "black",
    "case" => "upper"
  }

  # THE HOST'S OWN SETTING OF THEIR WORDS (Journey 19, Oct 2 2026: "Since
  # 2019" landed giant and slanted across the wave, with no size, place or
  # tilt to choose). The model still composes a display it DECLARED; a host
  # who picks a size, a place or a tilt overrides that one part, and host's
  # words on a drawing that declared none start as a CAPTION – small, straight,
  # low – not a stamp across the middle. Sizes are percentages of the
  # surface's height, like the model's own.
  @style_sizes %{"s" => 16.0, "m" => 28.0, "l" => 54.0}
  @style_places %{"top" => 18.0, "middle" => 48.0, "bottom" => 82.0}
  @style_tilts ~w(straight slanted)

  @host_default %{
    "role" => "accent",
    "x" => 50.0,
    "y" => 82.0,
    "size" => 18.0,
    "rotate" => 0.0,
    "weight" => "black",
    "case" => "upper"
  }

  @doc "The sizes, places and tilts a host may set (for the channel's checks and the app)."
  def style_options, do: %{"size" => Map.keys(@style_sizes), "place" => Map.keys(@style_places), "tilt" => @style_tilts}

  @doc """
  A host's style map, cleaned: only the known keys with known values. `%{}`
  is "nothing chosen" – the artwork's own composition, or the caption.
  """
  def sanitize_style(raw) when is_map(raw) do
    for {k, allowed} <- [{"size", Map.keys(@style_sizes)}, {"place", Map.keys(@style_places)}, {"tilt", @style_tilts}],
        v <- [raw[k]],
        v in allowed,
        into: %{},
        do: {k, v}
  end

  def sanitize_style(_), do: %{}

  @doc "The hard cap on a display string, in graphemes, across every line."
  def max_length, do: @max_length

  @doc "The most lines a display may wrap to."
  def max_lines, do: @max_lines

  @doc "The most graphemes on one line."
  def max_line, do: @max_line

  @doc """
  The cap the MODEL is held to, which is tighter than the host's.

  A host typing over their own event can have three lines; a generated
  declaration should still be an ornament, because the model is composing
  artwork rather than writing the invite. Read by `Generator`'s tool schema.
  """
  def max_declared_length, do: @max_declared

  @doc """
  The composition a host's own words get when the artwork declared none.

  A host can type into the display field on any motif, including one the model
  never thought to put a word on — so there has to be a placement for it, and
  a centred one is the safe answer at every crop.
  """
  def default, do: @default

  @doc """
  Normalize a raw `display` block against the motif's own declared palette.

  Returns a display map or nil. Nil is not an error: a display is ornament, and
  a malformed one drops away leaving the artwork exactly as it is.
  """
  def parse(raw, own_palette) when is_map(raw) do
    names = Palette.roles() ++ Map.keys(own_palette || %{})

    # The MODEL's cap. A host's words come through `resolve/2` instead and get
    # the longer one.
    case text(raw["text"], @max_declared) do
      {:ok, text} ->
        %{
          "text" => text,
          "role" => pick(raw["role"], names, @default["role"]),
          "x" => num(raw["x"], @default["x"], 0.0, 100.0),
          "y" => num(raw["y"], @default["y"], 0.0, 100.0),
          # A size is a percentage of the surface's HEIGHT. Below 8 it is not
          # ornament any more, it is a detail nobody can read; above 100 it
          # simply leaves the frame.
          "size" => num(raw["size"], @default["size"], 8.0, 100.0),
          "rotate" => num(raw["rotate"], @default["rotate"], -30.0, 30.0),
          "weight" => pick(raw["weight"], @weights, @default["weight"]),
          "case" => pick(raw["case"], @cases, @default["case"])
        }

      :error ->
        nil
    end
  end

  def parse(_, _), do: nil

  @doc """
  A host's typed string, on its way to `builds.motif_display`.

  Three answers, and the difference between the last two is the whole point of
  storing it on the build: `{:ok, text}` sets it, `:clear` is a host emptying
  the field (which must SILENCE a display the model declared, not fall back to
  it), and `:error` is a string that cannot be drawn.
  """
  def sanitize(nil), do: :clear

  def sanitize(raw) when is_binary(raw) do
    case text(raw, @max_length) do
      {:ok, text} -> {:ok, text}
      :error -> if String.trim(raw) == "", do: :clear, else: :error
    end
  end

  def sanitize(_), do: :error

  @doc """
  Resolve what this event actually draws: the artwork's composition, carrying
  the host's words when they have typed any.

  `declared` is the spec's own display (or nil); `host` is `builds.motif_display`
  (nil when untouched, "" when cleared).
  """
  def resolve(declared, host, style \\ nil) do
    style = sanitize_style(style)

    case sanitize_stored(host) do
      :untouched -> declared |> styled(style) |> fit()
      :cleared -> nil
      {:ok, text} -> (declared || @host_default) |> Map.put("text", text) |> styled(style) |> fit()
    end
  end

  # The host's choices laid over a composition, one part at a time. A place
  # centres the words across; a straight tilt is 0, a slanted one the model's
  # own angle or a small default.
  defp styled(nil, _), do: nil
  defp styled(display, style) when map_size(style) == 0, do: display

  defp styled(display, style) do
    display
    |> then(fn d -> if s = @style_sizes[style["size"]], do: Map.put(d, "size", s), else: d end)
    |> then(fn d -> if y = @style_places[style["place"]], do: Map.merge(d, %{"y" => y, "x" => 50.0}), else: d end)
    |> then(fn d ->
      case style["tilt"] do
        "straight" -> Map.put(d, "rotate", 0.0)
        "slanted" -> Map.put(d, "rotate", if(num(d["rotate"], 0.0, -30.0, 30.0) == 0.0, do: -4.0, else: d["rotate"]))
        _ -> d
      end
    end)
  end

  # Wrap the words and shrink the block to fit, in one place.
  #
  # DELIBERATELY NOT IN `parse/2`: what parse returns is STORED in the motif
  # column, and the host's words arrive later and change the line count. Fitting
  # at parse time would bake a size against the model's own string and then be
  # wrong for every host who typed over it — and re-fitting an already-fitted
  # size is how a display that went from three lines back to one would never get
  # its height back.
  defp fit(nil), do: nil

  defp fit(display) when is_map(display) do
    case wrap(display["text"]) do
      [] ->
        nil

      lines ->
        declared = num(display["size"], @default["size"], 8.0, 100.0)

        display
        |> Map.put("lines", lines)
        |> Map.put("size", fit_size(lines, declared, :infinity, @block_cap))
    end
  end

  defp fit(_), do: nil

  defp sanitize_stored(nil), do: :untouched

  defp sanitize_stored(host) when is_binary(host) do
    case text(host, @max_length) do
      {:ok, text} -> {:ok, text}
      :error -> :cleared
    end
  end

  defp sanitize_stored(_), do: :untouched

  @doc """
  The concrete colour this display draws in, given a substitution map.

  A display carries a NAME like everything else in a motif — a role or one of
  the artwork's own slots — so it goes through the same substitution the
  artwork does. A name that resolves to nothing falls back to the caller's ink
  rather than being drawn in the literal word "accent", which every renderer
  paints black.
  """
  def color(display, substitutions, fallback) when is_map(display) and is_map(substitutions) do
    Map.get(substitutions, display["role"]) || fallback
  end

  def color(_, _, fallback), do: fallback

  @doc "The string as it is drawn, with the declared casing applied."
  def shown(%{"text" => text} = display) do
    if display["case"] == "upper", do: String.upcase(text), else: text
  end

  def shown(_), do: ""

  @doc """
  The lines as they are drawn, cased.

  A sibling of `shown/1` rather than something each renderer derives: SVG
  `<text>` does not break on a newline, so the server draws one element per
  line, and the client draws one `Text` — two renderers splitting the same
  string two ways is how a word ends up in two places on two surfaces, which is
  the thing `MotifDisplay` was written to prevent in the first place.
  """
  def shown_lines(%{"lines" => lines} = display) when is_list(lines) do
    Enum.map(lines, fn line ->
      if display["case"] == "upper", do: String.upcase(line), else: line
    end)
  end

  # A display that never went through `resolve/2` (an old stored spec read
  # directly, a test fixture) still answers, rather than drawing nothing.
  def shown_lines(%{"text" => _} = display), do: shown_lines(Map.put(display, "lines", wrap(display["text"])))

  def shown_lines(_), do: []

  @doc "Line spacing as a multiple of the font size, for every renderer."
  def line_height, do: @line_height

  @doc """
  The per-line font size that fits `lines` into a `box_w` x `box_h` box without
  ever exceeding `declared`.

  Three constraints and the smallest wins: what the model asked for, the height
  of the box, and — the one that was missing until a contact sheet showed a
  twelve-letter word hanging off both edges of a share card — the WIDTH of the
  longest line.

  Units are the caller's own: pass pixels and get pixels back. It never
  enlarges, so a small declared size stays small.
  """
  def fit_size(lines, declared, box_w, box_h) when is_list(lines) do
    count = max(length(lines), 1)

    longest =
      case Enum.map(lines, &String.length/1) do
        [] -> 1
        lengths -> max(Enum.max(lengths), 1)
      end

    by_height = box_h / ((count - 1) * @line_height + 1)

    # `:infinity` is the surface-agnostic caller — `resolve/2`, whose `size` is a
    # percentage of height and which has no idea what shape the surface is. Only
    # a renderer knows its own width, so only a renderer constrains on it.
    by_width =
      if box_w == :infinity, do: declared, else: box_w / (longest * @advance)

    declared |> min(by_height) |> min(by_width) |> max(1.0)
  end

  def fit_size(_, declared, _, _), do: declared

  @doc """
  A host's words, broken into at most `max_lines/0` lines of at most
  `max_line/0` graphemes.

  An explicit newline is honoured — a host who typed their own break meant it.
  Everything else is wrapped on WORD boundaries to a BALANCED target width,
  because greedily filling to the maximum gives "I'M TURNING TWENTY" over
  "EIGHT", and a widow reads as a mistake rather than as a line break.
  """
  def wrap(text) when is_binary(text) do
    text
    |> String.split("\n")
    |> Enum.flat_map(&wrap_one/1)
    |> Enum.take(@max_lines)
  end

  def wrap(_), do: []

  defp wrap_one(chunk) do
    chunk = chunk |> String.replace(~r/\s+/u, " ") |> String.trim()

    cond do
      chunk == "" -> []
      String.length(chunk) <= @max_line -> [chunk]
      true -> chunk |> String.split(" ", trim: true) |> greedy(target(chunk)) |> Enum.map(&clip/1)
    end
  end

  # How wide each line should aim to be: the shortest width that still fits the
  # whole string in the fewest lines it can occupy. Aiming at @max_line instead
  # is what produces the widow.
  defp target(chunk) do
    len = String.length(chunk)
    lines = min(@max_lines, max(1, ceil(len / @max_line)))
    max(1, ceil(len / lines))
  end

  defp greedy(words, target) do
    words
    |> Enum.reduce([], fn word, acc ->
      case acc do
        [] ->
          [word]

        [current | rest] ->
          joined = current <> " " <> word
          if String.length(joined) <= target, do: [joined | rest], else: [word, current | rest]
      end
    end)
    |> Enum.reverse()
  end

  # A single word longer than a line cannot be broken anywhere sensible, so it
  # is cut. It could not have fitted whole at any size the block cap allows.
  defp clip(line), do: String.slice(line, 0, @max_line)

  # ── helpers ───────────────────────────────────────────────────────────────

  # Control characters are a way to make a renderer do something unintended, and
  # they still go. A NEWLINE no longer does: it is now a host's own line break,
  # which `wrap/1` honours. Everything else stays as they typed it — this is
  # their own word about their own event.
  defp text(raw, max) when is_binary(raw) and is_integer(max) do
    cleaned =
      raw
      |> String.replace(~r/[\x00-\x09\x0b-\x1f\x7f]/u, "")
      |> String.trim()

    cond do
      cleaned == "" -> :error
      String.length(cleaned) > max -> {:ok, String.slice(cleaned, 0, max)}
      true -> {:ok, cleaned}
    end
  end

  defp text(_, _), do: :error

  defp pick(v, allowed, fallback) do
    v = if is_binary(v), do: v, else: nil
    if v in allowed, do: v, else: fallback
  end

  defp num(v, default, lo, hi) do
    v
    |> to_number(default)
    |> max(lo)
    |> min(hi)
  end

  defp to_number(v, _default) when is_number(v), do: v / 1

  defp to_number(v, default) when is_binary(v) do
    case Float.parse(v) do
      {f, _} -> f
      :error -> default
    end
  end

  defp to_number(_, default), do: default
end
