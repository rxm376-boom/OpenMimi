defmodule Autogenesis.MultidayOutwardTest do
  @moduledoc """
  MULTIDAY-PLAN §6 and UX-AUDIT-4 H2 – everything that leaves the platform.

  A Friday-to-Sunday event has to read as Friday-to-Sunday wherever it goes:
  the calendar entry, the share card's kicker and chip, the invitation line,
  the change notice. And (owner, Sep 19 2026) no notice carries a calendar
  sentence, and no push ever carries a web address.

  Pure – no DB. The per-recipient calendar attachment on the notice email is
  in `NoticeCalendarTest`.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Announce, EventIcs, Notifications, ShareCopy, Words}

  # Lake Weekend: Fri Oct 2 – Sun Oct 4, 2026.
  defp weekend(overrides \\ %{}) do
    Map.merge(
      %{
        id: 1,
        title: "Lake Weekend",
        owner_id: 7,
        lifecycle: "dated",
        lifecycle_param: "2026-10-02",
        lifecycle_end: "2026-10-04",
        next_date: nil,
        start_time: nil,
        end_time: nil,
        location: %{"name" => "The cabin", "address" => "1 Shore Rd"},
        announced: nil,
        revision: 0,
        cancelled_at: nil,
        cancelled_reason: nil,
        share_token: "lake",
        guest_privacy: "open",
        visibility: "link"
      },
      overrides
    )
  end

  defp told(build), do: %{"snapshot" => Announce.snapshot(build), "at" => "2026-09-01T10:00:00Z"}

  describe "the calendar entry spans the days" do
    test "all-day Fri–Sun: DTSTART Friday, DTEND Monday (RFC 5545's end is exclusive)" do
      ics = EventIcs.render(weekend(), url: "https://mimi/e/lake")

      assert ics =~ "DTSTART;VALUE=DATE:20261002"
      assert ics =~ "DTEND;VALUE=DATE:20261005"
      # One entry, not three.
      assert length(String.split(ics, "BEGIN:VEVENT")) == 2
    end

    test "timed: first day at the start time to the last day at the end time" do
      ics = EventIcs.render(weekend(%{start_time: "16:00", end_time: "11:00"}), url: "https://mimi/e/lake")

      assert ics =~ "DTSTART:20261002T160000"
      # An end clock before the start clock is NOT rolled on a span: Sunday
      # 11 AM already ends after Friday 4 PM.
      assert ics =~ "DTEND:20261004T110000"
    end

    test "timed with no end time closes two hours after the start clock, on the last day" do
      ics = EventIcs.render(weekend(%{start_time: "16:00"}), url: "https://mimi/e/lake")
      assert ics =~ "DTEND:20261004T180000"
    end

    test "a one-day event is exactly what it always was" do
      one = weekend(%{lifecycle_end: nil})
      assert EventIcs.render(one, url: "") =~ "DTEND;VALUE=DATE:20261003"

      timed = EventIcs.render(weekend(%{lifecycle_end: nil, start_time: "19:00", end_time: "01:00"}), url: "")
      # The one-day roll past midnight is kept.
      assert timed =~ "DTEND:20261003T010000"
    end

    test "a series' last day (the same column) never stretches its first meeting" do
      series = weekend(%{lifecycle: "recurring", lifecycle_param: "weekly:fri", lifecycle_end: "2026-12-18"})
      ics = EventIcs.render(series, url: "", today: ~D[2026-09-20])

      assert ics =~ "RRULE:FREQ=WEEKLY;BYDAY=FR;UNTIL=20261218"
      assert ics =~ "DTSTART;VALUE=DATE:20260925"
      assert ics =~ "DTEND;VALUE=DATE:20260926"
    end
  end

  describe "the share copy reads the range" do
    test "the kicker, the description and the invitation name both ends" do
      facts = ShareCopy.card_facts(weekend(), nil, ~D[2026-09-20])
      assert facts.kicker == "FRI · OCT 2 – SUN · OCT 4"
      assert facts.chip == "12 days to go"

      desc = ShareCopy.description(weekend(), nil, ~D[2026-09-20])
      assert desc =~ "Fri, Oct 2 – Sun, Oct 4"
      refute desc =~ "days to go"

      assert ShareCopy.invite_text(weekend(), "Sam", nil) =~
               "You're invited to Lake Weekend, Fri, Oct 2 – Sun, Oct 4. Tap in to RSVP"
    end

    test "when_phrase puts each clock on its own day" do
      assert ShareCopy.when_phrase(weekend()) == "Fri, Oct 2 – Sun, Oct 4"

      assert ShareCopy.when_phrase(weekend(%{start_time: "16:00", end_time: "11:00"})) ==
               "Fri, Oct 2, 4 PM – Sun, Oct 4, 11 AM"

      assert ShareCopy.when_phrase(weekend(%{start_time: "16:00"})) == "Fri, Oct 2 – Sun, Oct 4 · from 4 PM"
      # One day: unchanged.
      assert ShareCopy.when_phrase(weekend(%{lifecycle_end: nil, start_time: "19:00"})) == "Friday, Oct 2 · 7 PM"
    end

    test "the details line gives each clock its weekday on a span" do
      assert ShareCopy.details_line(weekend(%{start_time: "16:00", end_time: "11:00"})) =~ "Fri 4 PM – Sun 11 AM"
      assert ShareCopy.details_line(weekend(%{lifecycle_end: nil, start_time: "19:00", end_time: "22:00"})) =~ "7–10 PM"
    end
  end

  describe "the chip during and after the span" do
    defp chip(day), do: ShareCopy.card_facts(weekend(), nil, day).chip

    test "day two of three says so – never \"Yesterday\"" do
      assert chip(~D[2026-10-01]) == "Tomorrow"
      assert chip(~D[2026-10-02]) == "Starts today"
      assert chip(~D[2026-10-03]) == "Day 2 of 3"
      assert chip(~D[2026-10-04]) == "Last day"
      # "Happened" only once the LAST day has passed.
      assert chip(~D[2026-10-05]) == "Happened"
    end

    test "a one-day event keeps its old words" do
      one = weekend(%{lifecycle_end: nil})
      assert ShareCopy.card_facts(one, nil, ~D[2026-10-03]).chip == "Yesterday"
    end
  end

  describe "a moved last day is material, in its own words" do
    test "the weekend now runs until Monday" do
      was = weekend()
      now = %{was | lifecycle_end: "2026-10-05", announced: told(was)}

      d = Announce.diff(now)
      assert d.changes == ["ending"]
      assert d.draft =~ "Change of plan for Lake Weekend – it now runs until Monday, Oct 5."
    end

    test "a one-day event that becomes a weekend" do
      was = weekend(%{lifecycle_end: nil})
      now = %{was | lifecycle_end: "2026-10-04", announced: told(was)}

      assert Announce.diff(now).draft =~ "it now runs until Sunday, Oct 4"
    end

    test "ending the span makes it one day, and says which" do
      was = weekend()
      now = %{was | lifecycle_end: nil, announced: told(was)}

      assert Announce.diff(now).draft =~ "it's now just the one day, Fri, Oct 2"
    end

    test "moving the whole weekend says the new range once" do
      was = weekend()
      now = %{was | lifecycle_param: "2026-10-09", lifecycle_end: "2026-10-11", announced: told(was)}

      draft = Announce.diff(now).draft
      assert draft =~ "it's now Fri, Oct 9 – Sun, Oct 11"
      refute draft =~ "runs until"
    end

    test "calling off and putting back on name the range" do
      assert Announce.cancel_draft(weekend()) =~ "It was going to be Fri, Oct 2 – Sun, Oct 4."
      assert Announce.restore_draft(weekend()) =~ "It's Fri, Oct 2 – Sun, Oct 4."
    end
  end

  describe "UX-AUDIT-4 H2: no calendar sentence, no web address, in any notice" do
    test "the change notice" do
      was = weekend()
      draft = Announce.diff(%{was | start_time: "17:00", announced: told(was)}).draft

      refute draft =~ ~r/https?:\/\//
      refute draft =~ ~r/calendar/i
      refute draft =~ "no need to do anything"
      assert draft =~ "your answer still stands."
    end

    test "the call-off and the back-on" do
      for words <- [Announce.cancel_draft(weekend(), "the lake froze"), Announce.restore_draft(weekend())] do
        refute words =~ ~r/https?:\/\//
        refute words =~ ~r/calendar/i
      end
    end

    test "no default a guest can get as a push, notice or chat line carries a web address" do
      for {id, %{via: via, default: default}} <- Words.table(), via in [:notify, :push, :chat] do
        refute default =~ ~r/https?:\/\/|www\./, "#{id} carries a web address"
      end
    end

    test "the three notices no longer offer a {calendar} slot" do
      for id <- ~w(announce.change announce.cancel announce.restore) do
        refute "calendar" in Words.entry(id).slots
        refute Words.entry(id).default =~ "{calendar}"
      end

      # A host's saved text that still names it renders empty, never "{calendar}".
      assert Words.fill("{title} is off. {calendar}", %{"title" => "Lake Weekend"}) == "Lake Weekend is off."
    end
  end

  describe "the push guard" do
    test "a web address never reaches a push, and the sentence around it is tidied" do
      assert Notifications.push_text("Your answer still stands. If it's in your calendar, this updates it: https://mimi.example/share/ics/k3J9.ics") ==
               "Your answer still stands. If it's in your calendar, this updates it"

      assert Notifications.push_text("See https://x.test/a?b=1 for more.") == "See for more."
      assert Notifications.push_text("Open www.example.com now") == "Open now"
      assert Notifications.push_text("HTTP://SHOUTY.TEST") == "Open the event to see more."
    end

    test "text with no address is untouched, byte for byte" do
      for t <- ["🎉 Lake Weekend is today", "Day 2 of 3 – hike at 9", "7–10 PM · at Sam's", "a:b – c", ""] do
        assert Notifications.push_text(t) == t
      end

      assert Notifications.push_text(nil) == nil
    end

    test "both push senders in Notifications pass through the guard (source guard)" do
      src = File.read!(Path.join(File.cwd!(), "lib/autogenesis/notifications.ex"))

      # Every Push.notify / HeldPush.hold in the module sends a guarded title and body.
      for [call] <- Regex.scan(~r/(?:Push\.notify|HeldPush\.hold)\([^\n]*/, src) do
        assert call =~ ~r/push_title, push_body|title, body/, "unguarded push: #{call}"
      end

      assert src =~ "{push_title, push_body} = {push_text(title), push_text(body)}"
      # PLAY-IT-THROUGH-PLAN: the alert push's wording moved into one pure
      # function the replay shares, and the guard moved with it.
      assert src =~ ~s|%{"title" => title, "body" => body} =\n        push_face(|
      assert src =~ ~s|%{"title" => push_text(title), "body" => push_text(body)}|
    end
  end
end
