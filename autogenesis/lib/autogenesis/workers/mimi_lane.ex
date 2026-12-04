defmodule Autogenesis.Workers.MimiLane do
  @moduledoc """
  MIMI ACTS WHEN SOMETHING CHANGES, not at 9 the next morning
  (ASSISTANT-BLUEPRINT §4.4, Sep 21 2026).

  Until this, every job a host handed over ran inside `Care.sweep/2`, once a
  day from 09:00: somebody dropped out at 6 PM and the next person on the
  waitlist was let in at 9 the next morning. The alerts never had that problem
  – they ride the event's own change signal (`Workers.EventRules`) – and this
  is the manager on the same lane.

  Signalled from the same one door (`Components.broadcast_build/2`) for every
  fact-bearing change, and from a guest's chat message (a question to answer).
  Debounced and unique per event like EventRules, so a burst of answers is one
  evaluation of the settled facts.

  It only QUEUES (`Care.act_now/1` → `Autogenesis.Intents`): the act runs at
  the time `Autogenesis.Pacing` gives it, after the host has had the chance to
  see it. The daily digest stays once a day, in `Care.sweep/2` – acting more
  often must never mean pushing the host more often.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  require Logger

  @debounce_seconds 8
  @unique_seconds 30

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"build_id" => id}}) when is_integer(id) do
    case Autogenesis.Sandbox.get_build(id) do
      %{} = build -> Autogenesis.Care.act_now(build)
      _ -> :ok
    end

    :ok
  rescue
    e ->
      Logger.warning("MimiLane: build #{inspect(id)} failed: #{Exception.message(e)}")
      :ok
  end

  def perform(_), do: :ok

  @doc """
  Ask for an evaluation of this event. Cheap to call on every change: it
  enqueues only when the event has anything handed to Mimi at all, which is
  one small Store read (`Autogenesis.Jobs.any_handed_over?/1`).
  """
  def signal(build_id) when is_integer(build_id) do
    if Autogenesis.Jobs.any_handed_over?(build_id) do
      %{"build_id" => build_id}
      |> new(
        schedule_in: @debounce_seconds,
        unique: [period: @unique_seconds, fields: [:worker, :args], states: [:available, :scheduled]]
      )
      |> Oban.insert()
    end

    :ok
  rescue
    e ->
      Logger.debug("MimiLane signal failed for build #{build_id}: #{inspect(e)}")
      :ok
  end

  def signal(_), do: :ok
end
