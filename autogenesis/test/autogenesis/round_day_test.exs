defmodule Autogenesis.RoundDayTest do
  @moduledoc """
  ROUND-DAY-PLAN (Sep 22 2026): one round of a series called off, and days
  that are announced by the host or voted on by guests – for a one-off, and
  for each round of a series whose day changes.

  Pure halves first (the grammar, the one projection, the sweeper's lapse
  rule, the watcher, the builder note), then the writes against a real row.
  2026-09-22 is a Tuesday; every date below is chosen from it.
  """
  use ExUnit.Case

  alias Autogenesis.{Announce, Cadence, DayMove, Epochs, EventIcs, GroupPicks, Occurrence, Repo, RoundOff, Sandbox, Watchers}
  alias Autogenesis.Workers.LifecycleSweeper

  @tue ~D[2026-09-22]

  defp series(cadence, extra \\ %{}),
    do: Map.merge(%{lifecycle: "recurring", lifecycle_param: cadence, skipped_dates: [], next_date: nil, lifecycle_end: nil}, extra)

  # ── the grammar ─────────────────────────────────────────────────────────────

  describe "the two floating cadences" do
    test "are admitted, described, and project no day of their own" do
      for c <- ["weekly:any", "monthly:any"] do
        assert Cadence.valid?(c)
        assert Cadence.floating?(c)
        assert Cadence.next_occurrence(c, @tue) == nil
      end

      assert Cadence.describe("weekly:any") == "Weekly · day varies"
      refute Cadence.floating?("weekly:thu")
      # A near miss is still refused – the grammar stays closed.
      refute Cadence.valid?("biweekly:any")
    end

    test "a round is the ISO week, or the calendar month" do
      assert Cadence.window("weekly:any", @tue) == {~D[2026-09-21], ~D[2026-09-27]}
      assert Cadence.window("weekly:any", ~D[2026-09-27]) == {~D[2026-09-21], ~D[2026-09-27]}
      assert Cadence.window("monthly:any", @tue) == {~D[2026-09-01], ~D[2026-09-30]}
      assert Cadence.window("weekly:thu", @tue) == nil
    end
  end

  # ── the one projection ──────────────────────────────────────────────────────

  describe "a called-off round" do
    test "is not the next one – the one after it is (a mirrored pair)" do
      assert Occurrence.next(series("weekly:thu"), @tue) == ~D[2026-09-24]
      assert Occurrence.next(series("weekly:thu", %{skipped_dates: ["2026-09-24"]}), @tue) == ~D[2026-10-01]
      # Two in a row are both skipped.
      assert Occurrence.next(series("weekly:thu", %{skipped_dates: ["2026-09-24", "2026-10-01"]}), @tue) == ~D[2026-10-08]
    end

    test "was never a meeting, so no rollover or wrap is due for it" do
      fri = ~D[2026-09-25]
      assert Occurrence.past_occurrences(series("weekly:thu"), fri, nil, 3) == [~D[2026-09-24]]
      assert Occurrence.past_occurrences(series("weekly:thu", %{skipped_dates: ["2026-09-24"]}), fri, nil, 3) == []
    end
  end

  describe "a series whose day changes" do
    test "has no next occurrence until the round's day is set, only an open round" do
      b = series("weekly:any")
      assert Occurrence.next(b, @tue) == nil
      assert Occurrence.tba_window(b, @tue) == {~D[2026-09-21], ~D[2026-09-27]}
      assert Occurrence.day_tba(b, @tue) == "week"
    end

    test "the round's day is its next occurrence, and then there is no open round" do
      b = series("weekly:any", %{next_date: "2026-09-23"})
      assert Occurrence.next(b, @tue) == ~D[2026-09-23]
      assert Occurrence.tba_window(b, @tue) == nil
      assert Occurrence.day_tba(b, @tue) == nil
    end

    test "once this round's day has passed, the open round is NEXT week's" do
      b = series("weekly:any", %{next_date: "2026-09-23"})
      assert Occurrence.next(b, ~D[2026-09-24]) == nil
      assert Occurrence.tba_window(b, ~D[2026-09-24]) == {~D[2026-09-28], ~D[2026-10-04]}
    end

    test "a round called off moves the open round on too" do
      b = series("weekly:any", %{skipped_dates: ["2026-09-21"]})
      assert Occurrence.tba_window(b, @tue) == {~D[2026-09-28], ~D[2026-10-04]}
    end

    test "is not ended while a round inside its last day is still open" do
      b = series("weekly:any", %{lifecycle_end: "2026-09-30"})
      refute Occurrence.ended?(b, @tue)
      assert Occurrence.ended?(b, ~D[2026-10-05])
    end

    test "stands in for no cadence day" do
      assert Occurrence.replaced_day(series("weekly:any", %{next_date: "2026-09-23"})) == nil
    end
  end

  describe "who picks the day" do
    test "each shape's default, and nobody where the day is fixed" do
      assert Sandbox.Build.day_by(%{lifecycle: "tbd", lifecycle_param: nil, day_by: nil}) == "guests"
      assert Sandbox.Build.day_by(%{lifecycle: "tbd", lifecycle_param: nil, day_by: "host"}) == "host"
      assert Sandbox.Build.day_by(series("weekly:any", %{day_by: nil})) == "host"
      assert Sandbox.Build.day_by(series("weekly:thu", %{day_by: "guests"})) == nil
      assert Sandbox.Build.day_by(%{lifecycle: "dated", lifecycle_param: "2026-10-01", day_by: "host"}) == nil
    end

    test "decides which vote the platform owes" do
      assert GroupPicks.wanted(%{lifecycle: "tbd", lifecycle_param: nil, day_by: nil}) == ["day"]
      assert GroupPicks.wanted(%{lifecycle: "tbd", lifecycle_param: nil, day_by: "host"}) == []
      assert GroupPicks.wanted(series("weekly:any", %{day_by: "guests"})) == ["day"]
      assert GroupPicks.wanted(series("weekly:any", %{day_by: "host"})) == []
      assert GroupPicks.wanted(series("weekly:thu", %{day_by: "guests"})) == []
    end

    test "a date the host announces is the occasion, never the group's vote" do
      tba = %{lifecycle: "tbd", lifecycle_param: nil, day_by: "host", archetype: nil}
      assert Autogenesis.Archetype.for_build(tba) == "gathering"
      assert Autogenesis.Archetype.for_build(%{tba | day_by: nil}) == "decision"
    end

    test "an announced date says so wherever the event says when" do
      tba = %{lifecycle: "tbd", lifecycle_param: nil, day_by: "host", start_time: nil, end_time: nil}
      assert Autogenesis.ShareCopy.when_phrase(tba) =~ "Date to be announced"
      assert Occurrence.day_tba(tba) == "date"
      assert Autogenesis.ShareCopy.when_phrase(%{tba | day_by: nil}) =~ "Date to be picked"
    end
  end

  # ── the sweeper's lapse rule (pure) ─────────────────────────────────────────

  describe "a round that ended with no day" do
    @mon ~D[2026-09-28]
    defp lapsing(extra),
      do: series("weekly:any", Map.merge(%{inserted_at: ~U[2026-09-01 10:00:00Z], round_reset: "next_day"}, extra))

    test "is due to close quietly the day its week is over" do
      assert LifecycleSweeper.lapse_due(lapsing(%{}), @mon, MapSet.new()) == ~D[2026-09-21]
    end

    test "but never one that happened, was called off, or was the week the event was made" do
      assert LifecycleSweeper.lapse_due(lapsing(%{next_date: "2026-09-23"}), @mon, MapSet.new()) == nil
      assert LifecycleSweeper.lapse_due(lapsing(%{}), @mon, MapSet.new(["rollover:2026-09-23"])) == nil
      assert LifecycleSweeper.lapse_due(lapsing(%{skipped_dates: ["2026-09-21"]}), @mon, MapSet.new()) == nil
      assert LifecycleSweeper.lapse_due(lapsing(%{inserted_at: ~U[2026-09-23 10:00:00Z]}), @mon, MapSet.new()) == nil
      assert LifecycleSweeper.lapse_due(lapsing(%{round_reset: "manual"}), @mon, MapSet.new()) == nil
      # And once is enough.
      assert LifecycleSweeper.lapse_due(lapsing(%{}), @mon, MapSet.new(["lapse:2026-09-21"])) == nil
      # A fixed cadence has no rounds without a day.
      assert LifecycleSweeper.lapse_due(Map.put(lapsing(%{}), :lifecycle_param, "weekly:thu"), @mon, MapSet.new()) == nil
    end
  end

  # ── the desk (pure) ─────────────────────────────────────────────────────────

  describe "the round_day watcher" do
    @facts %{day_tba: "week", round_ends: ~D[2026-09-27]}
    defp host_build, do: %{title: "Karaoke Night", cancelled_at: nil}

    test "asks the host for this round's day, and never suggests calling it off" do
      [c] = Watchers.round_day(Map.put(@facts, :day_by, "host"), host_build(), @tue)
      assert c.title == "This week's day for Karaoke Night isn't set"
      assert c.proposal.kind == :details
      refute c.detail =~ "call"
    end

    test "on a vote, names the leader" do
      facts = Map.merge(@facts, %{day_by: "guests", round_vote: %{date: ~D[2026-09-24], votes: 5, next: 2, voters: 7}})
      [c] = Watchers.round_day(facts, host_build(), @tue)
      assert c.title == "Thu, Sep 24 leads the vote – 5 to 2"
      assert c.proposal.kind == :open_poll
    end

    test "is silent once the round has its day, or on a fixed series" do
      assert Watchers.round_day(%{day_tba: nil, day_by: "host"}, host_build(), @tue) == []
      assert Watchers.round_day(%{}, host_build(), @tue) == []
    end
  end

  # ── the builder's note ──────────────────────────────────────────────────────

  describe "the lifecycle note" do
    test "a date the host announces is taught without a poll" do
      note = Autogenesis.AI.__lifecycle_note__({"tbd", nil}, "host")
      assert note =~ "THE DATE WILL BE ANNOUNCED"
      assert note =~ "Do NOT build a DatePoll"
      refute note =~ "MUST carry a DatePoll"
      # The group's vote keeps its instruction.
      assert Autogenesis.AI.__lifecycle_note__({"tbd", nil}, "guests") =~ "MUST carry a DatePoll"
    end

    test "a series whose day changes is told who sets it" do
      assert Autogenesis.AI.__lifecycle_note__({"recurring", "weekly:any"}, "host") =~ "the organizer announces it each week"
      assert Autogenesis.AI.__lifecycle_note__({"recurring", "weekly:any"}, "guests") =~ "do NOT build a vote of your own"
      refute Autogenesis.AI.__lifecycle_note__({"recurring", "weekly:thu"}, nil) =~ "THE DAY CHANGES"
    end
  end

  # ── the calendar file ───────────────────────────────────────────────────────

  describe "the .ics" do
    # Relative to the real day: the file is rendered against today.
    test "strikes the called-off rounds from the rule" do
      plain = Map.merge(series("weekly:thu"), %{title: "Trivia", start_time: nil, end_time: nil, id: 1})
      later = Occurrence.next(plain) |> Date.add(7)
      b = %{plain | skipped_dates: [Date.to_iso8601(later)]}
      ics = EventIcs.render(b, url: "https://mimi.test/e")
      assert ics =~ "RRULE:FREQ=WEEKLY;BYDAY=TH"
      assert ics =~ "EXDATE;VALUE=DATE:" <> String.replace(Date.to_iso8601(later), "-", "")
      refute EventIcs.render(plain, url: "https://mimi.test/e") =~ "EXDATE"
    end

    test "a series whose day changes is one entry on the round's day, with no rule" do
      day = Date.add(Date.utc_today(), 2)
      b = Map.merge(series("weekly:any", %{next_date: Date.to_iso8601(day)}), %{title: "Karaoke", start_time: nil, end_time: nil, id: 2})
      ics = EventIcs.render(b, url: "https://mimi.test/e")
      assert ics =~ "DTSTART;VALUE=DATE:" <> String.replace(Date.to_iso8601(day), "-", "")
      refute ics =~ "RRULE"
      # And nothing at all before the day is set.
      refute (EventIcs.render(%{b | next_date: nil}, url: "https://mimi.test/e") || "") =~ "DTSTART"
    end
  end

  # ── the writes ──────────────────────────────────────────────────────────────

  describe "against a real series" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "round-day-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "karaoke",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id,
          title: "Karaoke Night"
        })

      {:ok, build} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:thu")
      %{build: build, owner: owner}
    end

    # WALK (Sep 23 2026): the host's "Start next" and the next morning's sweep
    # dated the same meeting two different days, so the once-per-meeting
    # guard missed and the sweep could close a second, empty round.
    test "starting the next one by hand, then the sweep, closes ONE round, dated by its meeting", %{build: build} do
      meeting = Autogenesis.Occurrence.covered(build)
      assert {:ok, %{"date" => date}} = Epochs.rollover(build.id, "internal", undeclared: :platform)
      assert date == Date.to_iso8601(meeting)

      # The sweep names the same meeting and finds it closed.
      assert {:error, :already_rolled} =
               Epochs.rollover(build.id, "internal", undeclared: :platform, date: Date.to_iso8601(meeting))

      assert Epochs.round_number(build.id) == 2
    end

    test "calling off the next one skips it, closes the round without a number, and words it", %{build: build, owner: owner} do
      next = Occurrence.next(build)
      text = Announce.round_off_draft(build, next, "Kitchen's closed")
      assert text =~ "Karaoke Night is off on #{Announce.long_date(next)}. Kitchen's closed."
      assert text =~ "The next one is #{Announce.long_date(Date.add(next, 7))}."

      refute Epochs.past?(build.id)

      # WALK (Sep 23 2026): the reply says how many it reached – nobody here,
      # so the host is not told "everyone on it has been told".
      assert {:ok, %{"when" => "ahead", "reached" => 0}} = RoundOff.call_off(build, nil, "Kitchen's closed", owner.id)

      # A called-off night takes no number, but it IS a past to open.
      assert Epochs.round_number(build.id) == 1
      assert Epochs.past?(build.id)

      updated = Sandbox.get_build!(build.id)
      assert Date.to_iso8601(next) in updated.skipped_dates
      assert Occurrence.next(updated) == Date.add(next, 7)
      # The calendar entry is wrong from here, so its SEQUENCE rose.
      assert updated.revision > (build.revision || 0)

      [entry] = Epochs.history(build.id)
      assert entry["off"] == "called_off"
      assert entry["note"] == "Kitchen's closed"
      assert entry["round"] == nil
      # It holds no number: the round the event is on is still the first.
      assert Epochs.round_number(build.id) == 1
      assert Epochs.total(build.id) == 0

      # The same day twice is refused rather than logged twice.
      assert {:error, "That one is already off."} = RoundOff.target(updated, Date.to_iso8601(next))
    end

    test "a round that already closed can be marked off after the day, and gives its number back", %{build: build} do
      last = Date.add(Date.utc_today(), -2) |> Date.to_iso8601()
      key = "epoch:internal:#{last}"
      Sandbox.Store.put_quiet(build.id, key, %{"surface" => "internal", "date" => last, "state" => %{}, "collections" => %{}})
      Sandbox.Store.put_quiet(build.id, "epochs_index", %{"entries" => [%{"key" => key, "surface" => "internal", "date" => last, "round" => 1}]})
      assert Epochs.round_number(build.id) == 2

      assert {:after, _} = RoundOff.target(build, last)
      assert {:ok, %{"when" => "after", "told" => false}} = RoundOff.call_off(build, last, "Rained out", nil)

      assert Epochs.round_number(build.id) == 1
      assert [%{"off" => "called_off", "note" => "Rained out"}] = Epochs.history(build.id)
    end

    test "only the last closed round, and only within the week, can be marked off", %{build: build} do
      assert {:error, _} = RoundOff.target(build, Date.to_iso8601(Date.add(Date.utc_today(), -30)))
      # Nothing closed yet.
      assert {:error, "Only the last one can be called off after the day."} =
               RoundOff.target(build, Date.to_iso8601(Date.add(Date.utc_today(), -1)))
    end

    test "a day the series does not have is said, not drawn as a card", %{build: build} do
      # A Wednesday on a Thursday series – the one before a Thursday after
      # today, so on a Thursday it is not yesterday (which reads as "after
      # the day" and failed every Thursday).
      wed = Date.add(Occurrence.next(build, Date.add(Occurrence.event_today(build), 1)), -1)
      assert {:error, words} = RoundOff.target(build, Date.to_iso8601(wed))
      assert words =~ "isn't one of its days"
      assert {:error, ^words} = Autogenesis.HostCard.card("round_off", "date=#{wed}", build)
    end

    test "Ask Mimi's card carries the exact words the tap sends", %{build: build} do
      assert {:ok, card} = Autogenesis.HostCard.card("round_off", "Rain", build)
      assert card["kind"] == "round_off"
      assert card["text"] =~ "is off on"
      assert card["text"] =~ "Rain."
      assert card["confirm"]["body"] =~ card["text"]
    end

    test "who picks the day is written through the lifecycle writer only", %{build: build} do
      {:ok, _} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:any")
      assert {:ok, b} = Sandbox.set_day_by(build.id, "guests")
      assert b.day_by == "guests"
      assert {:error, _} = Sandbox.set_day_by(build.id, "everyone")
    end

    test "the day arriving on a host-announced date asks the yeses given before it", %{build: build} do
      {:ok, tba} = Sandbox.set_lifecycle(build.id, "tbd", nil, day_by: "host")
      watermark = %{"snapshot" => Announce.snapshot(tba)}
      {:ok, dated} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(Date.utc_today(), 10)))

      assert %{day_moved_at: %DateTime{}} = DayMove.on_change(tba, dated, watermark)
      # The first announcement is an announcement, not a change of plan.
      assert Announce.first_day?(dated, watermark["snapshot"])
      assert Announce.draft(dated, watermark["snapshot"], ["date"]) =~ "Karaoke Night is on "
      refute Announce.draft(dated, watermark["snapshot"], ["date"]) =~ "Change of plan"

      # A one-off whose GUESTS voted it in asks nobody again.
      {:ok, voted} = Sandbox.set_lifecycle(build.id, "tbd", nil, day_by: "guests")
      assert DayMove.on_change(voted, dated, %{"snapshot" => Announce.snapshot(voted)}) == %{}
    end
  end
end
