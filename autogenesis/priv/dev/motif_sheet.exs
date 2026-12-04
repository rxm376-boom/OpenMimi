# Contact sheet + lint for the vector motif bank.
#
#     mix run priv/dev/motif_sheet.exs [out.html] [id ...]
#     elixir priv/dev/motif_sheet.exs --specs terms.exs [out.html] [id ...]
#
# The first form is the normal one and reads the bank through `Bank.all/0`. The
# second exists because `Bank` decodes with Jason, which a bare `elixir` run has
# no way to load — `--specs` takes a file holding an Elixir list of the same
# maps, so the sheet can be produced (and this tool verified) outside mix.
#
# WHY THIS EXISTS. Eight motifs were authored in the first tranche and FOUR were
# wrong on the first contact sheet — every one of them invisible to code review
# and invisible to the validator, because none of them was invalid. They were
# wrong about what the drawing LOOKS LIKE once composed: a flower that reads as
# a medical cross, a sun clipped off the top of the card, marks that vanish at
# tile scale, and three entries with no figure at all.
#
# So the bank's real cost is not authoring, it is LOOKING — and at 150-300
# fragments the looking has to be one page per tranche, at every scale that
# matters, with the guides drawn on. That is this file.
#
# It renders through the REAL `Autogenesis.Motif`, never a reimplementation, so
# what is on this page is what ships. Two kinds of output:
#
#   * FLAGS, printed to stdout — the checks that can be made mechanically.
#   * The SHEET, which is the part that actually catches things.

# ── the module graph, standalone (no mix, no deps) ──────────────────────────
root = __DIR__ |> Path.join("../..") |> Path.expand()

# Order matters: bank.ex reads priv/motifs at COMPILE time and raises on an
# entry that does not parse, so it must load after everything parse/1 touches.
argv = System.argv()

{specs_file, argv} =
  case argv do
    ["--specs", file | rest] -> {file, rest}
    _ -> {nil, argv}
  end

# bank.ex reads priv/motifs at COMPILE time and raises on an entry that does not
# parse, so it loads last — and not at all when the caller brought its own list.
mods = ~w(motif/palette motif/validator motif/display motif/frame motif)
mods = if specs_file, do: mods, else: mods ++ ["motif/bank"]

for f <- mods do
  Code.require_file(Path.join(root, "lib/autogenesis/#{f}.ex"))
end

alias Autogenesis.Motif

# ── what the surfaces actually show of a figure box ─────────────────────────
#
# DERIVED, not remembered. `Motif.cover/5` is a cover-fit, so the box overflows
# the surface on one axis and the visible window is whatever is left. Anything a
# fragment draws outside this window is drawn on every render and seen on none —
# which is exactly how topo-ridge's sun survived review.
band = fn bw, bh, sw, sh ->
  scale = max(sw / bw, sh / bh)
  tx = (sw - bw * scale) / 2
  ty = (sh - bh * scale) / 2
  {Float.round(-tx / scale, 1), Float.round((sw - tx) / scale, 1),
   Float.round(-ty / scale, 1), Float.round((sh - ty) / scale, 1)}
end

{_, _, card_y0, card_y1} = band.(100, 100, 1200, 630)
{_, _, quiet_y0, quiet_y1} = band.(300, 100, 1200, 360)
{bold_x0, bold_x1, _, _} = band.(300, 100, 1200, 720)

IO.puts("")
IO.puts("VISIBLE BANDS, derived from Motif.cover/5:")
IO.puts("  card figure   y #{card_y0}..#{card_y1} of the 100-box")
IO.puts("  quiet hero    y #{quiet_y0}..#{quiet_y1} of the wide box")
IO.puts("  bold hero     x #{bold_x0}..#{bold_x1} of the 300-wide box")
IO.puts("")

# ── the mechanical flags ────────────────────────────────────────────────────
# `fill="ink"` on one element, with whatever fill-opacity that element declares.
ink_fill = ~r/<\w+[^>]*fill="ink"[^>]*>/
ink_opacity = ~r/fill-opacity="([\d.]+)"/

ink_fills = fn layer ->
  ink_fill
  |> Regex.scan(layer["svg"] || "")
  |> Enum.map(fn [el] ->
    case Regex.run(ink_opacity, el) do
      [_, o] -> String.to_float(o)
      _ -> 1.0
    end
  end)
end

