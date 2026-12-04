defmodule Autogenesis.Motif do
  @moduledoc """
  The event's generated visual identity: one small spec, four surfaces, three
  jobs.

  A motif is a PROPERTY OF THE EVENT, not a block on the page. It is never a
  node in the AST — the platform draws it, as the event page's background, as
  the hero band above the title, on the share card and in the invite email. That
  is what keeps the doctrine intact: nothing generated ever enters the tree, so
  audience resolution, `Shape.tidy`, `PagePhase` and `StructuralEdit` have
  nothing new to reason about, and `page_text`, the locale system,
  accessibility and search are untouched.

  ## The spec

      %{
        "v" => 3,
        "id" => "<stable id>",
        "vibe" => "<vibe id the same pass chose>",
        "variant" => "subject",
        "display" => %{"text" => "26", "role" => "accent", "x" => 50, "y" => 44,
                       "size" => 62, "rotate" => -4},
        "layers" => [
          %{"role" => "ground", "kind" => "tile",  "box" => %{"w" => 160, "h" => 160},
            "weight" => 0.06, "svg" => "<g>…</g>"},
          %{"role" => "figure", "kind" => "scale", "box" => %{"w" => 100, "h" => 100},
            "weight" => 1.0, "anchor" => "corner", "svg" => "<g>…</g>"},
          %{"role" => "figure_wide", "kind" => "scale", "box" => %{"w" => 300, "h" => 100},
            "weight" => 1.0, "anchor" => "center", "svg" => "<g>…</g>"}
        ]
      }

  `ground` is required; everything else is optional. `box` is the coordinate
  space the fragment was drawn in — for a `tile` it is the repeat size, for a
  `scale` it is the artwork's own frame, cover-fitted into the surface.

  ## Three jobs, not four surfaces

  A tile needs no per-surface composition: it repeats, so it fits every crop by
  construction. A FOCAL drawing does not — one figure cannot compose well into
  both a 10:3 hero band and a 1200×630 poster, and cover-fitting the same
  fragment into both throws most of one of them away. So the figure, and only
  the figure, is drawn twice: `figure` for the card and the email, `figure_wide`
  for the hero. That is EVENT-IMAGE-PLAN §2's "three jobs" at the one place
  where the job actually changes the drawing.

  ## The variant, and the one glyph

  `variant` is how loud the event is: `ground` (quiet, and what every event
  that never asks still gets), `subject` (a hero with real height and the figure
  at full strength) or `none`. The model SUGGESTS one and the host's own choice
  on the build outranks it — see `variant_for/1`.

  `display` is the one string the platform will draw over the artwork, declared
  by the model and never present in a fragment. See
  `Autogenesis.Motif.Display`.

  ## No literal colors, ever — but not only theme colors

  Every fill and stroke in a fragment is a NAME, never a literal: either a ROLE
  (`Motif.Palette.roles/0`), which resolves from the event's theme, or a SLOT
  (`Motif.Palette.slots/0`), which resolves from the motif's OWN declared
  palette.

  Roles alone were not enough. Two accents and a surface family cannot make a
  rainbow, a pride flag, a holiday's red and green, or any palette a host asked
  for by name — and none of those should follow a theme swap, because the
  specific colors ARE the subject. Slots carry that, and because they are still
  NAMES the platform keeps everything the ban on literals was for: substitution
  stays total, and each color is a thing a host can edit with a color well
  rather than a regenerate.

  `svg_for/4` composes with those names still in place and `paint/2` substitutes
  them at the very end. That split is deliberate:

    * the SERVER paints with `Motif.Palette` for the surfaces it renders itself
      (share card, email header);
    * the CLIENT is handed the composed, unpainted SVG and paints it from
      `DesignTokens`, which is authoritative for the event page.

  So composition logic exists once, and each side resolves colors the way the
  rest of its own surface is colored. A theme swap re-paints; it never
  regenerates.

  ## Loudness is the platform's call, not the model's

  Each layer carries a `weight`, and `svg_for/3` CLAMPS it per surface. A model
  that asks for full strength on the background gets the background's cap, not
  an unreadable event. The background and the hero are the same motif at
  different loudness, which is why they cannot clash with each other; both paint
  from the theme, which is why neither can clash with the page.
  """

  alias Autogenesis.Motif.{Display, Frame, Palette, Validator}

  require Logger

  @version 3

  # surface → the roles it includes. The hero prefers `figure_wide` and falls
  # back to `figure`; the card and the email never draw the wide one, because a
  # composition built for a 10:3 band is the wrong crop for a 1200×630 poster
  # and cover-fitting it there throws away most of the drawing.
  @surface_roles %{
    background: ~w(ground),
    hero: ~w(ground figure_wide figure),
    card: ~w(ground figure),
    email: ~w(ground figure),
    # THE POSTER (1080x1920) composes its artwork in TWO placed pieces rather
    # than one cover-fit, which is why it is two surfaces and not one. The
    # ground fills the whole face; the figure is composed into its own SQUARE
    # box that the poster then translates into the upper half. Cover-fitting a
    # square figure to 9:16 magnifies one corner ~19x - the same reason the
    # hero carries a `figure_wide` instead of stretching the square one.
    poster_ground: ~w(ground),
    poster_figure: ~w(figure),
    # MOTION-PLAN §11 — the EFFECT: the figure on its own, at full weight, in
    # its own square box. This is the one surface that is not part of a
    # composition; the client draws several copies of it moving across the page.
    # `figure` and never `figure_wide`, because a 3:1 composition tumbling end
    # over end is a banner, not an object.
    effect: ~w(figure),
    # THE BANNER'S FIGURE ON ITS OWN (owner, Sep 27 2026), each at its own
    # proportions – see `hero_figures/2`.
    hero_wide: ~w(figure_wide),
    hero_square: ~w(figure)
  }

  # The clamps that do not depend on how loud the event asked to be. The
  # background is 0.10 in every variant on purpose: body text sits on it, and
  # no variant may make the page harder to read.
  @caps %{
    background: %{"ground" => 0.10},
    card: %{"ground" => 1.0, "figure" => 1.0},
    email: %{"ground" => 1.0, "figure" => 1.0},
    # A poster is looked at rather than read over, so nothing is clamped: the
    # platform's own words sit on an opaque plate, not on the artwork.
    poster_ground: %{"ground" => 1.0},
    poster_figure: %{"figure" => 1.0},
    # MEASURED, not chosen, and the comment that stood here was wrong: it said
    # an effect object "is drawn where no text is". It is not. The sprite drifts
    # across the whole viewport and the event's body copy sits DIRECTLY on the
    # page ground, so an object passing under a line of text replaces the
    # surface that line is read against. At full weight that takes body text
    # from 17.2:1 to as low as 1.38:1 (gallery-white, whose accent sits near the
    # ink's own lightness) — unreadable, and it was true of the four motifs that
    # moved before it was true of forty-two.
    #
    # The number is the tightest vibe's own answer: stepping the blend per vibe,
    # luxe-noir stops clearing AA body text (4.5:1) above 0.47 on `accent`, and
    # every other vibe allows more. So 0.45, with the margin on the safe side.
    # An object is still plainly an object at that weight — checked by looking,
    # not by arguing.
    effect: %{"figure" => 0.45}
  }

  # The hero is the one surface the variant moves.
  @hero_caps %{
    "ground" => %{"ground" => 0.40, "figure" => 0.75, "figure_wide" => 0.75},
    "subject" => %{"ground" => 0.85, "figure" => 1.0, "figure_wide" => 1.0}
  }

  # variant → {composed width, composed height, drawn height in logical px}.
  #
  # ONE table, read by the serializer (which composes) and sent to the client
  # (which draws), because a composition whose proportions disagree with the
  # box it is drawn into is cropped by BoxFit and nobody can see why.
  @hero_geometry %{
    "ground" => {1200, 360, 132},
    "subject" => {1200, 720, 240},
    # A picture is the tallest: it is a picture, and the whole reason a host
    # chose one is to be looked at (EVENT-PAGE-PLAN §2 – 300 where the device
    # has the room; the client gives way on a short screen before the answer
    # buttons do, render_layout `_fitArtLead`).
    "photo" => {1200, 900, 300}
  }

  # Where a stored motif came from. A "template" motif is the SAFETY NET — the
  # artwork a routed exemplar carries, written when generation gave up — and it
  # is marked so it can be replaced by a real one later. A "model" motif is the
  # event's own and is never overwritten automatically.
  # "bank" is the curated artwork of ARTWORK-PLAN §1 — a real answer, not a
  # stand-in, which is why `from_template?/1` below still checks for "template"
  # specifically and `MotifRunner.skip?/2` treats a bank motif as artwork the
  # event HAS. What it marks is that the drawing is SHARED: two events can wear
  # it, and the palette, the frame and the display string are what tell them
  # apart.
  @sources ~w(model template bank)
  @default_source "model"

  # COVER HEIGHT (owner, Sep 22 2026) — how tall the host's own PHOTO is drawn,
  # in three named steps. The photo only, and that is the whole reason this is
  # safe: a photo is cropped to its box (BoxFit.cover), so any height is a real
  # height, while the generated artwork is COMPOSED at its variant's
  # proportions (the table above) and a height chosen apart from them would
  # crop the drawing. "medium" is the 300 every photo has been drawn at, so an
  # event that never chose is drawn exactly as before. On a short device the
  # client still gives the picture up before the answer buttons
  # (render_layout `_fitArtLead`), so "tall" is tall where there is room.
  # "square" (owner, Sep 28 2026 – MEDIA-AUDIT V3): most photos people add
  # are portrait, and at 3:2 a face and a cake still lose their tops. Square
  # keeps them whole; on a wide screen it sits BESIDE the title instead of
  # spanning the page (render_layout `_squareBeside`).
  @cover_heights [{"short", 200}, {"medium", 300}, {"tall", 420}, {"square", 420}]
  @default_cover_height "medium"

  # ONE SHAPE FOR THE PHOTO, EVERYWHERE (owner, Sep 27 2026: "why is it not
  # consistent" – the same photo was a whole picture on the home card, the
  # middle band on the opening screen and a sliver of bars on the event page,
  # because each surface cropped it to its own box). The host's height step is
  # now the photo's SHAPE, and every surface draws it at that shape: the
  # event's banner, the opening screen and the home's cards. Width / height.
  @cover_aspects %{"short" => 3.0, "medium" => 2.0, "tall" => 1.5, "square" => 1.0}

  @default_variant "ground"
  @variants ~w(ground subject photo none)
  @model_variants ~w(ground subject)

  @roles_ordered ~w(ground figure figure_wide)
  @max_layers 3
  @kinds ~w(tile scale)
  @anchors ~w(corner edge center)

  @doc "The surfaces a motif can be drawn on."
  def surfaces, do: Map.keys(@surface_roles)

  @doc """
  The loudness variants an event can be in.

  `ground` is the quiet texture this pipeline shipped with and stays the answer
  for an event that never asks – so nothing about an existing event changes
  until somebody chooses. `subject` gives the hero real height and lets the
  focal figure run at full strength. `photo` hands the hero and the card to the
  host's own picture (EVENT-IMAGE-PLAN §4) and drops the generated artwork back
  to the quiet page ground behind it. `none` is a host who wants plain.

  A model may only suggest the first two: neither "no artwork" nor "use my
  photo" is a thing to generate, they are things to ask for.
  """
  def variants, do: @variants

  @doc "The heights a host's own photo may be drawn at, shortest first."
  def cover_heights, do: Enum.map(@cover_heights, &elem(&1, 0))

  @doc """
  The step this event's photo is DRAWN at: the host's choice, else the step
  nearest the photo's own shape (`cover_ratio`, owner Sep 28 2026), else
  `"medium"`.
  """
  def cover_height_for(build) do
    case cover_height_choice(build) do
      "auto" -> nearest_step(Map.get(build || %{}, :cover_ratio))
      chosen -> chosen
    end
  end

  @doc """
  What the HOST chose: a step, or `"auto"` – they never chose, or handed it
  back – which follows the photo's own shape.
  """
  def cover_height_choice(build) do
    case Map.get(build || %{}, :cover_height) do
      h when is_binary(h) -> if h in cover_heights(), do: h, else: "auto"
      _ -> "auto"
    end
  end

  # THE PHOTO'S OWN SHAPE, as near as the steps allow: the step whose shape is
  # closest on a log scale, so a 3:4 portrait is square, 4:3 and 3:2 are tall,
  # 16:9 is medium and a panorama short. Unknown is the 2:1 every photo was.
  @doc false
  def nearest_step(ratio) when is_number(ratio) and ratio > 0 do
    @cover_aspects
    |> Enum.min_by(fn {_step, aspect} -> abs(:math.log(ratio / aspect)) end)
    |> elem(0)
  end

  def nearest_step(_), do: @default_cover_height

  @doc """
  The shape the event's photo is drawn at on every surface (width / height):
  short 3:1, medium 2:1, tall 3:2, square 1:1 – the host's step, or the one
  nearest the photo when they have not chosen.
  """
  def cover_aspect(build), do: Map.fetch!(@cover_aspects, cover_height_for(build))

  defp cover_drawn(build) do
    step = cover_height_for(build)
    Enum.find_value(@cover_heights, 300, fn {k, px} -> if k == step, do: px end)
  end

  @doc false
  def model_variants, do: @model_variants

  @doc "The variant an event that has never chosen one is drawn in."
  def default_variant, do: @default_variant

  @doc """
  The variant this event is actually drawn in: the host's choice, else the one
  the model suggested with the artwork, else quiet.

  Resolved at READ time rather than written at generation, which is what keeps
  the two answers from drifting – a host who picks `ground` on a motif that
  suggested `subject` keeps `ground` through a regenerate, and an event created
  before any of this existed has neither and is pixel-identical to yesterday.
  """
  def variant_for(build) when is_map(build) do
    host = Map.get(build, :motif_variant)

    cond do
      # A picture the host has since removed must not leave the event with an
      # empty hero. The choice stays stored — putting the picture back restores
      # it — but what is DRAWN falls back to the artwork.
      host == "photo" and not is_nil(cover_for(build)) -> "photo"
      host == "photo" -> unchosen_variant(build)
      is_binary(host) and host in @variants -> host
      true -> unchosen_variant(build)
    end
  end

  def variant_for(_), do: @default_variant

  # BOLD BY DEFAULT FOR A PARTY (owner, Sep 28 2026 – MEDIA-AUDIT V1). Every
  # event used to open Quiet – a small band and a faint texture – so a
  # birthday made in Mimi read like a notice until the host found Look ›
  # Artwork and turned it up; Luma and Partiful open on a big poster. The
  # occasions people dress up for (a gathering, a day-of event) now open Bold,
  # the drawing's figure drifting across the page; a weekly rota, a trip plan
  # and a vote keep the drawing's own suggestion, which is quiet unless it
  # says otherwise. Only ever the answer when the HOST has not chosen, and
  # only with a drawing to be bold with.
  @bold_archetypes ~w(gathering day_of)

  defp unchosen_variant(build) do
    motif = Map.get(build, :motif)

    if is_map(motif) and map_size(motif) > 0 and Autogenesis.Archetype.for_build(build) in @bold_archetypes,
      do: "subject",
      else: suggested_variant(motif)
  rescue
    _ -> suggested_variant(Map.get(build, :motif))
  end

  @doc """
  The event's own picture, or nil. Blank is nil — a cleared field is no picture,
  not a picture with no address.
  """
  def cover_for(build) when is_map(build) do
    case Map.get(build, :cover_image) do
      # Sharp on a wide screen (`Cover.sharp/1`) – every surface reads the
      # cover through here.
      url when is_binary(url) -> if String.trim(url) == "", do: nil, else: url |> String.trim() |> Autogenesis.Cover.sharp()
      _ -> nil
    end
  end

  def cover_for(_), do: nil

  @doc """
  Everything the client needs to draw the top of the event that is not the
  artwork itself: which variant is in force, how tall the band is, and the
  host's picture when there is one.

  Sent as ONE block on the build rather than inside the motif map, because an
  event can have a picture and no motif at all — and because the variant is a
  fact about the EVENT, so there should be exactly one place it comes from.
  """
  def artwork(build) do
    variant = variant_for(build)
    {_w, _h, drawn} = hero_geometry(variant)

    %{
      "variant" => variant,
      "hero_height" => if(variant == "photo", do: cover_drawn(build), else: drawn),
      # What the host chose ("auto" follows the photo) – the Look sheet lights
      # it; `cover_aspect` below is the shape that follows from it.
      "cover_height" => cover_height_choice(build),
      "cover_image" => if(variant == "photo", do: cover_for(build), else: nil),
      # The photo's one shape (`cover_aspect/1`); `hero_height` stays for an
      # app from before it.
      "cover_aspect" => cover_aspect(build),
      # The point every crop of it keeps (`Autogenesis.CoverFocus`), and who
      # chose it – nil is the centre.
      "cover_focus" => if(variant == "photo", do: Autogenesis.CoverFocus.for_build(build)),
      "cover_focus_by" => if(variant == "photo", do: Autogenesis.CoverFocus.set_by(build)),
      # Who took a stock photo (MEDIA-AUDIT U6): the banner names them small,
      # the way GIPHY's mark sits on a GIF.
      "cover_credit" => if(variant == "photo", do: cover_credit(build)),
      # Light or dark, read off the picture (COVER-PLAN §3): the page takes it
      # when the host has not chosen Light or Dark themselves. nil until a
      # host's app has read this cover.
      "cover_tone" => Autogenesis.CoverTone.tone_for(build)
    }
  end

  defp cover_credit(build) do
    case Map.get(build, :cover_credit) do
      %{"name" => name} = c when is_binary(name) and name != "" -> %{"name" => name, "provider" => c["provider"]}
      _ -> nil
    end
  end

  defp suggested_variant(%{"variant" => v}) when is_binary(v) do
    if v in @model_variants, do: v, else: @default_variant
  end

  defp suggested_variant(_), do: @default_variant

  defp source_of(%{"source" => src}) when is_binary(src) do
    if src in @sources, do: src, else: @default_source
  end

  defp source_of(_), do: @default_source

  @doc """
  Mark a spec as an exemplar's artwork rather than the event's own.

  Kept as a field on the spec instead of a column because it travels with the
  artwork: a fork carries it, a swap between held alternates keeps it, and
  anything reading a stored motif can tell what it is looking at.
  """
  def from_template(spec) when is_map(spec), do: Map.put(spec, "source", "template")
  def from_template(other), do: other

  @doc """
  Is this stored motif a template's artwork standing in for a real one?

  The automatic generation pass asks, because a stand-in must not be the reason
  the event never gets artwork of its own.
  """
  def from_template?(%{"source" => "template"}), do: true
  def from_template?(_), do: false

  @doc """
  What this event's artwork says, if anything: the composition the model
  declared, carrying the host's own words when they have typed some.

  See `Autogenesis.Motif.Display` for why the string lives on the build and the
  placement lives in the spec.
  """
  def display_for(spec, build) do
    # Not over a photograph: the platform guarantees the glyph's legibility by
    # measuring it against a colour IT chose, and it cannot make that promise
    # about someone's holiday snap. The word comes back the moment the artwork
    # does.
    if variant_for(build) in ["none", "photo"] do
      nil
    else
      Display.resolve(is_map(spec) && spec["display"], Map.get(build, :motif_display), Map.get(build, :motif_display_style))
    end
  end

  @doc """
  `{composed width, composed height, drawn height}` for the hero band in this
  variant.
  """
  def hero_geometry(variant) do
    Map.get(@hero_geometry, variant, Map.fetch!(@hero_geometry, @default_variant))
  end

  @doc """
  THE BANNER'S FIGURE, WHOLE (owner, Sep 27 2026 – the drawing "repeats itself
  at two scales" and a wide page "shows mostly the motif's small repeating tile
  and fragments of its figure").

  The composed `hero` is the ground tile AND the figure in one fixed box
  (`hero_geometry/1`), which the client cover-crops again into whatever the
  banner is – a 5:3 picture in a 6:1 desktop banner keeps a thin middle slice
  of it. And the tile is very often a miniature of the figure, so the banner
  wore the same drawing at two sizes.

  So the figure also travels on its own, composed at its OWN proportions
  (nothing is cropped when the box is its own box), with its aspect, for the
  client to FIT whole into the banner – the wide one or the square one,
  whichever shape the banner is closer to – with no tile behind it. `[]` for a
  motif with no figure, which keeps drawing `hero` as before; the hero caps
  apply, so a quiet event's figure is as quiet as it was.
  """
  def hero_figures(%{"layers" => layers} = spec, variant) when variant not in ["none", "photo"] do
    Enum.flat_map([{"figure_wide", :hero_wide}, {"figure", :hero_square}], fn {role, surface} ->
      with %{"box" => %{"w" => bw0, "h" => bh0}} = layer0 when is_number(bw0) and is_number(bh0) and bw0 > 0 and bh0 > 0 <-
             Enum.find(layers, &(&1["role"] == role)),
           %{"box" => %{"w" => bw, "h" => bh}} = layer = to_drawn(layer0),
           spec = %{spec | "layers" => Enum.map(layers, &if(&1 == layer0, do: layer, else: &1))},
           {w, h} = figure_size(bw, bh),
           svg when is_binary(svg) <- svg_for(spec, surface, w, h, variant) do
        [%{"svg" => svg, "aspect" => Float.round(bw / bh, 3)}]
      else
        _ -> []
      end
    end)
  end

  def hero_figures(_, _), do: []

  # THE DRAWING, NOT ITS FRAME (owner, Sep 28 2026 – MEDIA-AUDIT V2). A figure
  # is drawn inside a roomy box – a wide one often fills half of its 3:1 frame
  # – and the banner fitted the FRAME, so on a desktop the drawing sat small in
  # the middle of its band. A layer that carries `fit` (its drawn bounds,
  # measured once by `Motif.Bounds` when the drawing is made or banked) is
  # composed from those bounds with a little air around them instead, so the
  # banner fits the drawing itself. A layer without one is drawn as before.
  defp to_drawn(%{"fit" => %{"x" => x, "y" => y, "w" => fw, "h" => fh}, "svg" => svg} = layer)
       when fw > 0 and fh > 0 do
    pad = max(fw, fh) * 0.06

    %{
      layer
      | "svg" => ~s|<g transform="translate(#{trim(pad - x)},#{trim(pad - y)})">#{svg}</g>|,
        "box" => %{"w" => Float.round(fw + pad * 2, 2), "h" => Float.round(fh + pad * 2, 2)}
    }
  end

  defp to_drawn(layer), do: layer

  # The long side at 1200, the short side in proportion – the figure's own box.
  defp figure_size(bw, bh) when bw >= bh, do: {1200, Float.round(1200 * bh / bw, 1)}
  defp figure_size(bw, bh), do: {Float.round(1200 * bw / bh, 1), 1200}

  @doc "The current spec version."
  def version, do: @version

  # ── parsing ───────────────────────────────────────────────────────────────

  @doc """
  Normalize and validate a raw spec (a decoded JSON map, from the model or from
  `builds.motif`).

  Returns `{:ok, spec}` or `{:error, reason}`. Every fragment is put through
  `Validator.fragment/1`; a layer that fails is DROPPED rather than failing the
  whole spec, unless dropping it leaves no ground layer.
  """
  def parse(raw) when is_map(raw) do
    own = Palette.normalize_own(raw["palette"])
    own_dark = Palette.normalize_own(raw["palette_dark"])

    layers =
      raw
      |> Map.get("layers", [])
      |> List.wrap()
      |> Enum.take(@max_layers)
      |> Enum.map(&parse_layer/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.reject(&undeclared_slots?(&1, own))
      |> dedupe_roles()

    cond do
      layers == [] ->
        {:error, "no valid layers"}

      not Enum.any?(layers, &(&1["role"] == "ground")) ->
        {:error, "no ground layer"}

      true ->
        display = Display.parse(raw["display"], own)

        {:ok,
         %{
           "v" => @version,
           "id" => id_of(raw),
           "vibe" => vibe_of(raw),
           "variant" => suggested_variant(raw),
           "source" => source_of(raw),
           "palette" => own,
           "palette_dark" => own_dark,
           "display" => display,
           "card" => framed(raw["card"], own, display),
           "motion" => motion_of(raw),
           "layers" => Enum.sort_by(layers, fn l -> Enum.find_index(@roles_ordered, &(&1 == l["role"])) end)
         }}
    end
  end

  def parse(_), do: {:error, "not a map"}

  # A display is drawn UNDER the panel, never over the words – the platform
  # measures its ink against what it put behind the text, and it cannot do that
  # for a glyph sitting on the artwork. So on the default white-panel card a
  # declared display would be covered by the panel and simply never seen, which
  # is worse than either drawing it or refusing it.
  #
  # The panel is the platform's chrome, not the model's, so the platform moves
  # it: a card that carries a display gets the band instead. `none` and `band`
  # are left exactly as declared.
  defp framed(raw_card, own, display) do
    frame = Frame.parse(raw_card, own)

    if is_map(display) and frame["panel"] == "card",
      do: Map.put(frame, "panel", "band"),
      else: frame
  end

  defp parse_layer(layer) when is_map(layer) do
    role = to_string(layer["role"] || "")
    kind = to_string(layer["kind"] || "tile")
    anchor = to_string(layer["anchor"] || "center")

    with true <- role in @roles_ordered,
         true <- kind in @kinds,
         {:ok, w, h} <- box_of(layer["box"]),
         {:ok, svg} <- Validator.fragment(layer["svg"]) do
      %{
        "role" => role,
        "kind" => kind,
        "anchor" => if(anchor in @anchors, do: anchor, else: "center"),
        "box" => %{"w" => w, "h" => h},
        "weight" => weight_of(layer["weight"]),
        "svg" => svg
      }
      |> put_fit(layer["fit"], w, h)
    else
      {:error, reason} ->
        Logger.debug("Motif layer dropped (#{role}): #{reason}")
        nil

      _ ->
        nil
    end
  end

  defp parse_layer(_), do: nil

  # The drawn bounds (MEDIA-AUDIT V2), kept only when they are numbers that sit
  # inside the layer's own box – anything else is dropped, never guessed.
  defp put_fit(layer, %{"x" => x, "y" => y, "w" => fw, "h" => fh}, w, h)
       when is_number(x) and is_number(y) and is_number(fw) and is_number(fh) and fw > 1 and fh > 1 and
              x >= -1 and y >= -1 and x + fw <= w + 1 and y + fh <= h + 1 do
    Map.put(layer, "fit", %{"x" => x / 1, "y" => y / 1, "w" => fw / 1, "h" => fh / 1})
  end

  defp put_fit(layer, _, _, _), do: layer

  # A layer painting with `p4` when the spec declared three colors would survive
  # substitution as the literal word "p4" in a fill attribute, which every
  # renderer draws black. Refuse the layer instead.
  defp undeclared_slots?(layer, own) do
    missing = Validator.slots_used(layer["svg"]) -- Map.keys(own)

    if missing == [] do
      false
    else
      Logger.debug("Motif layer dropped (#{layer["role"]}): undeclared slots #{inspect(missing)}")
      true
    end
  end

  # One layer per role — a second "ground" is a generation slip, not a feature.
  defp dedupe_roles(layers) do
    layers
    |> Enum.reduce({[], MapSet.new()}, fn layer, {kept, seen} ->
      role = layer["role"]

      if MapSet.member?(seen, role),
        do: {kept, seen},
        else: {[layer | kept], MapSet.put(seen, role)}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp box_of(%{"w" => w, "h" => h}), do: box_of(w, h)
  defp box_of(%{w: w, h: h}), do: box_of(w, h)
  defp box_of(_), do: {:ok, 100.0, 100.0}

  defp box_of(w, h) do
    w = num(w, 100.0)
    h = num(h, 100.0)

    if w >= 4.0 and h >= 4.0 and w <= 2000.0 and h <= 2000.0,
      do: {:ok, w, h},
      else: {:error, "box out of range"}
  end

  defp weight_of(v), do: v |> num(1.0) |> max(0.0) |> min(1.0)

  defp num(v, _default) when is_number(v), do: v / 1
  defp num(v, default) when is_binary(v) do
    case Float.parse(v) do
      {f, _} -> f
      :error -> default
    end
  end

  defp num(_, default), do: default

  # MOTION-PLAN §11 — HOW THIS DRAWING MOVES, which is a property of the DRAWING
  # and not of the event. A tumbling confetti chip and a drifting star are facts
  # about what the thing is; whether an event runs them at all is a fact about
  # the event, and that lives in the theme (`motion`) where a host can reach it.
  #
  # ONE closed vocabulary, because each kind is a shape the renderer implements
  # and not a name it passes through. Anything else is dropped rather than
  # guessed - the same rule as every other field here.
  #
  # THE PAGE GROUND IS NOT IN HERE, and that is the shape of the answer rather
  # than an omission. Drifting the motif's own tile was measured before it was
  # built: at the background's 0.10 clamp, half a cycle changes 2.4% of the
  # page's pixels by at most 10 of 255, which is motion nobody can see. And the
  # ground the page actually stands on is composed by `Autogenesis.Ground`, not
  # by this drawing, so it is not this drawing's to declare - it breathes
  # whenever the event's `theme.motion` is on. What a MOTIF can say is what its
  # own figure does.
  @effect_kinds ~w(fall float)
  @max_effect_count 6

  @doc "The effect motions a motif may declare."
  def effect_kinds, do: @effect_kinds

  # EVENT-PAGE-PLAN §2 (owner, Sep 21 2026): BOLD MOVES BY DEFAULT. A host who
  # turns the artwork up to Bold is asking for it to be looked at, so its own
  # figure drifts across the page even when the drawing declared no motion of
  # its own – gently: few objects, a slow pass. The same three stops hold as
  # for any declared motion: the device's reduced-motion setting, the event's
  # `theme.motion` ("still" in the look sheet), and the host's variant.
  @bold_motion %{"effect" => "float", "seconds" => 22.0, "count" => 4}

  @doc """
  How this event's artwork moves: what the drawing declares, else – on Bold –
  a gentle float of its own figure. nil for a still drawing in any other
  variant.
  """
  def motion_for(spec, variant) when is_map(spec) do
    case spec["motion"] do
      %{} = declared -> declared
      _ -> if variant == "subject", do: @bold_motion
    end
  end

  def motion_for(_, _), do: nil

  @doc "The most effect objects the platform will ever draw at once."
  def max_effect_count, do: @max_effect_count

  @doc """
  The weight a drifting effect object is drawn at.

  Exposed because it is a LEGIBILITY GUARANTEE rather than a taste number — the
  event's body copy sits directly on the page ground and a sprite passing under
  a line replaces the surface that line is read against. `ground_test.exs` holds
  it against WCAG AA on every vibe, so a later edit toward "a bit bolder" fails
  rather than quietly making text unreadable on four of them.
  """
  def effect_weight, do: @caps.effect["figure"]

  defp motion_of(%{"motion" => %{} = m}) do
    if m["effect"] in @effect_kinds do
      %{
        "effect" => m["effect"],
        # Seconds for one pass. Bounded so a declaration cannot produce a strobe
        # or something that never visibly moves.
        "seconds" => m["seconds"] |> num(18.0) |> max(6.0) |> min(90.0) |> Float.round(1),
        "count" => m["count"] |> num(4) |> trunc() |> max(1) |> min(@max_effect_count)
      }
    else
      nil
    end
  end

  defp motion_of(_), do: nil

  defp id_of(raw) do
    case raw["id"] do
      id when is_binary(id) and id != "" -> String.slice(id, 0, 64)
      _ -> "m" <> (:crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false))
    end
  end

  defp vibe_of(raw) do
    case raw["vibe"] do
      v when is_binary(v) and v != "" -> String.slice(v, 0, 40)
      _ -> nil
    end
  end

  @doc """
  Swap the chosen motif for one of the held alternates.

  Returns `{:ok, chosen, options}` ready for `Build.motif_changeset/2`, or
  `:error` when the index names nothing. The old choice goes back into the pool
  rather than being discarded, so a host can change their mind twice — this is
  the free half of "show me a different look", with no model call at all.
  """
  def swap(build, index) when is_integer(index) and index >= 0 do
    current = Map.get(build, :motif)
    options = Map.get(build, :motif_options) || []

    case Enum.at(options, index) do
      nil ->
        :error

      picked ->
        rest = List.delete_at(options, index)
        {:ok, picked, if(is_map(current), do: rest ++ [current], else: rest)}
    end
  end

  def swap(_, _), do: :error

  @doc """
  Choose a look BY ID, from the bank or from what the event is holding.

  The sibling of `swap/2`, and the difference is the whole point: `swap/2`
  addresses an INDEX into `motif_options`, which this function reorders — fine
  for a strip composed from that column and wrong for one composed from the
  bank, where a stable id is what the client has.

  Returns `{:ok, chosen, options}` ready for `Build.motif_changeset/2`.

  ## `motif_options` holds only what the bank cannot give back

  A bank motif going out is DROPPED: it is a compile-time constant, so it is
  one tap away in the strip for ever and carrying a copy on the row buys
  nothing. A model's or a template's artwork going out is KEPT, because
  regenerating is the only other way back to it and that costs a call.

  So the column shrinks over time instead of growing, which matters — it is
  jsonb on every build, and a spec is a couple of KB.
  """
  def choose(build, chosen, max_held \\ 3)

  def choose(build, %{} = chosen, max_held) when is_map(build) and is_integer(max_held) do
    current = Map.get(build, :motif)

    # A SAVED DRAWING STAYS IN THE STRIP WHILE IT IS WORN (owner, Sep 25
    # 2026): it is one of the host's five, and wearing it is not spending it.
    # Only a template's artwork leaves the pool when it goes on.
    held =
      (Map.get(build, :motif_options) || [])
      |> Enum.reject(&(same_look?(&1, chosen) and not drawn?(&1)))
      |> then(fn rest ->
        if worth_holding?(current, chosen) and not Enum.any?(rest, &same_look?(&1, current)),
          do: [current | rest],
          else: rest
      end)

    # The saved drawings are never trimmed here – the cap is at the door that
    # makes them (`max_drawn/0`), because each one was paid for.
    {drawn, others} = Enum.split_with(held, &drawn?/1)
    {:ok, chosen, drawn ++ Enum.take(others, max_held)}
  end

  def choose(_, _, _), do: :error

  # ── the host's saved drawings (owner, Sep 25 2026) ─────────────────────────
  #
  # Every drawing a host asks for is kept – it was paid for – up to five: the
  # one the event wears counts, and the host removes one to make room.

  @max_drawn 5

  @doc "How many drawings an event keeps."
  def max_drawn, do: @max_drawn

  @doc "Is this stored spec one the model drew for this event?"
  def drawn?(raw), do: is_map(raw) and source_of(raw) == "model"

  @doc """
  The event's saved drawings, counted once each: the one it wears and the ones
  in its strip. Pass the build with the draft laid over it where there is one,
  so a drawing waiting in the edits counts too.
  """
  def drawn_count(build) when is_map(build) do
    [Map.get(build, :motif) | Map.get(build, :motif_options) || []]
    |> Enum.filter(&drawn?/1)
    |> Enum.uniq_by(& &1["id"])
    |> length()
  end

  def drawn_count(_), do: 0

  defp same_look?(raw, chosen), do: is_map(raw) and raw["id"] == chosen["id"]

  defp worth_holding?(current, chosen) do
    is_map(current) and not same_look?(current, chosen) and source_of(current) != "bank"
  end

  @doc """
  Replace a motif's own palette, keeping everything else.

  This is what a color well in the style sheet writes. Every slot the ARTWORK
  references must survive the edit — dropping one would leave its name in a fill
  attribute, which renders black — so a palette that would orphan a slot is
  refused rather than partly applied.
  """
  def with_palette(spec, colors) when is_map(spec) and is_map(colors) do
    merged = Palette.normalize_own(Map.merge(spec["palette"] || %{}, colors))

    used =
      spec
      |> Map.get("layers", [])
      |> Enum.flat_map(&Validator.slots_used(&1["svg"]))
      |> Enum.uniq()

    if used -- Map.keys(merged) == [] do
      {:ok, Map.put(spec, "palette", merged)}
    else
      :error
    end
  end

  def with_palette(_, _), do: :error

  @doc """
  The slots this motif's artwork actually paints with, in declared order.

  The style sheet shows one color well per entry — a slot the artwork never
  references would be a control that changes nothing.
  """
  def live_slots(spec) when is_map(spec) do
    used =
      spec
      |> Map.get("layers", [])
      |> Enum.flat_map(&Validator.slots_used(&1["svg"]))
      |> Enum.uniq()

    Palette.slots() |> Enum.filter(&(&1 in used))
  end

  def live_slots(_), do: []

  # ── composition ───────────────────────────────────────────────────────────

  @doc """
  Compose a complete SVG document for one surface, with ROLE NAMES still in
  place. Call `paint/2` to substitute colors.

  Returns nil when the spec is empty or the surface excludes every layer, which
  callers treat as "this event has no artwork here" — never as an error.
  """
  def svg_for(spec, surface, width, height, variant \\ @default_variant) do
    case body_for(spec, surface, width, height, variant) do
      nil ->
        nil

      body ->
        ~s|<svg xmlns="http://www.w3.org/2000/svg" width="#{trim(width)}" height="#{trim(height)}" | <>
          ~s|viewBox="0 0 #{trim(width)} #{trim(height)}">| <> body <> "</svg>"
    end
  end

  @doc """
  The same composition as `svg_for/4` but WITHOUT the enclosing `<svg>` element,
  for a caller that is composing the motif into a document of its own — the
  share card draws the motif as the ground under its own typographic frame, and
  two nested `<svg>` roots is not what it wants.
  """
  def body_for(spec, surface, width, height, variant \\ @default_variant)

  # "none" is a host who wants their event plain. It is not an error and it is
  # not a missing motif – the artwork is still there, held, and one tap away.
  def body_for(_, _, _, _, "none"), do: nil

  # EVENT-IMAGE-PLAN §4 — the host's picture takes the hero and the card, and
  # the generated artwork drops back to being the page's quiet ground behind
  # it. Two full-bleed images stacked is nobody's intent, and the photo is the
  # one they picked by hand.
  def body_for(_, surface, _, _, "photo")
      when surface in [:hero, :hero_wide, :hero_square, :card, :email, :poster_ground, :poster_figure],
      do: nil

  def body_for(%{"layers" => layers}, surface, width, height, variant)
      when is_map_key(@surface_roles, surface) and is_number(width) and is_number(height) do
    roles = Map.fetch!(@surface_roles, surface)
    caps = caps_for(surface, variant)

    body =
      layers
      |> Enum.filter(&(&1["role"] in roles))
      |> one_figure(surface)
      |> Enum.with_index()
      |> Enum.map(fn {layer, i} -> layer_markup(layer, i, caps, width, height) end)
      |> Enum.reject(&(&1 == ""))

    case body do
      [] -> nil
      parts -> Enum.join(parts, "")
    end
  end

  def body_for(_, _, _, _, _), do: nil

  defp caps_for(surface, variant) when surface in [:hero, :hero_wide, :hero_square], do: hero_caps_for(variant)

  defp caps_for(surface, _variant), do: Map.fetch!(@caps, surface)

  # "photo" reaches here only for the background, where it is the quiet ground
  # every variant draws.
  defp hero_caps_for(variant), do: Map.get(@hero_caps, variant, Map.fetch!(@hero_caps, @default_variant))

  # The hero includes both figure roles so it can fall back, but it draws ONE:
  # the wide composition when the model gave it one, the square figure when it
  # did not. Two focal drawings stacked in one band is nothing anybody asked
  # for.
  defp one_figure(layers, :hero) do
    if Enum.any?(layers, &(&1["role"] == "figure_wide")),
      do: Enum.reject(layers, &(&1["role"] == "figure")),
      else: layers
  end

  defp one_figure(layers, _surface), do: layers

  defp layer_markup(layer, index, caps, width, height) do
    weight =
      layer["weight"]
      |> min(Map.get(caps, layer["role"], 1.0))
      |> Float.round(4)

    if weight <= 0.0 do
      ""
    else
      fragment = namespace_ids(layer["svg"], index)
      %{"w" => bw, "h" => bh} = layer["box"]

      case layer["kind"] do
        # A TILE IS DRAWN AS REPEATS, NOT AS AN SVG <pattern>.
        #
        # `<pattern>` is the natural spelling and it is what shipped — and it is
        # why nothing painted in the app while every server-rendered card looked
        # right. flutter_svg does not implement `pattern`, so the rect that
        # references one resolves to a paint server that is not there, which
        # takes the WHOLE document down rather than that one rect. Every surface
        # carries the ground layer, so every surface drew nothing: background,
        # hero, all of it. resvg (the server) implements pattern, which is
        # exactly why the failure was invisible from this side.
        #
        # Repeated groups are the most portable subset there is — no defs, no
        # refs, nothing to resolve — and resvg draws them identically, so the
        # card and the page stay ONE drawing rather than two spellings that can
        # diverge. The cost is markup: bounded by @tile_cap below.
        "tile" ->
          tile_markup(fragment, index, bw, bh, width, height, weight)

        _ ->
          {scale, tx, ty} = cover(bw, bh, width, height, layer["anchor"])

          ~s|<g opacity="#{trim(weight)}" transform="translate(#{trim(tx)},#{trim(ty)}) | <>
            ~s|scale(#{trim(scale)})">#{fragment}</g>|
      end
    end
  end

  # The grid, and the ceiling on it. A 120px tile over a 1200x1200 background is
  # 100 copies of the fragment on every page load, so past @tile_cap the tile is
  # SCALED UP until the grid fits instead of repeating further. Texture at 0.10
  # opacity does not read as "the same dots, slightly larger", and a payload
  # that grows with the surface would.
  @tile_cap 64

  defp tile_markup(_fragment, _index, bw, bh, _width, _height, _weight)
       when not (is_number(bw) and is_number(bh)) or bw <= 0 or bh <= 0,
       do: ""

  defp tile_markup(fragment, index, bw, bh, width, height, weight) do
    {cols, rows, scale} = tile_grid(bw, bh, width, height)
    # An id inside the fragment (a gradient's stops) would be duplicated once
    # per copy, and duplicate ids in one document is exactly the collision
    # namespace_ids/2 exists to prevent. Re-namespaced per copy, and only when
    # there is an id to collide — most tiles are plain shapes.
    unique? = String.contains?(fragment, "id=\"")

    copies =
      for r <- 0..(rows - 1), c <- 0..(cols - 1) do
        body = if unique?, do: namespace_ids(fragment, "#{index}_#{r}_#{c}"), else: fragment

        ~s|<g transform="translate(#{trim(c * bw * scale)},#{trim(r * bh * scale)}) | <>
          ~s|scale(#{trim(scale)})">#{body}</g>|
      end

    ~s|<g opacity="#{trim(weight)}">| <> Enum.join(copies) <> "</g>"
  end

  defp tile_grid(bw, bh, width, height) do
    cols = ceil(width / bw)
    rows = ceil(height / bh)

    if cols * rows <= @tile_cap do
      {cols, rows, 1.0}
    else
      scale = Float.round(:math.sqrt(cols * rows / @tile_cap), 3)
      {ceil(width / (bw * scale)), ceil(height / (bh * scale)), scale}
    end
  end

  # Cover-fit the artwork box into the surface, then anchor it. "corner" pins
  # top-left, "edge" pins the right edge at vertical centre, "center" centres.
  defp cover(bw, bh, width, height, anchor) do
    scale = max(width / bw, height / bh)
    sw = bw * scale
    sh = bh * scale

    case anchor do
      "corner" -> {scale, 0.0, 0.0}
      "edge" -> {scale, width - sw, (height - sh) / 2}
      _ -> {scale, (width - sw) / 2, (height - sh) / 2}
    end
  end

  # Two layers that both declare id="a" would collide once they share a
  # document, and a gradient would silently paint with the wrong stops. Every
  # id is prefixed per layer, and every local reference to it follows.
  defp namespace_ids(fragment, index) do
    prefix = "m#{index}_"

    ids =
      ~r/\bid="([A-Za-z][A-Za-z0-9_-]*)"/
      |> Regex.scan(fragment)
      |> Enum.map(fn [_, id] -> id end)
      |> Enum.uniq()

    Enum.reduce(ids, fragment, fn id, acc ->
      acc
      |> String.replace(~s|id="#{id}"|, ~s|id="#{prefix}#{id}"|)
      |> String.replace(~s|"##{id}"|, ~s|"##{prefix}#{id}"|)
      |> String.replace("url(##{id})", "url(##{prefix}#{id})")
    end)
  end

  # ── painting ──────────────────────────────────────────────────────────────

  @doc """
  Substitute role names for concrete colors.

  `palette` is a role => "#rrggbb" map (`Motif.Palette.resolve/1` on the server;
  `DesignTokens` on the client). Only the three color attributes are touched,
  and only when their whole value is a role name — which the validator has
  already guaranteed is the only thing they can contain.
  """
  def paint(nil, _palette), do: nil

  def paint(svg, palette) when is_binary(svg) and is_map(palette) do
    # Longest name first, so `surface` can never eat `surface-alt`. (Matching on
    # the closing quote already prevents it; ordering makes that independent of
    # the match being exact.)
    palette
    |> Enum.sort_by(fn {name, _} -> -byte_size(name) end)
    |> Enum.reduce(svg, fn {name, color}, acc ->
      Enum.reduce(~w(fill stroke stop-color), acc, fn attr, inner ->
        String.replace(inner, ~s|#{attr}="#{name}"|, ~s|#{attr}="#{color}"|)
      end)
    end)
  end

  def paint(svg, _), do: svg

  @doc """
  The one-call convenience: spec + theme + surface → a painted SVG document,
  or nil.
  """
  def render(spec, theme, surface, width, height, variant \\ @default_variant) do
    spec
    |> svg_for(surface, width, height, variant)
    |> paint(substitutions(spec, theme))
  end

  @doc """
  The full name => color map for painting this spec against this theme: the
  theme's roles, plus the motif's own palette for the theme's brightness.

  A slot never shadows a role — `accent` means what the platform says it means.
  """
  def substitutions(spec, theme) when is_map(spec) do
    Palette.for_render(theme, spec["palette"], spec["palette_dark"])
  end

  def substitutions(_, theme), do: Palette.resolve(theme)

  # ── formatting ────────────────────────────────────────────────────────────

  # SVG numbers: drop the trailing ".0" that float formatting leaves behind, so
  # the markup stays small and diffs stay readable.
  defp trim(n) when is_float(n) do
    r = Float.round(n, 3)
    if r == Float.round(r, 0), do: Integer.to_string(trunc(r)), else: Float.to_string(r)
  end

  defp trim(n) when is_integer(n), do: Integer.to_string(n)
  defp trim(n), do: to_string(n)
end
