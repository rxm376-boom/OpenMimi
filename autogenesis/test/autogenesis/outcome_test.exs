defmodule Autogenesis.OutcomeTest do
  @moduledoc """
  SKELETON §6: what DONE looks like, and how far off it is.

  The rule this file exists to hold: every kind must be readable from facts
  the PLATFORM already owns. An outcome the page has to cooperate with would
  be declared wrong, or not at all, on most events — and then "on track"
  would go back to meaning "no watcher is complaining", which is the thing
  this replaces. Pure — no DB.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Outcome, Watchers}

  describe "the vocabulary and its defaults" do
    test "every shape implies an outcome, and every kind has a label" do
      for a <- Autogenesis.Archetype.all() do
        kind = Outcome.default_for(a)
        assert kind in Outcome.kinds(), "#{a} defaults to #{inspect(kind)}"
        assert is_binary(Outcome.label(kind))
        assert is_binary(Outcome.question(kind))
      end
    end

    # WALK-LOG journey 3: the hello showed "Everyone has answered, knows where
    # to go…" as a bare sentence, which a host reads as a report on the event.
    test "every kind's outcome is said as an aim, never as a fact about the event" do
      for kind <- Outcome.kinds() do
        q = Outcome.question(kind)
        assert q =~ ~r/^(Ready means|The aim is) /, "#{kind}: #{q}"
      end
    end

    test "a declared kind beats the shape's default" do
      assert Outcome.kind_for(%{archetype: "gathering", outcome_kind: nil}) == "ready"
      assert Outcome.kind_for(%{archetype: "gathering", outcome_kind: "headcount"}) == "headcount"
      # A DECLARED KIND IS ALL THERE IS FOR MONEY NOW. `drive` was the shape
      # whose default was "amount", and it went on Sep 20 2026 (UX-AUDIT-9) —
      # which is exactly what this line being the declared half proves: the
      # kind was never tied to the shape, only defaulted from it, so removing
      # the shape cost the capability nothing.
      assert Outcome.kind_for(%{archetype: "gathering", outcome_kind: "amount"}) == "amount"
      assert Outcome.kind_for(%{archetype: "drive", outcome_kind: nil}) == nil
    end

    test "a build with neither has no outcome at all" do
      assert Outcome.kind_for(%{archetype: nil, lifecycle: nil}) == nil
      assert Outcome.progress(%{archetype: nil, lifecycle: nil}, %{}) == nil
    end
  end

  describe "ready — the answer for an event that is just waiting for the day" do
    defp ready(facts, build \\ %{}) do
      Outcome.progress(Map.merge(%{archetype: "gathering", location: "Sam's"}, build), facts)
    end

    test "counts the three things that actually make an event ready" do
      r = ready(%{counts: %{responded: 4}, not_responded: 0, when_line: "Saturday", unclaimed: []})
      assert r.line == "Ready"
      assert r.met?
      assert r.at == 3 and r.of == 3
    end

    test "names the one thing left when there is only one" do
      r = ready(%{counts: %{responded: 4}, not_responded: 2, when_line: "Saturday", unclaimed: []})
      assert r.line == "Nearly there – some people haven't answered"
      refute r.met?
    end

    test "an event nobody has answered is not ready for having no unanswered guests" do
      r = ready(%{counts: %{responded: 0}, not_responded: 0, when_line: "Saturday", unclaimed: []})
      refute r.met?
    end

    test "missing details count against it" do
      r = ready(%{counts: %{responded: 4}, not_responded: 0, unclaimed: []}, %{location: nil})
      refute r.met?
      assert r.line =~ "the details aren't set"
    end
  end

  describe "headcount — straight off the RSVP" do
    test "reads against the declared target" do
      r = Outcome.progress(%{archetype: "gathering", outcome_kind: "headcount", outcome_target: "20"}, %{counts: %{going: 12}})
      assert r.line == "12 of 20 coming"
      assert r.pct == 60
      refute r.met?
    end

    test "falls back to the capacity when no target is declared" do
      r = Outcome.progress(%{archetype: "gathering", outcome_kind: "headcount", capacity: 10}, %{counts: %{going: 10}})
      assert r.line == "10 of 10 coming"
      assert r.met?
    end

    test "says something sensible with no target at all" do
      r = Outcome.progress(%{archetype: "gathering", outcome_kind: "headcount"}, %{counts: %{going: 0}})
      assert r.line == "Nobody's answered yet"
    end
  end

  describe "amount — the page's own headline number" do
    test "reads the leading number out of the pulse and measures it" do
      r = Outcome.progress(%{archetype: "gathering", outcome_kind: "amount", outcome_target: "500"}, %{pulse: "£320 of £500 raised"})
      assert r.at == 320
      assert r.of == 500
      assert r.line == "£320 of £500 raised · 64% of the way"
      refute r.met?
    end

    test "handles thousands separators and a met target" do
      r = Outcome.progress(%{archetype: "gathering", outcome_kind: "amount", outcome_target: "1000"}, %{pulse: "1,200 signups"})
      assert r.at == 1200
      assert r.met?
    end

    test "degrades to the pulse alone, then to a plain sentence" do
      assert Outcome.progress(%{archetype: "gathering", outcome_kind: "amount"}, %{pulse: "47 tickets"}).line == "47 tickets"
      assert Outcome.progress(%{archetype: "gathering", outcome_kind: "amount", outcome_target: "500"}, %{}).line =~ "nothing counted yet"
      assert Outcome.progress(%{archetype: "gathering", outcome_kind: "amount"}, %{}).line =~ "No number"
    end
  end

  describe "decided and kept" do
    test "a decision is settled once the lifecycle leaves tbd" do
      assert Outcome.progress(%{archetype: "decision", lifecycle: "tbd"}, %{}).met? == false
      assert Outcome.progress(%{archetype: "decision", lifecycle: "dated"}, %{}).line == "Settled"
    end

    test "an unsettled decision reports the leader, and a tie as a tie" do
      leader = %{id: "a", label: "Piranesi", count: 5}
      r = Outcome.progress(%{archetype: "decision", lifecycle: "tbd"}, %{polls: [%{leader: leader, tie?: false, total: 5}]})
      assert r.line =~ "Piranesi is ahead"

      t = Outcome.progress(%{archetype: "decision", lifecycle: "tbd"}, %{polls: [%{leader: leader, tie?: true, total: 10}]})
      assert t.line =~ "level"
    end

    # COMPONENT-CONTRACT-PLAN §3b: several votes on one event. The decision
    # is read off the vote that settles the place, not whichever came first.
    test "with several votes, the place vote is the decision" do
      film = %{leader: %{id: "f", label: "Alien", count: 9}, tie?: false, total: 9, settles: nil}
      place = %{leader: %{id: "p", label: "The Anchor", count: 3}, tie?: false, total: 3, settles: :place}

      r = Outcome.progress(%{archetype: "decision", lifecycle: "tbd"}, %{polls: [film, place]})
      assert r.line =~ "The Anchor is ahead"

      # With no place vote, the vote people are actually voting in.
      quiet = %{leader: nil, tie?: false, total: 0, settles: nil}
      r = Outcome.progress(%{archetype: "decision", lifecycle: "tbd"}, %{polls: [quiet, film]})
      assert r.line =~ "Alien is ahead"
    end

    test "kept is about silence, which is the only failure a series has" do
      assert Outcome.progress(%{archetype: "series"}, %{quiet_days: 2, round: 4, round_label: "Meeting"}).line == "Meeting 4 · still going"
      r = Outcome.progress(%{archetype: "log"}, %{quiet_days: 30})
      assert r.line == "Quiet for 30 days"
      refute r.met?
    end
  end

  describe "the desk headline" do
    test "says where the event stands instead of \"On track\" when nothing is wrong" do
      outcome = %{kind: "amount", line: "£320 of £500 raised · 64% of the way", at: 320, of: 500, pct: 64, met?: false}
      assert Watchers.headline([], 0, outcome) == "£320 of £500 raised · 64% of the way"
    end

    test "but never buries something that needs doing" do
      outcome = %{kind: "amount", line: "£320 of £500", at: 320, of: 500, pct: 64, met?: false}
      assert Watchers.headline([], 2, outcome) == "2 things to sort"
    end

    test "and falls back cleanly with no outcome" do
      assert Watchers.headline([], 0, nil) == "On track"
      assert Watchers.headline([], 0, %{line: ""}) == "On track"
    end
  end

  describe "met? is a real boolean" do
    # `target && going >= target` was nil, not false, when no target is
    # declared. Falsy either way in Elixir, so nothing misbehaved — but this
    # map is serialised to the client under "outcome", where nil arrives as
    # null and a boolean was promised. PHASE-PLAN §4's rule one layer up: an
    # answer of "no" is not the same value as no answer.
    defp met(build, facts) do
      Outcome.progress(Map.put(build, :lifecycle, "dated"), facts).met?
    end

    test "headcount, with and without a target" do
      counts = %{counts: %{going: 3, responded: 3}}
      base = %{archetype: "gathering", outcome_kind: "headcount"}

      assert met(base, counts) === false
      assert met(Map.put(base, :outcome_target, 2), counts) === true
      assert met(Map.put(base, :outcome_target, 9), counts) === false
    end

    test "amount, with and without a target or a number to read" do
      base = %{archetype: "gathering", outcome_kind: "amount"}

      assert met(base, %{pulse: "£320 raised"}) === false
      assert met(Map.put(base, :outcome_target, 300), %{pulse: "£320 raised"}) === true
      assert met(Map.put(base, :outcome_target, 500), %{pulse: nil}) === false
    end

    test "and every other kind was already honest" do
      for {kind, facts} <- [
            {"ready", %{counts: %{responded: 2}, unclaimed: []}},
            {"decided", %{}},
            {"kept", %{}}
          ] do
        assert is_boolean(met(%{archetype: "gathering", outcome_kind: kind}, facts)),
               "#{kind} returned a non-boolean met?"
      end
    end
  end
  # THE FLOOR (Sep 2026) — the number below which the event is off. Rides in
  # progress/2's one map so the sweeper, the watcher, the brief and the page
  # cannot each work out a different answer.
  describe "the floor" do
    defp fb(attrs),
      do:
        Map.merge(
          %{outcome_kind: nil, outcome_target: nil, outcome_floor: nil, rsvp_deadline: nil,
            lifecycle: nil, lifecycle_param: nil, archetype: "gathering", cost_currency: nil},
          attrs
        )

    test "short? on the two kinds that carry a number" do
      head = fb(%{outcome_kind: "headcount", outcome_floor: "10"})
      assert %{at: 7, floor: 10, short?: true} = Outcome.progress(head, %{counts: %{going: 7}})
      assert %{short?: false} = Outcome.progress(head, %{counts: %{going: 10}})

      amt = fb(%{outcome_kind: "amount", archetype: "gathering", outcome_floor: "800", cost_currency: "GBP"})
      assert %{at: 640, floor: 800, short?: true} = Outcome.progress(amt, %{amount_at: 640})
      assert %{short?: false} = Outcome.progress(amt, %{amount_at: 800})
    end

    # A floor typed onto a kind with no number is IGNORED, not obeyed — the
    # safe direction for a field whose job is calling things off.
    test "the numberless kinds ignore a floor" do
      for {kind, arch} <- [{"decided", "decision"}, {"kept", "series"}, {"ready", "gathering"}] do
        out = Outcome.progress(fb(%{outcome_kind: kind, outcome_floor: "5", archetype: arch}), %{})
        assert out.floor == nil, kind
        assert out.short? == false, kind
      end
    end

    test "no floor is the norm and is never short" do
      out = Outcome.progress(fb(%{outcome_kind: "headcount"}), %{counts: %{going: 0}})
      assert out.floor == nil and out.short? == false
    end

    test "floor_phrase carries the units the kind implies" do
      assert Outcome.floor_phrase(fb(%{outcome_kind: "headcount", outcome_floor: "10"})) == "10 people"
      assert Outcome.floor_phrase(fb(%{outcome_kind: "headcount", outcome_floor: "1"})) == "1 person"
      assert Outcome.floor_phrase(fb(%{outcome_kind: "amount", archetype: "gathering", outcome_floor: "800", cost_currency: "GBP"})) == "£800"
      assert Outcome.floor_phrase(fb(%{outcome_kind: "headcount"})) == nil
    end

    test "gap_phrase says what is still needed, in the same units" do
      assert Outcome.gap_phrase(fb(%{outcome_kind: "headcount", outcome_floor: "10"}), %{counts: %{going: 7}}) == "3 more people"
      assert Outcome.gap_phrase(fb(%{outcome_kind: "headcount", outcome_floor: "10"}), %{counts: %{going: 9}}) == "1 more person"
      assert Outcome.gap_phrase(fb(%{outcome_kind: "headcount", outcome_floor: "10"}), %{counts: %{going: 12}}) == nil
    end

    # ONE deadline, already on the row: an event with guests answers by
    # rsvp_deadline. (A drive carried its own ISO deadline in lifecycle_param
    # until that shape went — UX-AUDIT-9, Sep 20 2026.) The TARGET is kept
    # separately in outcome_target, and the one incoherent pair that fails
    # LOUD rather than being ignored is a floor above it: that would cancel
    # an event that reached what the host was aiming for.
    test "a floor above the target is refused" do
      err = fn attrs ->
        %Autogenesis.Sandbox.Build{}
        |> Autogenesis.Sandbox.Build.details_changeset(attrs)
        |> Map.get(:errors)
        |> Keyword.get(:outcome_floor)
      end

      assert err.(%{"outcome_floor" => "6", "outcome_target" => "12"}) == nil
      assert err.(%{"outcome_floor" => "12", "outcome_target" => "12"}) == nil
      assert err.(%{"outcome_floor" => "800"}) == nil
      assert err.(%{"outcome_floor" => "£800", "outcome_target" => "£2000"}) == nil

      assert {msg, _} = err.(%{"outcome_floor" => "20", "outcome_target" => "12"})
      assert msg =~ "cannot be higher than the target"
    end

    test "decide_by is the RSVP deadline, and nothing else is one" do
      assert Outcome.decide_by(fb(%{rsvp_deadline: "2026-10-02"})) == ~D[2026-10-02]
      assert Outcome.decide_by(fb(%{})) == nil

      # A second arm read a `goal`'s own ISO deadline out of lifecycle_param,
      # and went with the shape (UX-AUDIT-9, Sep 20 2026). A row still
      # carrying one is judged by the RSVP deadline like every other event,
      # which for this fixture is none.
      assert Outcome.decide_by(fb(%{lifecycle: "goal", lifecycle_param: "2026-11-20"})) == nil
    end
  end

end
