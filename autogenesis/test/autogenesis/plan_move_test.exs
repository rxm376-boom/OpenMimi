defmodule Autogenesis.PlanMoveTest do
  @moduledoc """
  THE SCHEDULE FOLLOWS THE EVENT.

  Seed macros expand ONCE, at first open, so `$event_date` gets a run of show
  onto the right day and nothing kept it there: a host who moved their party
  from the 14th to the 21st had a page saying both, and so did the calendar
  file and the day-before push.

  It is a HOST ACT, not a platform write. Every other platform write into page
  state lands in a key the page declared for the platform; the agenda `source`
  is the page's own list, so the platform computes the offer and the host taps
  — the same arrangement `poll_lock` uses, and the same shape ANNOUNCE uses for
  "Tell everyone?".

  The two pure halves are driven here; the write path needs a build.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Agenda

  @spec_stops %{source: "stops", at: "at", title: "name", detail: nil, day_starts_at: 0}
  @night %{@spec_stops | day_starts_at: 4}

  defp rows(ats), do: Enum.map(ats, &%{"at" => &1, "name" => "Stop"})

  # A LITERAL, not `rows(...)`: a module attribute is evaluated at compile time,
  # before any function in the module exists. Parse and arity checks cannot see
  # that — the file parses perfectly — which is the same shape as the row/6
  # arity error and the Kernel.node/1 clash before it.
  @sat [
    %{"at" => "2026-09-14T19:30:00", "name" => "Stop"},
    %{"at" => "2026-09-14T21:00:00", "name" => "Stop"},
    %{"at" => "2026-09-14T23:00:00", "name" => "Stop"}
  ]

  describe "the offer" do
    test "a date that moved is offered, with what the host will read" do
      plan = Agenda.plan_shift_for(@sat, @spec_stops, ~D[2026-09-14], ~D[2026-09-21])

      assert plan["count"] == 3
      assert plan["days"] == 7
      assert plan["from"] == "2026-09-14"
      assert plan["to"] == "2026-09-21"
      assert plan["line"] == "3 items move 7 days later"
    end

    test "moving it earlier says so" do
      plan = Agenda.plan_shift_for(@sat, @spec_stops, ~D[2026-09-14], ~D[2026-09-13])
      assert plan["days"] == -1
      assert plan["line"] == "3 items move a day earlier"
    end

    test "one item reads as one item" do
      plan = Agenda.plan_shift_for(rows(["2026-09-14T19:30:00"]), @spec_stops, ~D[2026-09-14], ~D[2026-09-15])
      assert plan["line"] == "1 item moves a day later"
    end

    test "no schedule, no offer" do
      assert Agenda.plan_shift_for([], @spec_stops, ~D[2026-09-14], ~D[2026-09-21]) == nil
    end

    test "rows with no parseable date are not a schedule" do
      assert Agenda.plan_shift_for(rows(["", "soon"]), @spec_stops, ~D[2026-09-14], ~D[2026-09-21]) == nil
    end

    test "a date that did not move is not offered" do
      assert Agenda.plan_shift_for(@sat, @spec_stops, ~D[2026-09-14], ~D[2026-09-14]) == nil
    end

    test "an event with no date at all is not offered" do
      assert Agenda.plan_shift_for(@sat, @spec_stops, ~D[2026-09-14], nil) == nil
    end

    test "AN EVENT THAT HAD NO DATE falls back to the schedule's own first day" do
      # The DatePoll lock-in: a tbd page's schedule was seeded with nothing to
      # anchor on, so it sits on whatever day the page was first opened. This
      # is the case a host would never think to check.
      plan = Agenda.plan_shift_for(@sat, @spec_stops, nil, ~D[2026-09-21])

      assert plan["from"] == "2026-09-14"
      assert plan["days"] == 7
    end

    test "the night-of boundary is honoured, so a crawl is one day and not two" do
      crawl = rows(["2026-09-14T19:30:00", "2026-09-14T23:30:00", "2026-09-15T00:45:00"])

      plan = Agenda.plan_shift_for(crawl, @night, nil, ~D[2026-09-21])

      # Without it the nightcap would drag the anchor onto the 14th anyway, but
      # a schedule read as two days is the bug day_starts_at exists to fix.
      assert plan["from"] == "2026-09-14"
      assert plan["count"] == 3
    end
  end

  describe "the move" do
    test "every dated row moves by the same number of days" do
      moved = Agenda.shift_rows(@sat, @spec_stops, 7)

      assert Enum.map(moved, & &1["at"]) == [
               "2026-09-21T19:30:00",
               "2026-09-21T21:00:00",
               "2026-09-21T23:00:00"
             ]
    end

    test "clocks are untouched — only the day changes" do
      [first | _] = Agenda.shift_rows(@sat, @spec_stops, 7)
      assert String.ends_with?(first["at"], "T19:30:00")
    end

    test "a row that crosses midnight keeps its own day, so the shape survives" do
      crawl = rows(["2026-09-14T23:30:00", "2026-09-15T00:45:00"])
      moved = Agenda.shift_rows(crawl, @night, 7)

      assert Enum.map(moved, & &1["at"]) == ["2026-09-21T23:30:00", "2026-09-22T00:45:00"]
    end

    test "each stored value keeps its own SHAPE" do
      mixed =
        rows([
          # all-day
          "2026-09-14",
          # naive
          "2026-09-14T19:30:00",
          # a UTC instant the DatePicker wrote
          "2026-09-14T19:30:00Z"
        ])

      assert Enum.map(Agenda.shift_rows(mixed, @spec_stops, 1), & &1["at"]) == [
               "2026-09-15",
               "2026-09-15T19:30:00",
               "2026-09-15T19:30:00Z"
             ]
    end

    test "a row without a parseable date is left exactly as it was" do
      mixed = rows(["2026-09-14T19:30:00", "", "whenever"])
      moved = Agenda.shift_rows(mixed, @spec_stops, 7)

      assert Enum.map(moved, & &1["at"]) == ["2026-09-21T19:30:00", "", "whenever"]
    end

    test "every other field on the row survives" do
      row = %{"at" => "2026-09-14T19:30:00", "name" => "Nightcap", "address" => "The Fox", "id" => "s6"}
      [moved] = Agenda.shift_rows([row], @spec_stops, 7)

      assert Map.drop(moved, ["at"]) == Map.drop(row, ["at"])
    end

    test "a shift of nothing is a no-op on a real build" do
      assert Agenda.shift(%{id: 1, raw_code: "{}"}, 0) == :noop
    end

    test "and so is a page with no declared schedule" do
      assert Agenda.shift(%{id: 1, raw_code: ~s({"state":{"stops":[]}})}, 7) == :noop
    end

    test "a RECURRING event is never offered the move" do
      # Its next occurrence also moves when the cadence changes, and dragging a
      # per-round schedule onto the new next date would be a guess.
      before = %{id: 1, raw_code: "{}", lifecycle: "recurring", lifecycle_param: "weekly:thu"}
      assert Agenda.plan_shift(before, %{before | lifecycle_param: "weekly:fri"}) == nil
    end
  end

  describe "round trip" do
    test "the offer and the move agree about what happens" do
      plan = Agenda.plan_shift_for(@sat, @spec_stops, ~D[2026-09-14], ~D[2026-09-21])
      moved = Agenda.shift_rows(@sat, @spec_stops, plan["days"])

      dates = moved |> Enum.map(&String.slice(&1["at"], 0, 10)) |> Enum.uniq()
      assert dates == [plan["to"]]
    end

    test "moving and moving back is the identity" do
      there = Agenda.shift_rows(@sat, @spec_stops, 7)
      back = Agenda.shift_rows(there, @spec_stops, -7)
      assert back == @sat
    end
  end
end
