defmodule Autogenesis.Uploads.Stream do
  @moduledoc """
  Cloudflare Stream integration for the VideoEmbed component's in-app video
  upload. This is the managed-pipeline path chosen for video because it delivers
  the cross-device UX with ZERO technical work for the end user:

    * The user taps "Upload video", picks a file from ANY device, and we hand
      them a one-time direct-upload URL — bytes go straight to Cloudflare, never
      through our server.
    * Cloudflare transcodes to adaptive formats and serves an HLS/iframe player
      that plays on web, iOS, and Android alike — so an iPhone .mov/HEVC clip
      (which would NOT play in Chrome/Android raw) works everywhere.
    * Cloudflare auto-generates a poster thumbnail — no image for the user to
      find or host.

  SETUP (one-time, platform owner only — end users configure nothing):
    Create a Cloudflare Stream subscription, then set:

        config :autogenesis, Autogenesis.Uploads.Stream,
          account_id: System.get_env("CLOUDFLARE_ACCOUNT_ID"),
          api_token:  System.get_env("CLOUDFLARE_STREAM_API_TOKEN")

    The API token needs the "Stream:Edit" permission. Without config, uploads
    return {:error, ...} and the component shows a friendly "video uploads aren't
    configured yet" state — it never crashes.

  Mux / api.video are drop-in alternatives — swap create_direct_upload/2 and the
  URL builders; the client contract (upload_url + playback_url) is unchanged.
  """

  require Logger

  @api "https://api.cloudflare.com/client/v4"

  # Max clip length Cloudflare will accept for a direct upload (seconds).
  @max_duration_seconds 3600

  @doc """
  Request a one-time direct-upload URL. The client POSTs the file bytes straight
  to `upload_url`; playback is served from `playback_url` once processing
  finishes (Cloudflare shows its own "processing" state until then).

  Returns {:ok, %{upload_url, uid, playback_url, thumbnail_url}} | {:error, msg}.
  """
  def create_direct_upload(user_id, opts \\ []) when is_integer(user_id) do
    with {:ok, account_id, token} <- creds() do
      body = %{
        "maxDurationSeconds" => Keyword.get(opts, :max_duration, @max_duration_seconds),
        "requireSignedURLs" => false,
        "creator" => "user-#{user_id}"
      }

      headers = [
        {"authorization", "Bearer #{token}"},
        {"content-type", "application/json"}
      ]

      case Req.post("#{@api}/accounts/#{account_id}/stream/direct_upload",
             headers: headers,
             json: body,
             receive_timeout: 15_000
           ) do
        {:ok, %{status: 200, body: %{"success" => true, "result" => result}}} ->
          uid = result["uid"]
          register_upload(uid, user_id)

          {:ok,
           %{
             upload_url: result["uploadURL"],
             uid: uid,
             # Universal iframe player (adaptive; works web + mobile webview).
             playback_url: "https://iframe.videodelivery.net/#{uid}",
             # Auto-generated poster — no user-supplied image needed.
             thumbnail_url: "https://videodelivery.net/#{uid}/thumbnails/thumbnail.jpg"
           }}

        {:ok, %{status: status, body: body}} ->
          Logger.error("Stream.create_direct_upload HTTP #{status}: #{inspect(body)}")
          {:error, "Could not start the video upload"}

        {:error, reason} ->
          Logger.error("Stream.create_direct_upload transport error: #{inspect(reason)}")
          {:error, "Could not reach the video service"}
      end
    end
  end

  @doc """
  CALLS-PLAN §4: have Stream fetch a video from a URL (a Zoom cloud recording,
  its download token on the URL), registered to `user_id` so it is theirs like
  any upload – taken down with the event, removed with the account.

  `{:ok, %{uid, playback_url}}` or `{:error, msg}`.
  """
  def copy_from_url(url, user_id, name \\ nil) when is_binary(url) and is_integer(user_id) do
    with {:ok, account_id, token} <- creds() do
      body =
        %{"url" => url, "requireSignedURLs" => false, "creator" => "user-#{user_id}"}
        |> then(&if(is_binary(name) and name != "", do: Map.put(&1, "meta", %{"name" => name}), else: &1))

      case Req.post("#{@api}/accounts/#{account_id}/stream/copy",
             headers: [{"authorization", "Bearer #{token}"}, {"content-type", "application/json"}],
             json: body,
             receive_timeout: 30_000,
             retry: false
           ) do
        {:ok, %{status: 200, body: %{"success" => true, "result" => %{"uid" => uid}}}} ->
          register_upload(uid, user_id)
          {:ok, %{uid: uid, playback_url: "https://iframe.videodelivery.net/#{uid}"}}

        {:ok, %{status: status, body: body}} ->
          Logger.error("Stream.copy_from_url HTTP #{status}: #{inspect(body)}")
          {:error, "Could not copy the recording"}

        {:error, reason} ->
          Logger.error("Stream.copy_from_url transport error: #{inspect(reason)}")
          {:error, "Could not reach the video service"}
      end
    end
  end

  # Hard ceiling on tus upload size — a hair above the client's 200MB
  # post-compression cap so legitimate uploads never trip it.
  @tus_max_bytes 210_000_000

  @doc """
  Create a RESUMABLE (tus) direct-creator upload. Unlike the one-shot
  direct_upload POST, a tus upload survives interruption: the client uploads
  in chunks, and after a network drop / app backgrounding it asks the server
  (HEAD) where it left off and continues from that byte offset — this is the
  fix for "my video died when I switched apps".

  Cloudflare Stream speaks tus natively: POST /stream?direct_user=true with
  tus headers returns a one-time upload endpoint in the `Location` header and
  the video uid in `stream-media-id`. Expires like a direct upload URL; the
  client must know the total size up front (Upload-Length is required).

  Returns {:ok, %{tus_url, uid, playback_url, thumbnail_url}} | {:error, msg}.
  """
  def create_tus_upload(user_id, upload_length, opts \\ [])
      when is_integer(user_id) and is_integer(upload_length) do
    cond do
      upload_length <= 0 ->
        {:error, "Bad video size"}

      upload_length > @tus_max_bytes ->
        {:error, "Video too large (max 200MB)"}

      true ->
        with {:ok, account_id, token} <- creds() do
          metadata =
            encode_tus_metadata(%{
              "maxDurationSeconds" =>
                Integer.to_string(Keyword.get(opts, :max_duration, @max_duration_seconds))
            })

          headers = [
            {"authorization", "Bearer #{token}"},
            {"tus-resumable", "1.0.0"},
            {"upload-length", Integer.to_string(upload_length)},
            {"upload-metadata", metadata},
            {"upload-creator", "user-#{user_id}"}
          ]

          case Req.post("#{@api}/accounts/#{account_id}/stream?direct_user=true",
                 headers: headers,
                 body: "",
                 receive_timeout: 15_000
               ) do
            {:ok, %{status: 201, headers: resp_headers}} ->
              tus_url = get_header(resp_headers, "location")
              uid = get_header(resp_headers, "stream-media-id")

              if is_binary(tus_url) and is_binary(uid) and tus_url != "" and uid != "" do
                register_upload(uid, user_id)

                {:ok,
                 %{
                   tus_url: tus_url,
                   uid: uid,
                   playback_url: "https://iframe.videodelivery.net/#{uid}",
                   thumbnail_url: "https://videodelivery.net/#{uid}/thumbnails/thumbnail.jpg"
                 }}
              else
                Logger.error("Stream.create_tus_upload: 201 without location/stream-media-id headers")
                {:error, "Could not start the video upload"}
              end

            {:ok, %{status: status, body: body}} ->
              Logger.error("Stream.create_tus_upload HTTP #{status}: #{inspect(body)}")
              {:error, "Could not start the video upload"}

            {:error, reason} ->
              Logger.error("Stream.create_tus_upload transport error: #{inspect(reason)}")
              {:error, "Could not reach the video service"}
          end
        end
    end
  end

  # tus Upload-Metadata: comma-separated "key base64(value)" pairs.
  defp encode_tus_metadata(map) do
    map
    |> Enum.map(fn {k, v} -> "#{k} #{Base.encode64(v)}" end)
    |> Enum.join(",")
  end

  # Req (depending on version) exposes response headers as a map of lists or a
  # list of {name, value} tuples — handle both, matching case-insensitively.
  defp get_header(headers, name) when is_map(headers) do
    case Map.get(headers, name) do
      [v | _] -> v
      v when is_binary(v) -> v
      _ -> nil
    end
  end

  defp get_header(headers, name) when is_list(headers) do
    Enum.find_value(headers, fn {k, v} ->
      if String.downcase(to_string(k)) == name, do: list_head(v)
    end)
  end

  defp get_header(_, _), do: nil

  defp list_head([v | _]), do: v
  defp list_head(v) when is_binary(v), do: v
  defp list_head(_), do: nil

  @doc """
  Delete a Cloudflare Stream video by its uid — so replacing or removing a video
  stops billing you for the old one (Stream charges per stored minute forever
  otherwise). Best-effort: an unknown/already-deleted uid is treated as success.
  """
  def delete_video(uid) when is_binary(uid) and uid != "" do
    with {:ok, account_id, token} <- creds() do
      headers = [{"authorization", "Bearer #{token}"}]

      case Req.delete("#{@api}/accounts/#{account_id}/stream/#{uid}",
             headers: headers,
             receive_timeout: 10_000
           ) do
        {:ok, %{status: status}} when status in [200, 204, 404] ->
          :ok

        {:ok, %{status: status, body: body}} ->
          Logger.warning("Stream.delete_video HTTP #{status}: #{inspect(body)}")
          {:error, :delete_failed}

        {:error, reason} ->
          Logger.warning("Stream.delete_video transport error: #{inspect(reason)}")
          {:error, :unreachable}
      end
    end
  end

  def delete_video(_), do: {:error, :bad_uid}

  @doc """
  Is a clip ready to play yet, and how long is it? MODERATION (Sep 18 2026)
  reads a few frames spread across the whole clip, and Stream only makes
  frames once it has transcoded. `{:ok, %{ready: bool, duration: seconds}}`
  (duration 0 until known) | `{:error, reason}`.
  """
  def video_info(uid) when is_binary(uid) and uid != "" do
    with {:ok, account_id, token} <- creds() do
      case Req.get("#{@api}/accounts/#{account_id}/stream/#{uid}",
             headers: [{"authorization", "Bearer #{token}"}],
             receive_timeout: 10_000
           ) do
        {:ok, %{status: 200, body: %{"result" => %{} = r}}} ->
          duration =
            case r["duration"] do
              d when is_number(d) and d > 0 -> d
              _ -> 0
            end

          {:ok, %{ready: r["readyToStream"] == true, duration: duration}}

        {:ok, %{status: status}} ->
          {:error, {:http, status}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def video_info(_), do: {:error, :bad_uid}

  @doc "One frame of a clip at `seconds` in, as a JPEG URL (Stream makes it on request)."
  def frame_url(uid, seconds) when is_binary(uid) and is_number(seconds),
    do: "https://videodelivery.net/#{uid}/thumbnails/thumbnail.jpg?time=#{Float.round(seconds * 1.0, 1)}s&height=480"

  @doc """
  Extract the Stream uid from a playback/thumbnail URL we generated
  (iframe.videodelivery.net/<uid> or videodelivery.net/<uid>/...). nil if it
  isn't one of ours.
  """
  def uid_from_url(url) when is_binary(url) do
    case Regex.run(~r|videodelivery\.net/([a-f0-9]{20,})|i, url) do
      [_, uid] -> uid
      _ -> nil
    end
  end

  def uid_from_url(_), do: nil

  @doc "The auto-generated poster for a Stream URL we minted, or nil."
  def poster_for(url) do
    case uid_from_url(url) do
      nil -> nil
      uid -> "https://videodelivery.net/#{uid}/thumbnails/thumbnail.jpg"
    end
  end

  @doc """
  Was this uid minted for this account? The registry row is written when the
  upload URL is handed out, so it is the proof that a playback URL somebody
  hands back is their own clip and not one they found on another page.
  """
  def owned_by?(uid, user_id) when is_binary(uid) and is_integer(user_id) do
    import Ecto.Query

    Autogenesis.Repo.exists?(
      from v in Autogenesis.Uploads.VideoUpload, where: v.uid == ^uid and v.user_id == ^user_id
    )
  rescue
    _ -> false
  end

  def owned_by?(_, _), do: false

  @doc """
  SAVING A CLIP. Stream plays an adaptive stream, which is not a file anybody
  can keep, so saving asks Stream for an MP4 rendition of the same video.

  Idempotent: an existing rendition is read back, a missing one is created.
  Creating is asynchronous on Stream's side, so the answer is
  `{:ok, url}` once the MP4 is ready, `:pending` while it is being made (the
  client says "still getting that ready"), or `{:error, msg}`.

  Called ahead of time when a clip lands in an event's photos (see
  `prepare_download/1`), so by the time somebody taps Save it is almost always
  ready.
  """
  def download_url(uid) when is_binary(uid) and uid != "" do
    with {:ok, account_id, token} <- creds() do
      headers = [{"authorization", "Bearer #{token}"}]
      endpoint = "#{@api}/accounts/#{account_id}/stream/#{uid}/downloads"

      case Req.get(endpoint, headers: headers, receive_timeout: 10_000) do
        {:ok, %{status: 200, body: %{"result" => %{"default" => %{} = d}}}} ->
          download_state(d)

        {:ok, %{status: status}} when status in [200, 404] ->
          case Req.post(endpoint, headers: headers, json: %{}, receive_timeout: 10_000) do
            {:ok, %{status: 200, body: %{"result" => %{"default" => %{} = d}}}} -> download_state(d)
            {:ok, %{status: s, body: body}} ->
              Logger.warning("Stream.download_url create HTTP #{s}: #{inspect(body)}")
              {:error, "Couldn't get that video ready to save."}

            {:error, reason} ->
              Logger.warning("Stream.download_url create transport error: #{inspect(reason)}")
              {:error, "Couldn't reach the video service."}
          end

        {:ok, %{status: s, body: body}} ->
          Logger.warning("Stream.download_url HTTP #{s}: #{inspect(body)}")
          {:error, "Couldn't get that video ready to save."}

        {:error, reason} ->
          Logger.warning("Stream.download_url transport error: #{inspect(reason)}")
          {:error, "Couldn't reach the video service."}
      end
    end
  end

  def download_url(_), do: {:error, "That isn't a video."}

  defp download_state(%{"status" => "ready", "url" => url}) when is_binary(url), do: {:ok, url}
  defp download_state(%{"status" => "error"}), do: {:error, "That video can't be saved."}
  defp download_state(_), do: :pending

  @doc "Ask for the MP4 rendition in the background, so Save is ready later."
  def prepare_download(uid) when is_binary(uid) do
    Task.start(fn -> download_url(uid) end)
    :ok
  end

  def prepare_download(_), do: :ok

  # Every minted uid goes in the video_uploads registry so the VideoReclaimer
  # can later delete what no build references. Best-effort: registration
  # failure must never block an upload (worst case the video is simply never
  # reclaimed — the pre-registry status quo).
  defp register_upload(uid, user_id) when is_binary(uid) and uid != "" do
    %Autogenesis.Uploads.VideoUpload{}
    |> Autogenesis.Uploads.VideoUpload.changeset(%{uid: uid, user_id: user_id})
    |> Autogenesis.Repo.insert(on_conflict: :nothing)

    :ok
  rescue
    e ->
      Logger.warning("Stream.register_upload failed for #{uid}: #{inspect(e)}")
      :ok
  end

  defp register_upload(_, _), do: :ok

  defp creds do
    cfg = Application.get_env(:autogenesis, __MODULE__, [])
    account_id = cfg[:account_id]
    token = cfg[:api_token]

    if is_binary(account_id) and account_id != "" and is_binary(token) and token != "" do
      {:ok, account_id, token}
    else
      {:error, "Video uploads aren't configured yet"}
    end
  end
end
