defmodule Autogenesis.PhotoMetadataTest do
  @moduledoc """
  UX-AUDIT-4 L2 – no photo leaves with the place it was taken.

  The fixtures are BUILT HERE, byte by byte, the way a phone writes them: a
  JPEG with an EXIF block (Orientation 6 – stored sideways – and a GPS
  block), XMP naming the coordinates, a comment and a trailer after the
  image; a PNG with eXIf, tEXt and iTXt; a WebP with EXIF and XMP chunks.

  Storage is `Autogenesis.S3Stub`, so full view, Save and the album zip run
  the real proxy and zip code over the real ExAws pipeline.

  Negative control, run by hand (Sep 19 2026): serving the stored bytes
  instead of `ImageScrub.served/3` in `FileController.original/3` and
  `AlbumZipController.write_entry/3` fails exactly "full view", "Save", "a big
  photo" and "the album zip".
  """
  use ExUnit.Case, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2]

  alias Autogenesis.{Collections, ImageMeta, MediaExport, Memories, Repo, S3Stub, Sandbox, Uploads}
  alias Autogenesis.Workers.ImageScrub

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    S3Stub.install()

    on_exit(fn ->
      S3Stub.uninstall()
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "meta-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    %{user: u}
  end

  # ── fixtures ────────────────────────────────────────────────────────────

  @place "12 Oak Lane"

  # Little-endian TIFF, the way most phones write it: IFD0 with Orientation
  # and a pointer to a GPS IFD holding N 51° 30' 12.34".
  defp exif_tiff(orientation) do
    gps_at = 8 + 2 + 2 * 12 + 4
    rationals_at = gps_at + 2 + 2 * 12 + 4

    ifd0 =
      <<2::little-16, 0x0112::little-16, 3::little-16, 1::little-32, orientation::little-16, 0::16, 0x8825::little-16,
        4::little-16, 1::little-32, gps_at::little-32, 0::little-32>>

    gps =
      <<2::little-16, 0x0001::little-16, 2::little-16, 2::little-32, "N", 0, 0, 0, 0x0002::little-16, 5::little-16,
        3::little-32, rationals_at::little-32, 0::little-32>>

    <<"II", 42::little-16, 8::little-32>> <>
      ifd0 <> gps <> <<51::little-32, 1::little-32, 30::little-32, 1::little-32, 1234::little-32, 100::little-32>>
  end

  defp seg(marker, data), do: <<0xFF, marker, byte_size(data) + 2::16, data::binary>>

  # Functions, not attributes: an attribute is evaluated before any function
  # of the module exists.
  defp jfif, do: seg(0xE0, <<"JFIF", 0, 1, 1, 0, 0, 1, 0, 1, 0, 0>>)
  defp icc, do: seg(0xE2, "ICC_PROFILE" <> <<0, 1, 1>> <> :binary.copy(<<9>>, 40))
  defp dqt, do: seg(0xDB, <<0>> <> :binary.copy(<<1>>, 64))
  defp sof, do: seg(0xC0, <<8, 0, 16, 0, 16, 1, 1, 0x11, 0>>)
  defp sos, do: seg(0xDA, <<1, 1, 0, 0, 0x3F, 0>>)

  # Scan data with a stuffed 0xFF and a restart marker, as real ones have.
  defp scan(fill), do: <<0x12, 0x34, 0xFF, 0x00, 0x56>> <> fill <> <<0xFF, 0xD0, 0x78>>

  defp gps_jpeg(fill \\ <<>>) do
    xmp = "http://ns.adobe.com/xap/1.0/" <> <<0>> <> ~s(<x:xmpmeta><rdf:Description exif:GPSLatitude="51,30.2N"/></x:xmpmeta>)

    <<0xFF, 0xD8>> <>
      jfif() <>
      seg(0xE1, "Exif" <> <<0, 0>> <> exif_tiff(6)) <>
      seg(0xE1, xmp) <>
      icc() <>
      seg(0xFE, "Taken at " <> @place) <>
      dqt() <> sof() <> sos() <> scan(fill) <> <<0xFF, 0xD9>> <> "MOTION-PHOTO " <> @place
  end

  # What a clean copy of `gps_jpeg/1` is: every pixel byte the same, the
  # colour profile kept, and one EXIF block that says only "rotate 90°".
  defp expected_jpeg(fill \\ <<>>) do
    <<0xFF, 0xD8>> <>
      jfif() <>
      <<0xFF, 0xE1, 34::16, "Exif", 0, 0>> <>
      <<"MM", 0, 42, 8::32, 1::16, 0x0112::16, 3::16, 1::32, 6::16, 0::16, 0::32>> <>
      icc() <> dqt() <> sof() <> sos() <> scan(fill) <> <<0xFF, 0xD9>>
  end

  # The single EXIF block a JPEG carries, as TIFF bytes (nil when none).
  defp jpeg_exif(<<0xFF, 0xD8, rest::binary>>), do: find_exif(rest)

  defp find_exif(<<0xFF, 0xDA, _::binary>>), do: nil

  defp find_exif(<<0xFF, m, len::16, rest::binary>>) do
    <<data::binary-size(len - 2), after_seg::binary>> = rest

    case {m, data} do
      {0xE1, <<"Exif", 0, 0, tiff::binary>>} -> tiff
      _ -> find_exif(after_seg)
    end
  end

  defp assert_clean_jpeg(bytes, fill \\ <<>>) do
    refute bytes =~ @place
    refute bytes =~ "GPSLatitude"
    refute bytes =~ "xap/1.0"

    tiff = jpeg_exif(bytes)
    assert ImageMeta.orientation(tiff) == 6
    refute ImageMeta.gps?(tiff)
    assert bytes == expected_jpeg(fill)
  end

  defp png_chunk(type, data), do: <<byte_size(data)::32, type::binary, data::binary, :erlang.crc32([type, data])::32>>

  defp gps_png do
    <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A>> <>
      png_chunk("IHDR", <<16::32, 16::32, 8, 2, 0, 0, 0>>) <>
      png_chunk("eXIf", exif_tiff(3)) <>
      png_chunk("tEXt", "Comment" <> <<0>> <> "Taken at " <> @place) <>
      png_chunk("IDAT", :binary.copy(<<7>>, 50)) <>
      png_chunk("iTXt", "XML:com.adobe.xmp" <> <<0, 0, 0, 0, 0>> <> ~s(exif:GPSLatitude="51,30.2N")) <>
      png_chunk("IEND", "")
  end

  defp png_chunks(<<_sig::binary-size(8), rest::binary>>), do: chunks(rest)
  defp chunks(<<>>), do: []

  defp chunks(<<len::32, type::binary-size(4), data::binary-size(len), crc::32, rest::binary>>) do
    assert crc == :erlang.crc32([type, data]), "bad CRC on #{type}"
    [{type, data} | chunks(rest)]
  end

  defp webp_chunk(fourcc, data) do
    pad = if rem(byte_size(data), 2) == 1, do: <<0>>, else: <<>>
    <<fourcc::binary, byte_size(data)::little-32, data::binary, pad::binary>>
  end

  defp gps_webp do
    body =
      webp_chunk("VP8X", <<0x0C, 0, 0, 0, 15, 0, 0, 15, 0, 0>>) <>
        webp_chunk("VP8 ", :binary.copy(<<5>>, 31)) <>
        webp_chunk("EXIF", exif_tiff(8)) <>
        webp_chunk("XMP ", ~s(exif:GPSLatitude="51,30.2N" #{@place}))

    <<"RIFF", byte_size(body) + 4::little-32, "WEBP", body::binary>>
  end

  defp webp_chunks(<<"RIFF", size::little-32, "WEBP", rest::binary>> = whole) do
    assert size == byte_size(whole) - 8
    wchunks(rest)
  end

  defp wchunks(<<>>), do: []

  defp wchunks(<<fourcc::binary-size(4), size::little-32, rest::binary>>) do
    pad = rem(size, 2)
    <<data::binary-size(size), _::binary-size(pad), more::binary>> = rest
    [{fourcc, data} | wchunks(more)]
  end

  defp key_for(u, name \\ "IMG_2041.jpg"), do: "prompt-uploads/#{u.id}/#{Ecto.UUID.generate()}-#{name}"

  defp stored(key) do
    [{^key, bytes, type}] = :ets.lookup(:autogenesis_s3_stub_objects, key)
    {bytes, type}
  end

  defp funnel(door) do
    Repo.all(
      from f in "funnel_events",
        where: f.event == "image_metadata_stripped" and fragment("?->>'door' = ?", f.props, ^door),
        select: f.props
    )
  end

  defp scrub_jobs(key) do
    Repo.all(
      from j in "oban_jobs",
        where: j.worker == "Autogenesis.Workers.ImageScrub" and fragment("?->>'key' = ?", j.args, ^key),
        select: j.id
    )
  end

  # ── the strip itself ────────────────────────────────────────────────────

  describe "a JPEG" do
    test "loses its GPS, XMP, comment and trailer, keeps its orientation, and not a pixel byte changes" do
      assert {:ok, out, %{format: "jpeg", gps: true, removed: removed}} = ImageMeta.strip(gps_jpeg())
      assert removed == byte_size(gps_jpeg()) - byte_size(out)
      assert_clean_jpeg(out)
    end

    test "an upright photo keeps no EXIF at all" do
      upright = String.replace(gps_jpeg(), exif_tiff(6), exif_tiff(1))
      assert {:ok, out, _} = ImageMeta.strip(upright)
      assert jpeg_exif(out) == nil
      refute out =~ @place
    end

    test "stripping twice changes nothing, so a clean photo is left alone" do
      {:ok, once, _} = ImageMeta.strip(gps_jpeg())
      assert ImageMeta.strip(once) == :unchanged
      refute ImageMeta.dirty?(once)
    end

    test "the start of a file is enough to know, and a file it cannot read is untouched" do
      assert ImageMeta.dirty?(binary_part(gps_jpeg(), 0, 60))
      assert ImageMeta.dirty?(gps_jpeg())

      odd = <<0xFF, 0xD8, 0xFF, 0xE0>> <> :binary.copy(<<7>>, 996)
      assert ImageMeta.strip(odd) == :unchanged
      refute ImageMeta.dirty?(odd)
      assert ImageMeta.strip("%PDF-1.4 not a picture") == :unchanged
    end
  end

  describe "a PNG and a WebP" do
    test "a PNG keeps one orientation-only eXIf, valid CRCs, and no text" do
      assert {:ok, out, %{format: "png", gps: true}} = ImageMeta.strip(gps_png())
      refute out =~ @place
      refute out =~ "GPSLatitude"

      chunks = png_chunks(out)
      assert Enum.map(chunks, &elem(&1, 0)) == ["IHDR", "eXIf", "IDAT", "IEND"]
      {"eXIf", tiff} = List.keyfind(chunks, "eXIf", 0)
      assert ImageMeta.orientation(tiff) == 3
      refute ImageMeta.gps?(tiff)
      assert ImageMeta.strip(out) == :unchanged
    end

    test "a WebP loses XMP, keeps orientation in EXIF, and its flags and size say so" do
      assert ImageMeta.dirty?(binary_part(gps_webp(), 0, 40))
      assert {:ok, out, %{format: "webp", gps: true}} = ImageMeta.strip(gps_webp())
      refute out =~ @place

      chunks = webp_chunks(out)
      assert Enum.map(chunks, &elem(&1, 0)) == ["VP8X", "VP8 ", "EXIF"]
      {"VP8X", <<flags, _::binary>>} = List.keyfind(chunks, "VP8X", 0)
      assert flags == 0x08
      {"EXIF", tiff} = List.keyfind(chunks, "EXIF", 0)
      assert ImageMeta.orientation(tiff) == 8
      refute ImageMeta.gps?(tiff)
      assert List.keyfind(chunks, "VP8 ", 0) == {"VP8 ", :binary.copy(<<5>>, 31)}
    end
  end

  # ── every door ──────────────────────────────────────────────────────────

  describe "full view, Save and the album zip" do
    test "full view hands out the clean photo, and the stored copy is queued", %{user: u} do
      key = key_for(u)
      S3Stub.put(key, gps_jpeg())

      conn = get(build_conn(), "/files/" <> key)
      assert conn.status == 200
      assert_clean_jpeg(conn.resp_body)
      assert [_] = scrub_jobs(key)
      assert [%{"gps" => true, "format" => "jpeg"} | _] = funnel("served")
    end

    test "Save hands out the clean photo as an attachment", %{user: u} do
      key = key_for(u)
      S3Stub.put(key, gps_jpeg())

      conn = get(build_conn(), "/files/" <> key <> "?download=1")
      assert conn.status == 200
      assert [disposition] = get_resp_header(conn, "content-disposition")
      assert disposition =~ "attachment"
      assert_clean_jpeg(conn.resp_body)
    end

    test "a big photo with metadata is read whole once and handed out clean", %{user: u} do
      key = key_for(u)
      fill = :binary.copy(<<0x11>>, Uploads.serve_chunk_bytes() + 500_000)
      S3Stub.put(key, gps_jpeg(fill))

      conn = get(build_conn(), "/files/" <> key)
      assert conn.status == 200
      assert_clean_jpeg(conn.resp_body, fill)
    end

    test "a big clean photo still streams in chunks, byte for byte", %{user: u} do
      key = key_for(u)
      {:ok, clean, _} = ImageMeta.strip(gps_jpeg(:binary.copy(<<0x11>>, 4_500_000)))
      S3Stub.put(key, clean)
      S3Stub.clear_log()

      conn = get(build_conn(), "/files/" <> key)
      assert conn.resp_body == clean
      assert length(for({:get, ^key, range} <- S3Stub.log(), do: range)) == 3
      assert scrub_jobs(key) == []
    end

    test "the album zip carries the clean photo", %{user: u} do
      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "A surprise party",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: u.id,
          title: "Surprise"
        })

      {:ok, _} = Sandbox.set_event_details(build.id, %{"archetype" => "gathering"})
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-2) |> Date.to_iso8601())

      key = key_for(u)
      S3Stub.put(key, gps_jpeg())

      :ok =
        Collections.insert(build.id, Memories.platform_source(), %{
          "id" => "p1",
          "image_url" => Uploads.file_url(key),
          "created_by" => to_string(u.id)
        })

      build = Sandbox.get_build!(build.id)
      assert [%{source: {:upload, ^key}}] = MediaExport.entries(build, to_string(u.id))

      %URI{path: path, query: query} = URI.parse(MediaExport.zip_url(build.id, to_string(u.id)))
      conn = get(build_conn(), path <> "?" <> query)

      assert conn.status == 200
      refute conn.resp_body =~ @place
      refute conn.resp_body =~ "GPSLatitude"
      assert :binary.match(conn.resp_body, expected_jpeg()) != :nomatch
      assert [_ | _] = funnel("zip")
    end
  end

  # ── the stored copy ─────────────────────────────────────────────────────

  describe "the scrub" do
    test "every image presign asks for one", %{user: u} do
      {:ok, %{key: key}} = Uploads.presign(u.id, "IMG_1.jpg", "image/jpeg", "image", size: 812_345)
      assert [_] = scrub_jobs(key)

      {:ok, %{key: pdf}} = Uploads.presign(u.id, "menu.pdf", "application/pdf", "pdf", size: 1_000)
      assert scrub_jobs(pdf) == []
    end

    test "rewrites the stored original once, at its own key and type", %{user: u} do
      key = key_for(u)
      S3Stub.put(key, gps_jpeg())

      assert :ok = ImageScrub.perform(%Oban.Job{args: %{"key" => key}})
      {bytes, type} = stored(key)
      assert type == "image/jpeg"
      assert_clean_jpeg(bytes)
      assert [%{"door" => "stored", "gps" => true} | _] = funnel("stored")

      # Clean now: a second run reads it and writes nothing.
      S3Stub.clear_log()
      assert :ok = ImageScrub.perform(%Oban.Job{args: %{"key" => key}})
      refute Enum.any?(S3Stub.log(), &match?({:put, _, _}, &1))
    end

    test "waits for an upload that has not landed, and never writes back a photo taken down", %{user: u} do
      missing = key_for(u)
      assert {:error, :not_uploaded} = ImageScrub.perform(%Oban.Job{args: %{"key" => missing}})

      key = key_for(u)
      S3Stub.put(key, gps_jpeg())
      Uploads.mark_removed([key])

      assert {:cancel, :removed} = ImageScrub.perform(%Oban.Job{args: %{"key" => key}})
      assert stored(key) == {gps_jpeg(), "image/jpeg"}
    end

    test "is only for uploaded images" do
      assert {:cancel, :not_an_image} = ImageScrub.perform(%Oban.Job{args: %{"key" => "prompt-uploads/1/x-menu.pdf"}})
      assert {:cancel, :not_an_image} = ImageScrub.perform(%Oban.Job{args: %{"key" => "elsewhere/x.jpg"}})
    end
  end
end
