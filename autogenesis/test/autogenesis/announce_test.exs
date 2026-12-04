defmodule Autogenesis.AnnounceTest do
  @moduledoc """
  ANNOUNCE-PLAN — the change notice, the cancellation, and putting a concern
  down.

  THE HOLE. `set_event_details` and `set_when` broadcast over PubSub, which
  repaints the page for whoever has it open. That was the entire
  notification: a host moved the venue on Thursday, fourteen people had said
  they were coming, and nobody was told. The countdown then counted down
  again to the new date without ever saying it had moved.

  THE SHAPE. What is stored is a WATERMARK — the date, time and place as the
  audience was last told them — not a change log. Everything below is a
  consequence of that choice, and the three tests worth reading first are
  "moved and moved back", "three edits are one notice" and "a dismissal
  cannot silence the next change".

  Pure — no DB. `record_change/2`, `pending/1` and `send_notice/3` need one
  and are exercised through the channel.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Announce, Care, EventBrief, EventIcs, Manager, Watchers}

  defp build(overrides \\ %{}) do
    Map.merge(
      %{
        id: 1,
        title: "Supper Club",
        owner_id: 7,
        lifecycle: "dated",
        lifecycle_param: "2026-09-20",
        next_date: nil,
        start_time: "19:00",
        end_time: nil,
        location: %{"name" => "Sam's", "address" => "12 Oak St"},
        announced: nil,
        revision: 0,
        cancelled_at: nil,
        cancelled_reason: nil,
        share_token: "tok",
        guest_privacy: "open",
        # A link event: only those have a calendar link anyone may use.
        visibility: "link"
      },
      overrides
    )
  end

  # What the audience was told: the build as it was, wrapped the way the
  # column stores it.
  defp told(build), do: %{"snapshot" => Announce.snapshot(build), "at" => "2026-09-01T10:00:00Z"}

  # WALK (Sep 23 2026): after "Not now" to a moved date, every later save
  # (check-in on, "show who's here") asked "Tell everyone?" again.
  describe "which save asks" do
    test "a save that moved nothing a guest holds carries no notice" do
      moved = build(%{lifecycle_param: "2026-09-27"})
      moved = %{moved | announced: told(build())}
      # Turning check-in on: the owed notice exists, but THIS save did not
      # make it.
      assert AutogenesisWeb.BuildChannel.Hosting.announce_reply(moved, Map.put(moved, :check_in, true)) == %{}
    end

    test "the save that moved the date carries it" do
      before = %{build() | announced: told(build())}
      after_ = %{before | lifecycle_param: "2026-09-27"}
      assert Map.has_key?(AutogenesisWeb.BuildChannel.Hosting.announce_reply(before, after_), "announce")
    end
  end

  describe "what counts as material" do
    test "exactly the facts a guest has to act on, and nothing else" do
      assert Announce.snapshot(build()) == %{
               "param" => "2026-09-20",
               "next_date" => nil,
               "start_time" => "19:00",
               "end_time" => nil,
               "venue" => "Sam's",
               "address" => "12 Oak St",
               # SERIES-END: when a repeat stops. nil here because this
               # fixture is a dated event, which can never carry one.
               "ends_on" => nil,
               # VIRTUAL-PLAN §1. Both nil here for the same reason `ends_on`
               # is: this fixture never said. They are in the watermark
               # because a join link that changes after the invite went out is
               # a moved venue — the people who said yes are holding a URL
               # that no longer opens anything, and nothing else would tell
               # them.
               "channel" => nil,
               "join_url" => nil
             }
    end

    test "a repeat gaining a last day is a move, because people said yes to something open-ended" do
      weekly = build(%{lifecycle: "recurring", lifecycle_param: "weekly:thu"})

      refute Announce.snapshot(weekly)["ends_on"]

      assert Announce.snapshot(Map.put(weekly, :lifecycle_end, "2026-10-19"))["ends_on"] ==
               "2026-10-19"

      assert Announce.snapshot(weekly) != Announce.snapshot(Map.put(weekly, :lifecycle_end, "2026-10-19"))
    end

    test "capacity, cost and privacy are the host's instruments, not the guest's" do
      base = build()

      for change <- [%{capacity: 20}, %{cost_per_person: 15}, %{guest_privacy: "rsvp"}, %{rsvp_closed: true}] do
        assert Announce.snapshot(Map.merge(base, change)) == Announce.snapshot(base)
      end
    end

    test "a blank string is the same as nothing — a cleared field is not a move" do
      assert Announce.snapshot(build(%{end_time: ""})) == Announce.snapshot(build(%{end_time: nil}))
    end
  end

  describe "the pending notice" do
    test "nothing told, nothing owed" do
      refute Announce.diff(build())
    end

    test "told the truth, nothing owed" do
      b = build()
      refute Announce.diff(%{b | announced: told(b)})
    end

    test "a moved date is owed, and the words name the new day" do
      was = build()
      now = %{was | lifecycle_param: "2026-09-27", announced: told(was)}

      d = Announce.diff(now)
      assert d.changes == ["date"]
      assert d.draft =~ "Change of plan for Supper Club"
      assert d.draft =~ "Sun, Sep 27"
    end

    test "moved and moved back has nothing to tell anyone" do
      # The reason this is a watermark and not a change log. A log would have
      # two entries to reconcile; a watermark simply matches again.
      was = build()
      moved = %{was | lifecycle_param: "2026-09-27", announced: told(was)}
      back = %{moved | lifecycle_param: "2026-09-20"}

      assert Announce.diff(moved)
      refute Announce.diff(back)
    end

    test "three edits in an afternoon are one notice about the net change" do
      was = build()
      # The watermark is set once, on the first change, and does not move
      # again until somebody is told — so the third edit is still measured
      # against what the guests actually know.
      third = %{was | lifecycle_param: "2026-09-27", start_time: "20:00", announced: told(was)}

      d = Announce.diff(third)
      assert Enum.sort(d.changes) == ["date", "time"]
      assert d.draft =~ "Sun, Sep 27"
      assert d.draft =~ "8 PM"
    end

    test "an address correction is not a move, so nobody is told" do
      # It still bumps the revision — the calendar entry is wrong — but the
      # venue is the same place and "Flat 2" does not earn a push each.
      was = build()
      fixed = %{was | location: %{"name" => "Sam's", "address" => "12 Oak St, Flat 2"}, announced: told(was)}

      refute Announce.diff(fixed)
    end

    test "the street never rides in the message; the page is where the gate is" do
      was = build()
      moved = %{was | location: %{"name" => "The Lighthouse", "address" => "9 Pier Rd"}, announced: told(was)}

      d = Announce.diff(moved)
      assert d.draft =~ "The Lighthouse"
      assert d.draft =~ "address is on the event page"
      refute d.draft =~ "9 Pier Rd"
    end

    test "a series says which occurrence moved, not that the rhythm changed" do
      was = build(%{lifecycle: "recurring", lifecycle_param: "weekly:thu"})
      moved = %{was | next_date: "2026-09-24", announced: told(was)}

      assert Announce.diff(moved).draft =~ "the next one is Thu, Sep 24"
    end

    test "a changed cadence says the rhythm" do
      was = build(%{lifecycle: "recurring", lifecycle_param: "weekly:thu"})
      moved = %{was | lifecycle_param: "biweekly:thu", announced: told(was)}

      assert Announce.diff(moved).draft =~ "every other Thursday"
    end

    test "the id is a fingerprint of the diff, so each change is its own concern" do
      was = build()
      a = Announce.diff(%{was | lifecycle_param: "2026-09-27", announced: told(was)})
      b = Announce.diff(%{was | start_time: "20:00", announced: told(was)})

      assert String.starts_with?(a.id, "announce:")
      refute a.id == b.id
    end

    test "a called-off event has one thing to say and this is not it" do
      was = build()
      moved = %{was | lifecycle_param: "2026-09-27", announced: told(was), cancelled_at: ~U[2026-09-05 10:00:00Z]}

      refute Announce.diff(moved)
    end
  end

  describe "the desk row" do
    test "the change notice is urgent by obligation, in its own family" do
      c = Watchers.announce(%{announce: pending()}, build(), ~D[2026-09-11])

      assert c.family == "announce"
      assert c.severity == :urgent
      assert c.about == :hosts
    end

    test "the title says what moved and how many people hold the old answer" do
      c = Watchers.announce(%{announce: pending()}, build(), ~D[2026-09-11])
      assert c.title == "You moved the date – 14 people still have the old details"

      one = Watchers.announce(%{announce: %{pending() | count: 1}}, build(), ~D[2026-09-11])
      assert one.title =~ "1 person still has"
    end

    # WALK-LOG journey 6: "You moved the date – Tell everyone" the day after.
    test "once the event is over nobody is told about its old details" do
      assert Watchers.announce(%{announce: pending(), days_to_go: 0}, build(), ~D[2026-09-11])
      refute Watchers.announce(%{announce: pending(), days_to_go: -1}, build(), ~D[2026-09-11])
      refute Watchers.announce(%{announce: pending(), ended: true}, build(), ~D[2026-09-11])

      schedule = %{id: "schedule:x", draft: "Dinner is at 8 now.", lines: ["Dinner 8 PM"]}
      assert Watchers.schedule_changed(%{schedule_change: schedule, days_to_go: 0}, build(), ~D[2026-09-11])
      refute Watchers.schedule_changed(%{schedule_change: schedule, days_to_go: -1}, build(), ~D[2026-09-11])
    end

    test "the words to confirm it travel WITH the row" do
      # A host must see exactly what is about to go out in their name, and
      # the verb table's copy is fixed at compile time — it cannot say
      # "it's now Sat, Sep 12".
      c = Watchers.announce(%{announce: pending()}, build(), ~D[2026-09-11])

      assert c.proposal.kind == :act
      assert c.proposal.verb == "announce_send"
      assert c.proposal.confirm["body"] == pending().draft
    end

    test "it leads every other concern" do
      facts = %{
        announce: pending(),
        days_to_go: 9,
        conditions: %{},
        needs: %{},
        claim_items: [],
        claims: [],
        page_text: "",
        open_questions: [],
        asks_owing: [],
        asks: [],
        counts: %{going: 5, maybe: 2}
      }

      assert hd(Watchers.concerns(facts, build(), ~D[2026-09-11])).family == "announce"
    end

    test "an event with no countdown still shows it" do
      # "always_on" suppresses every watcher but shape and hello, which is
      # exactly where a moved date would go unnoticed.
      c = Watchers.announce(%{announce: pending()}, build(), ~D[2026-09-11])
      assert EventBrief.visible_for_phase([c], "always_on") == [c]
      assert EventBrief.visible_for_phase([c], "just_created") == [c]
    end

    test "nothing pending, nothing said" do
      refute Watchers.announce(%{}, build(), ~D[2026-09-11])
    end
  end

  describe "the verb" do
    # Until Sep 17 2026 this was "telling everyone is never automatic". The
    # owner ruled it the HOST's call: a family of its own, off by default.
    test "telling everyone is automatic only when the host hands it over" do
      assert "announce_send" in Manager.verbs()
      assert Manager.auto_eligible?("announce_send")
      assert "announce" in Manager.act_families()

      refute Manager.acts?(%{"act" => %{"on" => true}}, "announce"), "on by default"
      assert Manager.acts?(%{"act" => %{"on" => true, "announce" => true}}, "announce")
      # Never from a host's alert: a threshold is not the host telling guests.
      refute Manager.alert_verb?("announce_send")
    end

    test "a co-host may relay a change, as they may send any blast" do
      refute Manager.owner_only?("announce_send")
    end
  end

  describe "putting a concern down" do
    test "a dismissal at one severity does not survive the concern getting worse" do
      mild = %{id: "weather:rain:50", family: "weather", severity: :attention}
      worse = %{id: "weather:rain:50", family: "weather", severity: :urgent}
      down = %{"weather:rain:50" => Watchers.rank(:attention)}

      assert Care.undismissed([mild], down) == []
      assert Care.undismissed([worse], down) == [worse]
    end

    test "putting one concern down leaves the others alone" do
      a = %{id: "a", family: "weather", severity: :attention}
      b = %{id: "b", family: "coverage", severity: :attention}

      assert Care.undismissed([a, b], %{"a" => 1}) == [b]
    end

    test "a change notice put down cannot silence the NEXT change" do
      # The whole reason the concern id carries a fingerprint of the diff.
      was = build()
      first = Announce.diff(%{was | lifecycle_param: "2026-09-27", announced: told(was)})
      second = Announce.diff(%{was | lifecycle_param: "2026-10-04", announced: told(was)})

      down = %{first.id => Watchers.rank(:urgent)}
      row = %{id: second.id, family: "announce", severity: :urgent}

      assert Care.undismissed([row], down) == [row]
    end

    test "nothing put down, nothing filtered" do
      rows = [%{id: "a", family: "weather", severity: :info}]
      assert Care.undismissed(rows, %{}) == rows
      assert Care.undismissed(rows, nil) == rows
    end
  end

  describe "the calendar (ANNOUNCE-PLAN §2)" do
    test "a fresh event is sequence zero, confirmed, published" do
      ics = EventIcs.render(build(), url: "https://mimi/e/tok")

      assert ics =~ "SEQUENCE:0"
      assert ics =~ "STATUS:CONFIRMED"
      assert ics =~ "METHOD:PUBLISH"
    end

    test "a moved event keeps its UID and raises its sequence — which is what makes the update land" do
      # The UID was always stable, so every client had the key to update the
      # entry by. Without a moved SEQUENCE it treats the file as the message
      # it already holds and drops it, and the guest's phone keeps pinging at
      # the old time.
      ics = EventIcs.render(build(%{lifecycle_param: "2026-09-27", revision: 3}), url: "https://mimi/e/tok")

      assert ics =~ "UID:mimi-tok@mimi.example"
      assert ics =~ "SEQUENCE:3"
      assert ics =~ "20260927"
    end

    # UX-AUDIT-4 H2 (owner, Sep 19 2026) replaced the four tests that pinned
    # the calendar SENTENCE ("If it's in your calendar, this updates it:
    # https://…/share/ics/…", "this clears it:", "put it back in your
    # calendar:", "no need to do anything"). The same words go out as a push
    # and a chat line, and a web address on a lock screen was noise; the
    # updated entry now rides the notice's EMAIL as an attachment
    # (`NoticeCalendarTest`), and the sentence says nothing about calendars.
    test "the notice carries no calendar sentence and no web address" do
      was = build()
      moved = %{was | lifecycle_param: "2026-09-27", announced: told(was)}

      draft = Announce.diff(moved).draft
      refute draft =~ "/share/ics/"
      refute draft =~ ~r/https?:\/\//
      refute draft =~ ~r/calendar/i
      # UX-AUDIT-5 M2: the DAY moved here, so the notice asks rather than
      # saying the answer still stands (`DayMoveTest` pins both halves).
      assert draft =~ "Still coming on Sun, Sep 27?"
      refute draft =~ "still stands"
    end

    test "a private event's notice reads the same as a link event's" do
      was = build(%{visibility: "private"})
      moved = %{was | lifecycle_param: "2026-09-27", announced: told(was)}

      assert Announce.diff(moved).draft ==
               Announce.diff(%{build() | lifecycle_param: "2026-09-27", announced: told(build())}).draft
    end

    test "calling off and putting back on say nothing about calendars" do
      for words <- [Announce.cancel_draft(build()), Announce.restore_draft(build())] do
        refute words =~ ~r/calendar/i
        refute words =~ ~r/https?:\/\//
        refute words =~ "update itself"
      end
    end

    test "nobody is told there is nothing to do" do
      # The reassurance was false for anyone holding the old day in their
      # calendar, and it went out on events that never had a calendar file.
      was = build(%{lifecycle: "ongoing", lifecycle_param: nil, start_time: "19:00"})
      moved = %{was | start_time: "20:00", announced: told(was)}

      draft = Announce.diff(moved).draft
      refute draft =~ "no need to do anything"
      assert draft =~ "your answer still stands."
    end

    test "a called-off event is cancelled, not silently removed" do
      ics = EventIcs.render(build(%{cancelled_at: ~U[2026-09-05 10:00:00Z], revision: 4}), url: "https://mimi/e/tok")

      assert ics =~ "METHOD:CANCEL"
      assert ics =~ "STATUS:CANCELLED"
      assert ics =~ "SEQUENCE:4"
    end
  end

  describe "called off (ANNOUNCE-PLAN §3)" do
    test "the reason is the host's own words, with the full stop they didn't type" do
      words = Announce.cancel_draft(build(), "the venue flooded")

      assert words =~ "Supper Club is off."
      assert words =~ "the venue flooded."
    end

    test "no reason given, none invented" do
      words = Announce.cancel_draft(build())

      assert words =~ "Supper Club is off."
      refute words =~ "something came up"
    end

    test "it says which event, so nobody has to guess" do
      assert Announce.cancel_draft(build()) =~ "It was going to be Sun, Sep 20 at 7 PM"
    end

    test "back on says so, and that the answer still stands" do
      words = Announce.restore_draft(build())

      assert words =~ "Supper Club is back on."
      assert words =~ "Your answer still stands"
    end

    test "a cancelled event needs no manager" do
      refute Care.due?(build(%{cancelled_at: ~U[2026-09-05 10:00:00Z]}), ~D[2026-09-06])
      assert Care.due?(build(), ~D[2026-09-06])
    end

    test "the desk drops everything but the two rows that are left" do
      assert EventBrief.phase(build(%{cancelled_at: ~U[2026-09-05 10:00:00Z]}), %{days_to_go: 14}, 8, ~D[2026-09-06]) ==
               "cancelled"
    end
  end

  defp pending do
    %{
      id: "announce:abc123def456",
      changes: ["date"],
      draft: "Change of plan for Supper Club – it's now Sun, Sep 27.",
      count: 14
    }
  end
end
