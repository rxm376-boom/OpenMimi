defmodule Autogenesis.Workers.CallSync do
  @moduledoc """
  CALLS-PLAN §3.3 — keep the event's Mimi-made Zoom meeting in step with the
  event, off the write path.

  Queued by `Autogenesis.Calls.changed/1` from the event's own writers (details,
  date, called off / put back on). A Zoom failure never blocks the event write:
  the event saves, this job retries with Oban's backoff, and `Calls.sync/1`
  marks the row `sync_failed_at` so the desk can say so. Unique per event over
  a short window, so a host nudging the time three times queues one sync.
  """

  use Oban.Worker, queue: :default, max_attempts: 5, unique: [period: 30, keys: [:build_id]]

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => id}}) do
    case Autogenesis.Sandbox.get_build(id) do
      nil -> :ok
      build -> Autogenesis.Calls.sync(build)
    end
  end
end
