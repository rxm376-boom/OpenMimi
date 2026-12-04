defmodule Autogenesis.Motif.Palette do
  @moduledoc """
  Resolves a motif's ROLE NAMES to concrete colors from a build's theme block.

  A generated motif contains no colors — every fill and stroke is one of five
  role names. This module is the server's half of turning those into hex, for
  the surfaces the SERVER renders (the share card, the invite email header).

  ## The deliberate duplication

  `design_tokens.dart` is authoritative for the EVENT PAGE (background, hero) —
  the client resolves roles from `DesignTokens` because that is what the rest of
  the page is painted with. This module mirrors the same ramp for the server's
  own renders.

  That is a real duplication and it is bounded on purpose:

    * `accent` and `accent2` are LITERAL HEX in the theme block, so the loud
      colors are identical on both sides by construction — there is nothing to
      drift;
    * only the ground tints (`surface`, `surface-alt`, `ink`) come from the ramp
      below, and nobody ever sees a share card and the event page side by side.

  The ramp is copied from `DesignTokens._surfaceBase/0` and `_surfaceRamp` —
  same hues, same saturations, same lightness stops. If that ramp changes,
  change this table too; the difference would show as a card whose ground is a
  shade off its event, which is cosmetic, never broken.

  `mode: "auto"` resolves LIGHT here. The server has no viewer to ask, and a
  link preview is shown on someone else's device in someone else's theme.
  """

  # Surface family → {hue, saturation}. Mirrors DesignTokens._surfaceBase/0.
  # `slate` takes its hue from the accent (the SaaS default look), so it is
  # resolved per-call rather than sitting in this table.
  @families %{
    "paper" => {40.0, 0.18},
    "warm" => {28.0, 0.30},
    "ink" => {230.0, 0.14}
  }

  @default_accent "#4F46E5"
  @default_accent2 "#06B6D4"

  # DesignTokens.textStrong's defaults, which is what `ink` means here.
  @ink_light "#0B1220"
  @ink_dark "#F8FAFC"

  @roles ~w(accent accent2 surface surface-alt ink)

  # A motif may also declare its OWN palette, in numbered slots. See
  # `normalize_own/1`.
  @slots ~w(p1 p2 p3 p4 p5 p6 p7 p8)

  @doc "The complete role vocabulary. The validator rejects anything else."
  def roles, do: @roles

  @doc """
  The motif's own palette slots.

  Roles are not enough for everything, and that is not a bug in the theme — it
  is the difference between artwork that BELONGS to the page and artwork whose
  colors ARE the subject. A rainbow, a pride flag, a holiday's red and green, a
  team's colors: none of those can be derived from two accents and a surface
  family, and none of them should follow a theme swap, because the host asked
  for that specific thing.

  So a motif may declare up to eight of its own colors and reference them by
  slot. What it may NOT do is write a literal hex inside the artwork — every
  color still arrives through a named vocabulary, which is what keeps
  substitution total and, more usefully, makes each color a thing a host can
  edit with a color well instead of a regenerate.
  """
  def slots, do: @slots

  @doc """
  Build the role → "#rrggbb" map for a theme block.

  Accepts the EXPANDED theme (what `Vibes.expand/1` returns and what a build's
  `raw_code` carries under "theme"). Missing or malformed values fall back to
  the platform defaults rather than raising — a motif is decorative, and a
  half-written theme must never be the reason a card fails to render.
  """
  def resolve(theme) when is_map(theme) do
    accent = hex(theme["accent"]) || @default_accent
    accent2 = hex(theme["accent2"]) || @default_accent2
    dark? = theme["mode"] == "dark"

    {hue, sat} = base(theme["surface"], accent)
    sat = if dark?, do: min(sat, 0.14), else: sat

    {l_surface, l_alt} = if dark?, do: {0.07, 0.15}, else: {0.964, 0.942}

    %{
      "accent" => accent,
      "accent2" => accent2,
      "surface" => hsl_hex(hue, sat, l_surface),
      "surface-alt" => hsl_hex(hue, sat, l_alt),
      "ink" => if(dark?, do: @ink_dark, else: @ink_light)
    }
  end

  def resolve(_), do: resolve(%{})

  @doc """
  Normalize a motif's OWN declared palette: slot => "#rrggbb".

  Unknown slot names and malformed colors are dropped rather than raising —
  a motif with half a palette is still a motif, and `Motif.parse/1` separately
  refuses any layer that references a slot this did not keep.
  """
  def normalize_own(declared) when is_map(declared) do
    declared
    |> Enum.reduce(%{}, fn {slot, color}, acc ->
      slot = to_string(slot)

      case {slot in @slots, hex(color)} do
        {true, "#" <> _ = c} -> Map.put(acc, slot, c)
        _ -> acc
      end
    end)
  end

  def normalize_own(_), do: %{}

  @doc """
  The full substitution map for one render: the theme's roles, plus the motif's
  own palette for this brightness.

  A slot never shadows a role — the role names are the platform's vocabulary and
  a motif does not get to redefine what `accent` means.
  """
  def for_render(theme, own_light, own_dark) do
    own =
      if is_map(theme) and theme["mode"] == "dark" and map_size(own_dark || %{}) > 0,
        do: own_dark,
        else: own_light

    Map.merge(normalize_own(own || %{}), resolve(theme))
  end

  defp base(family, accent) do
    case Map.fetch(@families, to_string(family)) do
      {:ok, pair} -> pair
      # "slate" and anything unrecognised: cool grey-blue keyed to the accent.
      :error -> {hue_of(accent), 0.10}
    end
  end

  # ── color math ────────────────────────────────────────────────────────────

  @doc """
  The legible ink for text sitting on `background`.

  Picks whichever of the platform's two ink tones has the better WCAG contrast
  ratio against the given color. This is how the card guarantees legibility
  without trusting a generated declaration: the color handed in is always one
  the PLATFORM chose to put behind the words (a panel, a band, a scrim), never
  a sample of the artwork.
  """
  def ink_on(background) do
    bg = relative_luminance(background)

    # @ink_light is the DARK glyph color used on light grounds; @ink_dark is the
    # light glyph color used on dark ones. Pick by measured contrast, not by a
    # guess about which way round the ground is.
    on_light = contrast(bg, relative_luminance(@ink_light))
    on_dark = contrast(bg, relative_luminance(@ink_dark))

    if on_dark > on_light, do: @ink_dark, else: @ink_light
  end

  @doc "WCAG relative luminance of a \"#rrggbb\" color (0..1). 1.0 for bad input."
  def relative_luminance(color) do
    case rgb(color) do
      nil ->
        1.0

      {r, g, b} ->
        0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    end
  end

  defp linear(c) when c <= 0.03928, do: c / 12.92
  defp linear(c), do: :math.pow((c + 0.055) / 1.055, 2.4)

  defp contrast(l1, l2) do
    {hi, lo} = if l1 >= l2, do: {l1, l2}, else: {l2, l1}
    (hi + 0.05) / (lo + 0.05)
  end

  @doc """
  Blend `a` toward `b` by `t` (0..1), returning \"#rrggbb\".

  Used for the softened ink the card's secondary lines take, so a card on a
  dark ground does not have to choose between one flat white and nothing.
  """
  def mix(a, b, t) do
    with {r1, g1, b1} <- rgb(a),
         {r2, g2, b2} <- rgb(b) do
      t = clamp01(t)
      rgb_hex(r1 + (r2 - r1) * t, g1 + (g2 - g1) * t, b1 + (b2 - b1) * t)
    else
      _ -> a
    end
  end

  defp rgb_hex(r, g, b), do: "#" <> byte(r) <> byte(g) <> byte(b)

  @doc "Normalize a user-supplied color to \"#rrggbb\", or nil."
  def hex("#" <> body) when byte_size(body) == 6 do
    if String.match?(body, ~r/^[0-9a-fA-F]{6}$/), do: "#" <> String.downcase(body), else: nil
  end

  def hex("#" <> body) when byte_size(body) == 3 do
    if String.match?(body, ~r/^[0-9a-fA-F]{3}$/) do
      "#" <> (body |> String.downcase() |> String.graphemes() |> Enum.map_join(&(&1 <> &1)))
    else
      nil
    end
  end

  def hex(_), do: nil

  @doc "Hue (0..360) of a \"#rrggbb\" color. 0.0 for greys and bad input."
  def hue_of(color) do
    case rgb(color) do
      nil ->
        0.0

      {r, g, b} ->
        max_c = Enum.max([r, g, b])
        min_c = Enum.min([r, g, b])
        d = max_c - min_c

        cond do
          d == 0.0 -> 0.0
          max_c == r -> 60.0 * :math.fmod((g - b) / d + 6.0, 6.0)
          max_c == g -> 60.0 * ((b - r) / d + 2.0)
          true -> 60.0 * ((r - g) / d + 4.0)
        end
    end
  end

  defp rgb(color) do
    case hex(color) do
      nil ->
        nil

      "#" <> body ->
        <<r::binary-2, g::binary-2, b::binary-2>> = body
        {chan(r), chan(g), chan(b)}
    end
  end

  defp chan(pair), do: String.to_integer(pair, 16) / 255.0

  @doc "HSL (h in degrees, s and l in 0..1) → \"#rrggbb\"."
  def hsl_hex(h, s, l) do
    h = :math.fmod(:math.fmod(h, 360.0) + 360.0, 360.0)
    s = clamp01(s)
    l = clamp01(l)

    c = (1.0 - abs(2.0 * l - 1.0)) * s
    h1 = h / 60.0
    x = c * (1.0 - abs(:math.fmod(h1, 2.0) - 1.0))

    {r1, g1, b1} =
      cond do
        h1 < 1.0 -> {c, x, 0.0}
        h1 < 2.0 -> {x, c, 0.0}
        h1 < 3.0 -> {0.0, c, x}
        h1 < 4.0 -> {0.0, x, c}
        h1 < 5.0 -> {x, 0.0, c}
        true -> {c, 0.0, x}
      end

    m = l - c / 2.0
    "#" <> byte(r1 + m) <> byte(g1 + m) <> byte(b1 + m)
  end

  defp byte(v) do
    v
    |> clamp01()
    |> Kernel.*(255.0)
    |> round()
    |> Integer.to_string(16)
    |> String.downcase()
    |> String.pad_leading(2, "0")
  end

  defp clamp01(v) when is_number(v), do: v |> max(0.0) |> min(1.0) |> :erlang.float()
  defp clamp01(_), do: 0.0
end
