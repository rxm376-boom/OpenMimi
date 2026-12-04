defmodule AutogenesisWeb.AlbumZipController do
  @moduledoc """
  One event's photos and videos as a single ZIP, for a browser — see
  `Autogenesis.MediaExport` for why a browser gets a zip and a device does not.

  STREAMED ENTRY BY ENTRY. A picture is read from storage and written out; a
  clip is piped from Stream's MP4 rendition chunk by chunk, with its CRC folded
  in as the bytes pass. Nothing holds the album, so a two-hundred-photo night
  costs one photograph of memory at a time.

  A CLIP THAT IS NOT READY IS LEFT OUT rather than failing the download: Stream
  makes MP4s on request, and a video added a minute ago may not have one yet.
  The pictures around it are still worth having.
  """
  use AutogenesisWeb, :controller

  require Logger

  alias Autogenesis.{MediaExport, Sandbox, Uploads}
  alias Autogenesis.Uploads.Stream, as: StreamVideo

  def show(conn, %{"t" => token}) do
    with {:ok, build_id, viewer_key} <- MediaExport.verify(token),
         %{} = build <- Sandbox.get_build(build_id) do
      entries = MediaExport.entries(build, viewer_key)
      name = MediaExport.safe_name(build.title)

      conn =
        conn
        |> put_resp_content_type("application/zip")
        |> put_resp_header("content-disposition", disposition(name <> ".zip"))
        |> put_resp_header("cache-control", "private, no-store")
        |> send_chunked(200)

      {conn, stats} = write_zip(conn, entries)

      Autogenesis.Funnel.track("media_zip_served", %{
        build_id: build_id,
        props: Map.put(stats, "entries", length(entries))
      })

      conn
    else
      _ -> send_resp(conn, 410, "This download link has expired – ask for it again.")
    end
  end

  def show(conn, _params), do: send_resp(conn, 400, "Missing token")

  # ASCII fallback plus the RFC 5987 UTF-8 name, so "Maya's 30th 🎉.zip" arrives
  # as itself where the browser supports it and as a plain name where not.
  @doc false
  def disposition(filename) do
    ascii = filename |> String.replace(~r/[^\x20-\x7E]/u, "") |> String.replace("\"", "")
    ascii = if String.trim(ascii) in ["", ".zip"], do: "photos.zip", else: ascii
    ~s(attachment; filename="#{ascii}"; filename*=UTF-8''#{URI.encode(filename, &URI.char_unreserved?/1)})
  end

  defp write_zip(conn, entries) do
    {conn, central, offset} =
      Enum.reduce_while(entries, {conn, [], 0}, fn entry, {conn, central, offset} ->
        if offset > MediaExport.zip_room() do
          {:halt, {conn, central, offset}}
        else
          case write_entry(conn, entry, offset) do
            {:ok, conn, record, next} -> {:cont, {conn, [record | central], next}}
            {:skip, conn} -> {:cont, {conn, central, offset}}
            {:closed, conn} -> {:halt, {conn, :closed, offset}}
          end
        end
      end)

    written = if is_list(central), do: length(central), else: 0

    stats = %{
      "written" => written,
      "skipped" => if(is_list(central), do: length(entries) - written, else: 0),
      "halted" => central == :closed or (is_list(central) and offset > MediaExport.zip_room())
    }

    {finish_zip(conn, central, offset), stats}
  end

  defp finish_zip(conn, central, offset) do
    case central do
      :closed ->
        conn

      records ->
        records = Enum.reverse(records)
        cd = Enum.map(records, fn {name, crc, size, at} -> MediaExport.central_entry(name, crc, size, at) end)
        cd_bin = IO.iodata_to_binary(cd)
        tail = MediaExport.end_record(length(records), byte_size(cd_bin), offset)

        case chunk(conn, [cd_bin, tail]) do
          {:ok, conn} -> conn
          {:error, _} -> conn
        end
    end
  end

  # An entry's bytes are fetched BEFORE its header is written, so a picture
  # that cannot be read is skipped without leaving half an entry behind.
  #
  # A picture goes in without its metadata (UX-AUDIT-4 L2) – the same strip
  # the /files proxy makes, so the zip never carries the place a photo was
  # taken even before its stored copy has been cleaned.
  defp write_entry(conn, %{name: name, source: {:upload, key}}, offset) do
    case Uploads.serve(key) do
      {:ok, raw, _type} ->
        bytes = Autogenesis.Workers.ImageScrub.served(key, raw, "zip")
        header = MediaExport.local_header(name)
        crc = :erlang.crc32(bytes)
        size = byte_size(bytes)

        case chunk(conn, [header, bytes, MediaExport.data_descriptor(crc, size)]) do
          {:ok, conn} ->
            {:ok, conn, {name, crc, size, offset},
             offset + byte_size(header) + size + 16}

          {:error, _} ->
            {:closed, conn}
        end

      _ ->
        {:skip, conn}
    end
  end

  defp write_entry(conn, %{name: name, source: {:stream, uid}}, offset) do
    with {:ok, url} <- StreamVideo.download_url(uid) do
      header = MediaExport.local_header(name)

      case chunk(conn, header) do
        {:ok, conn} -> pipe_clip(conn, url, name, header, offset)
        {:error, _} -> {:closed, conn}
      end
    else
      _ -> {:skip, conn}
    end
  end

  # The header is already out, so from here a failure cannot skip the entry.
  # It closes it with whatever arrived and a matching CRC — the archive stays
  # valid, and one short clip beats a zip that will not open.
  #
  # The running state lives in the process dictionary rather than in the
  # response: a transfer that dies mid-way returns an error and no response,
  # and the CRC and size must still describe exactly the bytes that went out.
  defp pipe_clip(conn, url, name, header, offset) do
    slot = {__MODULE__, make_ref()}
    Process.put(slot, %{conn: conn, crc: :erlang.crc32(<<>>), size: 0})

    into = fn {:data, data}, acc ->
      %{conn: c, crc: crc, size: size} = state = Process.get(slot)

      case chunk(c, data) do
        {:ok, c} ->
          Process.put(slot, %{state | conn: c, crc: :erlang.crc32(crc, data), size: size + byte_size(data)})
          {:cont, acc}

        {:error, _} ->
          Process.put(slot, Map.put(state, :closed, true))
          {:halt, acc}
      end
    end

    try do
      Req.get(url, into: into, receive_timeout: 60_000, retry: false, decode_body: false)
    rescue
      e -> Logger.warning("album zip: clip #{name} failed: #{Exception.message(e)}")
    end

    zip = Process.delete(slot)

    if Map.get(zip, :closed) do
      {:closed, zip.conn}
    else
      case chunk(zip.conn, MediaExport.data_descriptor(zip.crc, zip.size)) do
        {:ok, conn} ->
          {:ok, conn, {name, zip.crc, zip.size, offset},
           offset + byte_size(header) + zip.size + 16}

        {:error, _} ->
          {:closed, zip.conn}
      end
    end
  end
end
