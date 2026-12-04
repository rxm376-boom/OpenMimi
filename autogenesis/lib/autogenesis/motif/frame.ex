defmodule Autogenesis.Motif.Frame do
  @moduledoc """
  How the share card is COMPOSED, as a small closed set of variants.

  The first version of this pipeline had one frame: a white rounded panel with
  the artwork clamped behind it. That is a safe card and a poor product — a host
  who asks for "the whole thing deep navy", a full-bleed gradient, or splashes
  across the face could not get it at any palette, because the panel was
  structural rather than a choice.

  So the frame is a choice, from three:

    * `card`  — the white (or declared) rounded panel. The safe default, and
                what every event that never asks for anything else gets.
    * `band`  — a strip behind the text block only; the artwork owns the rest of
                the face.
    * `none`  — full bleed. The artwork IS the card, and the platform lays its
                own scrim under the text.

  ## The one thing the model does not get to decide

  Legibility. In every variant the platform picks the text color itself, and it
  picks it from a color it KNOWS — the panel's fill, the band's fill, or the
  scrim's — never from the artwork's pixels. That is a real guarantee rather
  than a declaration the model can get wrong, and it is why `none` is safe to
  offer at all: whatever the artwork does, the words sit on a surface the
  platform chose and measured.

  Text is never drawn by the model in any variant. The title, the kicker, the
  chip and the signature stay in the platform's fonts at the platform's
  positions, because that is what keeps a bad generation legible instead of
  unrecoverable.
  """

  alias Autogenesis.Motif.Palette

  @panels ~w(card band none)
  # "plate" is a fourth, internal variant — see `photo/1`. Deliberately not in
  # @panels: a motif may not ask for it, because it only makes sense over a
  # photograph the platform is drawing itself.
  @default_panel "card"
  @panel_white "#ffffff"

  @doc "The frame variants a motif may ask for."
  def panels, do: @panels

  @doc """
  Normalize a raw `card` block against the motif's own declared palette.

  Anything unrecognised falls back to the safe frame — a card that renders
  conservatively is a cost; a card that renders illegibly is a defect.
  """
  def parse(raw, own_palette) when is_map(raw) do
    names = Palette.roles() ++ Map.keys(own_palette || %{})

    %{
      "panel" => value(raw["panel"], @panels, @default_panel),
      # nil means UNDECLARED, not "surface". The card's ground has always been
      # the accent blended toward white (GAP-PLAN A3), and that is a platform
      # composition decision — a motif overrides it by naming a base, it does
      # not lose it by staying silent.
      "base" => value(raw["base"], names, nil),
      "panel_color" => value(raw["panel_color"], names, nil)
    }
  end

  def parse(_, _), do: default()

  @doc "The frame an event gets when its motif asks for nothing."
  def default do
    %{"panel" => @default_panel, "base" => nil, "panel_color" => nil}
  end

  defp value(v, allowed, fallback) do
    v = if is_binary(v), do: v, else: nil
    if v in allowed, do: v, else: fallback
  end

  @doc """
  Resolve a frame against a substitution map into the concrete colors the card
  renderer draws with.

  Returns `%{variant, panel, base, ink, ink_soft, scrim?}`. `ink` is chosen for
  contrast against whatever the words actually land on.

  `default_base` is the ground to use when the motif declared none — the card's
  accent-tinted wash. Passing it here rather than defaulting to the `surface`
  role is what keeps an event WITHOUT a motif looking exactly as it always has.
  """
  def resolve(frame, substitutions, default_base \\ nil)

  def resolve(frame, substitutions, default_base) when is_map(frame) and is_map(substitutions) do
    base =
      (frame["base"] && Map.get(substitutions, frame["base"])) ||
        default_base ||
        Map.get(substitutions, "surface") ||
        @panel_white

    panel =
      case frame["panel"] do
        "none" -> nil
        _ -> Map.get(substitutions, frame["panel_color"]) || @panel_white
      end

    # The words land on the panel when there is one, and on the scrim over the
    # base when there is not.
    behind_text = panel || base
    ink = Palette.ink_on(behind_text)

    %{
      variant: frame["panel"] || @default_panel,
      panel: panel,
      base: base,
      ink: ink,
      ink_soft: Palette.mix(ink, behind_text, 0.35),
      scrim?: frame["panel"] == "none"
    }
  end

  def resolve(_, substitutions, default_base), do: resolve(default(), substitutions, default_base)

  @doc """
  The frame for a card carrying the host's own PHOTOGRAPH (EVENT-IMAGE-PLAN §4).

  Not one of the three the model may ask for, and not reachable from a motif —
  a photo needs a frame of its own, and the reason is worth writing down.

  The full-bleed `none` frame lays a scrim over the whole canvas, and rendering
  one showed why that is wrong here: the scrim has to reach 0.88 in the middle
  to guarantee contrast against a photograph that might be white, and at 0.88
  the picture the host chose is very nearly gone. A decorative motif can be
  dimmed to nothing without losing anything. A photograph cannot — it IS the
  content.

  So a photo card is a PLATE: the picture owns the top of the face at full
  strength, and everything the platform draws sits below on an opaque surface
  it chose. The contrast guarantee gets stronger rather than weaker (an opaque
  plate is an exact colour, where a scrim is an estimate), and the host's
  picture is actually visible.
  """
  def photo, do: plate_frame(Palette.ink_on("#ffffff"))

  @doc """
  The same plate in the EVENT's own hue (walk, Journey 35: a moss and orange
  race's poster, flyer and email header all stood on the house navy). Still
  the dark ground whichever way the theme runs – the page's own dark surface,
  the hue of its theme at the lightness the platform picks – so the contrast
  guarantee is unchanged; only whose dark it is changes.
  """
  def photo(theme) when is_map(theme),
    do: plate_frame(Palette.resolve(Map.put(theme, "mode", "dark"))["surface"])

  def photo(_), do: photo()

  defp plate_frame(plate) do
    # The dark ground, whichever way the event's theme runs: a plate has to be
    # a deliberate surface rather than whatever the page happens to be, or a
    # light theme would put a white slab across a photograph.
    ink = Palette.ink_on(plate)

    %{
      variant: "plate",
      panel: plate,
      base: plate,
      ink: ink,
      ink_soft: Palette.mix(ink, plate, 0.35),
      scrim?: false
    }
  end
end
