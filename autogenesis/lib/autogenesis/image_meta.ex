defmodule Autogenesis.ImageMeta do
  @moduledoc """
  WHERE A PHOTO WAS TAKEN STAYS WITH THE PERSON WHO TOOK IT (UX-AUDIT-4 L2,
  Sep 19 2026).

  A camera writes the place into the file: EXIF's GPS block, and often XMP
  beside it. A photo from a surprise party at the host's house carried the
  house to everybody who opened it full size, saved it, or downloaded the
  album zip – the one thing the platform's "keep the address back until a set
  time" feature exists to prevent.

  `strip/1` takes the metadata out of an uploaded picture WITHOUT RE-ENCODING
  it: the segments and chunks that carry metadata are dropped and every pixel
  byte is left exactly as it was, so nothing is lost to a second compression
  and it needs no image library (libvips is production-only here, and a
  guarantee that only holds in production is not one the tests can see).

  ORIENTATION IS KEPT. A phone often stores a portrait photo sideways and says
  so in EXIF; dropping that tag would turn the picture on its side. When the
  EXIF said anything but "upright", a new EXIF block holding that one tag and
  nothing else takes the old one's place.

  What goes, per format:

    * JPEG – APP1 (EXIF and XMP), APP13 (IPTC / Photoshop), COM, the APP2
      multi-picture index and FlashPix, and anything after the image's end
      (a gain map, a motion photo's video – each with its own metadata). The
      colour profile (APP2 ICC_PROFILE), JFIF and Adobe segments stay.
    * PNG – eXIf, tEXt, zTXt, iTXt (XMP lives there) and tIME, and anything
      after IEND.
    * WebP – the EXIF and XMP chunks, with the VP8X flags put right.
    * GIF – left as it is. Cameras do not write a place into a GIF.

  Anything it cannot parse comes back unchanged: a picture is never broken to
  make it private, and the proxy still serves what it would have served.

  `dirty?/1` asks the same question of just the START of a file (the proxy's
  first chunk), so a big clean photo is still streamed and never held whole.
  The Dart twin is `stripImageMetadata` in the app's image_shrink.dart.
  """

  import Bitwise

  @doc """
  The picture without its metadata: `{:ok, bytes, info}` when anything was
  taken out, `:unchanged` when there was nothing to take (or it is not a
  format this reads). `info` is `%{format, gps, removed}` – `gps` says a
  location was among what went, `removed` how many bytes.
  """
  def strip(bytes) when is_binary(bytes) do
    result =
      case bytes do
        <<0xFF, 0xD8, _::binary>> -> jpeg(bytes)
        <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::binary>> -> png(bytes)
        <<"RIFF", _::little-32, "WEBP", _::binary>> -> webp(bytes)
        _ -> :unchanged
      end

    case result do
      {out, format, gps} when is_binary(out) and out != bytes ->
        {:ok, out, %{format: format, gps: gps, removed: byte_size(bytes) - byte_size(out)}}

      _ ->
        :unchanged
    end
  rescue
    _ -> :unchanged
  end

  def strip(_), do: :unchanged

  @doc """
  Does the start of a file (`prefix`, any length) show metadata `strip/1`
  would take out? For the proxy: a photo that answers false is streamed as
  it is stored.
  """
  def dirty?(prefix) when is_binary(prefix) do
    case prefix do
      <<0xFF, 0xD8, rest::binary>> ->
        jpeg_head_dirty?(rest)

      <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, rest::binary>> ->
        png_head_dirty?(rest)

      # VP8X's flags say whether an EXIF or XMP chunk follows, wherever in the
      # file it sits (WebP puts them at the END, past any first chunk).
      <<"RIFF", _::little-32, "WEBP", "VP8X", _::little-32, flags, _::binary>> ->
        (flags &&& 0x0C) != 0

      <<"RIFF", _::little-32, "WEBP", rest::binary>> ->
        :binary.match(rest, ["EXIF", "XMP "]) != :nomatch

      _ ->
        false
    end
  rescue
    _ -> false
  end

  def dirty?(_), do: false

  @doc """
  The orientation an EXIF block (TIFF bytes, with or without the `Exif\\0\\0`
  prefix) records, 1..8, or nil. Public for the tests.
  """
  def orientation(tiff) when is_binary(tiff), do: exif_info(tiff).orientation

  @doc "Does this EXIF block point at a GPS block? Public for the tests."
  def gps?(tiff) when is_binary(tiff), do: exif_info(tiff).gps

  # ── JPEG ──────────────────────────────────────────────────────────────────

  # Every segment up to the first scan, in order; then the scans themselves,
  # untouched, up to and including EOI. The walk only ever DROPS whole
  # segments it has fully read, so a file it does not understand comes back
  # byte for byte.
  defp jpeg(<<0xFF, 0xD8, rest::binary>> = whole) do
    case jpeg_head(rest, [], %{exif_done: false, gps: false}) do
      {:scan, kept, st, scan_start} ->
        head_len = byte_size(whole) - byte_size(scan_start)

        body =
          case jpeg_eoi(whole, head_len) do
            {:eoi, end_at} -> binary_part(whole, head_len, end_at - head_len)
            # No EOI found: keep the rest as it is rather than guess.
            :none -> scan_start
          end

        {IO.iodata_to_binary([<<0xFF, 0xD8>>, Enum.reverse(kept), body]), "jpeg", st.gps}

      :malformed ->
        :unchanged
    end
  end

  # Fill bytes before a marker.
  defp jpeg_head(<<0xFF, 0xFF, rest::binary>>, kept, st), do: jpeg_head(<<0xFF, rest::binary>>, kept, st)

  # The first scan: everything from here on is image data.
  defp jpeg_head(<<0xFF, 0xDA, _::binary>> = scan, kept, st), do: {:scan, kept, st, scan}

  # Standalone markers carry no length.
  defp jpeg_head(<<0xFF, m, rest::binary>>, kept, st) when m in 0xD0..0xD7 or m == 0x01,
    do: jpeg_head(rest, [<<0xFF, m>> | kept], st)

  defp jpeg_head(<<0xFF, m, len::16, rest::binary>>, kept, st) when len >= 2 and byte_size(rest) >= len - 2 do
    data = binary_part(rest, 0, len - 2)
    after_seg = binary_part(rest, len - 2, byte_size(rest) - (len - 2))
    segment = <<0xFF, m, len::16, data::binary>>

    {out, st} = jpeg_segment(m, data, segment, st)
    jpeg_head(after_seg, if(out, do: [out | kept], else: kept), st)
  end

  defp jpeg_head(_, _kept, _st), do: :malformed

  # APP1: EXIF (the first one becomes an orientation-only block, or nothing)
  # and XMP (always goes).
  defp jpeg_segment(0xE1, <<"Exif", 0, 0, tiff::binary>>, _segment, st) do
    info = exif_info(tiff)
    st = %{st | gps: st.gps or info.gps}

    if st.exif_done do
      {nil, st}
    else
      st = %{st | exif_done: true}

      case info.orientation do
        o when is_integer(o) and o in 2..8 -> {jpeg_app1(orientation_tiff(o)), st}
        _ -> {nil, st}
      end
    end
  end

  defp jpeg_segment(0xE1, data, _segment, st), do: {nil, %{st | gps: st.gps or xmp_gps?(data)}}

  # APP2: the colour profile stays; the multi-picture index and FlashPix go.
  defp jpeg_segment(0xE2, <<"MPF", 0, _::binary>>, _segment, st), do: {nil, st}
  defp jpeg_segment(0xE2, <<"FPXR", 0, _::binary>>, _segment, st), do: {nil, st}

  # APP13 (IPTC / Photoshop – can name the city and the place) and comments.
  defp jpeg_segment(m, data, _segment, st) when m in [0xED, 0xFE], do: {nil, %{st | gps: st.gps or xmp_gps?(data)}}

  defp jpeg_segment(_m, _data, segment, st), do: {segment, st}

  defp jpeg_app1(tiff), do: <<0xFF, 0xE1, byte_size(tiff) + 8::16, "Exif", 0, 0, tiff::binary>>

  # Where the image ends: the first EOI after the first scan. Inside a scan a
  # 0xFF is always followed by 0x00 (a stuffed byte) or a restart marker; any
  # other marker is a segment between scans (a progressive JPEG has several)
  # and is stepped over by its length.
  defp jpeg_eoi(bin, pos) do
    size = byte_size(bin)

    case :binary.match(bin, <<0xFF>>, scope: {pos, size - pos}) do
      :nomatch ->
        :none

      {i, 1} when i + 1 >= size ->
        :none

      {i, 1} ->
        case :binary.at(bin, i + 1) do
          0xD9 ->
            {:eoi, i + 2}

          m when m == 0x00 or m == 0xFF or m in 0xD0..0xD7 ->
            jpeg_eoi(bin, i + 1)

          _marker when i + 4 <= size ->
            len = :binary.decode_unsigned(binary_part(bin, i + 2, 2), :big)
            if len >= 2 and i + 2 + len <= size, do: jpeg_eoi(bin, i + 2 + len), else: :none

          _ ->
            :none
        end
    end
  end

  defp jpeg_head_dirty?(rest) do
    case jpeg_head(rest, [], %{exif_done: false, gps: false}) do
      # Dirty when the head the strip would keep is not the head that is there.
      {:scan, kept, _st, scan} ->
        IO.iodata_to_binary(Enum.reverse(kept)) != binary_part(rest, 0, byte_size(rest) - byte_size(scan))

      # The prefix ended inside the head (or the file is not one this reads):
      # dirty if what WAS read already holds something to drop.
      :malformed ->
        partial_jpeg_dirty?(rest)
    end
  end

  # Walk what is there; any segment the strip would drop makes it dirty.
  defp partial_jpeg_dirty?(<<0xFF, 0xFF, rest::binary>>), do: partial_jpeg_dirty?(<<0xFF, rest::binary>>)
  defp partial_jpeg_dirty?(<<0xFF, 0xDA, _::binary>>), do: false
  defp partial_jpeg_dirty?(<<0xFF, m, rest::binary>>) when m in 0xD0..0xD7 or m == 0x01, do: partial_jpeg_dirty?(rest)

  defp partial_jpeg_dirty?(<<0xFF, m, len::16, rest::binary>>) when len >= 2 do
    cond do
      m in [0xE1, 0xED, 0xFE] -> true
      m == 0xE2 and match?(<<"MPF", 0, _::binary>>, rest) -> true
      m == 0xE2 and match?(<<"FPXR", 0, _::binary>>, rest) -> true
      byte_size(rest) >= len - 2 -> partial_jpeg_dirty?(binary_part(rest, len - 2, byte_size(rest) - (len - 2)))
      true -> false
    end
  end

  defp partial_jpeg_dirty?(_), do: false

  # ── PNG ───────────────────────────────────────────────────────────────────

  @png_drop ~w(tEXt zTXt iTXt tIME)

  defp png(<<sig::binary-size(8), rest::binary>>) do
    case png_chunks(rest, [], false, false) do
      {:ok, kept, gps} -> {IO.iodata_to_binary([sig | Enum.reverse(kept)]), "png", gps}
      :malformed -> :unchanged
    end
  end

  defp png_chunks(<<len::32, type::binary-size(4), rest::binary>>, kept, exif_done, gps)
       when byte_size(rest) >= len + 4 do
    <<data::binary-size(len), crc::32, after_chunk::binary>> = rest
    chunk = <<len::32, type::binary, data::binary, crc::32>>

    cond do
      # The image's end; anything after it goes.
      type == "IEND" ->
        {:ok, [chunk | kept], gps}

      type == "eXIf" ->
        info = exif_info(data)
        gps = gps or info.gps

        out =
          case info.orientation do
            o when is_integer(o) and o in 2..8 and not exif_done -> png_chunk("eXIf", orientation_tiff(o))
            _ -> nil
          end

        png_chunks(after_chunk, if(out, do: [out | kept], else: kept), true, gps)

      type in @png_drop ->
        png_chunks(after_chunk, kept, exif_done, gps or xmp_gps?(data))

      true ->
        png_chunks(after_chunk, [chunk | kept], exif_done, gps)
    end
  end

  defp png_chunks(_, _kept, _exif_done, _gps), do: :malformed

  defp png_chunk(type, data), do: <<byte_size(data)::32, type::binary, data::binary, :erlang.crc32([type, data])::32>>

  defp png_head_dirty?(<<len::32, type::binary-size(4), rest::binary>>) do
    cond do
      type == "eXIf" or type in @png_drop -> true
      type in ["IDAT", "IEND"] -> false
      byte_size(rest) >= len + 4 -> png_head_dirty?(binary_part(rest, len + 4, byte_size(rest) - len - 4))
      true -> false
    end
  end

  defp png_head_dirty?(_), do: false

  # ── WebP ──────────────────────────────────────────────────────────────────

  defp webp(<<"RIFF", _::little-32, "WEBP", rest::binary>>) do
    case webp_chunks(rest, [], nil, false) do
      {:ok, chunks, orientation, gps} ->
        keep_exif? = is_integer(orientation) and orientation in 2..8 and Enum.any?(chunks, &match?({"VP8X", _}, &1))

        chunks =
          Enum.map(chunks, fn
            {"VP8X", <<flags, tail::binary>>} ->
              flags = flags &&& bnot(0x0C) &&& 0xFF
              flags = if keep_exif?, do: flags ||| 0x08, else: flags
              {"VP8X", <<flags, tail::binary>>}

            other ->
              other
          end)

        chunks = if keep_exif?, do: chunks ++ [{"EXIF", orientation_tiff(orientation)}], else: chunks
        body = IO.iodata_to_binary(Enum.map(chunks, &webp_chunk/1))
        {<<"RIFF", byte_size(body) + 4::little-32, "WEBP", body::binary>>, "webp", gps}

      :malformed ->
        :unchanged
    end
  end

  defp webp_chunks(<<>>, acc, orientation, gps), do: {:ok, Enum.reverse(acc), orientation, gps}

  defp webp_chunks(<<fourcc::binary-size(4), size::little-32, rest::binary>>, acc, orientation, gps)
       when byte_size(rest) >= size do
    pad = if rem(size, 2) == 1 and byte_size(rest) > size, do: 1, else: 0
    <<data::binary-size(size), _::binary-size(pad), after_chunk::binary>> = rest

    case fourcc do
      "EXIF" ->
        info = exif_info(data)
        webp_chunks(after_chunk, acc, orientation || info.orientation, gps or info.gps)

      "XMP " ->
        webp_chunks(after_chunk, acc, orientation, gps or xmp_gps?(data))

      _ ->
        webp_chunks(after_chunk, [{fourcc, data} | acc], orientation, gps)
    end
  end

  defp webp_chunks(_, _acc, _orientation, _gps), do: :malformed

  defp webp_chunk({fourcc, data}) do
    pad = if rem(byte_size(data), 2) == 1, do: <<0>>, else: <<>>
    [fourcc, <<byte_size(data)::little-32>>, data, pad]
  end

  # ── EXIF ──────────────────────────────────────────────────────────────────

  # An EXIF block holding exactly one tag: Orientation (0x0112, SHORT, 1).
  # Big-endian TIFF: header, IFD0 at 8, one entry, no next IFD.
  defp orientation_tiff(o), do: <<"MM", 0, 42, 8::32, 1::16, 0x0112::16, 3::16, 1::32, o::16, 0::16, 0::32>>

  defp exif_info(<<"Exif", 0, 0, tiff::binary>>), do: exif_info(tiff)
  defp exif_info(<<"II", 42::little-16, ifd::little-32, _::binary>> = t), do: ifd0(t, ifd, :little)
  defp exif_info(<<"MM", 42::big-16, ifd::big-32, _::binary>> = t), do: ifd0(t, ifd, :big)
  defp exif_info(_), do: %{orientation: nil, gps: false}

  defp ifd0(t, off, e) when byte_size(t) >= off + 2 do
    n = uint(t, off, 2, e)

    Enum.reduce(0..(n - 1)//1, %{orientation: nil, gps: false}, fn i, acc ->
      at = off + 2 + 12 * i

      if at + 12 <= byte_size(t) do
        case uint(t, at, 2, e) do
          0x0112 -> %{acc | orientation: uint(t, at + 8, 2, e)}
          0x8825 -> %{acc | gps: true}
          _ -> acc
        end
      else
        acc
      end
    end)
  end

  defp ifd0(_t, _off, _e), do: %{orientation: nil, gps: false}

  defp uint(bin, at, n, e), do: :binary.decode_unsigned(binary_part(bin, at, n), e)

  defp xmp_gps?(data), do: :binary.match(data, ["GPSLatitude", "GPSLongitude", "GPSPosition"]) != :nomatch
end
