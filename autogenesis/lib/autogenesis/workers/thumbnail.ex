defmodule Autogenesis.Workers.Thumbnail do
  @moduledoc """
  Makes one upload's grid thumbnail. See `Autogenesis.Thumbnails`.

  Asked for twice: by the presign, ahead of the upload, and by the `/files`
  proxy the first time a grid wants a thumbnail that is not there — which is
  how every photo uploaded before thumbnails existed gets one, lazily, on its
  first view, with no backfill to run.

  Its own small queue (`thumbs`), for the reason `motifs` has one: a thumbnail
  is a nicety, and a burst of them — an album of old photos opened for the
  first time — must never take a slot from work somebody is waiting on.

  RETRIES ARE THE WAIT FOR THE UPLOAD. The presign's job runs before the
  client has necessarily finished its PUT, so "no original yet" is an error
  that backs off (30s, 2m, 10m) and a presign nobody used is dropped after
  the last one.
  """

  use Oban.Worker,
    queue: :thumbs,
    max_attempts: 4,
    unique: [period: 3600, keys: [:key], states: [:available, :scheduled, :executing, :retryable]]

  alias Autogenesis.{Thumbnails, Uploads}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"key" => key}}) do
    cond do
      not Thumbnails.available?() -> {:cancel, :no_libvips}
      not Uploads.thumbable?(key) -> {:cancel, :not_an_image}
      true -> make(key, Enum.reject(Uploads.thumb_widths(), &Uploads.thumb_exists?(key, &1)))
    end
  end

  def perform(_job), do: {:cancel, :bad_args}

  # Every size that is missing, from ONE read of the original: the grid's 640
  # and, since MEDIA-AUDIT S1, the viewer's 1280.
  defp make(_key, []), do: :ok

  defp make(key, widths) do
    with {:ok, bytes} <- Uploads.fetch_original(key),
         :ok <-
           Enum.reduce_while(widths, :ok, fn w, :ok ->
             with {:ok, webp} <- Thumbnails.render(bytes, w),
                  :ok <- Uploads.put_thumb(key, webp, w) do
               {:cont, :ok}
             else
               other -> {:halt, other}
             end
           end) do
      :ok
    else
      {:error, :not_uploaded} -> {:error, :not_uploaded}
      # Nothing a retry changes: not ours, too big, taken down, or not an
      # image libvips can read (a mislabelled file). The proxy keeps serving
      # the original (or, taken down, nothing).
      {:error, reason} when reason in [:forbidden, :too_large, :removed] -> {:cancel, reason}
      {:error, reason} when is_binary(reason) -> {:cancel, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}) do
    case attempt do
      1 -> 30
      2 -> 120
      _ -> 600
    end
  end
end
