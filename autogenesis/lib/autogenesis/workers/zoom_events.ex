defmodule Autogenesis.Workers.ZoomMeetingEnded do
  @moduledoc """
  CALLS-PLAN §3.4 — after a Mimi-made meeting ends, read Zoom's participant
  report and record everybody it names (`CallAttendance.report/2`). Scheduled
  a few minutes after `meeting.ended`, because Zoom builds the report after the
  meeting closes; retried while it is not ready.
  """

  use Oban.Worker, queue: :default, max_attempts: 5

  alias Autogenesis.{CallAttendance, Calls}
  alias Autogenesis.Integrations.Zoom

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"meeting_id" => mid, "uuid" => uuid}}) do
    with %{} = build <- Calls.build_for_meeting(mid),
         %{"host_user_id" => host} <- Calls.get(build.id) do
      case Zoom.past_participants(host, uuid) do
        {:ok, rows} ->
          CallAttendance.report(build, rows)
          :ok

        # Not a Mimi account's meeting any more, or the host disconnected Zoom:
        # nothing to retry.
        {:error, reason} when reason in [:not_connected, :revoked] ->
          :ok

        {:error, reason} ->
          {:error, reason}
      end
    else
      _ -> :ok
    end
  end
end

defmodule Autogenesis.Workers.ZoomRecording do
  @moduledoc """
  CALLS-PLAN §4 — copy one finished Zoom cloud recording into the event's
  memories (`CallRecordings.completed/2`), off the webhook's clock: Zoom wants
  its answer in seconds, and a copy can take longer. Zoom's download token
  lasts a day, which the retries fit inside.
  """

  use Oban.Worker, queue: :default, max_attempts: 5

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"object" => object} = args}) do
    case Autogenesis.CallRecordings.completed(object, args["download_token"]) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
