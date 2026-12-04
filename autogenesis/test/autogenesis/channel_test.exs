defmodule Autogenesis.ChannelTest do
  @moduledoc """
  VIRTUAL-PLAN §1 (the channel axis) and §4.1 (the addressed audience).

  The GATE — who may read a join link — is covered by an extract-and-run
  harness against the real `Autogenesis.Channel` with a stubbed address gate,
  because every interesting case needs an RSVP row and the floor is the part
  worth a control on each half. What is here is everything pure: the cleaning,
  the watermark, the desk row, the weather suppression and the context split.

  The one thing to keep in mind reading these: NULL is the fourth channel and
  it means unsaid. Every assertion about "an event that has not said" is
  pinning that this axis changed nothing for the 83 templates and every event
  that already exists.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Announce, Channel, Conditions, EventBrief, EventContext, Payment}
  alias Autogenesis.Sandbox.Build

  defp changed(attrs) do
    %Build{} |> Build.details_changeset(attrs) |> Ecto.Changeset.apply_changes()
  end

  defp errors(attrs) do
    %Build{}
    |> Build.details_changeset(attrs)
    |> Map.get(:errors)
    |> Enum.map(fn {field, _} -> field end)
  end

  # MODULE LEVEL, not inside the describe that uses them: ExUnit compiles a
  # describe block as a scope that cannot hold a function definition. Sixth
  # time this shape has been written and caught before hand-off.
  # UX-AUDIT-8 H1: read from OUTSIDE the last week. These tests are about WHICH
  # noun the desk asks for, and inside seven days the same row escalates and
  # rewords itself ("Still no place", urgent) - a different question, pinned on
  # its own below. `details_row/2` is the one row whose copy depends on the
  # clock, so the clock is set where it does not.
  @far_out ~D[2026-10-01]

  defp desk_rows(build), do: desk_rows(build, @far_out)

  defp desk_rows(build, today) do
    facts = EventBrief.assemble(build, %{}, %{}, [], 0, today)

    EventBrief.desk_from(build, facts, 0, [], %{}, today)
    |> Map.get("rows")
  end

  defp desk_ids(build), do: build |> desk_rows() |> Enum.map(& &1["id"])

  defp details_line(build), do: details_row(build, @far_out)["title"]

  defp details_row(build, today) do
    Enum.find(desk_rows(build, today), &(&1["id"] == "details")) || %{}
  end

  describe "what a host may type into the link" do
    test "a real link survives untouched" do
      assert changed(%{"join_url" => "https://meet.google.com/abc-defg"}).join_url ==
               "https://meet.google.com/abc-defg"
    end

    test "the commonest thing a host types is repaired, not refused" do
      assert changed(%{"join_url" => "meet.google.com/abc-defg"}).join_url ==
               "https://meet.google.com/abc-defg"

      assert changed(%{"join_url" => "  zoom.us/j/12345  "}).join_url == "https://zoom.us/j/12345"
    end

    test "a scheme that is not a link is dropped rather than stored" do
      for hostile <- [
            "javascript:alert(1)",
            "data:text/html,<script>",
            "file:///etc/passwd",
            "not a url at all"
          ] do
        assert changed(%{"join_url" => hostile}).join_url == nil,
               "#{hostile} must not survive into a field the client hands to open_url"
      end
    end

    test "blank clears it" do
      assert changed(%{"join_url" => "   "}).join_url == nil
    end
  end

  describe "the channel itself" do
    test "the three values are accepted and anything else is refused" do
      for c <- Channel.channels(), do: assert(changed(%{"channel" => c}).channel == c)
      assert :channel in errors(%{"channel" => "zoom"})
    end

    test "unsaid is the fourth state, and it behaves as it always did" do
      b = %Build{}
      assert Channel.of(b) == nil
      refute Channel.online?(b)

      assert Channel.in_person?(b),
             "an event that has not said still has somewhere to be — this is what keeps " <>
               "every existing event's desk asking for its place"
    end

    test "hybrid is both, and that is the whole point of it" do
      b = %Build{channel: "hybrid"}
      assert Channel.online?(b)
      assert Channel.in_person?(b)
    end
  end

  # SETTINGS-PLAN §4 (the addressed audience that stood here was retired by
  # the owner on Sep 27 2026, §1).
  describe "chip-in" do
    test "chip-in is the one way to take money it accepts; blank turns it off" do
      assert changed(%{"payment" => "chip_in"}).payment == "chip_in"
      assert changed(%{"payment" => ""}).payment == nil

      for coming <- Payment.coming() do
        assert :payment in errors(%{"payment" => coming}),
               "#{coming} is named in Settings as coming later – the column must not take it yet"
      end
    end

    test "the gate means nothing without chip-in" do
      refute Payment.required?(%Build{payment: nil, payment_required: true})
      assert Payment.required?(%Build{payment: "chip_in", payment_required: true})
      refute Payment.required?(%Build{payment: "chip_in", payment_required: false})
    end

    test "only a going answer waits for it" do
      gated = %Build{payment: "chip_in", payment_required: true}
      assert Payment.holds?(gated, "going")
      refute Payment.holds?(gated, "maybe"), "a maybe has not committed to the money"
      refute Payment.holds?(%Build{payment: "chip_in"}, "going"), "no gate, no hold"
    end

    test "the approvals list knows a chip-in wait from an ordinary request" do
      gated = %Build{payment: "chip_in", payment_required: true}
      assert Payment.waiting_on_it?(gated, %{status: "going", approval: "pending", paid_at: nil})
      refute Payment.waiting_on_it?(gated, %{status: "going", approval: "pending", paid_at: ~U[2026-09-27 10:00:00Z]})
      refute Payment.waiting_on_it?(%Build{guest_privacy: "approval"}, %{status: "going", approval: "pending", paid_at: nil})
    end
  end

  describe "the watermark" do
    test "a changed link tells the people who said yes" do
      was = %Build{channel: "virtual", join_url: "https://meet/old"}
      now = %Build{channel: "virtual", join_url: "https://meet/new"}

      assert "joining link" in Announce.changed_keys(Announce.snapshot(was), Announce.snapshot(now)),
             "a stale link is a cancelled event nobody heard about"
    end

    test "moving an event from a room to a link reads as a venue change, once" do
      was = %Build{channel: "in_person", location: %{"name" => "The Bell"}}
      now = %Build{channel: "virtual", join_url: "https://meet/abc"}

      keys = Announce.changed_keys(Announce.snapshot(was), Announce.snapshot(now))
      assert "venue" in keys
      assert Enum.count(keys, &(&1 == "venue")) == 1, "one move, one notice"
    end

    test "an event that changes neither says nothing" do
      b = %Build{channel: "virtual", join_url: "https://meet/abc"}
      assert Announce.changed_keys(Announce.snapshot(b), Announce.snapshot(b)) == []
    end

    # DETECTING IT IS HALF THE JOB. The watermark moved and the notice fired,
    # but `draft/3` had no phrase for this key, so the body came out empty and
    # the whole message was "Book club has changed." — on the one change a
    # guest cannot work out for themselves. Every label `changed_keys/2` can
    # produce needs a clause, and this is the test that says so.
    test "a link-only change says what changed" do
      now = %Build{title: "Book club", channel: "virtual", join_url: "https://meet/new"}
      words = Announce.draft(now, %{}, ["joining link"])

      assert words =~ "joining link"
      refute words =~ "Book club has changed."
      refute words =~ "https://meet/new", "a blast has no viewer, so it never carries the link"
    end
  end

  describe "the channel question is asked where it changes the page (§5.2)" do
    # §5.2's whole argument is that a fourth chip row on every create is paid
    # by every host on every event, so the corpus has to say WHERE the answer
    # changes anything. These pin the two facts as an answer and a question:
    # `channel` settles it, `channel_flexible` asks it, and no template holds
    # both (the compile-time guard in `templates.ex` raises on that).
    test "the flexible occasions are declared, and nothing else is" do
      flexible =
        Autogenesis.Templates.corpus()
        |> Enum.filter(&(&1["channel_flexible"] == true))
        |> Enum.map(& &1["slug"])
        |> Enum.sort()

      # online-club joined the set Sep 17 2026. It is the first exemplar whose
      # page is written for the link — it binds $context.event.join_url and
      # reads join_locked, which nothing in the corpus did — so the axis is now
      # TAUGHT rather than only asked about. It asks rather than declaring,
      # because a writing club genuinely can sit in a café and because the
      # REVIEW PASS keeps the corpus at zero declarations.
      # workshop joined Oct 9 2026 (owner): a class runs in a studio or on a
      # link – the manual-lifecycle walk ran it both ways.
      assert flexible ==
               ~w(book-club cipher-night group-vote launch-party leaving-do listening-party
                  online-club poker-night secret-ballot showcase-day silent-auction
                  table-tournament workshop)
    end

    test "no template both answers and asks" do
      both =
        Autogenesis.Templates.corpus()
        |> Enum.filter(&(&1["channel_flexible"] == true and not is_nil(&1["channel"])))
        |> Enum.map(& &1["slug"])

      assert both == []
    end

    # The reverted DECLARE 10, pinned so the reasoning survives the next
    # reader: none of those occasions is an event anybody joins on a link, and
    # a false fact in the corpus is worse than the desk row it was silencing.
    test "no template claims a channel it does not have" do
      declared =
        Autogenesis.Templates.corpus()
        |> Enum.filter(&(not is_nil(&1["channel"])))
        |> Enum.map(& &1["slug"])

      assert declared == [],
             "a template declaring a channel must be an occasion that IS held that way — " <>
               "see VIRTUAL-PLAN's REVIEW PASS before adding one"
    end

    test "the gallery payload carries both facts" do
      book = Enum.find(Autogenesis.Templates.list_summaries(), &(&1["slug"] == "book-club"))

      assert book["channel_flexible"] == true
      assert book["channel"] == nil

      chart = Enum.find(Autogenesis.Templates.list_summaries(), &(&1["slug"] == "star-bank"))
      assert chart["channel_flexible"] == false
    end
  end

  describe "nothing is held back when there is nothing to hold" do
    # `link_locked/2` is what a page renders a lock line from. Answered on the
    # channel alone it said "rsvp" whether or not a link existed, so an event
    # with no link promised its guests a door — and the renderer's own guard,
    # written to stay silent about a link the host has not added, could never
    # fire. The host is told about the gap on the desk, where they can close
    # it; the guests are told nothing, which is the truth.
    test "an online event with no link locks nothing" do
      assert Channel.link_locked(%{id: 1, channel: "virtual"}, "9") == nil
      assert Channel.link_locked(%{id: 1, channel: "hybrid", join_url: "   "}, "9") == nil
    end

    test "an in-person event locks nothing either" do
      assert Channel.link_locked(%{id: 1, channel: "in_person"}, "9") == nil
      assert Channel.link_locked(%{id: 1}, "9") == nil
    end
  end

  describe "the desk stops asking for what will never exist" do
    test "a virtual event is never asked for a street" do
      build = %{
        title: "Book club",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        channel: "virtual",
        join_url: "https://meet/abc",
        start_time: "19:00"
      }

      refute "details" in desk_ids(build)
    end

    test "a virtual event with no link is asked for the LINK" do
      build = %{
        title: "Book club",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        channel: "virtual",
        start_time: "19:00"
      }

      assert details_line(build) == "No link yet"
    end

    # THE OTHER HALF OF THE SAME RULE. The place question has always been
    # gated on the occasion's SHAPE, so the drives and the logs stopped being
    # nagged for a street; asked on the channel alone, the link question put
    # a permanent "No link yet" on exactly those events instead — the same
    # unresolvable row wearing the other noun, on pages where nobody joins
    # anything.
    # Read `drive` until that shape was removed (UX-AUDIT-9, Sep 20 2026).
    # `decision` is the remaining shape nobody attends — there is no day yet
    # to be anywhere on — so it carries the same rule and the same test.
    test "a shape nobody attends is not asked for a link, however it was declared" do
      build = %{
        title: "Where shall we go?",
        archetype: "decision",
        lifecycle: "tbd",
        lifecycle_param: nil,
        channel: "virtual",
        start_time: "19:00"
      }

      refute "details" in desk_ids(build)
    end

    test "a hybrid event is asked for both" do
      build = %{
        title: "Launch",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        channel: "hybrid",
        start_time: "19:00"
      }

      assert details_line(build) == "No place or link yet"
    end

    test "an event that has not said is asked exactly what it was before" do
      build = %{
        title: "Picnic",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        start_time: "19:00"
      }

      assert details_line(build) == "No place yet"
    end

    # UX-AUDIT-8 H1 – AND IT DOES NOT GO QUIET WHEN IT MATTERS MOST. The row
    # was wired into the four early phases and neither of the two late ones,
    # so an event with no address was flagged from the day it was made and
    # then vanished on the way into the last week – out of the phase whose own
    # label is "Still needs doing", and out of the day itself. Three readings,
    # because inside the window there are two rows that can answer and exactly
    # one of them ever shows:
    #
    #   * far out            – the quiet phase row, "No place yet"
    #   * close, nobody invited – the phase row, escalated. `Watchers.setup/3`
    #     is filtered out of "just_created" with every other world watcher,
    #     and rightly: no guest list means no countdown going out to anybody
    #   * close, with guests – the WATCHER's row, which is the same row (it
    #     carries the id "details" so the desk dedups them) with a severity, a
    #     push and a pause on it
    test "in the last week it is still there, and urgent" do
      build = %{
        title: "Picnic",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        start_time: "19:00"
      }

      # Three days out, nobody invited yet: the phase row, escalated.
      row = details_row(build, ~D[2026-11-17])
      assert row["title"] == "Still no place"
      assert row["urgent"] == true
      assert row["detail"] =~ "3 days to go"

      # On the day: "day_of" outranks "just_created", so the watcher speaks.
      today = details_row(build, ~D[2026-11-20])
      assert today["title"] == "Picnic has no place – it's today"
      assert today["urgent"] == true
    end

    # ONE ROW, NOT TWO. The watcher and the phase row answer the same question,
    # so the watcher carries the phase row's id and the desk's existing dedup
    # drops the double. Pausing the family uncovers the phase row again, which
    # is what keeps a pause from re-opening the hole this closed.
    test "the watcher and the phase row never both show" do
      build = %{
        title: "Picnic",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        start_time: "19:00"
      }

      rows = desk_rows(build, ~D[2026-11-20])
      assert Enum.count(rows, &(&1["id"] == "details")) == 1
    end

    # The whole point of the escalation: an urgent row is eligible to be the
    # desk's primary, and on the day of an event with no address nothing else
    # on the desk is worth tapping first.
    test "on the day it leads the desk" do
      build = %{
        title: "Picnic",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        start_time: "19:00"
      }

      assert details_row(build, ~D[2026-11-20])["primary"] == true
    end
  end

  describe "a virtual event has no weather" do
    test "it is never outdoors, whatever setting says" do
      refute Conditions.outdoors?(%{channel: "virtual", setting: "outdoor"})
      refute Conditions.outdoors?(%{channel: "virtual", setting: "mixed"})
    end

    test "a hybrid one still is — there is a room, and people are walking to it" do
      assert Conditions.outdoors?(%{channel: "hybrid", setting: "outdoor"})
    end

    test "nothing changed for an event that has not said" do
      assert Conditions.outdoors?(%{setting: "outdoor"})
      refute Conditions.outdoors?(%{setting: "indoor"})
    end
  end

  describe "the context split" do
    test "THAT it is online is public; the link is not" do
      assert "channel" in EventContext.declared_keys()
      assert "payment" in EventContext.declared_keys()
      refute "addressed_to" in EventContext.keys()
      assert "join_url" in EventContext.gated_keys()
      assert "join_locked" in EventContext.gated_keys()
    end

    test "an anonymous viewer of an open virtual event learns the shape and not the door" do
      build = %Build{
        id: nil,
        title: "Book club",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        guest_privacy: "open",
        channel: "virtual",
        join_url: "https://meet/abc",
        payment: "chip_in",
        payment_required: true
      }

      ctx = EventContext.for_build(build, nil)

      refute ctx == %{}, "for_build/2 rescued — fix the fixture, not the assertion"
      assert ctx["channel"] == "virtual"
      assert ctx["payment"] == "chip_in", "the RSVP draws the Chip in button off this, for every viewer"
      assert ctx["payment_required"] == true
      assert ctx["join_url"] == "", "an open event still does not publish the door key"
      assert ctx["join_locked"] == "rsvp", "and it says what they can do about it"
    end
  end
end
