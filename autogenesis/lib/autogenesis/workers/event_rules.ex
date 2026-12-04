defmodule Autogenesis.Workers.EventRules do
  @moduledoc """
  Evaluates one event's custom alerts as soon as the event itself changes.

  RUNNING-PLAN §2 required the `event` topic to ride the event's own change
  broadcast rather than a per-rule poll: the facts are local reads that change
  on WRITE, and waiting up to a poll interval to notice is both slow ("tell me
  when 20 people say yes" arriving a quarter of an hour late) and wasteful (a
  read per rule per interval per event, whether or not anything moved).

  ## Debounced, because a change is rarely one change

  Ten people answering an invitation in the same minute is ten broadcasts and
  one thing worth evaluating. The job is scheduled a few seconds out and unique
  per build for a short window, so a burst collapses into a single evaluation
  that sees the settled facts rather than each intermediate one.

  ## It does not replace the poll

  Several event facts change with no write at all — `days_to_go` crosses
  midnight, `rain_chance` moves when the forecast does, `outcome_met` flips
  when a deadline passes. Push cannot see any of those, so the sweeper's poll
  stays as the backstop and this is the accelerator for everything else.
  Both go through ONE evaluation path (`NotificationSweeper.sweep_build/1`),
  because two lanes that decide when an alert fires would eventually disagree,
  and a host cannot debug that.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  # Long enough to swallow a burst, short enough that a host watching their own
  # page sees the alert land while they are still looking at it.
  @debounce_seconds 4
  @unique_seconds 20

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => build_id}}) do
    case as_id(build_id) do
      nil -> :ok
      id -> Autogenesis.Workers.NotificationSweeper.sweep_build(id)
    end
  end

  def perform(_job), do: :ok

  @doc """
  Queue an evaluation for this build. Best-effort by construction: a failed
  enqueue costs latency, never correctness, because the poll is still running.
  """
  def signal(build_id) when is_integer(build_id) do
    %{"build_id" => build_id}
    |> __MODULE__.new(
      schedule_in: @debounce_seconds,
      unique: [period: @unique_seconds, fields: [:worker, :args], states: [:available, :scheduled]]
    )
    |> Oban.insert()
  rescue
    e ->
      Logger.debug("EventRules signal failed for build #{build_id}: #{inspect(e)}")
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
