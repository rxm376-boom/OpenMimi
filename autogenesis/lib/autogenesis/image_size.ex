defmodule Autogenesis.ImageSize do
  @moduledoc """
  A picture's width and height from its own header – PNG, JPEG, WebP, GIF –
  with no image library, so it works on every machine. For placing the host's
  photo at its point on the share card and the poster (`CoverFocus.placement/2`),
  where an SVG `preserveAspectRatio` can only anchor to nine fixed spots.

  A JPEG taken sideways and turned by its EXIF orientation reports its stored
  size; covers the platform stores are already upright (`Uploads`' scrub and the
  providers' own renditions), so that is the size drawn.
  """

  import Bitwise

  @doc "`{:ok, {width, height}}` or `:error`."
  def of(<<0x89, "PNG", _::binary-size(12), w::32, h::32, _::binary>>) when w > 0 and h > 0, do: {:ok, {w, h}}

  def of(<<"GIF8", _::binary-size(2), w::little-16, h::little-16, _::binary>>) when w > 0 and h > 0, do: {:ok, {w, h}}

  def of(<<"RIFF", _::binary-size(4), "WEBP", rest::binary>>), do: webp(rest)

  def of(<<0xFF, 0xD8, rest::binary>>), do: jpeg(rest)

  def of(_), do: :error

  # WebP: lossy (VP8), lossless (VP8L), extended (VP8X).
  defp webp(<<"VP8 ", _::binary-size(4), _::binary-size(6), w::little-16, h::little-16, _::binary>>),
    do: ok(w &&& 0x3FFF, h &&& 0x3FFF)

  defp webp(<<"VP8L", _::binary-size(4), 0x2F, b0, b1, b2, b3, _::binary>>) do
    bits = b0 ||| b1 <<< 8 ||| b2 <<< 16 ||| b3 <<< 24
    ok((bits &&& 0x3FFF) + 1, (bits >>> 14 &&& 0x3FFF) + 1)
  end

  defp webp(<<"VP8X", _::binary-size(4), _::binary-size(4), w::little-24, h::little-24, _::binary>>),
    do: ok(w + 1, h + 1)

  defp webp(_), do: :error

  # JPEG: walk the segments to the first start-of-frame.
  defp jpeg(<<0xFF, marker, _::binary-size(3), h::16, w::16, _::binary>>)
       when marker in 0xC0..0xCF and marker not in [0xC4, 0xC8, 0xCC],
       do: ok(w, h)

  defp jpeg(<<0xFF, 0xFF, rest::binary>>), do: jpeg(<<0xFF, rest::binary>>)

  defp jpeg(<<0xFF, marker, _::binary>> = data) when marker in 0xD0..0xD9, do: jpeg(binary_part(data, 2, byte_size(data) - 2))

  defp jpeg(<<0xFF, _marker, len::16, rest::binary>>) when len >= 2 and byte_size(rest) >= len - 2,
    do: jpeg(binary_part(rest, len - 2, byte_size(rest) - (len - 2)))

  defp jpeg(_), do: :error

  defp ok(w, h) when w > 0 and h > 0, do: {:ok, {w, h}}
  defp ok(_, _), do: :error
end
