defmodule Autogenesis.Pacing do
  @moduledoc """
  WHEN EACH JOB MAY SEND (ASSISTANT-BLUEPRINT §3.3, Sep 21 2026).

  This replaces two old rules in MANAGER-PLAN's standing list – "at most one
  auto message per event per day per family" and "never during the event's
  day-of window" – which the owner called archaic on Sep 21. Mimi acts when
  something changes now, not once a day at 9, so the rule has to say, per
  job, how soon and at what hours.

  Per job:

    * `hold` – minutes between Mimi deciding and the send going, so the host
      sees it in Coming up first and can stop or change it. A waitlist seat is
      short (the next person is waiting); a message to everyone is an hour.
    * `hours` – the event's local hours the send may go in, `{from, to}`, or
      `:any`. Outside them it waits for the next morning.
    * `slot` – a fixed minute of the day for a job that belongs to a moment
      (the plan for tomorrow goes at 5 PM the day before), or nil.

  Page changes are not here: "one a day, never on the day" is about the page
  guests are holding, and that rule stands.
  """

  alias Autogenesis.OwnerClock

  @default %{hold: 60, hours: {8, 21}, slot: nil}

  @table %{
    # A seat is waiting for someone; ten minutes is enough to stop it.
    "waitlist" => %{hold: 10, hours: :any, slot: nil},
    # An approved answer to a question somebody is waiting on.
    "questions" => %{hold: 2, hours: :any, slot: nil},
    "maybes" => %{hold: 60, hours: {9, 20}, slot: nil},
    "roundup" => %{hold: 0, hours: :any, slot: 17 * 60},
    "nudge" => %{hold: 0, hours: :any, slot: 17 * 60 + 5},
    "weather" => %{hold: 60, hours: {8, 21}, slot: nil},
    "coverage" => %{hold: 60, hours: {8, 21}, slot: nil},
    "transport" => %{hold: 60, hours: {8, 21}, slot: nil},
    "asks" => %{hold: 60, hours: {9, 20}, slot: nil},
    "guests" => %{hold: 60, hours: {9, 20}, slot: nil},
    "met" => %{hold: 60, hours: {9, 21}, slot: nil},
    # Calling it off on the host's own floor: the date it is judged by is the
    # host's, so the hold is only the chance to change their mind.
    "shortfall" => %{hold: 60, hours: {8, 21}, slot: nil}
  }

  @doc "The pacing for a job."
  def of(job), do: Map.get(@table, job, @default)

  @doc false
  def table, do: @table

  @doc """
  When an act Mimi decides on NOW should go: after the hold, inside the
  hours, or at today's slot – and once a slot has passed, as soon as the hold
  allows (a plan for tomorrow decided at 7 PM goes at 7 PM, not tomorrow).
  UTC, to the second.
  """
  def due_at(build, job, now \\ DateTime.utc_now()) do
    %{hold: hold, hours: hours, slot: slot} = of(job)
    local = OwnerClock.now_local(build, now)
    earliest = NaiveDateTime.add(local, hold * 60, :second)

    local_due =
      cond do
        is_integer(slot) ->
          at = NaiveDateTime.new!(NaiveDateTime.to_date(local), minute_time(slot))
          if NaiveDateTime.compare(at, earliest) == :lt, do: earliest, else: at

        hours == :any ->
          earliest

        true ->
          into_hours(earliest, hours)
      end

    OwnerClock.to_utc(build, local_due, now)
  end

  @doc "Round a requested future send into this job's local delivery hours."
  def next_open(build, job, requested) do
    case of(job).hours do
      :any -> requested
      hours ->
        local = build |> OwnerClock.now_local(requested) |> into_hours(hours)
        OwnerClock.to_utc(build, local, requested)
    end
  end

  # Inside {from, to} on the local clock: before `from` waits for it, after
  # `to` waits for tomorrow's.
  defp into_hours(%NaiveDateTime{} = t, {from, to}) do
    cond do
      t.hour < from -> NaiveDateTime.new!(NaiveDateTime.to_date(t), Time.new!(from, 0, 0))
      t.hour >= to -> NaiveDateTime.new!(Date.add(NaiveDateTime.to_date(t), 1), Time.new!(from, 0, 0))
      true -> t
    end
  end

  defp minute_time(m), do: Time.new!(div(m, 60), rem(m, 60), 0)
end
