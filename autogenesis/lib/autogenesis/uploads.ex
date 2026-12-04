defmodule Autogenesis.Uploads do
  @moduledoc """
  Prompt-time (and in-app) file uploads: presigned S3 PUTs out, validated
  fetches back in.

  ## Security model

  The client NEVER sends file bytes over the channel and the server NEVER
  fetches arbitrary client URLs:

    1. Client asks for a presigned PUT for a declared {filename, kind, size}.
       We validate kind + extension + content-type against an allowlist,
       refuse a size over the kind's upload cap, count it against the
       account's burst and daily quotas, namespace the key under
       `prompt-uploads/<user_id>/<uuid>-…`, and SIGN BOTH `content-length`
       AND `content-type` into the URL (SigV4 signed headers). S3 rejects a
       PUT whose length or type differs from what was signed, so the link
       carries exactly the declared bytes and nothing larger. The link lives
       120 seconds.
    2. Client PUTs directly to S3.
    3. Client hands back the file URL. Before USE we verify the URL is under
       OUR bucket + prefix (SSRF guard), HEAD the object and refuse it over
       the cap, read it with a bounded Range (never more than cap + 1 bytes),
       and sniff magic bytes — the client's declared MIME is never trusted.

  An app from before the size was signed sends no size and is refused with
  words asking for an update: an unconstrained link is never minted.

  Upload limits bound signed writes. Read limits separately bound the bytes
  returned by the file proxy and attachment readers. Personal agents handle
  document interpretation. Phoenix validates files and parses CSV data.

  ## Removal

  Taking a photo down (`mark_removed/2`) makes its key 404 at once through
  `removed?/1`, and `Workers.UploadReclaimer` deletes the original and its
  thumbnail after a grace, only when nothing else still references the key
  (`reference/1`). Undo lifts the mark (`unmark_removed/1`). A HIDDEN photo is
  not removed and keeps its file.
  """

  require Logger

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.Repo
  alias Autogenesis.Uploads.Removal

  def bucket do
    Application.fetch_env!(:autogenesis, :upload_bucket) ||
      raise "Configure S3_BUCKET for uploads and share-card storage"
  end
  @prefix "prompt-uploads"

  # What a presigned link accepts, per kind — signed into the link itself.
  # Images: the app shrinks JPEG/PNG to 2048px (~0.5–1.5MB) before upload;
  # WebP/GIF go as taken, and 15MB is well above any real one. The rest match
  # their read caps below, so nothing is stored that could never be read.
  @max_upload_bytes %{
    "image" => 15_000_000,
    "csv" => 2_000_000,
    "pdf" => 8_000_000,
    "audio" => 2_000_000
  }

  # A presigned link is used the moment it is minted; two minutes is plenty
  # for the PUT to START (S3 checks expiry at the start of the request).
  @link_seconds 120

  # Per ACCOUNT, across every door (prompt attachments, the drop, voice,
  # avatars). The per-event guard in BuildChannel.Access is the other layer.
  @user_burst [{30, 60}]
  @user_daily_count [{1_000, 86_400}]
  @user_daily_bytes [{3_000_000_000, 86_400}]

  @update_app "Update Mimi to add files – this version can't upload any more."

  @max_image_bytes 4_500_000
  @max_csv_bytes 2_000_000
  @max_pdf_bytes 8_000_000
  # 60s clip cap (product decision). AAC/opus at a sane bitrate is well under
  # 1MB/min; 2MB leaves headroom for higher-bitrate native recordings.
  @max_audio_bytes 2_000_000

  @image_types %{
    "image/png" => ".png",
    "image/jpeg" => ".jpg",
    "image/webp" => ".webp",
    "image/gif" => ".gif"
  }

  @csv_types ["text/csv", "text/plain", "application/vnd.ms-excel", "text/tab-separated-values"]
  @csv_exts [".csv", ".tsv", ".txt"]

  # In-app voice recordings. Native `record` emits AAC in an MP4/M4A container
  # (audio/mp4 | audio/aac); web MediaRecorder emits Opus in WebM/OGG
  # (audio/webm | audio/ogg). MP3 is allowed for completeness. The container's
  # mime is stored alongside the URL so the player can branch on it.
  @audio_types %{
    "audio/mp4" => ".m4a",
    "audio/aac" => ".m4a",
    "audio/mpeg" => ".mp3",
    "audio/webm" => ".webm",
    "audio/ogg" => ".ogg"
  }
  @audio_exts [".m4a", ".aac", ".mp3", ".webm", ".ogg"]

  @kinds ["image", "csv", "pdf", "audio"]

  @doc """
  Shape-check client-declared attachment descriptors (channel input). Only
  {kind, url, name} survive, only known kinds, capped count. Everything
  else about the file is re-verified when fetched (URL prefix, size, magic
  bytes) — the descriptor is never trusted.
  """
  def sanitize_descriptors(attachments, cap \\ 5)

  def sanitize_descriptors(attachments, cap) when is_list(attachments) do
    attachments
    |> Enum.filter(&is_map/1)
    |> Enum.filter(fn a -> a["kind"] in @kinds and is_binary(a["url"]) end)
    |> Enum.map(fn a ->
      %{
        "kind" => a["kind"],
        "url" => a["url"],
        "name" => (is_binary(a["name"]) && a["name"]) || "file"
      }
    end)
    |> Enum.take(cap)
  end

  def sanitize_descriptors(_, _), do: []

  # ====================================================================
  # PRESIGN
  # ====================================================================

  @doc """
  Presign an upload. kind: "image" | "csv" | "pdf" | "audio".

  opts:
    * `:size` — the exact byte length the client will PUT. REQUIRED: it is
      signed into the link, and a request without one is refused (an app
      from before this, see the moduledoc).
    * `:door` / `:build_id` — telemetry only (`upload_refused`).

  Returns {:ok, %{upload_url, file_url, key, max_bytes}} | {:error, message}.
  """
  def presign(user_id, filename, content_type, kind, opts \\ [])

  def presign(user_id, filename, content_type, kind, opts)
      when is_integer(user_id) and is_binary(filename) and is_binary(content_type) and is_list(opts) do
    size = Keyword.get(opts, :size)

    refuse = fn reason, message ->
      track_refusal(reason, kind, user_id, opts)
      {:error, message}
    end

    cond do
      not allowed_type?(kind, filename, content_type) ->
        refuse.("bad_type", "Unsupported file type for #{kind}: #{filename} (#{content_type})")

      not (is_integer(size) and size > 0) ->
        refuse.("outdated_client", @update_app)

      size > max_upload_bytes(kind) ->
        refuse.("too_large", "That file is too big – the limit is #{div(max_upload_bytes(kind), 1_000_000)}MB.")

      not Autogenesis.SpamGuard.allow?({:upload_user, user_id}, @user_burst) ->
        refuse.("rate_limited", "You're adding files a bit too fast – give it a moment and try again.")

      not (Autogenesis.SpamGuard.allow?({:upload_user_day, user_id}, @user_daily_count) and
               Autogenesis.SpamGuard.allow_amount?({:upload_bytes_day, user_id}, size, @user_daily_bytes)) ->
        refuse.("quota", "You've added a lot of files today – try again tomorrow.")

      true ->
        sign(user_id, filename, content_type, kind, size)
    end
  end

  def presign(_, _, _, _, _), do: {:error, "invalid presign request"}

  @doc "The most bytes an upload link of this kind accepts."
  def max_upload_bytes(kind), do: Map.get(@max_upload_bytes, kind, 0)

  @doc """
  Record an upload refusal decided outside `presign/5` (a channel's
  per-event rate limit). reason: too_large | bad_type | rate_limited | quota |
  outdated_client | not_uploaded | removed | not_yours.
  """
  def track_refusal(reason, kind, user_id, opts \\ []) do
    Autogenesis.Funnel.track("upload_refused", %{
      user_id: user_id,
      build_id: Keyword.get(opts, :build_id),
      props: %{"reason" => reason, "kind" => to_string(kind), "door" => to_string(Keyword.get(opts, :door, "unknown"))}
    })
  end

  defp allowed_type?(kind, filename, content_type) do
    ext = filename |> Path.extname() |> String.downcase()

    case kind do
      "image" ->
        Map.has_key?(@image_types, content_type) and
          ext in (Map.values(@image_types) ++ [".jpeg"])

      "csv" ->
        content_type in @csv_types and ext in @csv_exts

      "pdf" ->
        content_type == "application/pdf" and ext == ".pdf"

      "audio" ->
        Map.has_key?(@audio_types, content_type) and ext in @audio_exts

      _ ->
        false
    end
  end

  defp sign(user_id, filename, content_type, kind, size) do
    safe_name = sanitize_filename(filename)
    key = "#{@prefix}/#{user_id}/#{Ecto.UUID.generate()}-#{safe_name}"

    # SIGNED HEADERS. Both go into X-Amz-SignedHeaders, so S3 recomputes the
    # signature from the request's own Content-Length and Content-Type and
    # refuses a PUT whose body is not exactly `size` bytes of this type. The
    # client sets neither by hand beyond Content-Type: every HTTP stack sends
    # the body's real length.
    headers = [{"content-length", Integer.to_string(size)}, {"content-type", content_type}]

    # presigned_url RAISES (not just {:error, _}) when AWS credentials are
    # missing/invalid — e.g. a prod deploy without AWS_ACCESS_KEY_ID /
    # AWS_SECRET_ACCESS_KEY. Rescue it so the channel returns a clean error
    # instead of crashing (which surfaced client-side as an opaque exception).
    try do
      case ExAws.Config.new(:s3)
           |> ExAws.S3.presigned_url(:put, bucket(), key, expires_in: @link_seconds, headers: headers) do
        {:ok, upload_url} ->
          # Every image upload in the product comes through here, so this is
          # the one place a thumbnail is asked for ahead of its first view.
          # Scheduled a little later — the PUT has not happened yet — and
          # retried by the worker until the original lands.
          #
          # The same for its metadata (UX-AUDIT-4 L2): the stored original is
          # rewritten without the place it was taken, whatever app or door
          # sent it (Workers.ImageScrub).
          if kind == "image" do
            Autogenesis.Thumbnails.schedule(key, delay: 20)
            Autogenesis.Workers.ImageScrub.schedule(key, delay: 20)
          end

          {:ok,
           %{
             upload_url: upload_url,
             # The object is PRIVATE — clients can't read S3 directly. Hand back
             # our own credentialed proxy URL (see serve/1 + /files/*key route)
             # so browsers/mobile can display it while the bucket stays private.
             file_url: file_url(key),
             key: key,
             max_bytes: max_upload_bytes(kind)
           }}

        {:error, reason} ->
          Logger.error("Uploads.presign failed: #{inspect(reason)}")
          {:error, "Could not create upload link"}
      end
    rescue
      e ->
        Logger.error("Uploads.presign crashed (check AWS creds/config): #{Exception.message(e)}")

        {:error, "File uploads aren't configured on the server yet."}
    end
  end

  # A stock photo is a few hundred KB at large2x; anything past this is not one.
  @adopt_cap 8_000_000

  @doc """
  MEDIA-AUDIT S3 – keep our OWN copy of a stock photo a host picked.

  A picked Pexels photo used to be stored as Pexels' address, so the cover on
  the page, the preview, the poster, the email and the loading screen all
  depended on a server we do not run, and broke silently the day the photo
  went. The photo is fetched once, checked by its magic bytes (JPEG or PNG
  only), and written under the owner's own upload prefix – so from here on it
  is an ordinary upload: served by `/files`, thumbnailed, scrubbed, framed,
  and cleaned up by the same rules.

  `{:ok, our_url}` or `:error`; every failure is `:error` and the caller
  keeps the provider's address rather than losing the host's pick. Off in
  test (`config :autogenesis, Autogenesis.Uploads, adopt_stock: false`).
  """
  def adopt_remote_image(url, owner_id) when is_binary(url) and is_integer(owner_id) do
    if Application.get_env(:autogenesis, __MODULE__, []) |> Keyword.get(:adopt_stock, true) do
      with {:ok, %{status: 200, body: bytes}} when is_binary(bytes) and byte_size(bytes) in 1..@adopt_cap <-
             Req.get(url, receive_timeout: 8_000, retry: false, decode_body: false, max_redirects: 2),
           {:ok, type} <- validate_content(bytes, "image"),
           true <- type in ["image/jpeg", "image/png"] do
        ext = if type == "image/png", do: ".png", else: ".jpg"
        key = "#{@prefix}/#{owner_id}/#{Ecto.UUID.generate()}-stock#{ext}"

        case ExAws.S3.put_object(bucket(), key, bytes, content_type: type) |> ExAws.request() do
          {:ok, _} ->
            Autogenesis.Thumbnails.schedule(key)
            {:ok, file_url(key)}

          other ->
            Logger.warning("Uploads.adopt_remote_image put failed: #{inspect(other)}")
            :error
        end
      else
        _ -> :error
      end
    else
      :error
    end
  rescue
    e ->
      Logger.warning("Uploads.adopt_remote_image failed: #{Exception.message(e)}")
      :error
  catch
    :exit, _ -> :error
  end

  def adopt_remote_image(_, _), do: :error

  @doc """
  Delete every private upload owned by a user. Used during permanent account
  deletion; the prefix is user-scoped, so it cannot touch another account.
  """
  def delete_user_uploads(user_id) when is_integer(user_id), do: delete_user_uploads(user_id, MapSet.new())

  def delete_user_uploads(_), do: {:error, :invalid_user}

  @doc """
  `delete_user_uploads/1` minus a KEEP SET: every key under the account's
  prefix is deleted except those whose original (`original_key/1`, so a kept
  picture keeps its thumbnail too) is in `keep`. Deleted BY KEY, a thousand
  per request, and a per-key error inside S3's 200 answer counts as a failure
  so the caller retries. `:ok` or `{:error, reason}`.
  """
  def delete_user_uploads(user_id, keep) when is_integer(user_id) do
    prefix = "#{@prefix}/#{user_id}/"
    keep = MapSet.new(keep)

    bucket()
    |> ExAws.S3.list_objects_v2(prefix: prefix)
    |> ExAws.stream!()
    |> Stream.map(& &1.key)
    |> Stream.filter(&String.starts_with?(&1, prefix))
    |> Stream.reject(&MapSet.member?(keep, original_key(&1)))
    |> Stream.chunk_every(1000)
    |> Enum.reduce_while(:ok, fn keys, :ok ->
      # ex_aws_s3 2.6 embeds "?delete" in the path. ExAws 2.8 encodes it
      # as an object key. Put the DeleteObjects subresource in the query so
      # the signer and S3 both receive POST /bucket/?delete=.
      delete = ExAws.S3.delete_multiple_objects(bucket(), keys, quiet: true)
      operation = %{delete | path: "/", params: Map.put(delete.params, "delete", "")}

      case ExAws.request(operation) do
        {:ok, %{body: body}} when is_binary(body) ->
          if String.contains?(body, "<Error>"),
            do: {:halt, {:error, :partial_delete}},
            else: {:cont, :ok}

        {:ok, _} ->
          {:cont, :ok}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
    |> case do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("Could not delete uploads for user #{user_id}: #{inspect(reason)}")
        {:error, reason}
    end
  rescue
    e ->
      Logger.warning("Upload cleanup failed for user #{user_id}: #{Exception.message(e)}")
      {:error, e}
  end

  defp sanitize_filename(name) do
    base = Path.basename(name)

    base
    |> String.replace(~r/[^\w.\-]/u, "_")
    |> String.slice(0, 120)
  end

  # ====================================================================
  # FETCH + VALIDATE
  # ====================================================================

  @doc """
  Fetch an uploaded attachment for processing. Refuses any URL that isn't
  under our bucket/prefix; enforces the per-kind size cap; verifies magic
  bytes (image) or text-ness (csv). Returns
  {:ok, %{kind, bytes, media_type}} | {:error, message}.
  """
  def fetch_attachment(url, kind) when is_binary(url) and kind in ["image", "csv", "pdf"] do
    with {:ok, key} <- key_from_url(url),
         {:ok, bytes} <- download_key(key, cap_for(kind)),
         {:ok, media_type} <- validate_content(bytes, kind) do
      {:ok, %{kind: kind, bytes: bytes, media_type: media_type}}
    end
  end

  def fetch_attachment(_, _), do: {:error, "invalid attachment"}

  @doc "Does this URL point at an object under OUR upload prefix (no fetch)?"
  def our_url?(url) when is_binary(url), do: match?({:ok, _}, key_from_url(url))
  def our_url?(_), do: false

  @doc "The object key behind one of OUR upload URLs, prefix-scoped, or nil."
  def key_for_url(url) when is_binary(url) do
    case key_from_url(url) do
      {:ok, key} -> key
      _ -> nil
    end
  end

  def key_for_url(_), do: nil

  # ====================================================================
  # SERVE (credentialed proxy) — /files/*key streams a PRIVATE object back
  # to the client. The bucket stays private; access goes through the app, so
  # we can scope/extend access control here. Keys are unguessable UUIDs under
  # the user-namespaced prefix.
  #
  # NEVER THE WHOLE OBJECT IN MEMORY. Every read is a bounded Range: the proxy
  # streams `serve_chunk_bytes/0` at a time (`AutogenesisWeb.FileController`),
  # and a read that must be one binary (`serve/1` for the album zip,
  # `fetch_original/1`, `download_key/2`) asks for at most its cap + 1 bytes
  # and refuses anything the object's total says is bigger.
  # ====================================================================
  @doc "Public URL the client uses to view an uploaded object (via the proxy)."
  def file_url(key), do: "#{AutogenesisWeb.Endpoint.url()}/files/#{key}"

  @serve_chunk_bytes 2_000_000

  @doc "How much of an object the proxy reads per request to storage."
  def serve_chunk_bytes, do: @serve_chunk_bytes

  @doc """
  Fetch an object's bytes + content-type in one binary (the album zip). Scoped
  to the upload prefix (no traversal, no arbitrary keys), refused for a removed
  key, and never larger than the biggest upload a link accepts. Returns
  {:ok, bytes, content_type} | {:error, :forbidden | :removed | :not_found | :too_large}.
  """
  def serve(key) when is_binary(key) do
    with :ok <- servable(key),
         {:ok, bytes} <- read_capped(key, max_upload_bytes("image")) do
      {:ok, bytes, content_type_for(key)}
    else
      {:error, {:not_found, reason}} ->
        Logger.warning("Uploads.serve failed for #{key}: #{inspect(reason)}")
        {:error, :not_found}

      other ->
        other
    end
  end

  def serve(_), do: {:error, :forbidden}

  @doc """
  May the proxy serve this key at all? `:ok`, `{:error, :forbidden}` outside
  the upload prefix, or `{:error, :removed}` for a photo taken down (and its
  thumbnail, which is removed with it).
  """
  def servable(key) when is_binary(key) do
    cond do
      not owned_key?(key) -> {:error, :forbidden}
      removed?(key) -> {:error, :removed}
      true -> :ok
    end
  end

  def servable(_), do: {:error, :forbidden}

  @doc "The proxy's content type for a key — from its extension, never from storage."
  def serve_content_type(key), do: content_type_for(key)

  @doc """
  One bounded read: bytes `first..last` (inclusive) of an owned object, with
  the object's TOTAL size from `Content-Range`. `{:ok, bytes, total}` — an
  empty object is `{:ok, "", 0}` — or `{:error, :forbidden}` /
  `{:error, {:not_found, reason}}`.
  """
  def read_range(key, first, last) when is_binary(key) and is_integer(first) and is_integer(last) and last >= first do
    if owned_key?(key) do
      case ExAws.S3.get_object(bucket(), key, range: "bytes=#{first}-#{last}") |> ExAws.request() do
        {:ok, %{status_code: 206, body: body, headers: headers}} when is_binary(body) ->
          {:ok, body, total_from_range(headers) || first + byte_size(body)}

        # A 200 answers the whole object (a store that ignores Range). Its
        # length IS the total — and the caller's cap check still applies.
        {:ok, %{body: body}} when is_binary(body) ->
          {:ok, body, byte_size(body)}

        # 416: the range starts past the end — only an empty object at 0.
        {:error, {:http_error, 416, _}} when first == 0 ->
          {:ok, "", 0}

        {:error, reason} ->
          {:error, {:not_found, reason}}
      end
    else
      {:error, :forbidden}
    end
  end

  defp total_from_range(headers) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(to_string(k)) == "content-range" do
        case Regex.run(~r{/(\d+)\s*$}, to_string(v)) do
          [_, total] -> String.to_integer(total)
          _ -> nil
        end
      end
    end)
  end

  # The whole object as one binary, or `{:error, :too_large}` — asking storage
  # for at most cap + 1 bytes, so an object that grew past its HEAD (or never
  # had one) still cannot be buffered.
  @doc """
  An audio upload's bytes, whole, capped at the audio upload size — for
  moderation (`Autogenesis.Screening`), which must hear a voice clip it is
  HOLDING, so it asks no removal question (the caller decides). Owned keys
  only. `{:ok, bytes}` | `{:error, _}`.
  """
  def read_capped_public(key) when is_binary(key) do
    if owned_key?(key), do: read_capped(key, max_upload_bytes("audio")), else: {:error, :forbidden}
  end

  def read_capped_public(_), do: {:error, :forbidden}

  @doc """
  An uploaded image's bytes, whole, capped at the image upload size – for
  moderation's blur (`Autogenesis.Screening.Blur`), which works on a picture
  it may be HOLDING, so it asks no removal question. Images under the upload
  prefix only. `{:ok, bytes}` | `{:error, _}`.
  """
  def read_image_held(key) when is_binary(key) do
    if thumbable?(key), do: read_capped(key, max_upload_bytes("image")), else: {:error, :forbidden}
  end

  def read_image_held(_), do: {:error, :forbidden}

  defp read_capped(key, cap) do
    case read_range(key, 0, cap) do
      {:ok, _bytes, total} when total > cap -> {:error, :too_large}
      {:ok, bytes, _total} when byte_size(bytes) > cap -> {:error, :too_large}
      {:ok, bytes, _total} -> {:ok, bytes}
      other -> other
    end
  end

  @doc """
  HEAD an owned object: `{:ok, %{size: bytes, content_type: stored_type}}` or
  `{:error, :forbidden | :not_found}`. No body is transferred.
  """
  def head(key) when is_binary(key) do
    if owned_key?(key) do
      case ExAws.S3.head_object(bucket(), key) |> ExAws.request() do
        {:ok, %{headers: headers}} ->
          size =
            case header(headers, "content-length") do
              nil -> nil
              v -> String.to_integer(String.trim(v))
            end

          {:ok, %{size: size, content_type: header(headers, "content-type")}}

        {:error, _} ->
          {:error, :not_found}
      end
    else
      {:error, :forbidden}
    end
  rescue
    _ -> {:error, :not_found}
  end

  def head(_), do: {:error, :forbidden}

  defp header(headers, name) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(to_string(k)) == name, do: to_string(v)
    end)
  end

  @doc """
  Is this URL an image upload that ACTUALLY LANDED and may be used — the check
  `memory_add` makes before accepting a URL. `:ok`, or `{:error, reason}` with
  reason `:not_ours | :removed | :not_uploaded | :too_large | :bad_type`.
  """
  def verify_image_url(url) do
    with {:ok, key} <- key_from_url(to_string(url)) |> tag_error(:not_ours),
         :ok <- servable(key) |> tag_error(:removed),
         {:ok, %{size: size, content_type: type}} <- head(key) |> tag_error(:not_uploaded) do
      cond do
        not is_integer(size) or size <= 0 -> {:error, :not_uploaded}
        size > max_upload_bytes("image") -> {:error, :too_large}
        not Map.has_key?(@image_types, type |> to_string() |> String.split(";") |> hd() |> String.trim()) -> {:error, :bad_type}
        true -> :ok
      end
    end
  end

  @doc """
  The same check as `verify_image_url/1`, for a DOCUMENT — a PDF, the one
  document kind `presign/5` will sign. `memory_add` makes it before a file
  joins an event's drop (AFTER-PLAN §4), for the same reasons the image check
  exists: an upload that never finished, one past the cap, or a stored type
  that is not what the link allowed is not added.
  """
  def verify_pdf_url(url) do
    with {:ok, key} <- key_from_url(to_string(url)) |> tag_error(:not_ours),
         :ok <- servable(key) |> tag_error(:removed),
         {:ok, %{size: size, content_type: type}} <- head(key) |> tag_error(:not_uploaded) do
      cond do
        not is_integer(size) or size <= 0 -> {:error, :not_uploaded}
        size > max_upload_bytes("pdf") -> {:error, :too_large}
        (type |> to_string() |> String.split(";") |> hd() |> String.trim()) != "application/pdf" -> {:error, :bad_type}
        true -> :ok
      end
    end
  end

  defp tag_error({:error, _}, tag), do: {:error, tag}
  defp tag_error(other, _tag), do: other

  defp owned_key?(key), do: String.starts_with?(key, @prefix <> "/") and not String.contains?(key, "..")

  # ====================================================================
  # THUMBNAILS — one small WebP beside each uploaded image, for grids.
  #
  # A 190px tile was downloading and decoding the whole original (up to the
  # 4.5MB cap), so a 120-photo album page was hundreds of MB. The thumbnail
  # sits beside its original at `<key>.w640.webp`, made once by
  # `Workers.Thumbnail`, and a grid asks for it with `/files/<key>?w=640`.
  # A CLOSED LIST of widths on purpose: an open `?w=` would let anybody make
  # the server render every size of every photo. See `Autogenesis.Thumbnails`.
  #
  # TWO SINCE MEDIA-AUDIT S1 (Sep 28 2026): 640 for grids, and 1280 for the
  # full-screen viewer, which used to download the original (~2048px, up to
  # megabytes) to fill a device's screen. Save still hands over the original.
  # ====================================================================

  @thumb_width 640
  @view_width 1280
  @thumb_widths [@thumb_width, @view_width]
  @thumb_sources [".png", ".jpg", ".jpeg", ".webp", ".gif"]

  @doc "The grid thumbnail's width (`?w=640`)."
  def thumb_width, do: @thumb_width

  @doc "The full-screen viewing size (`?w=1280`, MEDIA-AUDIT S1)."
  def view_width, do: @view_width

  @doc "Every width the proxy serves."
  def thumb_widths, do: @thumb_widths

  @doc """
  The grid-thumbnail address of one of our upload URLs (`/files/<key>?w=640`),
  for a surface that needs the picture small – a notification (MEDIA-AUDIT U8).
  """
  def thumb_url(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{} = uri -> URI.to_string(%{uri | query: "w=#{@thumb_width}"})
    end
  end

  @doc "Where an original's thumbnail (at `width`) lives."
  def thumb_key(key, width \\ @thumb_width) when is_binary(key), do: "#{key}.w#{width}.webp"

  @doc "Is this an uploaded image a thumbnail can be made from (and not itself one)?"
  def thumbable?(key) when is_binary(key) do
    owned_key?(key) and not Enum.any?(@thumb_widths, &String.ends_with?(key, ".w#{&1}.webp")) and
      String.downcase(Path.extname(key)) in @thumb_sources
  end

  def thumbable?(_), do: false

  # A thumbnail is 640px WebP — tens of KB. Anything bigger at that key is not
  # one of ours, and is not buffered.
  @thumb_cap 2_000_000

  @doc """
  The thumbnail's bytes if it has been made, quietly `:missing` when not.
  The caller checks `servable/1` on the ORIGINAL first (the proxy does).
  """
  def fetch_thumb(key, width \\ @thumb_width) do
    case read_capped(thumb_key(key, width), @thumb_cap) do
      {:ok, bytes} when byte_size(bytes) > 0 -> {:ok, bytes}
      _ -> :missing
    end
  end

  @doc "Does the thumbnail exist? (HEAD, no download.)"
  def thumb_exists?(key, width \\ @thumb_width) do
    match?({:ok, _}, ExAws.S3.head_object(bucket(), thumb_key(key, width)) |> ExAws.request())
  end

  @doc """
  MEDIA-AUDIT S1 – a short-lived, signed storage address for a made thumbnail,
  so the bytes go from storage to the device without passing through the app.

  Only for the widths libvips makes (they are stripped of metadata by
  construction; an original may still be waiting for its scrub, so originals
  stay on the proxy). The signature's start is rounded down to the quarter
  hour and it lasts half an hour, so the SAME address is handed out for a
  quarter hour – a device caches it – and a photo taken down stops being
  reachable within half an hour at the most, even at an address already out.
  The proxy checks the takedown before it hands one out.

  Off unless `config :autogenesis, Autogenesis.Uploads, direct_media: true`
  (MEDIA_DIRECT=1): the bucket must allow a browser GET from the app's origin
  (CORS), which only whoever runs the bucket can switch on.
  """
  def direct_thumb_url(key, width) when is_binary(key) and width in @thumb_widths do
    if Application.get_env(:autogenesis, __MODULE__, []) |> Keyword.get(:direct_media, false) do
      now = DateTime.utc_now() |> DateTime.to_unix()
      start = now - rem(now, 900)
      start_at = start |> DateTime.from_unix!() |> DateTime.to_naive()

      ExAws.Config.new(:s3)
      |> ExAws.S3.presigned_url(:get, bucket(), thumb_key(key, width),
        expires_in: 1800,
        start_datetime: start_at,
        query_params: [{"response-cache-control", "private, max-age=900"}]
      )
      |> case do
        {:ok, url} -> {:ok, url}
        _ -> :off
      end
    else
      :off
    end
  rescue
    _ -> :off
  end

  def direct_thumb_url(_, _), do: :off

  @doc """
  An original's bytes for the thumbnail worker — `{:ok, bytes}`,
  `{:error, :not_uploaded}` while the client's PUT has not landed,
  `{:error, :removed}` for a photo taken down, or `{:error, :too_large}` past
  the image upload cap.

  HEAD FIRST. Every image presign schedules one of these, so this is the one
  read an anonymous-enough caller can aim at an object of its choosing; the
  size is refused from the HEAD before a byte is downloaded, and the read
  itself is a Range of at most cap + 1 bytes in case the object changed.
  """
  def fetch_original(key) do
    cap = max_upload_bytes("image")

    with :ok <- servable(key),
         {:ok, %{size: size}} <- head(key),
         :ok <- if(is_integer(size) and size > cap, do: {:error, :too_large}, else: :ok),
         {:ok, bytes} <- read_capped(key, cap) do
      {:ok, bytes}
    else
      {:error, :forbidden} -> {:error, :forbidden}
      {:error, :removed} -> {:error, :removed}
      {:error, :too_large} -> {:error, :too_large}
      {:error, _} -> {:error, :not_uploaded}
    end
  end

  @doc "Store a made thumbnail. Private like its original (see FileController's cache header)."
  def put_thumb(key, bytes, width \\ @thumb_width) when is_binary(bytes) do
    ExAws.S3.put_object(bucket(), thumb_key(key, width), bytes,
      content_type: "image/webp",
      cache_control: "private, max-age=86400"
    )
    |> ExAws.request()
    |> case do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Write an uploaded image's original back, at its own key – only ever with
  the same picture minus its metadata (`Workers.ImageScrub`). Images under
  the upload prefix only; the type is the key's, which is what the link was
  signed for. `:ok` or `{:error, reason}`.
  """
  def put_original(key, bytes) when is_binary(key) and is_binary(bytes) do
    if thumbable?(key) do
      ExAws.S3.put_object(bucket(), key, bytes, content_type: content_type_for(key))
      |> ExAws.request()
      |> case do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      {:error, :forbidden}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp content_type_for(key) do
    case key |> Path.extname() |> String.downcase() do
      ".png" -> "image/png"
      e when e in [".jpg", ".jpeg"] -> "image/jpeg"
      ".webp" -> "image/webp"
      ".gif" -> "image/gif"
      ".pdf" -> "application/pdf"
      e when e in [".csv", ".tsv", ".txt"] -> "text/csv"
      ".m4a" -> "audio/mp4"
      ".aac" -> "audio/aac"
      ".mp3" -> "audio/mpeg"
      ".webm" -> "audio/webm"
      ".ogg" -> "audio/ogg"
      _ -> "application/octet-stream"
    end
  end

  # Extract the S3 object key from EITHER the proxy URL (<host>/files/<key>) or
  # a legacy direct-S3 URL — and scope it to our upload prefix (the SSRF guard;
  # we only ever get_object from OUR bucket by this key).
  defp key_from_url(url) do
    case URI.parse(url) do
      %URI{path: path} when is_binary(path) ->
        p = String.trim_leading(path, "/")

        cond do
          String.starts_with?(p, "files/") ->
            scope_key(String.replace_prefix(p, "files/", ""))

          # legacy: https://<bucket>.s3.<region>.amazonaws.com/<key>
          true ->
            scope_key(p)
        end

      _ ->
        {:error, "attachment URL not recognized"}
    end
  end

  defp scope_key(key) do
    if String.starts_with?(key, @prefix <> "/") and not String.contains?(key, ".."),
      do: {:ok, key},
      else: {:error, "attachment URL outside the upload area"}
  end

  defp cap_for("image"), do: @max_image_bytes
  defp cap_for("csv"), do: @max_csv_bytes
  defp cap_for("pdf"), do: @max_pdf_bytes
  defp cap_for("audio"), do: @max_audio_bytes

  # The uploaded object is PRIVATE (default S3 ACL), so a plain public GET 403s.
  # Fetch it with the server's S3 credentials. Key is prefix-scoped above.
  #
  # HEAD, THEN A BOUNDED RANGE. It used to GET the whole object and compare
  # its size afterwards — so the cap was checked only once the bytes were
  # already in memory. Now an oversize object is refused from its HEAD, and
  # the read asks for at most cap + 1 bytes.
  defp download_key(key, cap) do
    too_large = {:error, "file too large (max #{div(cap, 1_000_000)}MB)"}

    with :ok <- servable(key),
         {:ok, %{size: size}} <- head(key) do
      if is_integer(size) and size > cap do
        too_large
      else
        case read_capped(key, cap) do
          {:ok, bytes} ->
            {:ok, bytes}

          {:error, :too_large} ->
            too_large

          {:error, reason} ->
            Logger.warning("Uploads.download (S3 get_object) failed: #{inspect(reason)}")
            {:error, "could not fetch attachment (#{inspect(reason)})"}
        end
      end
    else
      {:error, reason} ->
        Logger.warning("Uploads.download refused #{key}: #{inspect(reason)}")
        {:error, "could not fetch attachment (#{inspect(reason)})"}
    end
  end

  # Magic-byte sniffing — the declared content type is never trusted.
  defp validate_content(<<0x89, "PNG", _::binary>>, "image"), do: {:ok, "image/png"}
  defp validate_content(<<0xFF, 0xD8, 0xFF, _::binary>>, "image"), do: {:ok, "image/jpeg"}
  defp validate_content(<<"GIF8", _::binary>>, "image"), do: {:ok, "image/gif"}

  defp validate_content(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>, "image"),
    do: {:ok, "image/webp"}

  defp validate_content(_, "image"), do: {:error, "file is not a supported image"}

  defp validate_content(<<"%PDF", _::binary>>, "pdf"), do: {:ok, "application/pdf"}
  defp validate_content(_, "pdf"), do: {:error, "file is not a PDF"}

  defp validate_content(bytes, "csv") do
    cond do
      :binary.match(bytes, <<0>>) != :nomatch ->
        {:error, "file is not a text CSV"}

      String.valid?(bytes) ->
        {:ok, "text/csv"}

      true ->
        # Tolerate latin-1 exports from older spreadsheet tools.
        case :unicode.characters_to_binary(bytes, :latin1, :utf8) do
          converted when is_binary(converted) -> {:ok, "text/csv"}
          _ -> {:error, "file is not valid text"}
        end
    end
  end

  @doc "Transcode CSV bytes to UTF-8 (latin-1 fallback), stripping a BOM."
  def to_utf8(bytes) do
    bytes =
      case bytes do
        <<0xEF, 0xBB, 0xBF, rest::binary>> -> rest
        other -> other
      end

    if String.valid?(bytes) do
      bytes
    else
      case :unicode.characters_to_binary(bytes, :latin1, :utf8) do
        converted when is_binary(converted) -> converted
        _ -> ""
      end
    end
  end

  # ====================================================================
  # REMOVAL — taking a photo down takes the file down (Sep 17 2026).
  #
  # The row went and the object stayed, served for a year from a public
  # cache header to anybody holding the link. Now:
  #
  #   1. `mark_removed/2` writes an `upload_removals` row. With
  #      `blocks_serving` (a photo taken down) the proxy 404s the key and its
  #      thumbnail from that moment.
  #   2. Undo (`unmark_removed/1`) deletes the row inside the grace.
  #   3. `Workers.UploadReclaimer` takes due rows and asks `reference/1`:
  #        :live      another row, cover, page, avatar or message still uses
  #                   the key — the mark is lifted and the file kept.
  #        :evidence  a moderation report points at it — the file is kept
  #                   (still unserved) and asked about again later.
  #        :none      the original and its `.w640.webp` are deleted.
  #
  # Hidden photos never come through here: hidden is reversible and the host
  # may show it again, so its file stays.
  # ====================================================================

  @removal_grace_seconds 600
  @event_delete_grace_seconds 3_600

  @doc "Grace before a taken-down photo's file may be deleted (seconds)."
  def removal_grace_seconds, do: @removal_grace_seconds

  @doc "Grace before a deleted event's files may be deleted (seconds)."
  def event_delete_grace_seconds, do: @event_delete_grace_seconds

  @doc "The original an upload key belongs to — a thumbnail's key maps to its source."
  def original_key(key) when is_binary(key),
    do: Enum.reduce(@thumb_widths, key, &String.replace_suffix(&2, ".w#{&1}.webp", ""))

  @doc """
  Has this key (or, for a thumbnail, its original) been taken down? FAILS OPEN
  on a database error: an outage must not blank every picture in the product,
  and the removal is also enforced by the file's deletion.
  """
  def removed?(key) when is_binary(key) do
    base = original_key(key)
    Repo.exists?(from r in Removal, where: r.key == ^base and r.blocks_serving == true)
  rescue
    e ->
      Logger.warning("Uploads.removed? failed open for #{key}: #{Exception.message(e)}")
      false
  end

  def removed?(_), do: false

  @doc """
  Schedule `keys` (upload keys or URLs) for deletion. opts:

    * `:reason` — "memory_removed" (default) | "event_deleted"
    * `:build_id`
    * `:blocks_serving` — 404 at once (default true)
    * `:grace` — seconds before the reclaimer may delete

  A key marked twice keeps the stricter serving answer and the later
  deadline. Returns the number of keys scheduled.
  """
  def mark_removed(keys, opts \\ []) when is_list(keys) do
    reason = Keyword.get(opts, :reason, "memory_removed")
    blocks = Keyword.get(opts, :blocks_serving, true)
    grace = Keyword.get(opts, :grace, @removal_grace_seconds)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    due = DateTime.add(now, grace, :second)

    rows =
      keys
      |> Enum.flat_map(fn k -> if is_binary(k), do: [key_for_url(k) || k], else: [] end)
      |> Enum.map(&original_key/1)
      |> Enum.filter(&owned_key?/1)
      |> Enum.uniq()
      |> Enum.map(fn key ->
        %{
          key: key,
          build_id: Keyword.get(opts, :build_id),
          reason: reason,
          blocks_serving: blocks,
          delete_after: due,
          deleted_at: nil,
          inserted_at: now,
          updated_at: now
        }
      end)

    if rows == [] do
      0
    else
      {n, _} =
        Repo.insert_all(Removal, rows,
          conflict_target: :key,
          on_conflict:
            from(r in Removal,
              update: [
                set: [
                  blocks_serving: fragment("? OR EXCLUDED.blocks_serving", r.blocks_serving),
                  delete_after: fragment("GREATEST(?, EXCLUDED.delete_after)", r.delete_after),
                  updated_at: fragment("EXCLUDED.updated_at")
                ]
              ]
            )
        )

      Autogenesis.Funnel.track("upload_delete_scheduled", %{
        build_id: Keyword.get(opts, :build_id),
        props: %{"reason" => reason, "count" => length(rows), "blocks_serving" => blocks}
      })

      n
    end
  rescue
    e ->
      Logger.warning("Uploads.mark_removed failed: #{Exception.message(e)}")
      0
  end

  @doc """
  Undo: lift the removal of `keys` (keys or URLs) that have not been deleted
  yet. Returns how many were lifted.
  """
  def unmark_removed(keys) when is_list(keys) do
    keys =
      keys
      |> Enum.flat_map(fn k -> if is_binary(k), do: [original_key(key_for_url(k) || k)], else: [] end)
      |> Enum.uniq()

    if keys == [] do
      0
    else
      {n, _} = Repo.delete_all(from r in Removal, where: r.key in ^keys and is_nil(r.deleted_at))
      n
    end
  rescue
    e ->
      Logger.warning("Uploads.unmark_removed failed: #{Exception.message(e)}")
      0
  end

  # A key as it sits inside any text: an AST, a JSON row, a message body. The
  # filename part is exactly `sanitize_filename/1`'s alphabet.
  @key_pattern ~r"prompt-uploads/\d+/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}(?:-[\w.\-]*)?"u

  @doc "Every upload key mentioned anywhere in `term` (text, map, list), originals only."
  def keys_in(term) do
    text =
      cond do
        is_binary(term) -> term
        is_nil(term) -> ""
        true -> Jason.encode!(term)
      end

    @key_pattern
    |> Regex.scan(text)
    |> Enum.map(fn [k] -> original_key(k) end)
    |> Enum.uniq()
  rescue
    _ -> []
  end

  @doc """
  What still uses this key? `:live`, `:evidence` (a moderation report) or
  `:none`. FAILS SAFE: if it cannot be proven unreferenced it is `:live`.

  A substring match, as `Workers.VideoReclaimer.referenced?/1` does, over
  every place an upload URL is stored: pages and their saved versions, event
  covers, app state, collection rows, avatars, event chat and direct
  messages. The key carries a v4 UUID, so a match is never a coincidence.
  Sequential scans — it runs in the reclaimer, a batch at a time, never on a
  request.
  """
  def reference(key) when is_binary(key) do
    p = "%" <> like_escape(original_key(key)) <> "%"

    live? =
      Repo.exists?(from b in Autogenesis.Sandbox.Build, where: like(b.raw_code, ^p) or like(b.cover_image, ^p)) or
        Repo.exists?(from av in Autogenesis.Sandbox.AppVersion, where: like(av.raw_code, ^p)) or
        Repo.exists?(from s in Autogenesis.Sandbox.Store, where: fragment("?::text LIKE ?", s.value, ^p)) or
        Repo.exists?(from cr in Autogenesis.Sandbox.CollectionRecord, where: fragment("?::text LIKE ?", cr.data, ^p)) or
        Repo.exists?(from u in "users", where: like(u.profile_icon_url, ^p), select: 1) or
        # A host's logo (BRAND) and a saved look's background photo live on the
        # account, not on any event.
        Repo.exists?(from u in "users", where: fragment("?::text LIKE ?", u.brand, ^p), select: 1) or
        Repo.exists?(from l in "saved_looks", where: fragment("?::text LIKE ?", l.theme, ^p), select: 1) or
        Repo.exists?(
          from m in "build_messages",
            where: is_nil(m.deleted_at) and (like(m.body, ^p) or fragment("?::text LIKE ?", m.meta, ^p)),
            select: 1
        ) or
        Repo.exists?(from d in "direct_messages", where: is_nil(d.deleted_at) and like(d.body, ^p), select: 1)

    cond do
      live? -> :live
      Repo.exists?(from c in "content_reports", where: like(c.target_url, ^p), select: 1) -> :evidence
      true -> :none
    end
  rescue
    e ->
      Logger.warning("Uploads.reference failed safe for #{key}: #{Exception.message(e)}")
      :live
  end

  defp like_escape(s), do: String.replace(s, ~r/([\\%_])/, "\\\\\\1")

  # THE SAME QUESTION FOR A WHOLE BATCH, ONE PASS PER TABLE (Oct 20 2026).
  # `reference/1` scans nine tables PER KEY, so a reclaimer run of 100 due
  # keys read every page, every saved version and every state blob 100 times
  # – 1.5–2.8 s a key on a test database, growing with every event made.
  # Here each place is read ONCE for the whole batch: a regex of the batch's
  # UUIDs, every match pulled out of the row in the same pass. Matching the
  # UUID alone (a v4 UUID is in every key, thumbnails included) can only find
  # MORE uses than matching the whole key, never fewer – the safe direction.
  @uuid ~r/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/

  @live_sources [
    "SELECT coalesce(raw_code, '') || ' ' || coalesce(cover_image, '') FROM builds",
    "SELECT raw_code FROM app_versions",
    "SELECT value::text FROM build_stores",
    "SELECT data::text FROM collection_records",
    "SELECT coalesce(profile_icon_url, '') || ' ' || coalesce(brand::text, '') FROM users",
    "SELECT theme::text FROM saved_looks",
    "SELECT coalesce(body, '') || ' ' || coalesce(meta::text, '') FROM build_messages WHERE deleted_at IS NULL",
    "SELECT body FROM direct_messages WHERE deleted_at IS NULL"
  ]

  @doc """
  `reference/1` for many keys at once: `%{key => :live | :evidence | :none}`.
  Same places, same answers, same FAILS SAFE (a key it cannot prove free is
  `:live`); each place read once for the batch. A key with no UUID in it is
  asked about on its own.
  """
  def references(keys) when is_list(keys) do
    keys = Enum.uniq(keys)
    {with_id, without} = Enum.split_with(keys, &Regex.match?(@uuid, &1))
    alone = Map.new(without, &{&1, reference(&1)})

    ids = with_id |> Enum.map(&(@uuid |> Regex.run(&1) |> hd() |> String.downcase())) |> Enum.uniq()

    batch =
      if ids == [] do
        %{}
      else
        live = Enum.reduce(@live_sources, MapSet.new(), &MapSet.union(&2, uuids_in(&1, ids)))
        reported = uuids_in("SELECT target_url FROM content_reports", ids)

        Map.new(with_id, fn key ->
          id = @uuid |> Regex.run(key) |> hd() |> String.downcase()

          cond do
            MapSet.member?(live, id) -> {key, :live}
            MapSet.member?(reported, id) -> {key, :evidence}
            true -> {key, :none}
          end
        end)
      end

    Map.merge(alone, batch)
  rescue
    e ->
      Logger.warning("Uploads.references failed safe for #{length(keys)} keys: #{Exception.message(e)}")
      Map.new(keys, &{&1, :live})
  end

  # The batch's UUIDs found anywhere in one place: one read of its rows. Every
  # stored use of an upload carries its key's path – `prompt-uploads/<folder>/
  # <uuid>…`, which is all the per-key check ever matched – so a row without
  # that path is skipped by a plain string search, and the rest give up every
  # upload UUID they hold to ONE fixed pattern, kept when it is in the batch.
  # A pattern of the batch's own UUIDs ran 100 alternatives over every row and
  # was barely faster than asking key by key.
  @upload_uuid "prompt-uploads/[^/\\s\"]{1,64}/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})"

  defp uuids_in(source, ids) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT DISTINCT lower(m[1]) FROM (#{source}) AS t(txt)
        CROSS JOIN LATERAL regexp_matches(t.txt, $1, 'g') AS m
        WHERE strpos(t.txt, 'prompt-uploads/') > 0 AND lower(m[1]) = ANY($2)
        """,
        [@upload_uuid, ids],
        timeout: :timer.minutes(5)
      )

    MapSet.new(rows, fn [id] -> id end)
  end

  @doc """
  The account an upload key (or one of our URLs) was minted for — the
  `<user_id>` in `prompt-uploads/<user_id>/…`, which only `presign/5` writes
  and only for the signed-in caller. nil for anything else.
  """
  def upload_owner(url_or_key) when is_binary(url_or_key) do
    key = key_for_url(url_or_key) || url_or_key

    case Regex.run(~r"^prompt-uploads/(\d+)/", key) do
      [_, id] -> String.to_integer(id)
      _ -> nil
    end
  end

  def upload_owner(_), do: nil

  # ── a guest's own photo (the host's option, Oct 10 2026) ──────────────────
  #
  # A guest with no account adds to ONE event's drop, so their uploads live
  # under that event and a one-way stamp of their device token: the same
  # prefix every upload is served and verified under, a folder no account's
  # can ever be (an account's is its number), and nothing that names them.

  @doc "The folder a guest's uploads to one event go in."
  def guest_segment(build_id, guest_key) when is_integer(build_id) and is_binary(guest_key) do
    "g#{build_id}x" <> (:crypto.hash(:sha256, guest_key) |> Base.encode16(case: :lower) |> binary_part(0, 16))
  end

  @doc "The guest folder an upload sits in, or nil for any other upload."
  def guest_owner(url_or_key) when is_binary(url_or_key) do
    key = key_for_url(url_or_key) || url_or_key

    case Regex.run(~r"^prompt-uploads/(g\d+x[0-9a-f]{16})/", key) do
      [_, seg] -> seg
      _ -> nil
    end
  end

  def guest_owner(_), do: nil

  # Tighter than an account's: a guest is one person at one event.
  @guest_burst [{10, 60}]
  @guest_daily_count [{40, 86_400}]
  @guest_daily_bytes 200_000_000
  @guest_event_daily [{400, 86_400}]

  @doc """
  `presign/5` for a guest with no account, photos only, signed into their
  folder for this event. The same type, size and signing rules as an
  account's; its own, smaller quotas, per guest and per event.
  """
  def presign_guest(build_id, guest_key, filename, content_type, opts \\ [])

  def presign_guest(build_id, guest_key, filename, content_type, opts)
      when is_integer(build_id) and is_binary(guest_key) and is_binary(filename) and is_binary(content_type) do
    size = Keyword.get(opts, :size)
    opts = Keyword.merge(opts, build_id: build_id, door: "memory_guest")

    refuse = fn reason, message ->
      track_refusal(reason, "image", nil, opts)
      {:error, message}
    end

    cond do
      not allowed_type?("image", filename, content_type) ->
        refuse.("bad_type", "Add a photo – PNG, JPG, WEBP or GIF.")

      not (is_integer(size) and size > 0) ->
        refuse.("outdated_client", @update_app)

      size > max_upload_bytes("image") ->
        refuse.("too_large", "That photo is too big – the limit is #{div(max_upload_bytes("image"), 1_000_000)}MB.")

      not Autogenesis.SpamGuard.allow?({:upload_guest, build_id, guest_key}, @guest_burst) ->
        refuse.("rate_limited", "You're adding photos a bit too fast – give it a moment and try again.")

      not (Autogenesis.SpamGuard.allow?({:upload_guest_day, build_id, guest_key}, @guest_daily_count) and
               Autogenesis.SpamGuard.allow_amount?({:upload_guest_bytes, build_id, guest_key}, size, @guest_daily_bytes) and
               Autogenesis.SpamGuard.allow?({:upload_guest_event, build_id}, @guest_event_daily)) ->
        refuse.("quota", "That's a lot of photos for today – try again tomorrow.")

      true ->
        sign(guest_segment(build_id, guest_key), filename, content_type, "image", size)
    end
  end

  def presign_guest(_, _, _, _, _), do: {:error, "invalid presign request"}

  @doc """
  Does this one event already show `key` — its page, its versions, its cover,
  its app state or its own collection rows? The narrow, per-event cousin of
  `reference/1`, keyed by `build_id` so it stays on that event's rows.
  """
  def used_by_build?(key, build_id) when is_binary(key) and is_integer(build_id) do
    p = "%" <> like_escape(original_key(key_for_url(key) || key)) <> "%"

    Repo.exists?(
      from b in Autogenesis.Sandbox.Build,
        where: b.id == ^build_id and (like(b.raw_code, ^p) or like(b.cover_image, ^p))
    ) or
      Repo.exists?(from av in Autogenesis.Sandbox.AppVersion, where: av.build_id == ^build_id and like(av.raw_code, ^p)) or
      Repo.exists?(
        from s in Autogenesis.Sandbox.Store, where: s.build_id == ^build_id and fragment("?::text LIKE ?", s.value, ^p)
      ) or
      Repo.exists?(
        from cr in Autogenesis.Sandbox.CollectionRecord,
          where: cr.build_id == ^build_id and fragment("?::text LIKE ?", cr.data, ^p)
      )
  rescue
    _ -> false
  end

  def used_by_build?(_, _), do: false

  @doc """
  Every upload key under `prefix` that the PAGES of `build_ids` use — their
  page trees, saved versions, covers and app state — as a map
  `key => [build_id]`. Collection rows are not page content and are not read.

  For account deletion (`Workers.AccountCleanup`): what a departed host placed
  on an event they handed on belongs to that event now, and must outlive
  their account.
  """
  def page_keys(build_ids, prefix) when is_list(build_ids) and is_binary(prefix) do
    ids = Enum.filter(build_ids, &is_integer/1)

    if ids == [] do
      %{}
    else
      p = "%" <> like_escape(prefix) <> "%"

      builds =
        Repo.all(
          from b in Autogenesis.Sandbox.Build,
            where: b.id in ^ids and (like(b.raw_code, ^p) or like(b.cover_image, ^p)),
            select: {b.id, [b.raw_code, b.cover_image]}
        )

      versions =
        Repo.all(
          from av in Autogenesis.Sandbox.AppVersion,
            where: av.build_id in ^ids and like(av.raw_code, ^p),
            select: {av.build_id, av.raw_code}
        )

      stores =
        Repo.all(
          from s in Autogenesis.Sandbox.Store,
            where: s.build_id in ^ids and fragment("?::text LIKE ?", s.value, ^p),
            select: {s.build_id, s.value}
        )

      (builds ++ versions ++ stores)
      |> Enum.reduce(%{}, fn {build_id, term}, acc ->
        term
        |> keys_in()
        |> Enum.filter(&String.starts_with?(&1, prefix))
        |> Enum.reduce(acc, fn key, a -> Map.update(a, key, [build_id], &Enum.uniq([build_id | &1])) end)
      end)
    end
  end

  @doc """
  Delete only an image's thumbnail – its picture changed under it (a blur put
  in or taken out), so the next grid view makes a new one. `:ok` or
  `{:error, reason}`.
  """
  def delete_thumb(key) when is_binary(key) do
    if thumbable?(key) do
      Enum.reduce_while(@thumb_widths, :ok, fn w, :ok ->
        case ExAws.S3.delete_object(bucket(), thumb_key(key, w)) |> ExAws.request() do
          {:ok, _} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    else
      {:error, :forbidden}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  @doc "Delete an original and its thumbnail from storage. `:ok` or `{:error, reason}`."
  def delete_object_and_thumb(key) when is_binary(key) do
    if owned_key?(key) do
      Enum.reduce_while([key | Enum.map(@thumb_widths, &thumb_key(key, &1))], :ok, fn k, :ok ->
        case ExAws.S3.delete_object(bucket(), k) |> ExAws.request() do
          {:ok, _} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    else
      {:error, :forbidden}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end
end
