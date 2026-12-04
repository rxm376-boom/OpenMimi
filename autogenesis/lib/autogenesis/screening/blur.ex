defmodule Autogenesis.Screening.Blur do
  @moduledoc """
  BLUR INSTEAD OF KEEPING OUT (owner, Sep 27 2026) – the picture half.

  "Right now we enable 'don't allow logos', but we should also provide
  auto-actions … that would allow that photo to be submitted but just with a
  blurred photo." When the host allows it and Mimi says a blur fixes it, the
  problem's parts are covered and the photo goes up. `Autogenesis.Screening`
  decides WHEN; this module is the pixels and the files.

  ## The pixels (libvips, production only)

  `render/3` turns the picture upright (EXIF), blurs each box heavily enough
  that a logo or a plate cannot be read back out, and writes it in the key's
  own format with the metadata stripped. Boxes are on a 0–1000 scale of the
  upright picture – the same picture the model looked at (`model_copy/1` is
  upright too) – padded a little, because a box drawn tight to a logo misses
  its edge.

  libvips has no Windows build, so this is `Thumbnails`' arrangement: the
  module is resolved at runtime and every call asks `available?/0`. Without it
  (development) there is no blur, and a flagged picture is kept out exactly as
  it was before blur existed.

  ## The files: one copy for everyone

  The blurred picture takes the ORIGINAL'S KEY (`swap_in/3`), and the original
  moves to a new key of its own, held (the proxy 404s it) and never deleted,
  for the host's desk and for "Share the original". So every place that reads
  the photo – the album, the memory, thumbnails, Save, the zip, the public
  memory, a friend's alert – gets the blurred one without being told about
  blur at all. The thumbnail made from the original is deleted and made again.

  The photo's key is held while it is swapped, so the metadata cleaner and
  the thumbnail maker (both read through `Uploads.fetch_original/1`, which
  refuses a held key) cannot read the original on one side of the swap and
  write it back on the other.

  ## The model's copy

  `model_copy/1` is the picture shrunk to what the model looks at anyway
  (1568px on the long edge, about 1.15 megapixels): the model sees the same
  pixels, the request is a fraction of the size, and the answer comes sooner.
  Without libvips it is the original, unchanged.

  Test seams: `:screening_blur` (a 3-arity fun: bytes, boxes, ext) for the
  pixels, `:screening_blur_store` (a module with `read/1`, `put/2`,
  `drop_thumb/1`) for the files.
  """

  require Logger

  alias Autogenesis.Uploads

  @operation Module.concat([Vix, Vips, Operation])
  @image Module.concat([Vix, Vips, Image])

  # What the model looks at: the long edge and the pixel count Anthropic
  # shrinks a picture to before reading it.
  @model_edge 1568
  @model_pixels 1_150_000

  # A box grows by this share of its own size on each side.
  @pad 0.08

  # No more boxes than this: a picture that needs more is not one a blur fixes.
  @max_boxes 8

  # Formats a blur is written back in. A GIF may move, and a still blur of one
  # frame is not the picture; it is kept out instead.
  @exts ~w(.jpg .jpeg .png .webp)

  def max_boxes, do: @max_boxes

  @doc "Can this server blur (libvips, or the test seam)?"
  def available? do
    is_function(Application.get_env(:autogenesis, :screening_blur), 3) or Code.ensure_loaded?(@operation)
  end

  @doc "Is this upload key a picture a blur can be written back into?"
  def blurrable_key?(key) when is_binary(key) do
    Uploads.thumbable?(key) and String.downcase(Path.extname(key)) in @exts
  end

  def blurrable_key?(_), do: false

  # ── the pixels ─────────────────────────────────────────────────────────────

  @doc """
  The picture with every box blurred, in the format of `ext` (".jpg", ".png",
  ".webp"), upright and without metadata. `{:ok, bytes}` | `{:error, reason}`.
  """
  def render(bytes, boxes, ext) when is_binary(bytes) and is_list(boxes) and is_binary(ext) do
    case Application.get_env(:autogenesis, :screening_blur) do
      f when is_function(f, 3) -> f.(bytes, boxes, ext)
      _ -> vips_render(bytes, boxes, ext)
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp vips_render(bytes, boxes, ext) do
    if Code.ensure_loaded?(@operation) do
      # thumbnail_buffer at a size it never reaches is libvips' "upright, not
      # resized": it applies the EXIF orientation and never enlarges.
      with {:ok, img} <- apply(@operation, :thumbnail_buffer, [bytes, 100_000, [height: 100_000, size: :VIPS_SIZE_DOWN]]) do
        w = apply(@image, :width, [img])
        h = apply(@image, :height, [img])

        boxes
        |> Enum.take(@max_boxes)
        |> Enum.reduce_while({:ok, img}, fn box, {:ok, acc} ->
          case blur_box(acc, pixels(box, w, h)) do
            {:ok, next} -> {:cont, {:ok, next}}
            other -> {:halt, other}
          end
        end)
        |> case do
          {:ok, out} -> apply(@image, :write_to_buffer, [out, save_suffix(ext)])
          other -> other
        end
      end
    else
      {:error, :unavailable}
    end
  end

  defp blur_box(img, {left, top, bw, bh}) when bw > 1 and bh > 1 do
    # Heavy on purpose: a quarter of the box's longer side, so a logo's
    # letters or a plate's characters are gone, not softened.
    sigma = max(max(bw, bh) / 4, 12.0) * 1.0

    with {:ok, part} <- apply(@operation, :extract_area, [img, left, top, bw, bh]),
         {:ok, soft} <- apply(@operation, :gaussblur, [part, sigma]) do
      apply(@operation, :insert, [img, soft, left, top])
    end
  end

  defp blur_box(img, _), do: {:ok, img}

  @doc false
  # A 0–1000 box → a pixel rectangle on a w×h picture, padded and clamped.
  def pixels([ymin, xmin, ymax, xmax], w, h) do
    pad_x = (xmax - xmin) * @pad
    pad_y = (ymax - ymin) * @pad
    # Multiply before dividing: 0.316 × 500 is not 158 in floating point.
    left = clamp(floor((xmin - pad_x) * w / 1000), 0, w - 1)
    top = clamp(floor((ymin - pad_y) * h / 1000), 0, h - 1)
    right = clamp(ceil((xmax + pad_x) * w / 1000), left + 1, w)
    bottom = clamp(ceil((ymax + pad_y) * h / 1000), top + 1, h)
    {left, top, right - left, bottom - top}
  end

  def pixels(_, _, _), do: {0, 0, 0, 0}

  defp clamp(v, lo, hi), do: v |> max(lo) |> min(hi)

  defp save_suffix(ext) do
    case String.downcase(ext) do
      ".png" -> ".png[strip]"
      ".webp" -> ".webp[Q=90,strip]"
      _ -> ".jpg[Q=90,strip]"
    end
  end

  # ── the model's copy ───────────────────────────────────────────────────────

  @doc """
  The picture as the model will look at it: upright, no bigger than 1568px on
  its long edge and about 1.15 megapixels, as a JPEG. `{bytes, media_type}`;
  the original and nil when there is no libvips or it cannot be read.
  """
  def model_copy(bytes) when is_binary(bytes) do
    if Code.ensure_loaded?(@operation) do
      with {:ok, img} <- apply(@image, :new_from_buffer, [bytes]),
           w when is_integer(w) and w > 0 <- apply(@image, :width, [img]),
           h when is_integer(h) and h > 0 <- apply(@image, :height, [img]) do
        scale = Enum.min([1.0, @model_edge / max(w, h), :math.sqrt(@model_pixels / (w * h))])

        if scale >= 1.0 do
          {bytes, nil}
        else
          # A square box of the long edge fits the picture either way up,
          # whichever way its EXIF turns it.
          edge = max(1, floor(max(w, h) * scale))

          with {:ok, small} <- apply(@operation, :thumbnail_buffer, [bytes, edge, [height: edge, size: :VIPS_SIZE_DOWN]]),
               {:ok, jpeg} <- apply(@image, :write_to_buffer, [small, ".jpg[Q=85,strip]"]) do
            {jpeg, "image/jpeg"}
          else
            _ -> {bytes, nil}
          end
        end
      else
        _ -> {bytes, nil}
      end
    else
      {bytes, nil}
    end
  rescue
    _ -> {bytes, nil}
  end

  # ── the files ──────────────────────────────────────────────────────────────

  @hold_forever_seconds 100 * 365 * 86_400

  @doc """
  A new key beside `key`, in its uploader's folder and its format:
  `prompt-uploads/<id>/<uuid>-<tag><ext>`. Account deletion takes it with
  the rest of that folder.
  """
  def sibling_key(key, tag) when is_binary(key) do
    folder = key |> Path.dirname()
    "#{folder}/#{Ecto.UUID.generate()}-#{tag}#{String.downcase(Path.extname(key))}"
  end

  @doc """
  Keep a made blur beside the photo, held (host preview only), until a host or
  Mimi puts it in. `{:ok, blur_key}` | `{:error, reason}`.
  """
  def keep(key, blurred, build_id) do
    blur_key = sibling_key(key, "blurred")

    with :ok <- store().put(blur_key, blurred) do
      hold([blur_key], build_id)
      {:ok, blur_key}
    end
  end

  @doc """
  PUT THE BLUR IN: the original moves to a held key of its own, the blur takes
  the photo's key, and the old thumbnail goes. `{:ok, original_key}` |
  `{:error, reason}`. `hold?` says whether the caller already holds the key
  (a page picture waiting for its check); otherwise it is held for the swap
  and let go after.
  """
  def swap_in(key, blur_key, build_id, already_held? \\ false) do
    unless already_held?, do: hold([key], build_id)

    try do
      with {:ok, original} <- store().read(key),
           {:ok, blurred} <- store().read(blur_key),
           original_key = sibling_key(key, "original"),
           :ok <- store().put(original_key, original),
           _ = hold([original_key], build_id),
           :ok <- store().put(key, blurred) do
        store().drop_thumb(key)
        {:ok, original_key}
      end
    after
      unless already_held?, do: Uploads.unmark_removed([key])
    end
  end

  @doc "TAKE THE BLUR OUT: the original back at the photo's key. `:ok` | `{:error, reason}`."
  def swap_out(key, original_key, build_id, already_held? \\ false) do
    unless already_held?, do: hold([key], build_id)

    try do
      with {:ok, original} <- store().read(original_key),
           :ok <- store().put(key, original) do
        store().drop_thumb(key)
        :ok
      end
    after
      unless already_held?, do: Uploads.unmark_removed([key])
    end
  end

  @doc "A picture's bytes from the store, held or not. `{:ok, bytes}` | `{:error, _}`."
  def read(key), do: store().read(key)

  defp hold(keys, build_id) do
    Uploads.mark_removed(keys,
      reason: "screening",
      build_id: build_id,
      blocks_serving: true,
      grace: @hold_forever_seconds
    )
  end

  defp store, do: Application.get_env(:autogenesis, :screening_blur_store) || __MODULE__.Store

  defmodule Store do
    @moduledoc false
    # The real files: the upload bucket through `Uploads`.
    alias Autogenesis.Uploads

    def read(key), do: Uploads.read_image_held(key)

    def put(key, bytes), do: Uploads.put_original(key, bytes)

    def drop_thumb(key) do
      Uploads.delete_thumb(key)
      Autogenesis.Thumbnails.schedule(key, delay: 5)
      :ok
    end
  end
end