flags = fn spec ->
  layers = spec["layers"] || []
  roles = Enum.map(layers, & &1["role"])
  svg = Enum.map_join(layers, "", & &1["svg"])

  {figure_layers, ground_layers} = Enum.split_with(layers, &(&1["role"] != "ground"))

  elements =
    Regex.scan(~r/<([a-zA-Z]+)/, svg) |> length()

  []
  # RULE 1, and it is the picker's geometry rather than a matter of style: the
  # tile IS a `:card` render, which draws ground+figure, so a ground-only entry
  # is a texture and four textures side by side is not a choice.
  |> then(fn f -> if "figure" in roles, do: f, else: ["NO FIGURE - unpickable" | f] end)
  |> then(fn f -> if "figure_wide" in roles, do: f, else: ["no figure_wide (hero falls back to the square one)" | f] end)
  # RULE 2, and the LAYER is the whole of it — running this over the first
  # tranche flagged 5 of 8 shipped entries until it was split, and a check that
  # fires on known-good work is a check people learn to scroll past.
  #
  # In a FIGURE, ink as a fill is the defect: the figure is blown up ~12x onto
  # the face of the card, where a grey shape reads as dirt rather than as
  # drawing. Ink for LINES is fine anywhere — a contour or a rule reads as
  # design.
  #
  # In the GROUND it is fine and every entry in the first tranche does it: the
  # tile sits behind the card's panel and is capped at 0.10 on the background,
  # so ink there is a neutral speck. Loud ink in a ground is still worth a look,
  # hence the softer note.
  |> then(fn f ->
    case Enum.flat_map(figure_layers, ink_fills) do
      [] -> f
      os -> ["ink used as a FILL in a figure (#{Enum.join(os, ", ")}) - reads as dirt at card scale; ink is for lines" | f]
    end
  end)
  |> then(fn f ->
    case Enum.filter(Enum.flat_map(ground_layers, ink_fills), &(&1 > 0.25)) do
      [] -> f
      os -> ["note: loud ink fill in the ground (#{Enum.join(os, ", ")}) - check it does not read as a scuff" | f]
    end
  end)
  |> then(fn f -> if elements > 240, do: ["#{elements} elements - over the validator's 240 cap" | f], else: f end)
  |> Enum.reverse()
end

# ── the sheet ───────────────────────────────────────────────────────────────
[out | wanted] =
  case argv do
    [] -> ["motif_sheet.html"]
    given -> given
  end

all =
  if specs_file do
    {list, _} = Code.eval_file(specs_file)
    list
  else
    Autogenesis.Motif.Bank.all()
  end

specs = Enum.filter(all, fn e -> wanted == [] or e["id"] in wanted end)

if specs == [], do: (IO.puts("no motifs matched"); System.halt(1))

# Neutral theme: the picker tile paints from DesignTokens.fallback, and the
# event's own theme does not exist while the wait screen is up.
theme = %{}
subs = Motif.Palette.resolve(theme)
surface = subs["surface"]

# Guides drawn IN box coordinates over the figure, so a clipped element is
# visible as a clipped element rather than as an absence.
guide = fn y0, y1 ->
  ~s|<rect x="0" y="0" width="100" height="#{y0}" fill="#ff2d55" fill-opacity="0.13"/>| <>
    ~s|<rect x="0" y="#{y1}" width="100" height="#{100 - y1}" fill="#ff2d55" fill-opacity="0.13"/>| <>
    ~s|<line x1="0" y1="#{y0}" x2="100" y2="#{y0}" stroke="#ff2d55" stroke-width="0.6" stroke-dasharray="3 2"/>| <>
    ~s|<line x1="0" y1="#{y1}" x2="100" y2="#{y1}" stroke="#ff2d55" stroke-width="0.6" stroke-dasharray="3 2"/>|
end

