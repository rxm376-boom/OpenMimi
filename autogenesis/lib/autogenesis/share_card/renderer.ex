defmodule Autogenesis.ShareCard.Renderer do
  @moduledoc """
  Rasterizes a card SVG to PNG bytes by shelling out to the `resvg` binary.

  resvg is a single self-contained SVG renderer with first-class custom-font
  support: we point it at the fonts directory the Assets module fills, and it
  matches the SVG's `font-family` names against those TTFs (falling back to
  system fonts, never to a crash). System fonts stay enabled so a missing
  family degrades gracefully instead of rendering tofu.

  Any failure — binary missing, non-zero exit, unreadable output — returns
  `{:error, _}` so the caller can fall back to the generic static card.
  """

  require Logger

  @doc "Render `svg` (a string) to `{:ok, png_bytes}` or `{:error, reason}`."
  # `width:` draws the PNG that many pixels wide, scaling the SVG as vectors –
  # the printable flyer is laid out in points and drawn at print size
  # (MEDIA-AUDIT U3).
  def render_png(svg, opts \\ [])

  def render_png(svg, opts) when is_binary(svg) do
    tmp = Path.join(System.tmp_dir!(), "sharecard-#{System.unique_integer([:positive])}")
    in_svg = tmp <> ".svg"
    out_png = tmp <> ".png"

    try do
      File.write!(in_svg, svg)

      case System.cmd(resvg_bin(), args(in_svg, out_png, opts[:width]), stderr_to_stdout: true) do
        {_out, 0} ->
          case File.read(out_png) do
            {:ok, <<0x89, "PNG", _::binary>> = png} -> {:ok, png}
            _ -> {:error, :no_output}
          end

        {out, code} ->
          Logger.warning("resvg exited #{code}: #{String.slice(to_string(out), 0, 400)}")
          {:error, {:resvg_exit, code}}
      end
    rescue
      e in ErlangError ->
        # System.cmd raises if the binary isn't found on PATH.
        Logger.warning("resvg not runnable (#{resvg_bin()}): #{inspect(e)}")
        {:error, :resvg_missing}

      e ->
        Logger.warning("ShareCard render crashed: #{inspect(e)}")
        {:error, :render_crashed}
    after
      File.rm(in_svg)
      File.rm(out_png)
    end
  end

  def render_png(_, _), do: {:error, :bad_svg}

  defp args(in_svg, out_png, width) do
    font_dirs =
      Autogenesis.ShareCard.Assets.font_search_dirs()
      |> Enum.flat_map(&["--use-fonts-dir", &1])

    # System fonts stay enabled (resvg default) as the graceful fallback for
    # any family we couldn't fetch.
    size = if is_integer(width) and width > 0, do: ["--width", Integer.to_string(width)], else: []
    font_dirs ++ size ++ [in_svg, out_png]
  end

  defp resvg_bin do
    Application.get_env(:autogenesis, Autogenesis.ShareCard, [])
    |> Keyword.get(:resvg_path, "resvg")
  end
end
