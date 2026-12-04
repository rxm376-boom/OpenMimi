defmodule Autogenesis.ScheduledMessagesTest do
  @moduledoc """
  UX-AUDIT-3 M9 — write it now, send it later.

  A message is scheduled against the EVENT ("the morning of", "an hour
  before", "the day after") so it follows the event when the date moves, and
  goes through the same door as Send. Calling the event off drops it; the host
  can switch it off in "Runs by itself".
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Running, Sandbox, ScheduledMessages}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "sched-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, b} = Sandbox.create_build(%{prompt: "taco night", raw_code: @ast, owner_id: owner.id, title: "Taco night"})
    day = Date.utc_today() |> Date.add(5)
    {:ok, build} = Sandbox.set_lifecycle(b.id, "dated", Date.to_iso8601(day))
    {:ok, build} = Sandbox.set_event_details(build.id, %{start_time: "19:00"})

    %{build: build, owner: owner, day: day}
  end

  defp utc(day, h, m), do: DateTime.new!(day, Time.new!(h, m, 0), "Etc/UTC")

  test "the morning of waits until that morning, then goes", %{build: build, owner: owner, day: day} do
    {:ok, row} = ScheduledMessages.create(build, owner.id, %{"message" => "Parking is on Oak St", "anchor" => "morning_of"})

    assert ScheduledMessages.decide(row, build, utc(Date.add(day, -1), 12, 0)) == :wait
    assert ScheduledMessages.decide(row, build, utc(day, 11, 0)) == :send
  end

  test "an hour before reads the start time", %{build: build, owner: owner, day: day} do
    {:ok, row} = ScheduledMessages.create(build, owner.id, %{"message" => "Doors open soon", "anchor" => "hour_before"})

    assert ScheduledMessages.due_local(row, build) == NaiveDateTime.new!(day, ~T[18:00:00])
    assert ScheduledMessages.decide(row, build, utc(day, 17, 59)) == :wait
    assert ScheduledMessages.decide(row, build, utc(day, 18, 0)) == :send
  end

  test "it follows the event when the date moves", %{build: build, owner: owner, day: day} do
    {:ok, row} = ScheduledMessages.create(build, owner.id, %{"message" => "Thanks for coming", "anchor" => "day_after"})

    later = Date.add(day, 7)
    {:ok, moved} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(later))

    assert ScheduledMessages.due_local(row, moved) == NaiveDateTime.new!(Date.add(later, 1), ~T[12:00:00])
    assert ScheduledMessages.decide(row, moved, utc(Date.add(day, 1), 13, 0)) == :wait
  end

  test "calling it off drops it; a missed moment is not sent late", %{build: build, owner: owner, day: day} do
    {:ok, row} = ScheduledMessages.create(build, owner.id, %{"message" => "See you!", "anchor" => "morning_of"})

    assert ScheduledMessages.decide(row, %{build | cancelled_at: DateTime.utc_now()}, utc(day, 11, 0)) == {:drop, "called_off"}
    assert ScheduledMessages.decide(row, build, utc(day, 23, 0)) == {:drop, "missed"}
  end

  test "a picked time must be in the future", %{build: build, owner: owner} do
    past = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.to_iso8601()
    assert ScheduledMessages.create(build, owner.id, %{"message" => "x", "anchor" => "at", "at" => past}) == {:error, :in_the_past}

    future = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()
    assert {:ok, _} = ScheduledMessages.create(build, owner.id, %{"message" => "x", "anchor" => "at", "at" => future})
  end

  test "it is a row in Runs by itself, and the switch holds it back", %{build: build, owner: owner} do
    {:ok, row} = ScheduledMessages.create(build, owner.id, %{"message" => "Parking is on Oak St", "anchor" => "morning_of"})

    assert %{enabled: true, kind: :scheduled} = Enum.find(Running.list(build), &(&1.id == "send:#{row.id}"))

    assert {:ok, _} = Running.set_enabled(build, "send:#{row.id}", false, owner.id)
    assert %{enabled: false} = Enum.find(Running.list(build), &(&1.id == "send:#{row.id}"))
    assert Running.area_of("send:#{row.id}") == "day"
  end
end