rows =
  Enum.map_join(specs, "\n", fn entry ->
    spec = entry["spec"] || entry
    id = spec["id"]
    tags = entry["tags"] || %{}
    fs = flags.(spec)

    card = Motif.render(spec, theme, :card, 1200, 630, spec["variant"]) || ""
    quiet = Motif.render(spec, theme, :hero, 1200, 360, spec["variant"]) || ""
    bold = Motif.render(spec, theme, :hero, 1200, 720, spec["variant"]) || ""
    bg = Motif.render(spec, theme, :background, 1200, 1200, spec["variant"]) || ""

    figure =
      case Enum.find(spec["layers"], &(&1["role"] == "figure")) do
        %{"svg" => f} ->
          ~s|<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg">| <>
            ~s|<rect width="100" height="100" fill="#{surface}"/>| <>
            Motif.paint(f, subs) <> guide.(card_y0, card_y1) <> "</svg>"

        _ ->
          ~s|<div class="none">no figure</div>|
      end

    flagmarkup =
      if fs == [],
        do: "",
        else: ~s|<ul class="flags">| <> Enum.map_join(fs, "", &"<li>#{&1}</li>") <> "</ul>"

    """
    <section>
      <h2>#{id} <span class="lang">#{tags["language"]}</span>
        <span class="arch">#{Enum.join(tags["archetypes"] || [], " · ")}</span></h2>
      <p class="kw">#{Enum.join(tags["keywords"] || [], ", ")}</p>
      #{flagmarkup}
      <div class="grid">
        <figure class="card"><div class="box" style="background:#{surface}">#{card}</div><figcaption>card 1200×630 — and the picker tile is this, at 122×72</figcaption></figure>
        <figure class="tile"><div class="box t" style="background:#{surface}">#{card}</div><figcaption>tile, real size</figcaption></figure>
        <figure class="fig"><div class="box">#{figure}</div><figcaption>figure box — pink is CLIPPED on the card</figcaption></figure>
        <figure class="hq"><div class="box" style="background:#{surface}">#{quiet}</div><figcaption>hero quiet 1200×360</figcaption></figure>
        <figure class="hb"><div class="box" style="background:#{surface}">#{bold}</div><figcaption>hero bold 1200×720</figcaption></figure>
        <figure class="bg"><div class="box" style="background:#{surface}">#{bg}</div><figcaption>background 1200×1200 @ 0.10 cap — faint is correct, ABSENT is not</figcaption></figure>
      </div>
    </section>
    """
  end)

page = """
<!doctype html><meta charset="utf-8"><title>motif contact sheet</title>
<style>
 body{margin:0;background:#f2f2f4;font:14px/1.5 system-ui;color:#111}
 header{padding:20px 28px;background:#fff;border-bottom:1px solid #ddd}
 header h1{margin:0;font-size:17px}
 header p{margin:4px 0 0;color:#666;font-size:12.5px}
 section{background:#fff;margin:16px 20px;padding:18px 22px 22px;border-radius:14px;
         box-shadow:0 1px 3px rgba(0,0,0,.09)}
 h2{margin:0 0 2px;font-size:16px}
 .lang{font-size:11.5px;font-weight:600;color:#fff;background:#4F46E5;
       padding:2px 7px;border-radius:20px;vertical-align:2px;margin-left:6px}
 .arch{font-size:12px;color:#888;font-weight:400;margin-left:6px}
 .kw{margin:0 0 12px;color:#777;font-size:12px}
 .flags{margin:0 0 14px;padding:10px 14px 10px 30px;background:#fff3f4;
        border:1px solid #ffd0d4;border-radius:8px;color:#b00020;font-size:12.5px}
 .grid{display:flex;flex-wrap:wrap;gap:14px;align-items:flex-start}
 figure{margin:0}
 figcaption{font-size:11px;color:#888;margin-top:5px;max-width:260px}
 .box{border-radius:8px;overflow:hidden;border:1px solid #e2e2e6}
 .box svg{display:block;width:100%;height:100%}
 .card .box{width:340px;aspect-ratio:1200/630}
 .tile .box{width:122px;height:72px}
 .fig .box{width:150px;height:150px}
 .hq .box{width:300px;aspect-ratio:1200/360}
 .hb .box{width:300px;aspect-ratio:1200/720}
 /* Bigger than it looks like it needs to be: the background is capped at 0.10,
    so at thumbnail size a tile that has gone wrong is indistinguishable from a
    tile that is simply quiet. This is the panel where grid-plot's marks
    vanished, so it has to be large enough to tell those two apart. */
 .bg .box{width:300px;height:300px}
 .none{width:150px;height:150px;display:flex;align-items:center;justify-content:center;
       color:#b00020;font-size:12px;background:#fff3f4}
</style>
<header>
  <h1>Motif contact sheet — #{length(specs)} entr#{if length(specs) == 1, do: "y", else: "ies"}</h1>
  <p>Rendered through Autogenesis.Motif, neutral theme. Pink on the figure box is
     what the card CLIPS (y #{card_y0}..#{card_y1} is what it shows).</p>
</header>
#{rows}
"""

File.write!(out, page)

IO.puts("FLAGS")

flagged =
  Enum.reduce(specs, 0, fn entry, acc ->
    spec = entry["spec"] || entry

    case flags.(spec) do
      [] ->
        acc

      fs ->
        IO.puts("  #{spec["id"]}")
        Enum.each(fs, &IO.puts("      #{&1}"))
        acc + 1
    end
  end)

if flagged == 0, do: IO.puts("  none")
IO.puts("")
IO.puts("wrote #{out} — #{length(specs)} entries, #{flagged} flagged. NOW LOOK AT IT.")
