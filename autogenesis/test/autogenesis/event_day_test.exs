defmodule Autogenesis.EventDayTest do
  # WALK-LOG journey 6: "has it happened" and "are answers still open" read
  # the event's own day, as the page does. They used to default to UTC's, so
  # a 7 PM party in Chicago was over – answers closed, the link a memory –
  # from 7 PM on its own night.
  #
  # The zone is UTC-12, so its day is behind UTC's for half of every day –
  # the half in which the old reading fails. The event-yesterday rows are the
  # control that the reading is not simply refusing to answer.
  use ExUnit.Case, async: true

  alias Autogenesis.{DataWindow, PagePhase, Rsvps}
  alias Autogenesis.Sandbox.Build

  @zone "Etc/GMT+12"

  defp local_today do
    {:ok, now} = DateTime.shift_zone(DateTime.utc_now(), @zone)
    DateTime.to_date(now)
  end

  defp event_on(day) do
    %Build{
      title: "Taco Night",
      lifecycle: "dated",
      lifecycle_param: Date.to_iso8601(day),
      start_time: "19:00",
      time_zone: @zone,
      setting: "dinner"
    }
  end

  test "an event on its own day has not happened, whatever UTC's date" do
    tonight = event_on(local_today())
    refute PagePhase.past?(tonight)
    assert PagePhase.for_build(tonight) == "during"
    assert Rsvps.close_reason(tonight) == nil
    assert Rsvps.open?(tonight)
    refute DataWindow.frozen?(tonight)
  end

  test "an event on the day before its own day has happened" do
    last_night = event_on(Date.add(local_today(), -1))
    assert PagePhase.past?(last_night)
    assert Rsvps.close_reason(last_night) == "over"
  end

  test "a caller's own day still wins" do
    tonight = event_on(local_today())
    assert PagePhase.past?(tonight, Date.add(local_today(), 1))
    assert Rsvps.close_reason(tonight, Date.add(local_today(), 1)) == "over"
  end
end
