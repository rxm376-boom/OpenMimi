defmodule Autogenesis.GapPlanTest do
  @moduledoc """
  GAP-PLAN B/E — pure pieces: the sweeper's blast suggestions, the guest
  rejoin link, the .ics projection, and the guest funnel vocabulary.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{EventIcs, Funnel, Invites}
  alias Autogenesis.Workers.LifecycleSweeper

  describe "B2 — lifecycle blast suggestions" do
    test "every milestone the arc fires has a suggestion; the prefill is host-voiced" do
      for key <- ~w(d7 d1 d0 wrap) do
        assert {headline, prefill} = LifecycleSweeper.suggestion_for(key, "Game night")
        assert headline =~ "Game night"
        # "Blast", the host's word (owner, Sep 29 2026).
        assert headline =~ "blast"
        refute prefill =~ ~r/\bapp\b/i
      end

      assert LifecycleSweeper.suggestion_for("nope", "x") == nil
    end
  end

  describe "B3 — guest rejoin links" do
    # A row with no owner has no handle path, so the /e/ form is the address.
    test "a row with no address falls back to the /e/ path with the claim code" do
      b = %{id: 7, slug: nil, share_token: "tok123", visibility: "link"}
      # The PATH form (EVENT-PAGE-PLAN §1): a hash link never reaches the edge.
      assert Invites.rejoin_url(b, "CLAIM") =~ ~r|\.com/e/tok123\?invite=CLAIM$|
      assert Invites.rejoin_url(%{b | share_token: nil}, "CLAIM") =~ ~r|\.com/e/7\?invite=CLAIM$|
      assert Invites.rejoin_url(b, nil) =~ ~r|\.com/e/tok123$|
      refute Invites.rejoin_url(b, "CLAIM") =~ "#"
    end

    # ADDRESS-PLAN: the custom address is an address on any rung.
    test "a custom address is the rejoin link on every rung" do
      for v <- ~w(link private) do
        b = %{id: 7, slug: "poker", share_token: "tok123", visibility: v}
        assert Invites.rejoin_url(b, "C") =~ ~r|^https?://poker\..+\?invite=C$|, v
      end
    end
  end

  describe "D1 — guest funnel vocabulary" do
    test "guest events are a subset of the closed vocabulary and never include auth events" do
      for e <- Funnel.guest_events(), do: assert(e in Funnel.events(), e)
      refute "verification_succeeded" in Funnel.guest_events()
      refute "session_started" in Funnel.guest_events()
      assert "guest_first_action" in Funnel.guest_events()
      assert "share_sheet_failed" in Funnel.events()
    end
  end

  describe "E2 — .ics projection" do
    @now ~U[2026-09-02 10:00:00Z]
    @base %{id: 1, share_token: "tok", title: "Poker night", visibility: "link"}

    test "dated all-day event" do
      ics = EventIcs.render(Map.merge(@base, %{lifecycle: "dated", lifecycle_param: "2026-11-20"}), url: "https://m/e/tok", now: @now)
      assert ics =~ "BEGIN:VCALENDAR"
      assert ics =~ "DTSTART;VALUE=DATE:20261120\r\n"
      assert ics =~ "DTEND;VALUE=DATE:20261121\r\n"
      assert ics =~ "SUMMARY:Poker night\r\n"
      assert ics =~ "URL:https://m/e/tok\r\n"
      assert ics =~ "UID:mimi-tok@mimi.example"
      refute ics =~ "RRULE"
    end

    test "dated with a time keeps it (2h block, UTC)" do
      ics = EventIcs.render(Map.merge(@base, %{lifecycle: "dated", lifecycle_param: "2026-11-20T19:30:00Z"}), now: @now)
      assert ics =~ "DTSTART:20261120T193000Z"
      assert ics =~ "DTEND:20261120T213000Z"
    end

    test "recurring carries an RRULE from the closed cadence grammar, starting at the next occurrence" do
      ics = EventIcs.render(Map.merge(@base, %{lifecycle: "recurring", lifecycle_param: "weekly:thu"}), now: @now, today: ~D[2026-09-02])
      assert ics =~ "DTSTART;VALUE=DATE:20260903"
      assert ics =~ "RRULE:FREQ=WEEKLY;BYDAY=TH"

      assert EventIcs.rrule("daily", nil) == "FREQ=DAILY"
      assert EventIcs.rrule("biweekly:fri:2026-09-04", nil) == "FREQ=WEEKLY;INTERVAL=2;BYDAY=FR"
      assert EventIcs.rrule("monthly:15", nil) == "FREQ=MONTHLY;BYMONTHDAY=15"
      assert EventIcs.rrule("monthly:last", nil) == "FREQ=MONTHLY;BYMONTHDAY=-1"
      assert EventIcs.rrule("yearly:10-19", nil) == "FREQ=YEARLY;BYMONTH=10;BYMONTHDAY=19"
    end

    # A `goal` rendered an all-day "<title> deadline" VEVENT, and that clause
    # went with the shape (UX-AUDIT-9, Sep 20 2026). The rule it leaves behind
    # is the one worth holding: a shape with no real day hands out no calendar
    # file at all, rather than a plausible-looking entry on a guessed date.
    test "a shape with no day renders nothing" do
      assert EventIcs.render(Map.merge(@base, %{lifecycle: "goal", lifecycle_param: "2026-10-01"})) == nil
      assert EventIcs.render(Map.merge(@base, %{lifecycle: "ongoing", lifecycle_param: ""})) == nil
      assert EventIcs.render(Map.merge(@base, %{lifecycle: "tbd", lifecycle_param: ""})) == nil
      assert EventIcs.render(Map.merge(@base, %{lifecycle: "dated", lifecycle_param: "soon"})) == nil
    end

    test "escapes and folds per RFC 5545" do
      long = String.duplicate("Friendsgiving, at Sam's; ", 6)
      ics = EventIcs.render(Map.merge(@base, %{title: long, lifecycle: "dated", lifecycle_param: "2026-11-20"}), now: @now)
      assert ics =~ "Friendsgiving\\, at Sam's\\;"
      # No physical line longer than 75 octets.
      for line <- String.split(ics, "\r\n"), do: assert(byte_size(line) <= 75, line)
      assert ics =~ "\r\n "
      assert EventIcs.filename(%{title: "Sam's Big Night!!"}) == "sam-s-big-night.ics"
    end
  end
end
