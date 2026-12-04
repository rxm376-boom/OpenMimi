defmodule Autogenesis.CoverShape do
  @moduledoc """
  THE PHOTO'S OWN SHAPE (owner, Sep 28 2026).

  Every cover used to be drawn at 2:1 until the host chose another shape, and
  2:1 only suits a wide picture: a portrait phone photo kept 38% of its
  height, a square album cover half, even a 3:2 stock photo three quarters.
  So when a picture is set, its proportions are read from its own header
  (`Autogenesis.ImageSize` – no image library, so every machine can) and
  stored as `builds.cover_ratio`; `Motif.cover_aspect/1` draws an event whose
  host has not chosen a shape at the step nearest those proportions. The
  host's own choice always wins, and "Auto" hands it back.

  Only the first part of the file is read – a header sits at the start – from
  storage for one of our uploads, and with a ranged request for a picture
  elsewhere (a GIF, a named album's cover). Anything that cannot be read is
  nil, which draws the old 2:1.
  """

  require Logger

  # A JPEG's size sits after its metadata; the device strips most of that
  # before upload, and a quarter of a megabyte covers what is left.
  @head_bytes 262_144

  @doc "The picture's width over its height, or nil."
  def ratio(url) when is_binary(url) and url != "" do
    with {:ok, head} <- head_of(url),
         {:ok, {w, h}} <- Autogenesis.ImageSize.of(head) do
      Float.round(w / h, 3)
    else
      _ -> nil
    end
  rescue
    e ->
      Logger.debug("CoverShape.ratio: #{Exception.message(e)}")
      nil
  end

  def ratio(_), do: nil

  defp head_of(url) do
    # Test seam: a 1-arity fun (url → {:ok, bytes} | :error), or :off – the
    # test config's default, so no test reaches a network.
    case Application.get_env(:autogenesis, :cover_shape_fetch) do
      f when is_function(f, 1) -> f.(url)
      :off -> :error
      _ -> fetch_head(url)
    end
  end

  defp fetch_head(url) do
    case Autogenesis.Uploads.key_for_url(url) do
      key when is_binary(key) ->
        case Autogenesis.Uploads.read_range(key, 0, @head_bytes - 1) do
          {:ok, bytes, _total} -> {:ok, bytes}
          _ -> :error
        end

      _ ->
        case Req.get(url,
               headers: [{"range", "bytes=0-#{@head_bytes - 1}"}],
               receive_timeout: 3_000,
               retry: false,
               max_redirects: 2,
               decode_body: false
             ) do
          {:ok, %{status: status, body: body}} when status in [200, 206] and is_binary(body) ->
            {:ok, binary_part(body, 0, min(byte_size(body), @head_bytes))}

          _ ->
            :error
        end
    end
  end
end
