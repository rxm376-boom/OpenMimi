defmodule Autogenesis.SeriesAwarenessTest do
  @moduledoc """
  THE MANAGER AND A SERIES THAT ENDS.

  SERIES-END gave a repeat the ability to stop — the `lifecycle_end` column,
  the clamp inside `Occurrence.next/2`, `ended?/2`, the RRULE `UNTIL` and a
  goodbye the sweeper pushes the morning after the last meeting. What it did
  NOT do was tell the manager, and standing DOWN on a finished series is not
  the same as knowing about the ending.

  Three things were wrong underneath that. `lifecycle_end` reached no watcher
  at all: `assemble/7` carried nothing about the end, so no rule could read
  one. `days_to_go` is nil once a series ends, so the desk phase fell to
  "always_on" — the phase for a page with no countdown to organise — and the
  desk of a run club that finished on purpose offered to blast everyone about
  how quiet it had gone. And `Care.due?/2` stood down the instant the last
  meeting passed, so even a concern computed on the desk could never be
  delivered, which is the exact failure the dated closing tail exists to stop.

  Nothing warned anybody either. The only word about an ending arrived the day
  AFTER the last one, which is late for the one thing a host would want to
  say in advance.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Care, EventBrief, Occurrence, Watchers}

  # A weekly Thursday run club that stops on Thursday 15 October 2026.
  defp series(overrides \\ %{}) do
    Map.merge(
      %{
        id: 1,
        title: "Run club",
        lifecycle: "recurring",
        lifecycle_param: "weekly:thu",
        lifecycle_end: "2026-10-15",
        next_date: nil,
        archetype: "series",
        cancelled_at: nil,
        rsvp_closed: false,
        rsvp_deadline: nil,
        inserted_at: ~U[2026-01-01 00:00:00Z]
      },
      overrides
    )
  end

  # The shape assemble/7 now produces, built from the real projections so the
  # test cannot drift from what the facts map actually carries.
  defp facts(build, today) do
    next = Occurrence.next(build, today)
    last = Occurrence.last_occurrence(build)

    %{
      lifecycle: build.lifecycle,
      archetype: "series",
      next_date: next,
      # `&&` yields FALSE, not nil, when there is no next occurrence - and the
      # real next_and_days/2 returns {nil, nil}. A fixture that is not the shape
      # it stands in for is the same defect class as a too-permissive stub.
      days_to_go: if(match?(%Date{}, next), do: Date.diff(next, today)),
      ends_on: Occurrence.ends_on(build),
      ended: Occurrence.ended?(build, today),
      last_date: last,
      final_round: match?(%Date{}, next) and next == last,
      round: 12,
      round_label: "Week",
      when_line: "It's Thursday at 6:30pm",
      details_line: "Bramley Park gates",
      counts: %{going: 9, responded: 11, maybe: 2},
      outcome: %{kind: "kept", line: "Ran its course – 12 weeks", met?: true}
    }
  end

  describe "the ending reaches the facts" do
    test "final_round turns over exactly once, on the run-up to the last meeting" do
      b = series()

      # Comparing the two projections beats counting forward: next/2 is
      # already clamped to the end, so an equal pair IS "this is the last".
      refute facts(b, ~D[2026-10-02]).final_round
      assert facts(b, ~D[2026-10-09]).final_round
      assert facts(b, ~D[2026-10-15]).final_round
      refute facts(b, ~D[2026-10-16]).final_round
    end

    test "an open-ended series never reports one" do
      b = series(%{lifecycle_end: nil})
      refute facts(b, ~D[2026-10-09]).final_round
      refute facts(b, ~D[2026-10-09]).ended
      assert facts(b, ~D[2026-10-09]).ends_on == nil
    end
  end

  describe "the heads-up before the last one" do
    test "fires on the run-up, in the host's voice, to the people coming" do
      b = series()
      today = ~D[2026-10-09]
      assert [c] = Watchers.last_round(facts(b, today), b, today)

      assert c.family == "hello"
      assert c.severity == :attention
      assert c.proposal.kind == :blast
      assert c.proposal.audience == "coming"
      assert c.proposal.voice == :host
      assert c.detail =~ "6 days to go"
      assert c.proposal.draft =~ "Run club"
    end

    test "the id carries the last date, so moving the end says it again" do
      b = series()
      assert [c] = Watchers.last_round(facts(b, ~D[2026-10-09]), b, ~D[2026-10-09])
      assert c.id == "last_round:2026-10-15"

      moved = series(%{lifecycle_end: "2026-10-22"})
      assert [m] = Watchers.last_round(facts(moved, ~D[2026-10-16]), moved, ~D[2026-10-16])
      assert m.id == "last_round:2026-10-22"
    end

    test "silent on a series that is not on its last, has no end, or is over" do
      b = series()
      assert Watchers.last_round(facts(b, ~D[2026-09-24]), b, ~D[2026-09-24]) == []
      assert Watchers.last_round(facts(b, ~D[2026-10-16]), b, ~D[2026-10-16]) == []

      open = series(%{lifecycle_end: nil})
      assert Watchers.last_round(facts(open, ~D[2026-10-09]), open, ~D[2026-10-09]) == []
    end

    test "it is not an act family — telling people a run is ending is speech" do
      # Same line the roundup sits behind: auto-send is for chasing an answer
      # the host already asked for, never for speaking in their name when
      # nothing is wrong.
      refute "hello" in Autogenesis.Manager.act_families()
    end
  end

  describe "the last word, once it is over" do
    test "a finished series finally gets one" do
      b = series()
      today = ~D[2026-10-16]
      f = facts(b, today)

      assert f.ended
      assert is_nil(f.days_to_go)

      c = Watchers.closing(f, b, today)
      assert c.id == "closing:2026-10-15"
      assert c.detail =~ "Ran its course"
      assert c.proposal.verb == "reuse_fork"
    end

    test "a series still running does not, and neither does one long finished" do
      b = series()
      assert Watchers.closing(facts(b, ~D[2026-10-09]), b, ~D[2026-10-09]) == nil
      assert Watchers.closing(facts(b, ~D[2026-10-25]), b, ~D[2026-10-25]) == nil
    end

    test "an open-ended recurring event is still excluded — its next one IS the wrap" do
      open = series(%{lifecycle_end: nil})
      assert Watchers.closing(%{days_to_go: -1, lifecycle: "recurring"}, open, ~D[2026-10-16]) == nil
    end

    test "the dated closing word is unchanged" do
      dated = %{id: 2, title: "Party", lifecycle: "dated", lifecycle_param: "2026-10-10", cancelled_at: nil}

      c =
        Watchers.closing(
          %{days_to_go: -1, outcome: %{met?: true, line: "12 came"}, counts: %{going: 12}},
          dated,
          ~D[2026-10-11]
        )

      assert c.id == "closing"
    end
  end

  describe "the desk" do
    test "a finished series is AFTER, not a page with nothing to watch" do
      b = series()
      assert EventBrief.phase(b, facts(b, ~D[2026-10-16]), 9, ~D[2026-10-16]) == "after"
    end

    test "cancelled still wins over ended" do
      b = series(%{cancelled_at: ~U[2026-10-01 00:00:00Z]})
      assert EventBrief.phase(b, facts(b, ~D[2026-10-16]), 9, ~D[2026-10-16]) == "cancelled"
    end

    test "an ongoing page is untouched" do
      b = %{id: 3, lifecycle: "ongoing", archetype: "log", cancelled_at: nil}
      assert EventBrief.phase(b, %{days_to_go: nil, archetype: "log"}, 2, ~D[2026-10-16]) == "always_on"
    end

    test "'after' does not suppress watchers the way 'always_on' did" do
      # The phase move is the whole fix: always_on filters every concern down
      # to four families, so the last word would have been computed and
      # thrown away one line later.
      c = %{id: "closing:x", family: "hello", severity: :attention}
      assert EventBrief.visible_for_phase([c], "after") == [c]
      assert EventBrief.visible_for_phase([%{c | family: "coverage"}], "always_on") == []
    end
  end

  describe "the manager keeps the same tail every other event gets" do
    test "Care.due? runs for the closing days after the last meeting, then stops" do
      b = series()
      assert Care.due?(b, ~D[2026-10-16])
      assert Care.due?(b, Date.add(~D[2026-10-15], Watchers.closing_days()))
      refute Care.due?(b, Date.add(~D[2026-10-15], Watchers.closing_days() + 1))
    end

    test "a cancelled series is still not due" do
      refute Care.due?(series(%{cancelled_at: ~U[2026-10-01 00:00:00Z]}), ~D[2026-10-16])
    end

    test "an open-ended recurring page is due forever" do
      assert Care.due?(series(%{lifecycle_end: nil}), ~D[2027-05-01])
    end
  end

  describe "the standing-down asymmetries" do
    test "a finished series stops taking answers" do
      # `Rsvps.open?/2` checked `cancelled_at` and not `ended?` — the clearest
      # place the two predicates were not siblings. A finished weekly went on
      # accepting answers to a night that will never happen.
      b = struct(Autogenesis.Sandbox.Build, series())
      refute Autogenesis.Rsvps.open?(b, ~D[2026-10-16])
      assert Autogenesis.Rsvps.open?(b, ~D[2026-10-09])
    end

    test "setting a last day is a change the guests are told about" do
      # ANNOUNCE has carried "ends_on" in its snapshot since SERIES-END, with
      # a comment saying a series that now stops in October changes what
      # somebody said yes to — and `changed_keys/2` never listed it, so it
      # bumped the .ics SEQUENCE and drafted nobody a sentence.
      was = %{"param" => "weekly:thu", "ends_on" => nil}
      now = %{"param" => "weekly:thu", "ends_on" => "2026-10-15"}
      assert "ending" in Autogenesis.Announce.changed_keys(was, now)
    end
  end
end
