defmodule Autogenesis.Workers.IntentRunner do
  @moduledoc """
  Runs one queued act (`Autogenesis.Intents`, kind "held") at its time.

  Scheduled for the act's `due_at` when it is queued; `sweep/1` is the
  backstop for any whose job was lost (a deploy, a failed enqueue), called by
  the LifecycleSweeper every quarter hour. Both go through `run/1`, which
  re-reads the row and does nothing unless it is still held – so a stop that
  lands a second before the job fires wins, and a row run twice runs once.

  Everything that decides whether the act is still WANTED lives in
  `Care.run_intent/2`: the concern still there, the job still handed over,
  the event still on.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  alias Autogenesis.Intents
  alias Autogenesis.Intents.Intent

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"id" => id}}) when is_integer(id) do
    case Autogenesis.Repo.get(Intent, id) do
      %Intent{} = row -> run(row)
      nil -> :ok
    end

    :ok
  end

  def perform(_), do: :ok

  @doc "Queue the run for a held row's time."
  def schedule(%Intent{id: id, state: "held", kind: "held", due_at: due}) do
    opts =
      case due do
        %DateTime{} -> [scheduled_at: due]
        _ -> []
      end

    %{"id" => id}
    |> new(opts ++ [unique: [period: :infinity, fields: [:worker, :args], states: [:available, :scheduled]]])
    |> Oban.insert()

    :ok
  rescue
    e ->
      Logger.debug("IntentRunner.schedule failed: #{inspect(e)}")
      :ok
  end

  def schedule(_), do: :ok

  @doc """
  A held row's time was MOVED by a host: drop the job queued for the old time
  and queue one for the new. Moved later, the old job would only re-queue
  itself (`run/1` checks); moved EARLIER, the unique job for the old time
  would keep the new one out, and the act would go up to a quarter hour late
  on the sweep.
  """
  def reschedule(%Intent{id: id} = row) do
    import Ecto.Query

    from(j in Oban.Job,
      where:
        j.worker == ^inspect(__MODULE__) and j.state in ["scheduled", "available"] and
          fragment("(?->>'id')::bigint = ?", j.args, ^id)
    )
    |> Oban.cancel_all_jobs()

    schedule(row)
  rescue
    e ->
      Logger.debug("IntentRunner.reschedule failed: #{inspect(e)}")
      schedule(row)
  end

  @doc "Every held row past due, run now. The quarter-hourly backstop."
  def sweep(now \\ DateTime.utc_now()) do
    now |> Intents.overdue() |> Enum.each(&run/1)
    :ok
  end

  @doc """
  Run one row if it is still held and due. A row whose time moved later
  (a "Send now" undone, a resumed stop) is rescheduled rather than run.
  """
  def run(%Intent{id: id}) do
    case Autogenesis.Repo.get(Intent, id) do
      %Intent{state: "held", kind: "held"} = row ->
        now = DateTime.utc_now()

        if row.due_at && DateTime.compare(row.due_at, DateTime.add(now, 5, :second)) == :gt do
          schedule(row)
        else
          Autogenesis.Care.run_intent(row, now)
        end

      _ ->
        :ok
    end
  rescue
    e ->
      Logger.warning("IntentRunner: intent #{id} failed: #{Exception.message(e)}")
      :ok
  end
end
