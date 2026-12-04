defmodule Autogenesis.MultidaySpanTest do
  @moduledoc """
  MULTIDAY-PLAN §1–§2 — the fact and the one reader.

  A dated event may declare a LAST DAY in `lifecycle_end`, and every reader
  asks `Occurrence` which days the event occupies. Pinned here: the span
  arithmetic, the changeset's rules for the column, the moved-start carry,
  and PagePhase reading the span for every archetype – a festival is not
  over on day two any more than a trip is.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Occurrence, PagePhase}
  alias Autogenesis.Sandbox.Build

  # October 2026: Fri 2, Sat 3, Sun 4.
  defp weekend(extra \\ %{}),
    do: Map.merge(%{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: "2026-10-04"}, extra)

  defp one_day, do: %{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: nil}

  defp on(iso), do: Date.from_iso8601!(iso)

  describe "the span" do
    test "a Fri–Sun event occupies three days" do
      assert Occurrence.last_day(weekend()) == on("2026-10-04")
      assert Occurrence.multi_day?(weekend())
      assert Occurrence.span(weekend()) == {on("2026-10-02"), on("2026-10-04")}
      assert Occurrence.span_length(weekend()) == 3
      assert Occurrence.span_days(weekend()) == [on("2026-10-02"), on("2026-10-03"), on("2026-10-04")]
    end

    test "a one-day event is a span of one, with no last day" do
      assert Occurrence.last_day(one_day()) == nil
      refute Occurrence.multi_day?(one_day())
      assert Occurrence.span(one_day()) == {on("2026-10-02"), on("2026-10-02")}
      assert Occurrence.span_length(one_day()) == 1
    end

    test "which day of the event it is" do
      assert Occurrence.day_of_span(weekend(), on("2026-10-01")) == nil
      assert Occurrence.day_of_span(weekend(), on("2026-10-02")) == {1, 3}
      assert Occurrence.day_of_span(weekend(), on("2026-10-03")) == {2, 3}
      assert Occurrence.day_of_span(weekend(), on("2026-10-04")) == {3, 3}
      assert Occurrence.day_of_span(weekend(), on("2026-10-05")) == nil
      # Nobody says "day 1 of 1".
      assert Occurrence.day_of_span(one_day(), on("2026-10-02")) == nil
    end

    test "over is the day after the LAST day" do
      refute Occurrence.over?(weekend(), on("2026-10-03"))
      refute Occurrence.over?(weekend(), on("2026-10-04"))
      assert Occurrence.over?(weekend(), on("2026-10-05"))
      assert Occurrence.days_to_end(weekend(), on("2026-10-03")) == 1
      assert Occurrence.over?(one_day(), on("2026-10-03"))
    end

    test "in_span? covers every day and nothing else" do
      assert Occurrence.in_span?(weekend(), on("2026-10-03"))
      refute Occurrence.in_span?(weekend(), on("2026-10-01"))
      refute Occurrence.in_span?(weekend(), on("2026-10-05"))
    end

    test "range words are the house long date with an en dash" do
      assert Occurrence.range_words(weekend()) == "Fri, Oct 2 – Sun, Oct 4"
      assert Occurrence.range_words(one_day()) == "Fri, Oct 2"
    end

    test "an end on or before the first day is not a span" do
      refute Occurrence.multi_day?(weekend(%{lifecycle_end: "2026-10-02"}))
      refute Occurrence.multi_day?(weekend(%{lifecycle_end: "2026-09-30"}))
    end

    test "a series' end is not a last day, and a dated end is not a series end" do
      series = %{lifecycle: "recurring", lifecycle_param: "weekly:thu", lifecycle_end: "2026-10-19"}
      assert Occurrence.last_day(series) == nil
      assert Occurrence.ends_on(weekend()) == nil
      refute Occurrence.ended?(weekend(), on("2026-12-01"))
    end
  end

  describe "a moved first day carries the end" do
    test "the event keeps its length" do
      assert Occurrence.carried_end(weekend(), "2026-10-09") == "2026-10-11"
    end

    test "nothing to carry on a one-day event" do
      assert Occurrence.carried_end(one_day(), "2026-10-09") == nil
    end
  end

  describe "the changeset" do
    defp cs(attrs), do: Build.lifecycle_changeset(%Build{}, attrs)

    test "a dated event keeps a last day after its first" do
      c = cs(%{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: "2026-10-04"})
      assert c.valid?
      assert Ecto.Changeset.get_field(c, :lifecycle_end) == "2026-10-04"
    end

    test "an end on the first day is one day, stored as nil" do
      c = cs(%{lifecycle: "dated", lifecycle_param: "2026-10-02", lifecycle_end: "2026-10-02"})
      assert c.valid?
      assert Ecto.Changeset.get_field(c, :lifecycle_end) == nil
    end

    test "a span over the ceiling is refused, not trimmed" do
      c = cs(%{lifecycle: "dated", lifecycle_param: "2026-10-01", lifecycle_end: "2026-12-31"})
      refute c.valid?
      assert {_, _} = c.errors[:lifecycle_end]
    end

    test "the longest allowed span is accepted" do
      last = Date.add(on("2026-10-01"), Build.max_span_days() - 1) |> Date.to_iso8601()
      assert cs(%{lifecycle: "dated", lifecycle_param: "2026-10-01", lifecycle_end: last}).valid?
    end

    test "goal and tbd never keep one" do
      for lc <- ~w(goal tbd) do
        c = cs(%{lifecycle: lc, lifecycle_param: "2026-10-02", lifecycle_end: "2026-10-04"})
        assert Ecto.Changeset.get_field(c, :lifecycle_end) == nil
      end
    end

    test "a series still keeps its end" do
      c = cs(%{lifecycle: "recurring", lifecycle_param: "weekly:thu", lifecycle_end: "2026-10-19"})
      assert Ecto.Changeset.get_field(c, :lifecycle_end) == "2026-10-19"
    end
  end

  describe "PagePhase reads the span for every archetype" do
    test "a festival (a gathering) is during on day two and after on Monday" do
      fest = weekend(%{archetype: "gathering"})
      assert PagePhase.for_build(fest, today: on("2026-10-01")) == "before"
      assert PagePhase.for_build(fest, today: on("2026-10-02")) == "during"
      assert PagePhase.for_build(fest, today: on("2026-10-03")) == "during"
      assert PagePhase.for_build(fest, today: on("2026-10-04")) == "during"
      assert PagePhase.for_build(fest, today: on("2026-10-05")) == "after"
    end

    test "a declared end beats the trip's guess" do
      # A five-day trip with no agenda used to be guessed as three days.
      trip = weekend(%{archetype: "trip", lifecycle_end: "2026-10-06"})
      assert PagePhase.for_build(trip, today: on("2026-10-05")) == "during"
      assert PagePhase.for_build(trip, today: on("2026-10-07")) == "after"
    end

    test "a one-day event is unchanged" do
      b = Map.put(one_day(), :archetype, "gathering")
      assert PagePhase.for_build(b, today: on("2026-10-02")) == "during"
      assert PagePhase.for_build(b, today: on("2026-10-03")) == "after"
    end
  end
end
