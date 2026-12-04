defmodule AutogenesisWeb.FileController do
  @moduledoc """
  Credentialed proxy for PRIVATE uploaded files (images/PDFs). The S3 bucket is
  never public; the browser/mobile client fetches `/files/<key>` and we stream
  the object back using the server's S3 credentials. Access is scoped to the
  upload prefix in `Uploads.servable/1`; keys are unguessable UUIDs.

  `?w=640` asks for the grid thumbnail instead (`Autogenesis.Thumbnails`). Any
  other width, or none, is the original — there is exactly one thumbnail size.

  STREAMED, NOT BUFFERED (Sep 17 2026). This route is unauthenticated, and it
  used to read the whole object into memory before answering — so anybody
  holding one link to a large object could make the server hold it once per
  request. It now reads `Uploads.serve_chunk_bytes/0` at a time with Range
  requests and passes each chunk on: a photo is one request to storage, and
  nothing is ever held whole.

  A TAKEN-DOWN PHOTO IS A 404 at once (`Uploads.removed?/1`), its thumbnail
  too, and the answer is `private, max-age=86400` rather than a public
  year-long immutable cache — a removal can only be as prompt as the cache in
  front of it, and a shared cache must not keep somebody's photograph at all.
  `x-content-type-options: nosniff` rides every answer: the type comes from
  the key's extension, and a browser must not second-guess it into HTML.

  AN ORIGINAL IS NEVER THE FILE AS TAKEN (UX-AUDIT-4 L2): a picture goes out
  without its metadata – the place it was taken above all – whether or not
  its stored copy has been cleaned yet. See `original/3`.
  """
  use AutogenesisWeb, :controller

  alias Autogenesis.{ImageMeta, Thumbnails, Uploads}
  alias Autogenesis.Workers.ImageScrub

  @cache "private, max-age=86400"
  @cache_short "private, max-age=300"

  def show(conn, %{"key" => segments} = params) when is_list(segments) do
    key = Enum.join(segments, "/")
    conn = put_resp_header(conn, "x-content-type-options", "nosniff")

    case Uploads.servable(key) do
      {:error, :forbidden} ->
        send_resp(conn, 403, "Forbidden")

      {:error, :removed} ->
        # MODERATION: a picture Mimi is holding is still the HOST's to look
        # at — the desk row carries a signed pass for exactly this key
        # (`Screening.preview_url/1`). Never cached.
        if Autogenesis.Screening.preview_ok?(Uploads.original_key(key), params["preview"]) do
          original(conn, key, "no-store")
        else
          Autogenesis.Funnel.track("upload_removed_served", %{
            props: %{"thumb" => thumbnail_request?(params, key) or key != Uploads.original_key(key)}
          })

          conn
          |> put_resp_header("cache-control", "no-store")
          |> send_resp(404, "Not found")
        end

      :ok ->
        cond do
          thumbnail_request?(params, key) ->
            thumbnail(conn, key, requested_width(params))

          # SAVING A PICTURE (Autogenesis.MediaExport): the same original, sent as
          # an attachment so a browser keeps it instead of opening it.
          Map.get(params, "download") == "1" ->
            conn
            |> put_resp_header("content-disposition", AutogenesisWeb.AlbumZipController.disposition(download_name(key)))
            |> original(key, @cache)

          true ->
            original(conn, key, @cache)
        end
    end
  end

  def show(conn, _params), do: send_resp(conn, 404, "Not found")

  @doc false
  # The name a person would recognise: the uploaded file's own, with the
  # upload's uuid prefix taken off.
  def download_name(key) do
    key
    |> Path.basename()
    |> String.replace(~r/^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}-/, "")
    |> case do
      "" -> "photo"
      name -> name
    end
  end

  @doc false
  # Exactly the one width, on an uploaded image. Anything else — another
  # width, a file that is not a picture, a thumbnail's own key — is the
  # original's route, so no request can make the server render a new size.
  def thumbnail_request?(params, key) do
    requested_width(params) != nil and Uploads.thumbable?(key)
  end

  # One of the closed list (640 for a grid, 1280 for the viewer), or nil.
  defp requested_width(params) do
    Enum.find(Uploads.thumb_widths(), &(Map.get(params, "w") == Integer.to_string(&1)))
  end

  # No libvips (development): there will never be a thumbnail, so this is
  # exactly the original's response — without first asking S3 for a thumbnail
  # that cannot exist, which put a wasted round trip in front of every tile.
  defp thumbnail(conn, key, width) do
    if Thumbnails.available?() do
      case Uploads.fetch_thumb(key, width) do
        {:ok, bytes} ->
          # MEDIA-AUDIT S1: when direct media is on, the made size goes from
          # storage to the device – the app hands out a short-lived signed
          # address (the takedown was checked above) instead of carrying the
          # bytes. The read above proved it exists; a failed sign falls back
          # to sending it ourselves.
          case Uploads.direct_thumb_url(key, width) do
            {:ok, url} ->
              conn
              |> put_resp_header("cache-control", "private, max-age=300")
              |> put_resp_header("location", url)
              |> send_resp(302, "")

            :off ->
              send_bytes(conn, bytes, "image/webp", @cache)
          end

        :missing ->
          # Not made yet — a photo from before thumbnails, or one uploaded a
          # moment ago. Ask for it, and serve the original meanwhile with a
          # SHORT cache: this URL is the thumbnail's, and caching the original
          # under it for a day would mean this device never sees the
          # thumbnail at all.
          Thumbnails.schedule(key)
          original(conn, key, @cache_short)
      end
    else
      original(conn, key, @cache)
    end
  end

  # The first chunk decides the answer: a miss is a 404 before any header
  # goes out; an object that fits is one plain response with its length; a
  # bigger one is chunked, a Range request per chunk.
  #
  # NO PHOTO LEAVES WITH ITS METADATA (UX-AUDIT-4 L2). Full view and Save both
  # come through here, so a picture is stripped of the place it was taken
  # (`Autogenesis.ImageMeta`) on the way out, orientation kept, and its
  # stored copy is queued to be cleaned for good (`Workers.ImageScrub`). A
  # photo that fits the first chunk is stripped in hand. A bigger one whose
  # first chunk shows metadata is the ONE case read whole (capped at the
  # upload limit, `Uploads.serve/1`): it is self-healing – once the stored
  # copy is clean, it streams like every other – and a streamed answer could
  # not drop what sits at a WebP's end or after a JPEG's image.
  defp original(conn, key, cache_control) do
    chunk_bytes = Uploads.serve_chunk_bytes()
    type = Uploads.serve_content_type(key)

    case Uploads.read_range(key, 0, chunk_bytes - 1) do
      {:ok, bytes, total} when total <= byte_size(bytes) ->
        send_bytes(conn, ImageScrub.served(key, bytes, "served"), type, cache_control)

      {:ok, bytes, total} ->
        if Uploads.thumbable?(key) and ImageMeta.dirty?(bytes) do
          case Uploads.serve(key) do
            {:ok, whole, _type} -> send_bytes(conn, ImageScrub.served(key, whole, "served"), type, cache_control)
            {:error, :forbidden} -> send_resp(conn, 403, "Forbidden")
            {:error, _} -> send_resp(conn, 404, "Not found")
          end
        else
          conn =
            conn
            |> put_resp_content_type(type, nil)
            |> put_resp_header("cache-control", cache_control)
            |> send_chunked(200)

          stream_rest(conn, key, bytes, byte_size(bytes), total, chunk_bytes)
        end

      {:error, :forbidden} ->
        send_resp(conn, 403, "Forbidden")

      {:error, _} ->
        send_resp(conn, 404, "Not found")
    end
  end

  # Headers are out, so a storage failure mid-way can only end the response
  # early — the client sees a short body, never a mixed one.
  defp stream_rest(conn, key, bytes, sent, total, chunk_bytes) do
    case chunk(conn, bytes) do
      {:ok, conn} when sent >= total ->
        conn

      {:ok, conn} ->
        last = min(sent + chunk_bytes, total) - 1

        case Uploads.read_range(key, sent, last) do
          {:ok, next, _} when byte_size(next) > 0 ->
            stream_rest(conn, key, next, sent + byte_size(next), total, chunk_bytes)

          _ ->
            conn
        end

      {:error, _} ->
        conn
    end
  end

  defp send_bytes(conn, bytes, content_type, cache_control) do
    conn
    |> put_resp_content_type(content_type, nil)
    |> put_resp_header("cache-control", cache_control)
    |> send_resp(200, bytes)
  end
end
