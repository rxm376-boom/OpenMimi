defmodule Autogenesis.OccurrenceTest do
  @moduledoc "ROUNDS-PLAN §1: the one projection of the next occurrence, and the host's moved one."
  use ExUnit.Case, async: true

  alias Autogenesis.Occurrence
  alias Autogenesis.Workers.LifecycleSweeper, as: S

  # 2026-09-03 is a Thursday.
  @weekly %{lifecycle: "recurring", lifecycle_param: "weekly:thu", next_date: nil}

  # WALK (Sep 23 2026): a round is dated by the meeting it covered, never by
  # the day somebody pressed "Start next" (or the sweep ran).
  describe "covered/2" do
    test "on the meeting day it is that day" do
      assert Occurrence.covered(@weekly, ~D[2026-09-03]) == ~D[2026-09-03]
    end

    test "the morning after, and days after, it is still the last meeting" do
      assert Occurrence.covered(@weekly, ~D[2026-09-04]) == ~D[2026-09-03]
      assert Occurrence.covered(@weekly, ~D[2026-09-09]) == ~D[2026-09-03]
    end

    test "a meeting before the event existed is not one it covered" do
      made = Map.put(@weekly, :inserted_at, ~U[2026-09-05 12:00:00Z])
      assert Occurrence.covered(made, ~D[2026-09-06]) == ~D[2026-09-06]
    end

    test "a called-off night is not the meeting a round covered" do
      off = Map.put(@weekly, :skipped_dates, ["2026-09-10"])
      assert Occurrence.covered(off, ~D[2026-09-11]) == ~D[2026-09-03]
    end
  end

  test "next/2 is the cadence's day when nothing is moved" do
    assert Occurrence.next(@weekly, ~D[2026-09-01]) == ~D[2026-09-03]
    assert Occurrence.next_iso(@weekly, ~D[2026-09-01]) == "2026-09-03"
    refute Occurrence.overridden?(@weekly, ~D[2026-09-01])
    assert Occurrence.label(@weekly) == "Weekly · Thu"
  end

  test "a moved next occurrence beats the cadence until it has passed" do
    moved = %{@weekly | next_date: "2026-09-05"}
    assert Occurrence.next(moved, ~D[2026-09-01]) == ~D[2026-09-05]
    assert Occurrence.overridden?(moved, ~D[2026-09-01])
    # On the day itself it is still the meeting.
    assert Occurrence.next(moved, ~D[2026-09-05]) == ~D[2026-09-05]
    # The day after, the cadence takes over again.
    assert Occurrence.next(moved, ~D[2026-09-06]) == ~D[2026-09-10]
    refute Occurrence.overridden?(moved, ~D[2026-09-06])
  end

  test "dated reads its stored date; a retired or undecided shape has none" do
    assert Occurrence.next(%{lifecycle: "dated", lifecycle_param: "2026-11-20T19:00"}, ~D[2026-09-01]) == ~D[2026-11-20]
    # `goal` had a clause here reading its optional deadline, and went with
    # the shape (UX-AUDIT-9, Sep 20 2026). A row written before the removal
    # now projects no occurrence, which is the same answer every other
    # retired shape gets and the one the rail and the sweeper handle.
    assert Occurrence.next(%{lifecycle: "goal", lifecycle_param: "2026-12-31"}, ~D[2026-09-01]) == nil
    assert Occurrence.next(%{lifecycle: "ongoing", lifecycle_param: nil}, ~D[2026-09-01]) == nil
    assert Occurrence.next(%{lifecycle: "tbd", lifecycle_param: nil}, ~D[2026-09-01]) == nil
    # next_date never applies outside recurring.
    assert Occurrence.next(%{lifecycle: "dated", lifecycle_param: "2026-11-20", next_date: "2026-09-05"}, ~D[2026-09-01]) ==
             ~D[2026-11-20]
  end

  test "the rollover is due for the moved meeting, not the cadence day it replaced" do
    # Moved LATER: Thu Sep 3 → Sat Sep 5. On Fri the 4th nothing is due (the
    # 3rd was not a meeting); on Sun the 6th the 5th is due.
    moved = %{@weekly | next_date: "2026-09-05"}
    assert S.rollover_due(moved, ~D[2026-09-04], MapSet.new()) == nil
    assert S.rollover_due(moved, ~D[2026-09-06], MapSet.new()) == ~D[2026-09-05]
    assert S.rollover_due(moved, ~D[2026-09-06], MapSet.new(["rollover:2026-09-05"])) == nil

    # Moved EARLIER: Thu Sep 10 → Tue Sep 8. On Wed the 9th the 8th is due;
    # the cadence's Thursday is not a second meeting.
    earlier = %{@weekly | next_date: "2026-09-08"}
    assert S.rollover_due(earlier, ~D[2026-09-09], MapSet.new()) == ~D[2026-09-08]
    assert Occurrence.past_occurrences(earlier, ~D[2026-09-11], nil, 7) == [~D[2026-09-08]]
  end

  test "a bare cadence string still works for the sweeper's due check" do
    assert S.rollover_due("weekly:thu", ~D[2026-09-04], MapSet.new()) == ~D[2026-09-03]
  end
end
