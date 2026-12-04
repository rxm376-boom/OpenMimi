defmodule Autogenesis.CoverTint do
  @moduledoc """
  TINT THE COVER WITH THE EVENT'S COLOURS (COVER-PLAN §5, owner Sep 28 2026).

  A duotone: the cover's darks become a deep shade of the event's colour and
  its lights a pale shade of its second colour, so any photo – a stock shot, a
  GIF, an album cover – belongs to the event without the host hunting for one
  that matches. `theme.cover_tint` is its strength, 0 (off) to 1 (all the way);
  absent or "" is off.

  One rule for every surface, so the page, the home card, the opening screens,
  the share card, the poster and the email all tint alike: the colours are
  worked out here and SENT (`colours/1`), and the server-drawn cards take the
  same numbers as an SVG colour matrix (`svg_filter/2`). The app computes the
  identical matrix from the same two colours (`coverTintFilter`).
  """

  alias Autogenesis.Motif.Palette

  # How deep the darks go and how pale the lights: black at this share over
  # the event's colour, white at this share over its second colour.
  @shadow_depth 0.75
  @highlight_lift 0.35

  @doc "The tint's strength, 0 < s <= 1, or nil when it is off."
  def strength(theme) when is_map(theme) do
    case theme["cover_tint"] do
      s when is_number(s) and s > 0 -> min(s, 1) * 1.0
      _ -> nil
    end
  end

  def strength(_), do: nil

  @doc """
  `%{"strength", "shadow", "highlight"}` (the two as "#rrggbb") for a theme
  with the tint on, else nil.
  """
  def colours(theme) when is_map(theme) do
    case strength(theme) do
      nil ->
        nil

      s ->
        roles = Palette.resolve(theme)
        accent = Palette.hex(theme["accent"]) || roles["accent"]
        accent2 = Palette.hex(theme["accent2"]) || accent

        %{
          "strength" => Float.round(s, 2),
          "shadow" => Palette.mix(accent, "#000000", @shadow_depth),
          "highlight" => Palette.mix(accent2, "#FFFFFF", @highlight_lift)
        }
    end
  rescue
    _ -> nil
  end

  def colours(_), do: nil

  @doc """
  The 4×5 colour matrix (row-major, offsets 0–1): the picture's lightness
  mapped from shadow to highlight, mixed with the picture itself by strength.
  """
  def matrix(%{"strength" => t, "shadow" => shadow, "highlight" => highlight}) do
    {sr, sg, sb} = unit_rgb(shadow)
    {hr, hg, hb} = unit_rgb(highlight)
    {lr, lg, lb} = {0.2126, 0.7152, 0.0722}

    row = fn s, h, own ->
      d = h - s
      Enum.map(Enum.with_index([lr, lg, lb]), fn {l, i} -> (if(i == own, do: 1 - t, else: 0.0)) + t * d * l end) ++
        [0.0, t * s]
    end

    row.(sr, hr, 0) ++ row.(sg, hg, 1) ++ row.(sb, hb, 2) ++ [0.0, 0.0, 0.0, 1.0, 0.0]
  end

  @doc "An SVG `<filter>` applying `tint` (for the server-drawn cards)."
  def svg_filter(tint, id) when is_map(tint) and is_binary(id) do
    values = tint |> matrix() |> Enum.map_join(" ", &:erlang.float_to_binary(&1 * 1.0, decimals: 4))

    ~s|<defs><filter id="#{id}" color-interpolation-filters="sRGB">| <>
      ~s|<feColorMatrix type="matrix" values="#{values}"/></filter></defs>|
  end

  defp unit_rgb("#" <> <<r::binary-2, g::binary-2, b::binary-2>>) do
    {String.to_integer(r, 16) / 255, String.to_integer(g, 16) / 255, String.to_integer(b, 16) / 255}
  end
end
