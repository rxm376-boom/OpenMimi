defmodule Autogenesis.Motif.Bounds do
  @moduledoc """
  WHERE A FIGURE IS ACTUALLY DRAWN inside its box (MEDIA-AUDIT V2, Sep 28 2026).

  A figure is drawn in a roomy frame – a wide one often fills half its 3:1 box –
  and the banner used to fit the FRAME, so on a desktop the drawing sat small in
  the middle of its band. `Motif.hero_figures/2` composes from a layer's `fit`
  (its drawn bounds) instead, and this is what measures them: once, when a
  drawing is made (`Workers.MotifRunner`) or banked (`priv/dev/motif_bounds.exs`),
  never on a request.

  Measured by resvg itself (`--query-all`), the same renderer that draws the
  share card, so a bound is what a renderer draws and not an estimate of path
  data. Best-effort: no resvg, or anything it cannot read, is `:error` and the
  layer simply keeps its frame.
  """

  require Logger

  @doc "`{:ok, %{\"x\", \"y\", \"w\", \"h\"}}` for a fragment drawn in a `w`×`h` box, or `:error`."
  def measure(fragment, w, h) when is_binary(fragment) and is_number(w) and is_number(h) do
    tmp = Path.join(System.tmp_dir!(), "motif-bounds-#{System.unique_integer([:positive])}.svg")

    doc =
      ~s|<svg xmlns="http://www.w3.org/2000/svg" width="#{w}" height="#{h}" viewBox="0 0 #{w} #{h}">| <>
        ~s|<g id="mimi-fig">#{fragment}</g></svg>|

    try do
      File.write!(tmp, doc)

      case System.cmd(resvg_bin(), ["--query-all", tmp], stderr_to_stdout: true) do
        {out, 0} -> parse(out)
        _ -> :error
      end
    rescue
      e ->
        Logger.debug("Motif.Bounds: #{Exception.message(e)}")
        :error
    after
      File.rm(tmp)
    end
  end

  def measure(_, _, _), do: :error

  @doc false
  def parse(out) when is_binary(out) do
    out
    |> String.split("\n", trim: true)
    |> Enum.find_value(:error, fn line ->
      case String.split(String.trim(line), ",") do
        ["mimi-fig", x, y, w, h] ->
          with {x, _} <- Float.parse(x), {y, _} <- Float.parse(y), {w, _} <- Float.parse(w), {h, _} <- Float.parse(h),
               true <- w > 1 and h > 1 do
            {:ok, %{"x" => x, "y" => y, "w" => w, "h" => h}}
          else
            _ -> nil
          end

        _ ->
          nil
      end
    end)
  end

  @doc """
  Every figure layer of a raw spec with its `fit` measured (a layer that will
  not measure is left as it is). For the moment a drawing is made.
  """
  def with_fits(%{"layers" => layers} = spec) when is_list(layers) do
    %{spec | "layers" => Enum.map(layers, &fit_layer/1)}
  end

  def with_fits(spec), do: spec

  defp fit_layer(%{"role" => role, "svg" => svg, "box" => %{"w" => w, "h" => h}} = layer)
       when role in ["figure", "figure_wide"] and is_binary(svg) do
    case measure(svg, w, h) do
      {:ok, fit} -> Map.put(layer, "fit", fit)
      :error -> layer
    end
  end

  defp fit_layer(layer), do: layer

  defp resvg_bin do
    Application.get_env(:autogenesis, Autogenesis.ShareCard, [])
    |> Keyword.get(:resvg_path, "resvg")
  end
end
