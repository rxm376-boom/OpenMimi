defmodule Autogenesis.SeriesEndTest do
  @moduledoc """
  SERIES-END — a recurring event that stops.

  Until now it could not. `Occurrence.next/2` never returned nil for a valid
  cadence, so a weekly whose last real meeting was in October kept flowing
  down the rail forever, kept firing its day-before and day-of pushes, and
  kept rolling its epochs. The .ics emitted an RRULE with no UNTIL, so every
  recurring event Mimi had ever put in a calendar repeated until the end of
  time. The only stop was calling it off, which says the wrong thing.

  THE ONE IDEA: a nullable ISO date on the build — the twin of `next_date`,
  written only through `lifecycle_changeset` — and a CLAMP inside
  `Occurrence.next/2`. Thirteen readers go through that module and follow
  with no change.

  THE TRAP, and most of what is pinned below: four readers do NOT go through
  it, and each of them reads "no next occurrence" as "no terminus" — an
  ongoing page. `ended?/2` is the difference between those two, and it is
  deliberately the CLAMP rather than a comparison against the end date: a
  weekly ending on a Monday has no meeting left from the Friday before.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Occurrence

  # October 2026: Thursdays fall on 1, 8, 15, 22, 29.
  defp weekly(ends_on \\ nil),
    do: %{lifecycle: "recurring", lifecycle_param: "weekly:thu", lifecycle_end: ends_on, next_date: nil}

  defp on(iso), do: Date.from_iso8601!(iso)

  describe "an event with no declared end is exactly what it was" do
    test "it projects forward, forever, as every recurring event does" do
      assert Occurrence.next(weekly(), on("2026-10-02")) == on("2026-10-08")
      assert Occurrence.next(weekly(), on("2027-06-01")) == on("2027-06-03")
    end

    test "and is never ended" do
      refute Occurrence.ended?(weekly(), on("2027-06-01"))
      assert Occurrence.ends_on(weekly()) == nil
      assert Occurrence.last_occurrence(weekly()) == nil
    end
  end

  describe "with an end, the series runs to its last meeting inside it" do
    test "the meetings up to the end still project" do
      assert Occurrence.next(weekly("2026-10-19"), on("2026-10-12")) == on("2026-10-15")
      assert Occurrence.next(weekly("2026-10-19"), on("2026-10-15")) == on("2026-10-15")
    end

    test "and nothing after it does" do
      assert Occurrence.next(weekly("2026-10-19"), on("2026-10-16")) == nil
      assert Occurrence.next(weekly("2026-10-19"), on("2026-10-19")) == nil
    end

    test "the last meeting is the last cadence day inside the end, not the end" do
      assert Occurrence.last_occurrence(weekly("2026-10-19")) == on("2026-10-15")
    end

    test "a host override cannot outlive the series" do
      inside = %{weekly("2026-10-19") | next_date: "2026-10-13"}
      outside = %{weekly("2026-10-19") | next_date: "2026-10-26"}
      assert Occurrence.next(inside, on("2026-10-12")) == on("2026-10-13")
      assert Occurrence.next(outside, on("2026-10-20")) == nil
    end

    test "and the rollover walk never finds a day past it" do
      assert Occurrence.past_occurrences(weekly("2026-10-19"), on("2026-11-05"), nil, 30) ==
               [on("2026-10-15"), on("2026-10-08")]
    end
  end

  describe "ended? is the clamp, which is the whole point" do
    test "it turns over the day after the LAST MEETING, not after the end date" do
      # The four days between the last Thursday and the Monday the host typed
      # are the window a date comparison would get wrong.
      refute Occurrence.ended?(weekly("2026-10-19"), on("2026-10-15"))
      assert Occurrence.ended?(weekly("2026-10-19"), on("2026-10-16"))
      assert Occurrence.ended?(weekly("2026-10-19"), on("2026-10-19"))
      assert Occurrence.ended?(weekly("2026-10-19"), on("2027-01-01"))
    end

    test "an end that IS a meeting day still gets its meeting" do
      refute Occurrence.ended?(weekly("2026-10-15"), on("2026-10-15"))
      assert Occurrence.ended?(weekly("2026-10-15"), on("2026-10-16"))
    end
  end

  describe "NO NEXT OCCURRENCE IS NOT THE SAME AS OVER" do
    # This is what the four readers outside Occurrence were getting wrong, and
    # the reason ended?/2 exists at all rather than each of them testing for a
    # nil date.
    test "an ongoing page has no next occurrence and has not ended" do
      refute Occurrence.ended?(%{lifecycle: "ongoing", lifecycle_param: nil}, on("2026-10-16"))
    end

    test "nor has a tbd one" do
      refute Occurrence.ended?(%{lifecycle: "tbd", lifecycle_param: nil}, on("2026-10-16"))
    end

    test "nor a dated event whose day has passed — that is a different word" do
      refute Occurrence.ended?(%{lifecycle: "dated", lifecycle_param: "2026-01-01"}, on("2026-10-16"))
    end

    test "nor a repeat that simply never declared an end" do
      refute Occurrence.ended?(weekly(), on("2026-10-16"))
    end

    test "and an end on a non-recurring event is not read at all" do
      assert Occurrence.ends_on(%{
               lifecycle: "dated",
               lifecycle_param: "2026-10-01",
               lifecycle_end: "2026-10-19"
             }) == nil
    end
  end

  describe "the last meeting has to have happened" do
    test "an annual series ending in January met last June" do
      annual = %{lifecycle: "recurring", lifecycle_param: "yearly:06-01", lifecycle_end: "2026-01-05"}
      assert Occurrence.last_occurrence(annual) == on("2025-06-01")
    end

    test "...unless the event did not exist yet, in which case it never met" do
      # Otherwise the wrap says goodbye to something that never happened.
      annual = %{
        lifecycle: "recurring",
        lifecycle_param: "yearly:06-01",
        lifecycle_end: "2026-01-05",
        inserted_at: ~U[2025-12-01 00:00:00Z]
      }

      assert Occurrence.last_occurrence(annual) == nil
    end
  end

  describe "the calendar has to be told, or it repeats forever" do
    # Clamping the projection only stops NEW fetches. Every calendar that
    # already added the event holds an RRULE with no terminus, so the
    # amendment has to travel: UNTIL, plus the bumped SEQUENCE the revision
    # column already emits.
    test "no end, no UNTIL — every event that exists today" do
      refute ics_rrule(weekly()) =~ "UNTIL"
    end

    test "all-day DTSTART takes a DATE" do
      assert ics_rrule(weekly("2026-10-19")) =~ "UNTIL=20261015"
      refute ics_rrule(weekly("2026-10-19")) =~ "T235959"
    end

    test "a timed DTSTART takes a floating DATE-TIME, per RFC 5545 3.3.10" do
      timed = Map.put(weekly("2026-10-19"), :start_time, "19:30")
      assert ics_rrule(timed) =~ "UNTIL=20261015T235959"
      # Floating, never Z: DTSTART is local wall-clock here, and a mismatched
      # value type makes clients drop the whole rule.
      refute ics_rrule(timed) =~ "235959Z"
    end

    # RFC 5545 3.3.10 HAS A SECOND HALF. Once DTSTART carries a TZID the UNTIL
    # must be in UTC, and a floating one under a zoned DTSTART is the shape
    # strict clients answer by dropping the rule — which is the never-ending
    # series this section exists to stop, arriving through the fix for it.
    # M2 gave events a zone; this is the pair of tests that keeps the two
    # halves honest about each other.
    test "a zoned DTSTART takes a UTC UNTIL" do
      timed =
        weekly("2026-10-19")
        |> Map.put(:start_time, "19:30")
        |> Map.put(:time_zone, "America/Chicago")

      rrule = ics_rrule(timed)

      assert rrule =~ "UNTIL="
      assert rrule =~ "Z", "a TZID DTSTART and a floating UNTIL is the mismatch that drops the rule"
      refute rrule =~ "UNTIL=20261015T235959;"
      refute String.ends_with?(rrule, "UNTIL=20261015T235959")
    end

    test "the stamp is the last MEETING, not the day the host typed" do
      assert ics_rrule(weekly("2026-10-19")) =~ "20261015"
      refute ics_rrule(weekly("2026-10-19")) =~ "20261019"
    end
  end

  describe "an end is a material change" do
    test "the announce snapshot carries it" do
      # Guests said yes to something open-ended; "this now finishes on the
      # 19th" changes what they agreed to. A series created WITH an end
      # announces nothing, because the watermark has no before-value — which
      # is what it already does for every other fact here.
      snap = Autogenesis.Announce.snapshot(%{lifecycle_end: "2026-10-19", location: %{}})
      assert snap["ends_on"] == "2026-10-19"
    end
  end

  # The .ics builds one VEVENT for a recurring event; this pulls its RRULE
  # line out so the UNTIL can be read on its own.
  #
  # A real %Build{} rather than a bare map, and an explicit `today`: render/2
  # reads several fields through helpers that rescue on anything they cannot
  # read, so a thin fixture can fail the test for a reason unrelated to what
  # it pins.
  defp ics_rrule(attrs) do
    build = struct(Autogenesis.Sandbox.Build, Map.put(attrs, :id, 1)) |> Map.put(:title, "Watch party")

    case Autogenesis.EventIcs.render(build, today: on("2026-10-02"), url: "https://example.test/e/x") do
      s when is_binary(s) ->
        s
        |> String.split(~r/\r?\n/)
        |> Enum.find(&String.starts_with?(&1, "RRULE:"))
        |> to_string()

      _ ->
        ""
    end
  end
end
