defmodule Autogenesis.Workers.ImageScrub do
  @moduledoc """
  Takes the metadata out of one STORED original (UX-AUDIT-4 L2) – see
  `Autogenesis.ImageMeta` for what goes and why the pixels are never touched.

  Asked for twice, the way `Workers.Thumbnail` is:

    * by the presign, ahead of the upload, so a new photo is clean at rest
      within a minute of landing, whatever app or door sent it;
    * by the `/files` proxy and the album zip whenever they had to strip a
      photo on the way out (`served/3`) – which is how every photo stored
      before this existed is cleaned: lazily, on its first view, with no
      backfill over the whole bucket. Until then the proxy strips it on
      every answer, so no view ever waits on this job.

  Rewrites the object ONLY when something came out, at the same key, so
  every link to it keeps working. Its own queue is `thumbs`' for the same
  reason thumbnails have one: a nicety that must never take a slot from work
  somebody is waiting on. Retries are the wait for the upload.
  """

  use Oban.Worker,
    queue: :thumbs,
    max_attempts: 4,
    unique: [period: 3600, keys: [:key], states: [:available, :scheduled, :executing, :retryable]]

  require Logger

  alias Autogenesis.{ImageMeta, Uploads}

  @doc """
  Ask for `key` to be cleaned at rest. A no-op for anything that is not an
  uploaded image. `delay:` seconds before the first try. Duplicate asks
  collapse (unique on the key).
  """
  def schedule(key, opts \\ []) do
    if Uploads.thumbable?(key) do
      %{"key" => key}
      |> new(schedule_in: Keyword.get(opts, :delay, 0))
      |> Oban.insert()
    end

    :ok
  rescue
    e ->
      Logger.warning("ImageScrub.schedule failed for #{key}: #{Exception.message(e)}")
      :ok
  end

  @doc """
  The bytes a door is about to hand out for `key`, without their metadata.
  `door` is "served" (the `/files` proxy: full view and Save) or "zip". When
  anything came out, the stored copy is asked to be cleaned too and the
  strip is counted.
  """
  def served(key, bytes, door) when is_binary(bytes) do
    if Uploads.thumbable?(key) do
      case ImageMeta.strip(bytes) do
        {:ok, out, info} ->
          schedule(key)
          track(door, info)
          out

        :unchanged ->
          bytes
      end
    else
      bytes
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"key" => key}}) do
    if Uploads.thumbable?(key), do: scrub(key), else: {:cancel, :not_an_image}
  end

  def perform(_job), do: {:cancel, :bad_args}

  defp scrub(key) do
    with {:ok, bytes} <- Uploads.fetch_original(key) do
      case ImageMeta.strip(bytes) do
        :unchanged ->
          :ok

        {:ok, out, info} ->
          # Taken down while this ran: never write a removed photo back.
          with :ok <- Uploads.servable(key),
               :ok <- Uploads.put_original(key, out) do
            track("stored", info)
            :ok
          else
            {:error, :removed} -> {:cancel, :removed}
            {:error, :forbidden} -> {:cancel, :forbidden}
            {:error, reason} -> {:error, reason}
          end
      end
    else
      {:error, :not_uploaded} -> {:error, :not_uploaded}
      {:error, reason} when reason in [:forbidden, :too_large, :removed] -> {:cancel, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp track(door, info) do
    Autogenesis.Funnel.track("image_metadata_stripped", %{
      props: %{"door" => door, "format" => info.format, "gps" => info.gps, "bytes" => info.removed}
    })
  rescue
    _ -> :ok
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
