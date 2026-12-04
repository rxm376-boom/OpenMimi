defmodule Autogenesis.Workers.ArchiveActivity do
  @moduledoc """
  Tells the people who were there that something landed on the archive.

  Debounced per build: somebody emptying their camera roll is ONE thing that
  happened, and the write path signals on every row. The job is scheduled a
  few minutes out and unique per build for that window, so a burst collapses
  into a single push naming the total — the same arrangement
  `Workers.EventRules` uses for a burst of RSVPs, with a longer window
  because nobody is watching an archive fill in real time.

  The decision lives in `Autogenesis.ArchiveActivity.sweep/1`; this is only
  the debounce.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  # Long enough that a camera roll is one notification. There is no urgency
  # here at all — the event has already happened.
  @debounce_seconds 300
  @unique_seconds 600

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id}}) do
    case as_id(build_id) do
      nil -> :ok
      id ->
        Autogenesis.ArchiveActivity.sweep(id)
        # PUBLIC-MEMORIES-PLAN: the same batch, told to the friends of whoever
        # added it when the event is a public memory. Same debounce, no job
        # of its own per row.
        Autogenesis.FriendMemories.announce_build_photos(id)
    end

    :ok
  end

  def perform(_job), do: :ok

  @doc "Queue a decision for this build. Best-effort by construction."
  def signal(build_id) when is_integer(build_id) do
    %{"build_id" => build_id}
    |> __MODULE__.new(
      schedule_in: @debounce_seconds,
      unique: [period: @unique_seconds, fields: [:worker, :args], states: [:available, :scheduled]]
    )
    |> Oban.insert()
  rescue
    e ->
      Logger.debug("ArchiveActivity signal failed for build #{build_id}: #{inspect(e)}")
      {:error, :enqueue_failed}
  end

  def signal(_), do: :ok

  defp as_id(id) when is_integer(id), do: id

  defp as_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp as_id(_), do: nil
end
