defmodule Autogenesis.Workers.FriendMemories do
  @moduledoc """
  The debounce behind `Autogenesis.FriendMemories`.

  A memory can become public three ways in one minute – the host flips it,
  two guests add it. Each signal is scheduled a few minutes out and unique on
  its args for that window, so a burst is ONE decision: one alert per event
  for "new memory". `ArchiveActivity`'s arrangement, for the same reason.

  The decisions live in `Autogenesis.FriendMemories`; this is only the wait.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  @debounce_seconds 300
  @unique_seconds 600

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"kind" => "memory", "build_id" => build_id}}) when is_integer(build_id) do
    Autogenesis.FriendMemories.announce_memory(build_id)
    :ok
  end

  # (The "photos" kind was queued only when a guest turned their photos
  # public – that switch is gone, Sep 27 2026. A job still queued lands in
  # the catch-all; the photo sweep announces every uploader now.)

  def perform(_job), do: :ok

  @doc "Queue one decision. Best-effort by construction."
  def signal(args) when is_map(args) do
    args
    |> __MODULE__.new(
      schedule_in: @debounce_seconds,
      unique: [period: @unique_seconds, fields: [:worker, :args], states: [:available, :scheduled]]
    )
    |> Oban.insert()
  rescue
    e ->
      Logger.debug("FriendMemories signal failed for #{inspect(args)}: #{inspect(e)}")
      {:error, :enqueue_failed}
  end
end
