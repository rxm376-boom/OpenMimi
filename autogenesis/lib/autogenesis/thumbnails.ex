defmodule Autogenesis.Thumbnails do
  @moduledoc """
  GRID THUMBNAILS — a 640px WebP beside every uploaded image (Sep 2026).

  Every picture on a grid — the album, the memory wall — used to be the whole
  original: up to the image upload cap, downloaded through the `/files` proxy
  and decoded at full size to fill a 190px tile. A 120-photo album page was
  hundreds of megabytes on first open.

  ## Why the server makes them, not the device

  The device shrinks what it uploads (to ~2048px, which is what makes a
  guest's upload fast), but the THUMBNAIL is made here, for three reasons that
  are all about the product rather than the code:

    * EVERY photo gets one — those uploaded before this existed, those from an
      app version still in somebody's pocket, and every upload door a
      generated page has. A device-made thumbnail covers none of those.
    * A size can change later without anybody re-uploading.
    * The thumbnail is guaranteed to BE the photo. A device-made one is a
      second upload a client chooses, and a host approving photos from a grid
      would be approving a picture they never saw.

  ## libvips, production only

  `vix` (libvips) makes a thumbnail with shrink-on-load — tens of
  milliseconds and little memory for a phone photo — and autorotates from
  EXIF and strips metadata on the way out. It has no Windows build, so it is
  a `:prod`-only dependency (mix.exs) and every call here goes through
  `available?/0`. Without it nothing breaks: the proxy serves the original
  exactly as it did before, which is what development sees.

  The module is resolved at RUNTIME (`Module.concat`) so a dev/test compile,
  where it does not exist, has no undefined-module warning to print.
  """

  require Logger

  alias Autogenesis.Uploads

  @operation Module.concat([Vix, Vips, Operation])
  @image Module.concat([Vix, Vips, Image])

  @doc "Is libvips here to make thumbnails with?"
  def available?, do: Code.ensure_loaded?(@operation)

  @doc """
  Ask for `key`'s thumbnail. A no-op for anything that is not an uploaded
  image, or where libvips is absent. `delay:` seconds before the first try
  (the presign schedules one before the client has uploaded anything).
  Duplicate asks for the same key collapse (the worker is unique on it).
  """
  def schedule(key, opts \\ []) do
    if available?() and Uploads.thumbable?(key) do
      delay = Keyword.get(opts, :delay, 0)

      %{"key" => key}
      |> Autogenesis.Workers.Thumbnail.new(schedule_in: delay)
      |> Oban.insert()
    end

    :ok
  rescue
    e ->
      Logger.warning("Thumbnails.schedule failed for #{key}: #{Exception.message(e)}")
      :ok
  end

  @doc """
  An image's bytes in, a WebP thumbnail's bytes out: `{:ok, webp}` or
  `{:error, reason}`.

  `thumbnail_buffer` fits the image INSIDE a width x width box — a portrait
  photo keeps its shape, so a cover-cropped tile still has pixels to spare —
  never enlarges a small one, and turns it upright from its EXIF orientation.
  `strip` drops the metadata, the location a device wrote into it included.
  """
  def render(bytes, w \\ Uploads.thumb_width()) when is_binary(bytes) do
    if available?() do
      with {:ok, img} <- apply(@operation, :thumbnail_buffer, [bytes, w, [height: w, size: :VIPS_SIZE_DOWN]]),
           {:ok, webp} <- apply(@image, :write_to_buffer, [img, ".webp[Q=75,strip]"]) do
        {:ok, webp}
      end
    else
      {:error, :unavailable}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end
end
