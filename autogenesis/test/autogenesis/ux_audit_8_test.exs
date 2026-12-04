defmodule Autogenesis.UxAudit8Test do
  @moduledoc """
  UX-AUDIT-8 (Sep 20 2026) — the last week, the afterlife of a repeat, numbers
  that answer different questions under the same words, and the holes that
  leave a person with nothing.

  MIRRORED PAIRS wherever the finding allows one: the case the fix changes
  beside the case it must leave alone, so a fix that simply switched something
  on for everybody cannot pass.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{EventBrief, Occurrence, SetupFacts, Watchers}
  alias Autogenesis.Workers.LifecycleSweeper

  # ── H1: the event with no address, in the last week ────────────────────────

  defp dated(attrs \\ %{}) do
    Map.merge(%{id: 1, title: "Taco night", lifecycle: "dated", lifecycle_param: "2026-11-20"}, attrs)
  end

  defp setup_concerns(build, today) do
    facts = EventBrief.assemble(build, %{}, %{}, [], 3, today)
    Watchers.setup(facts, build, today)
  end

  describe "H1 · the setup watcher reaches a host who never opens the app" do
    test "fires inside the last week, and not before it" do
      build = dated(%{start_time: "19:00"})

      assert [] == setup_concerns(build, ~D[2026-11-01])
      assert [%{family: "setup"}] = setup_concerns(build, ~D[2026-11-17])
    end

    test "escalates once, attention to urgent, on one stable id" do
      build = dated(%{start_time: "19:00"})

      assert [%{severity: :attention, id: id}] = setup_concerns(build, ~D[2026-11-15])
      assert [%{severity: :urgent, id: ^id}] = setup_concerns(build, ~D[2026-11-19])

      # The same id across the window is what makes it two pushes and not
      # seven: `watch_fired` holds the severity and re-fires only on a worse
      # one. It is the DESK ROW's id, so the two never both show.
      assert id == "details"
    end

    test "it is the host's business, never a guest's" do
      assert [%{about: :hosts}] = setup_concerns(dated(%{start_time: "19:00"}), ~D[2026-11-19])
    end

    # THE PAIR. An event that HAS what it needs is silent, and so is one that
    # was never going to need it — `SetupFacts.wanted/1` asks a gathering for a
    # place and a decision for neither, which is what stops this becoming a
    # row that can never be resolved.
    test "silent on an event that has its place and time" do
      build = dated(%{start_time: "19:00", location: %{"name" => "The park"}})
      assert [] == setup_concerns(build, ~D[2026-11-19])
    end

    test "silent on a shape that is never asked for a place" do
      # Read `drive` until that shape was removed (UX-AUDIT-9, Sep 20 2026);
      # `decision` is the remaining shape nobody attends.
      assert [] == setup_concerns(dated(%{archetype: "decision", start_time: "19:00"}), ~D[2026-11-19])
    end

    test "silent on an event that has been called off" do
      build = dated(%{start_time: "19:00", cancelled_at: DateTime.utc_now()})
      assert [] == setup_concerns(build, ~D[2026-11-19])
    end

    # THE DEFECT THE FIRST CUT HAD, kept as a test because it is the shape of
    # mistake the moduledoc's "pure function FROM THE FACTS" exists to prevent.
    # `push_body/1` hands the watchers a synthetic build, and
    # `SetupFacts.missing/1` over an empty map answers "everything" — which is
    # the absence of information, not an event with nothing set.
    test "silent on a synthetic build with no setup facts in hand" do
      assert [] == Watchers.setup(%{days_to_go: 1}, %{}, ~D[2026-11-19])
    end
  end

  describe "H1 · and the countdown stops hiding it from the guest" do
    test "a d1 line says the address is not up yet" do
      assert LifecycleSweeper.place_suffix(dated(), "d1", true) =~ "hasn't posted the address"
    end

    # THE PAIR, three ways: an event WITH a place says the place, an event that
    # is never asked for one says nothing, and the lines that are not a
    # countdown to a day are left alone.
    test "an event with a place says the place" do
      suffix = LifecycleSweeper.place_suffix(dated(%{location: %{"name" => "The park"}}), "d1", true)

      assert suffix =~ "The park"
      refute suffix =~ "hasn't posted"
    end

    test "an online event is never told an address is missing" do
      assert "" == LifecycleSweeper.place_suffix(dated(%{channel: "virtual"}), "d1", true)
    end

    test "the wrap and the daily line are left alone" do
      assert "" == LifecycleSweeper.place_suffix(dated(), "wrap", true)
      assert "" == LifecycleSweeper.place_suffix(dated(), "daily", true)
    end
  end

  # ── H2: the afterlife of a repeating event ─────────────────────────────────

  # 2026-11-19 is a Thursday; the 20th is the Friday after it.
  @thu ~D[2026-11-19]
  @fri ~D[2026-11-20]

  defp weekly(attrs \\ %{}) do
    Map.merge(%{id: 2, title: "Run club", lifecycle: "recurring", lifecycle_param: "weekly:thu"}, attrs)
  end

  describe "H2 · a repeat is wrapped after every round" do
    test "the morning after a round, that round is due its wrap" do
      assert @thu == LifecycleSweeper.round_wrap_due(weekly(), @fri, MapSet.new())
    end

    test "not on the day itself, and not two days late" do
      assert nil == LifecycleSweeper.round_wrap_due(weekly(), @thu, MapSet.new())
      assert nil == LifecycleSweeper.round_wrap_due(weekly(), ~D[2026-11-21], MapSet.new())
    end

    test "once per round, and the next round earns its own" do
      fired = MapSet.new(["round_wrap:#{@thu}"])

      assert nil == LifecycleSweeper.round_wrap_due(weekly(), @fri, fired)
      assert ~D[2026-11-26] == LifecycleSweeper.round_wrap_due(weekly(), ~D[2026-11-27], fired)
    end

    # THE PAIR. A standup does not want a daily "add your files", which is the
    # same judgement `milestones_for/1` already makes about the countdown.
    test "a daily page is never wrapped" do
      refute LifecycleSweeper.round_wrap_cadence?("daily")
      assert nil == LifecycleSweeper.round_wrap_due(weekly(%{lifecycle_param: "daily"}), @fri, MapSet.new())
    end

    test "every cadence that earns a countdown earns a wrap" do
      for c <- ~w(weekly:thu biweekly:thu monthly:3 yearly:11-19) do
        assert LifecycleSweeper.round_wrap_cadence?(c), "#{c} should earn a wrap"
      end
    end

    # A finished series says goodbye ONCE, through `maybe_series_wrap/3`. The
    # two are mutually exclusive on `ended?/2`, so the last night is not
    # wrapped twice in two different registers on the same morning.
    test "a series that has run its course is left to its goodbye" do
      done = weekly(%{lifecycle_end: "2026-11-19"})

      assert Occurrence.ended?(done, @fri)
      assert nil == LifecycleSweeper.round_wrap_due(done, @fri, MapSet.new())
    end

    test "a cancelled series is not wrapped" do
      cancelled = weekly(%{cancelled_at: DateTime.utc_now()})
      assert nil == LifecycleSweeper.round_wrap_due(cancelled, @fri, MapSet.new())
    end

    # `Archetype.afterwards/1` gives `series` the value `:files`, with a note
    # explaining why a book club is asked for its notes and not its
    # photographs. That answer was only ever read by the wrap line, and a
    # repeating event never earned a wrap — so the one archetype the table was
    # extended for was the one that could never reach it.
    test "the wrap's words carry the round's own noun" do
      line =
        Autogenesis.Words.text(weekly(), "arc.round_wrap", %{
          "title" => "Run club",
          "round_label" => "week"
        })

      assert line =~ "this week of Run club"
    end
  end

  # ── M1: one population behind one noun ─────────────────────────────────────

  describe "M1 · the count, the list and the nudge" do
    test "the desk row hands the sheet its own number" do
      build = %{
        title: "Potluck",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        start_time: "18:00",
        location: %{"name" => "Hall"}
      }

      facts = EventBrief.assemble(build, %{"screens" => %{}}, %{}, [%{status: "going", plus_ones: 0}], 5, ~D[2026-11-19])
      desk = EventBrief.desk_from(build, facts, 5, nil, nil, ~D[2026-11-19])
      chase = Enum.find(desk["rows"], &(&1["id"] == "chase"))

      # Without this the Nudge sheet recomputed the reach from the RSVP payload
      # and a row reading "4 haven't answered" opened a sheet whose button said
      # something else.
      assert chase["action"]["count"] == facts.not_responded
      assert chase["title"] =~ "#{facts.not_responded} haven't answered"
    end
  end

  # ── M3: the host and their party are in none of the numbers ────────────────

  defp gathering do
    %{
      title: "Potluck",
      lifecycle: "dated",
      lifecycle_param: "2026-11-20",
      start_time: "18:00",
      location: %{"name" => "Hall"},
      capacity: 12
    }
  end

  defp desk_for(build, viewer_answered, today \\ ~D[2026-11-19]) do
    rows = [%{status: "going", plus_ones: 0}, %{status: "going", plus_ones: 0}]

    facts =
      build
      |> EventBrief.assemble(%{"screens" => %{}}, %{}, rows, 5, today)
      |> Map.put(:viewer_answered, viewer_answered)

    EventBrief.desk_from(build, facts, 5, nil, nil, today)
  end

  describe "M3 · the host's own answer" do
    # A HOST IS NOT A GUEST WHO OWES AN ANSWER (owner, Oct 2 2026; walk
    # Journey 15): no "Are you coming?" in Needs you – the number beside it
    # says what it is not counting, and its list is where a host takes a seat.
    test "a host who has not answered is not asked, and the number says so" do
      refute Enum.any?(desk_for(gathering(), false)["rows"], &(&1["id"] == "host_rsvp"))
      head = Enum.find(desk_for(gathering(), false)["rows"], &(&1["id"] == "headcount"))
      assert head["detail"] =~ "answer on the list to count yourself"
    end

    # THE PAIR, and the reason this is per-VIEWER rather than per
    # `hosts_unanswered`: a co-host who HAS answered must not be asked because
    # the owner has not.
    test "a host who has answered is not asked" do
      refute Enum.any?(desk_for(gathering(), true)["rows"], &(&1["id"] == "host_rsvp"))
    end

    test "nobody is asked where the brief has no viewer at all" do
      refute Enum.any?(desk_for(gathering(), nil)["rows"], &(&1["id"] == "host_rsvp"))
    end

    test "the headcount says what it is not counting" do
      head = Enum.find(desk_for(gathering(), false)["rows"], &(&1["id"] == "headcount"))

      assert head["detail"] =~ "not counting you"
      assert head["detail"] =~ "Capacity 12"
    end

    test "and says nothing extra once they have answered" do
      head = Enum.find(desk_for(gathering(), true)["rows"], &(&1["id"] == "headcount"))

      assert head["detail"] == "Capacity 12"
    end
  end

  # ── the reader all of the above leans on ───────────────────────────────────

  describe "SetupFacts.missing/1 is the one reader" do
    test "returns only what this event is NOT optional about" do
      missing = SetupFacts.missing(%{lifecycle: "dated", lifecycle_param: "2026-11-20"})

      assert "place" in missing
      assert "time" in missing

      # Cost, capacity and audience carry `optional` and are never chased —
      # which is why escalating the row needed no new distinction.
      refute "cost" in missing
      refute "capacity" in missing
      refute "audience" in missing
    end
  end
end
