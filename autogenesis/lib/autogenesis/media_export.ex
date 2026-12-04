defmodule Autogenesis.MediaExport do
  @moduledoc """
  SAVING WHAT AN EVENT LEFT BEHIND — one picture, one clip, or the whole lot.

  Owner, Sep 16 2026: "nobody can download or export photos" was a gap for
  hosts and guests alike. Two acts, and each has one answer per platform:

    * ONE PICTURE OR CLIP. `download_for/1` turns what a viewer is looking at
      into something a device can keep. An upload is its own `/files/` URL with
      `?download=1`, which makes the proxy send it as an attachment. A Stream
      clip plays as an adaptive stream, which is not a file, so it is answered
      with the MP4 rendition Stream makes on request (`Stream.download_url/1`)
      — asked for ahead of time when the clip lands, so it is normally ready.

    * THE WHOLE EVENT. A device saves the pictures one by one into its own
      photo library, where they belong. A browser has no photo library, so it
      gets ONE ZIP: `zip_url/2` mints a short-lived encrypted token, and
      `AutogenesisWeb.AlbumZipController` streams the archive straight from
      storage — entry by entry, never the whole album in memory.

  WHAT GOES IN THE ZIP IS WHAT THE VIEWER CAN SEE. The rows are read through
  `Memories.items_for/2` with the viewer the token carries, so the approval
  gate holds here exactly as it does on the wall: a photograph a host has not
  let through never leaves in somebody else's download.

  THE TOKEN IS ENCRYPTED, NOT SIGNED. It carries the viewer key, which for a
  link guest is their device token — a signed token would print that in a URL.
  """

  alias Autogenesis.{Memories, Uploads}
  alias Autogenesis.Uploads.Stream, as: StreamVideo

  @salt "album_zip"
  @max_age 900

  # A plain (non-zip64) archive addresses at most 4 GiB. A new entry starts only
  # while there is room for the largest thing one can be (a Stream clip is
  # capped at 210 MB), so the archive always closes valid.
  @zip_room 4_294_967_295 - 260_000_000

  # ══ one picture ══════════════════════════════════════════════════════════

  @doc """
  What a device should fetch to keep this item: `{:ok, url}`, `:pending` for a
  clip whose MP4 is still being made, or `{:error, message}`.

  Only the platform's own media is answered. Anything else is a picture a page
  pointed at on somebody else's server, and the client already has its URL.
  """
  def download_for(url) when is_binary(url) do
    cond do
      uid = StreamVideo.uid_from_url(url) ->
        StreamVideo.download_url(uid)

      Uploads.our_url?(url) ->
        {:ok, with_download_flag(url)}

      String.starts_with?(url, ["https://", "http://"]) ->
        {:ok, url}

      true ->
        {:error, "That one can't be saved."}
    end
  end

  def download_for(_), do: {:error, "That one can't be saved."}

  @doc "Record one save request: which door, what kind of media, what came back."
  def track_download(answer, url, surface, user_id, build_id) do
    kind =
      cond do
        is_binary(StreamVideo.uid_from_url(url)) -> "video"
        Uploads.our_url?(url) -> "upload"
        match?({:error, _}, answer) -> "refused"
        true -> "external"
      end

    result =
      case answer do
        {:ok, _} -> "ok"
        :pending -> "pending"
        _ -> "error"
      end

    Autogenesis.Funnel.track("media_download_requested", %{
      user_id: user_id,
      build_id: build_id,
      props: %{"surface" => surface, "kind" => kind, "result" => result}
    })
  end

  defp with_download_flag(url) do
    uri = URI.parse(url)
    query = URI.decode_query(uri.query || "") |> Map.delete("w") |> Map.put("download", "1")
    URI.to_string(%{uri | query: URI.encode_query(query)})
  end

  # ══ the whole event ══════════════════════════════════════════════════════

  @doc "A download link for this event's photos and videos, as this viewer sees them."
  def zip_url(build_id, viewer_key) when is_integer(build_id) and is_binary(viewer_key) do
    token =
      Phoenix.Token.encrypt(AutogenesisWeb.Endpoint, @salt, %{"b" => build_id, "v" => viewer_key})

    "#{AutogenesisWeb.Endpoint.url()}/exports/album.zip?t=#{URI.encode_www_form(token)}"
  end

  @doc "`{:ok, build_id, viewer_key}` for a live token, else `:error`."
  def verify(token) when is_binary(token) do
    case Phoenix.Token.decrypt(AutogenesisWeb.Endpoint, @salt, token, max_age: @max_age) do
      {:ok, %{"b" => b, "v" => v}} when is_integer(b) and is_binary(v) -> {:ok, b, v}
      _ -> :error
    end
  end

  def verify(_), do: :error

  @doc """
  The entries the zip will hold, in the event's own order (oldest first):
  `%{name, source}` where `source` is `{:upload, key}` or `{:stream, uid}`.
  Files are left out — this is the album, and a file already opens as itself.
  Names are numbered so a camera roll of `IMG_0001.jpg`s cannot collide.
  """
  def entries(build, viewer_key) do
    title = safe_name(Map.get(build, :title) || "Event")

    build
    |> Memories.items_for(viewer_key)
    |> Enum.flat_map(fn item ->
      url = item["url"]

      cond do
        item["kind"] == "video" and is_binary(StreamVideo.uid_from_url(url)) ->
          [{:stream, StreamVideo.uid_from_url(url), ".mp4"}]

        item["kind"] == "image" and is_binary(Uploads.key_for_url(url)) ->
          key = Uploads.key_for_url(url)
          [{:upload, key, image_ext(key)}]

        true ->
          []
      end
    end)
    |> Enum.with_index(1)
    |> Enum.map(fn {{kind, ref, ext}, i} ->
      %{name: "#{title} #{String.pad_leading(Integer.to_string(i), 3, "0")}#{ext}", source: {kind, ref}}
    end)
  end

  defp image_ext(key) do
    case key |> Path.extname() |> String.downcase() do
      e when e in [".png", ".jpg", ".jpeg", ".webp", ".gif"] -> e
      _ -> ".jpg"
    end
  end

  @doc "A title as a file name every OS accepts."
  def safe_name(title) when is_binary(title) do
    title
    |> String.replace(~r/[\\\/:*?"<>|\x00-\x1F]/u, "")
    |> String.trim()
    |> String.slice(0, 80)
    |> case do
      "" -> "Event"
      s -> s
    end
  end

  def safe_name(_), do: "Event"

  def zip_room, do: @zip_room

  # ══ the zip, written as it streams ═══════════════════════════════════════
  #
  # STORED, NOT DEFLATED: photographs and video are already compressed, so
  # deflating them costs CPU and saves nothing. Each entry uses a data
  # descriptor (flag bit 3), which is what lets the CRC and size follow the
  # bytes instead of being known before them. Flag bit 11 marks names UTF-8,
  # so an event called "Maya's 30th 🎉" keeps its name.

  import Bitwise

  @flags 0x0008 ||| 0x0800
  # 2026-01-01 00:00 in DOS time — the entries are copies, not originals, and a
  # fixed stamp keeps the archive byte-stable for the same album.
  @dos_time 0
  @dos_date ((2026 - 1980) <<< 9) ||| (1 <<< 5) ||| 1

  @doc false
  def local_header(name) do
    <<0x04034B50::little-32, 20::little-16, @flags::little-16, 0::little-16,
      @dos_time::little-16, @dos_date::little-16, 0::little-32, 0::little-32, 0::little-32,
      byte_size(name)::little-16, 0::little-16, name::binary>>
  end

  @doc false
  def data_descriptor(crc, size) do
    <<0x08074B50::little-32, crc::little-32, size::little-32, size::little-32>>
  end

  @doc false
  def central_entry(name, crc, size, offset) do
    <<0x02014B50::little-32, 20::little-16, 20::little-16, @flags::little-16, 0::little-16,
      @dos_time::little-16, @dos_date::little-16, crc::little-32, size::little-32,
      size::little-32, byte_size(name)::little-16, 0::little-16, 0::little-16, 0::little-16,
      0::little-16, 0::little-32, offset::little-32, name::binary>>
  end

  @doc false
  def end_record(count, cd_size, cd_offset) do
    <<0x06054B50::little-32, 0::little-16, 0::little-16, count::little-16, count::little-16,
      cd_size::little-32, cd_offset::little-32, 0::little-16>>
  end
end
