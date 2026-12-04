defmodule Autogenesis.Workers.Room do
  @moduledoc """
  The debounce behind `Autogenesis.Room.signal/2` (ALERTS-PLAN §2.5).

  Somebody claiming six things off the list is ONE thing that happened, and
  ten people answering in a minute is one count — but the write paths that
  cause them fire once each. The job is scheduled a few minutes out and unique
  per build AND KIND for a longer window, so a burst collapses into a single
  evaluation of the SETTLED numbers. Same arrangement as
  `Workers.EventRules.signal/1` and `Workers.ArchiveActivity`, with the window
  a room's pace rather than an alert's.

  Unique on the args means a flurry of RSVPs and a flurry of claims still get
  one job each, which is right: they are two different facts about the event
  and collapsing them would lose one.

  The decision lives in `Room.settle/2`; this is only the wait.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  # Long enough that a burst is one sentence, short enough that "we're full"
  # lands while people are still looking at the page.
  @debounce_seconds 180
  @unique_seconds 600

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id, "kind" => kind}}) when is_binary(kind) do
    case as_id(build_id) do
      nil -> :ok
      id -> Autogenesis.Room.settle(id, kind)
    end

    :ok
  end

  def perform(_job), do: :ok

  @doc "Queue a settle for this build and kind. Best-effort by construction."
  def signal(build_id, kind) when is_integer(build_id) and is_binary(kind) do
    %{"build_id" => build_id, "kind" => kind}
    |> __MODULE__.new(
      schedule_in: @debounce_seconds,
      unique: [period: @unique_seconds, fields: [:worker, :args], states: [:available, :scheduled]]
    )
    |> Oban.insert()
  rescue
    e ->
      Logger.debug("Room signal failed for build #{build_id}: #{inspect(e)}")
      {:error, :enqueue_failed}
  end

  def signal(_, _), do: :ok

  defp as_id(id) when is_integer(id), do: id

  defp as_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp as_id(_), do: nil
end
