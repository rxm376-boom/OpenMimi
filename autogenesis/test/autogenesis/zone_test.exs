defmodule Autogenesis.ZoneTest do
  @moduledoc """
  VIRTUAL-PLAN §M2 (the floor) — the event's own clock, and the VTIMEZONE.

  These run against the REAL configured time zone database, not a stub, because
  the thing being tested is agreement with it. US DST dates are fixed by
  statute — second Sunday in March, first Sunday in November — so they can be
  asserted without pinning a library version.

  THE ONE THAT MATTERS is the DTSTART of each observance. RFC 5545 §3.6.5 puts
  it in the OUTGOING offset's local time, which is 02:00 in both directions in
  the US. A first implementation of this scanned the WALL clock forward and got
  03:00 in spring and 01:00 in autumn — both wrong, and both wrong invisibly:
  the file parses, the event lands, and it is an hour out twice a year.

  The wall clock cannot find the spring transition at all. 02:00 on the second
  Sunday in March is not a time that exists in Chicago, so probing it reads the
  OLD offset and reports the change an hour late. Scanning UTC instants and
  converting back is what makes both directions fall out correctly.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Zone

  describe "of/1 — nil is floating, and floating is the default" do
    test "an event with no zone is floating" do
      assert Zone.of(%{time_zone: nil}) == nil
      assert Zone.of(%{}) == nil
    end

    test "a blank is floating, not a zone called nothing" do
      assert Zone.of(%{time_zone: "   "}) == nil
    end

    test "a name the database does not know never reaches the renderer" do
      assert Zone.of(%{time_zone: "Mars/Olympus"}) == nil
    end

    test "a real one passes through" do
      assert Zone.of(%{time_zone: "America/Chicago"}) == "America/Chicago"
    end
  end

  describe "valid? — refused at the write, not discovered in a calendar" do
    test "a real zone" do
      assert Zone.valid?("America/Chicago")
      assert Zone.valid?("Europe/London")
      assert Zone.valid?("Asia/Kolkata")
    end

    test "a plausible typo" do
      refute Zone.valid?("America/Chigago")
      refute Zone.valid?("CST")
    end

    test "and the empty cases" do
      refute Zone.valid?("")
      refute Zone.valid?(nil)
      refute Zone.valid?(:america)
    end
  end

  describe "offset_at" do
    test "reads standard and daylight" do
      assert Zone.offset_at("America/Chicago", ~N[2026-01-15 12:00:00]).total == -21600
      assert Zone.offset_at("America/Chicago", ~N[2026-07-15 12:00:00]).total == -18000
    end

    test "flags daylight, which is what picks DAYLIGHT over STANDARD" do
      refute Zone.offset_at("America/Chicago", ~N[2026-01-15 12:00:00]).dst?
      assert Zone.offset_at("America/Chicago", ~N[2026-07-15 12:00:00]).dst?
    end

    # An hour that does not exist and an hour that happens twice are both
    # things a host can type. Refusing to render the calendar file is a worse
    # answer than resolving them and being an hour out for the one event in
    # the world scheduled inside a transition.
    test "a gap and an overlap resolve rather than fail" do
      assert Zone.offset_at("America/Chicago", ~N[2026-03-08 02:30:00])
      assert Zone.offset_at("America/Chicago", ~N[2026-11-01 01:30:00])
    end

    test "an unknown zone is nil, never a raise" do
      assert Zone.offset_at("Mars/Olympus", ~N[2026-01-15 12:00:00]) == nil
    end
  end

  describe "vtimezone" do
    setup do
      %{lines: Zone.vtimezone("America/Chicago", ~D[2026-01-01])}
    end

    test "is a block that names its zone", %{lines: lines} do
      assert List.first(lines) == "BEGIN:VTIMEZONE"
      assert List.last(lines) == "END:VTIMEZONE"
      assert "TZID:America/Chicago" in lines
    end

    test "every observance is closed", %{lines: lines} do
      opens = Enum.count(lines, &(&1 in ["BEGIN:STANDARD", "BEGIN:DAYLIGHT"]))
      closes = Enum.count(lines, &(&1 in ["END:STANDARD", "END:DAYLIGHT"]))

      assert opens == closes
      assert opens >= 2, "a two-year window over a DST zone has transitions in it"
    end

    # THE ASSERTION THIS FILE EXISTS FOR.
    test "the transition is 02:00 local in BOTH directions", %{lines: lines} do
      assert "DTSTART:20260308T020000" in lines, "spring forward is the second Sunday in March at 02:00"
      assert "DTSTART:20261101T020000" in lines, "fall back is the first Sunday in November at 02:00"
    end

    test "and the offsets around them are right", %{lines: lines} do
      spring = observance_at(lines, "20260308T020000")
      autumn = observance_at(lines, "20261101T020000")

      assert "TZOFFSETFROM:-0600" in spring and "TZOFFSETTO:-0500" in spring
      assert "BEGIN:DAYLIGHT" in spring
      assert "TZOFFSETFROM:-0500" in autumn and "TZOFFSETTO:-0600" in autumn
      assert "BEGIN:STANDARD" in autumn
    end

    test "the window reaches the following year, so a recurring event places", %{lines: lines} do
      assert "DTSTART:20270314T020000" in lines
      assert "DTSTART:20271107T020000" in lines
    end

    # Only the BASELINE observance may have FROM == TO. Anywhere else it is an
    # observance describing a transition that does not transition.
    test "no real transition leaves the offset unchanged", %{lines: lines} do
      pairs =
        lines
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.filter(fn [a, b] ->
          String.starts_with?(a, "TZOFFSETFROM:") and String.starts_with?(b, "TZOFFSETTO:")
        end)
        |> Enum.map(fn [a, b] ->
          {String.replace_prefix(a, "TZOFFSETFROM:", ""), String.replace_prefix(b, "TZOFFSETTO:", "")}
        end)

      assert Enum.count(pairs, fn {f, t} -> f == t end) <= 1
    end

    test "a zone with no DST still gets a valid block" do
      lines = Zone.vtimezone("Asia/Kolkata", ~D[2026-01-01])

      assert Enum.count(lines, &(&1 in ["BEGIN:STANDARD", "BEGIN:DAYLIGHT"])) == 1
      assert "TZOFFSETTO:+0530" in lines
    end

    # A floating event's .ics must stay byte-identical to what it always was.
    test "floating and unknown produce nothing at all, never a broken block" do
      assert Zone.vtimezone(nil, ~D[2026-01-01]) == []
      assert Zone.vtimezone("Mars/Olympus", ~D[2026-01-01]) == []
      assert Zone.vtimezone("", ~D[2026-01-01]) == []
    end
  end

  defp observance_at(lines, stamp) do
    i = Enum.find_index(lines, &(&1 == "DTSTART:" <> stamp))
    assert i, "no observance starting at #{stamp}"
    Enum.slice(lines, (i - 1)..(i + 4))
  end
end
