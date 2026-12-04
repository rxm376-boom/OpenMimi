defmodule Autogenesis.QrCode do
  @moduledoc """
  A QR code as SVG markup, for the pictures the platform draws itself – the
  poster and the printable flyer (MEDIA-AUDIT U3, Sep 28 2026).

  A poster prints its link, and on a story that is enough. On a café wall, a
  dorm noticeboard or a volunteer sign-up table nobody can tap a link, and the
  hosts Mimi is for print things. The code opens the same address the link
  names (`Addresses.url_for/1`), so it is never an access key the link is not.

  Drawn as ONE path of dark runs on a light tile, with the four-module quiet
  zone the standard asks for inside the tile. `crispEdges` so a scanner sees
  squares, not anti-aliased mush. Error correction `:m` – a printed flyer gets
  creased and a sticker gets put over a corner.

  Pure: text in, markup out. `nil` for anything that cannot be encoded, and
  the caller simply draws no code.
  """

  @quiet 4

  @doc """
  Markup for a code encoding `text`, drawn as a `size`×`size` tile with its top
  left at (`x`, `y`). Options: `:fg` (default near-black), `:bg` (default
  white), `:radius` for the tile's corners.
  """
  def markup(text, x, y, size, opts \\ [])

  def markup(text, x, y, size, opts) when is_binary(text) and text != "" and is_number(size) and size > 0 do
    with {:ok, rows} <- matrix(text) do
      fg = Keyword.get(opts, :fg, "#0B1220")
      bg = Keyword.get(opts, :bg, "#FFFFFF")
      radius = Keyword.get(opts, :radius, 0)
      n = length(rows) + @quiet * 2
      scale = size / n

      d =
        rows
        |> Enum.with_index()
        |> Enum.map_join("", fn {row, r} -> runs(row, r + @quiet) end)

      ~s|<g transform="translate(#{num(x)},#{num(y)})">| <>
        ~s|<rect width="#{num(size)}" height="#{num(size)}" rx="#{num(radius)}" fill="#{bg}"/>| <>
        ~s|<path transform="scale(#{num(scale)})" shape-rendering="crispEdges" fill="#{fg}" d="#{d}"/>| <>
        "</g>"
    else
      _ -> nil
    end
  end

  def markup(_, _, _, _, _), do: nil

  @doc "The module rows (lists of booleans), or `:error`."
  def matrix(text) when is_binary(text) and byte_size(text) <= 1000 do
    %{matrix: m} = EQRCode.encode(text, :m)

    rows =
      m
      |> Tuple.to_list()
      |> Enum.map(fn row -> row |> Tuple.to_list() |> Enum.map(&(&1 == 1)) end)

    {:ok, rows}
  rescue
    _ -> :error
  end

  def matrix(_), do: :error

  # One `M x y h w v1 h-w z` per horizontal run of dark modules, which keeps a
  # version-4 code to a few KB rather than one element per module.
  defp runs(row, y) do
    row
    |> Enum.with_index(@quiet)
    |> Enum.chunk_by(fn {dark, _} -> dark end)
    |> Enum.filter(fn [{dark, _} | _] -> dark end)
    |> Enum.map_join("", fn [{_, x} | _] = run ->
      w = length(run)
      "M#{x} #{y}h#{w}v1h-#{w}z"
    end)
  end

  defp num(n) when is_integer(n), do: Integer.to_string(n)
  defp num(n) when is_float(n), do: :erlang.float_to_binary(n, decimals: 3)
end
