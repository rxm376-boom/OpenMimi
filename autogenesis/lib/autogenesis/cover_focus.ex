defmodule Autogenesis.CoverFocus do
  @moduledoc """
  THE POINT OF THE HOST'S PHOTO THAT EVERY CROP KEEPS (owner, Sep 27 2026).

  The photo has one shape on every surface (`Motif.cover_aspect/1`), and a
  shape is not a frame: a portrait picture at 2:1 loses over half its height,
  and cropping to the middle is how a group shot loses its heads. So each cover
  carries a focus – `%{"x", "y"}` from 0 to 1 across the picture – and every
  surface that crops it (the event's banner, the opening screen, the home's
  cards) aligns its crop to that point.

  Two ways it gets there, and the host's wins:

    * AUTOMATICALLY, when a cover is set or first seen without one: libvips'
      attention crop reads the picture (edges, skin tones, saturation – what an
      eye goes to) and its centre of attention is the point. A background job,
      because it downloads the picture (`Workers.CoverFocus`). Production only,
      like the thumbnails: without libvips there is no automatic point and the
      crop stays centred.
    * BY THE HOST, dragging the photo in the Look sheet. Never overwritten by
      the automatic pass; a host can hand it back ("Let Mimi choose").

  ZOOM (COVER-PLAN §5, owner Sep 28 2026): the host can also zoom in, 1 to 3,
  about the point – `"zoom"` beside it. Every crop scales by it around the
  point, so the point stays where it was and the frame closes in on it.

  `"for"` is the cover the point was set on, so a new picture never wears the
  old one's point – no clean-up is needed when the cover changes, a stale
  point is simply not read. Test seams: `:cover_focus_finder` (a 1-arity fun,
  bytes → `{:ok, {x, y}}` | `:error`) and `:cover_focus_fetch` (url → bytes).
  """

  require Logger

  alias Autogenesis.{Motif, Repo, Sandbox}

  @operation Module.concat([Vix, Vips, Operation])
  @image Module.concat([Vix, Vips, Image])

  # The picture is read small: attention does not need detail, and the point
  # is a fraction of the picture either way.
  @read_edge 400

  @doc """
  The cover's current point, `%{"x", "y"}` – with `"zoom"` when the host
  zoomed in – or nil (centre, not zoomed).
  """
  def for_build(build) when is_map(build) do
    with cover when is_binary(cover) <- Motif.cover_for(build),
         %{"x" => x, "y" => y, "for" => ^cover} = focus <- Map.get(build, :cover_focus) do
      case focus["zoom"] do
        z when is_number(z) and z > 1 -> %{"x" => x, "y" => y, "zoom" => z}
        _ -> %{"x" => x, "y" => y}
      end
    else
      _ -> nil
    end
  end

  def for_build(_), do: nil

  @doc "Who set the current point: \"host\", \"auto\" or nil."
  def set_by(build) do
    with cover when is_binary(cover) <- Motif.cover_for(build),
         %{"by" => by, "for" => ^cover} <- Map.get(build, :cover_focus) do
      by
    else
      _ -> nil
    end
  end

  @doc """
  Where the share card and the poster place the photo (Sep 27 2026): the
  point and the picture's own size, `%{x, y, w, h}`, for a cover-crop aligned
  exactly as the app's is. nil – drawn centred, as before – when there is no
  point or the size cannot be read. `spec` is `ShareCard.Assets.cover_spec/1`'s.
  """
  def placement({:image_cover, "data:" <> uri}, build) do
    with %{"x" => x, "y" => y} = focus <- for_build(build),
         [_, b64] <- String.split(uri, ";base64,", parts: 2),
         {:ok, bytes} <- Base.decode64(b64),
         {:ok, {w, h}} <- Autogenesis.ImageSize.of(bytes) do
      %{x: x, y: y, w: w, h: h, zoom: Map.get(focus, "zoom", 1.0)}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def placement(_, _), do: nil

  @doc """
  The `<image>` attributes that cover a `fw`×`fh` frame with the picture,
  aligned at the point – the same answer as the app's
  `Alignment(2x − 1, 2y − 1)`: the overflow is split x : (1 − x) across and
  y : (1 − y) down. A zoom scales the picture about the point, which the same
  split keeps where it was (the app's `Transform.scale` about the alignment).
  """
  def cover_rect(%{x: x, y: y, w: w, h: h} = place, fw, fh) when w > 0 and h > 0 do
    scale = max(fw / w, fh / h) * max(Map.get(place, :zoom, 1.0) * 1.0, 1.0)
    dw = w * scale
    dh = h * scale
    {(fw - dw) * x, (fh - dh) * y, dw, dh}
  end

  @doc "Can this server find a point on its own (libvips, or the test seam)?"
  def available? do
    is_function(Application.get_env(:autogenesis, :cover_focus_finder), 1) or Code.ensure_loaded?(@operation)
  end

  @doc """
  Queue the automatic look for an event whose cover has no point yet. Cheap
  when there is nothing to do; the job is unique per event.
  """
  def ensure(build) when is_map(build) do
    if available?() and is_binary(Motif.cover_for(build)) and is_nil(set_by(build)) do
      schedule(build.id)
    end

    :ok
  rescue
    _ -> :ok
  end

  def ensure(_), do: :ok

  def schedule(build_id) when is_integer(build_id) do
    %{"build_id" => build_id}
    |> Autogenesis.Workers.CoverFocus.new()
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.warning("CoverFocus.schedule failed for #{build_id}: #{Exception.message(e)}")
      :ok
  end

  @doc """
  The host's own point, as the attrs `motif_changeset/2` takes – or, with
  `:auto`, the host handing the choice back (the automatic look runs again).
  """
  def host_attrs(build, :auto) do
    if is_binary(Motif.cover_for(build)), do: {:ok, %{cover_focus: nil}}, else: {:error, "There is no photo to frame."}
  end

  def host_attrs(build, {x, y}) when is_number(x) and is_number(y), do: host_attrs(build, {x, y, nil})

  def host_attrs(build, {x, y, zoom}) when is_number(x) and is_number(y) do
    case Motif.cover_for(build) do
      cover when is_binary(cover) ->
        focus = %{"x" => clamp(x), "y" => clamp(y), "by" => "host", "for" => cover}

        # Zoomed in, 1–3 (COVER-PLAN §5); 1 or nothing is not zoomed.
        focus =
          case zoom do
            z when is_number(z) and z > 1 -> Map.put(focus, "zoom", Float.round(min(z, 3) * 1.0, 2))
            _ -> focus
          end

        {:ok, %{cover_focus: focus}}

      _ ->
        {:error, "There is no photo to frame."}
    end
  end

  def host_attrs(_, _), do: {:error, "That isn't a point on the photo."}

  @doc """
  The automatic look, for one event (the worker's body). Writes only while
  the cover is the one it read and no host has chosen a point.
  """
  def run(build_id) when is_integer(build_id) do
    with %{} = build <- Sandbox.get_build(build_id),
         cover when is_binary(cover) <- Motif.cover_for(build),
         nil <- set_by(build),
         {:ok, bytes} <- fetch(cover),
         {:ok, {x, y}} <- find(bytes),
         # Read again: the host may have dragged it, or changed the picture,
         # while the picture was downloading.
         %{} = fresh <- Sandbox.get_build(build_id),
         ^cover <- Motif.cover_for(fresh),
         nil <- set_by(fresh),
         {:ok, updated} <-
           fresh
           |> Sandbox.Build.motif_changeset(%{cover_focus: %{"x" => clamp(x), "y" => clamp(y), "by" => "auto", "for" => cover}})
           |> Repo.update() do
      announce(updated)
      Autogenesis.Funnel.track("cover_focus_set", %{build_id: build_id, props: %{"by" => "auto"}})
      :ok
    else
      _ -> :ok
    end
  rescue
    e ->
      Logger.warning("CoverFocus.run failed for #{build_id}: #{Exception.message(e)}")
      :ok
  end

  @doc """
  The centre of attention of a picture, as `{x, y}` from 0 to 1 of the
  upright picture. `:error` without libvips or on a picture it cannot read.
  """
  def find(bytes) when is_binary(bytes) do
    case Application.get_env(:autogenesis, :cover_focus_finder) do
      f when is_function(f, 1) -> f.(bytes)
      _ -> vips_find(bytes)
    end
  rescue
    _ -> :error
  end

  defp vips_find(bytes) do
    if Code.ensure_loaded?(@operation) do
      with {:ok, img} <- apply(@operation, :thumbnail_buffer, [bytes, @read_edge, [height: @read_edge, size: :VIPS_SIZE_DOWN]]) do
        w = apply(@image, :width, [img])
        h = apply(@image, :height, [img])
        side = max(1, div(min(w, h), 2))

        # libvips names the outputs "attention-x" / "attention-y" (checked in a
        # Linux container, Sep 27 2026); the underscored spelling is accepted
        # too in case vix ever normalises them.
        with {:ok, {_crop, %{} = meta}} <-
               apply(@operation, :smartcrop, [img, side, side, [interesting: :VIPS_INTERESTING_ATTENTION]]),
             ax when is_number(ax) <- meta[:"attention-x"] || meta[:attention_x],
             ay when is_number(ay) <- meta[:"attention-y"] || meta[:attention_y],
             true <- w > 0 and h > 0 do
          {:ok, {ax / w, ay / h}}
        else
          _ -> :error
        end
      else
        _ -> :error
      end
    else
      :error
    end
  end

  # The picture's bytes – the share card's own fetch and cache. Test seam
  # `:cover_focus_fetch` (a 1-arity fun, url → `{:ok, bytes}` | `:error`).
  defp fetch(url) do
    case Application.get_env(:autogenesis, :cover_focus_fetch) do
      f when is_function(f, 1) -> f.(url)
      _ -> Autogenesis.ShareCard.Assets.cover_bytes(url)
    end
  end

  defp clamp(v), do: v |> max(0.0) |> min(1.0) |> Kernel.*(1.0) |> Float.round(3)

  # Open pages redraw with the point; the host's home card reads it again.
  defp announce(build) do
    Phoenix.PubSub.broadcast(Autogenesis.PubSub, "build_#{build.id}", {:cover_focus_changed, build.id})

    if build.owner_id,
      do: Phoenix.PubSub.broadcast(Autogenesis.PubSub, "user_builds_#{build.owner_id}", {:build_artwork, build.id})
  rescue
    _ -> :ok
  end
end
