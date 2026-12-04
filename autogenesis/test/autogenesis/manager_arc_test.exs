defmodule Autogenesis.ManagerArcTest do
  @moduledoc """
  The manager's arc: a first word and a last word, and the reach that makes
  them possible.

  THE BUG UNDERNEATH. `Care.sweep/2` — the watchers, the autonomous acting,
  the daily digest — had two callers: the undated pass (decision/drive only)
  and `refresh_conditions/2`, gated by `Conditions.in_window?/2`. That
  predicate answers "is the date close enough to forecast", and it was
  answering "does the manager run" as well. A dated event more than seven
  days out therefore had no manager at all, and `Watchers.quiet_since/3` was
  written for fourteen days it could never see.

  Everything here is pure — no DB.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Care, EventBrief, Manager, Watchers}

  @today ~D[2026-09-04]

  defp build(overrides \\ %{}) do
    Map.merge(
      %{
        id: 1,
        title: "Sunday Roast",
        lifecycle: "dated",
        lifecycle_param: "2026-10-18",
        archetype: "gathering",
        inserted_at: DateTime.new!(@today, ~T[09:00:00], "Etc/UTC")
      },
      overrides
    )
  end

  defp aged(days), do: DateTime.new!(Date.add(@today, -days), ~T[09:00:00], "Etc/UTC")

  defp hello(facts, build \\ nil), do: Watchers.hello(facts, build || build(), @today)
  defp closing(facts, build \\ nil), do: Watchers.closing(facts, build || build(), @today)

  # ── the reach ──────────────────────────────────────────────────────────────

  describe "Care.due?/2 — whether the manager runs at all" do
    test "a dated event far out is due, which is the whole fix" do
      # This is the regression. Before the split this build got no sweep: no
      # digest, no acting, no watchers, for six of the seven weeks it existed.
      assert Care.due?(build(%{lifecycle_param: "2026-10-18"}), @today)
    end

    test "is due through the run-up and on the day" do
      for date <- ["2026-09-11", "2026-09-05", "2026-09-04"] do
        assert Care.due?(build(%{lifecycle_param: date}), @today), "expected #{date} to be due"
      end
    end

    test "keeps talking for a few days after, then stops for good" do
      last = Date.add(@today, -Watchers.closing_days())
      past = Date.add(@today, -(Watchers.closing_days() + 1))

      assert Care.due?(build(%{lifecycle_param: Date.to_iso8601(last)}), @today)
      refute Care.due?(build(%{lifecycle_param: Date.to_iso8601(past)}), @today)
    end

    test "an event with no date is always due — the undated pass owns it" do
      assert Care.due?(build(%{lifecycle: "ongoing", lifecycle_param: nil}), @today)
    end

    test "the tail agrees with the closing watcher's own window" do
      # If Care stopped sweeping before `closing/3` stopped firing, the last
      # word would be computed and never delivered. One number, one owner.
      assert Watchers.closing_days() > 0
      day_after = Date.add(@today, -1)
      assert Care.due?(build(%{lifecycle_param: Date.to_iso8601(day_after)}), @today)
      assert closing(%{days_to_go: -1, counts: %{going: 9}})
    end
  end

  # ── the first word ─────────────────────────────────────────────────────────

  describe "hello/3" do
    test "speaks on a new event, and says what it is aiming at" do
      c = hello(%{days_to_go: 44})

      assert c.id == "hello"
      assert c.family == "hello"
      # Must clear :info, or Care.sweep never puts it in the digest.
      assert Watchers.rank(c.severity) >= 1
      assert c.about == :hosts
      assert c.title =~ "ready on the day"
      assert c.detail =~ "Ready means everyone has answered"
    end

    test "the title stands alone as a sentence, naming the event" do
      # Care.sweep delivers the TITLE only. It once read "I'll be watching
      # for: kept going" — a chip label spliced into a sentence.
      series = build(%{title: "Band Practice", lifecycle: "recurring", archetype: "series", outcome_kind: "kept"})
      c = hello(%{days_to_go: nil}, series)

      assert c.title == "I'll help keep Band Practice going – and tell you if it goes quiet"
      refute c.title =~ "watching for:"
      assert c.detail =~ "as things come up"
      refute c.detail =~ "as it gets closer"

      for kind <- ["ready", "headcount", "amount", "decided", "kept", nil] do
        t = hello(%{days_to_go: 44}, build(%{outcome_kind: kind})).title
        assert t =~ "Sunday Roast", "#{inspect(kind)} dropped the name: #{t}"
      end

      assert hello(%{days_to_go: 44}, build(%{title: "  "})).title =~ "this event"
    end

    test "names the trust model up front, because nothing else does" do
      assert hello(%{days_to_go: 44}).detail =~ "unless you hand me the job"
    end

    test "carries no action — the desk's own share row is the thing to do" do
      assert hello(%{days_to_go: 44}).proposal.kind == :none
    end

    test "mentions the forecast only when there is a sky involved" do
      outdoor = build(%{setting: "outdoor"})
      indoor = build(%{setting: "indoor"})

      assert hello(%{days_to_go: 44}, outdoor).detail =~ "forecast"
      refute hello(%{days_to_go: 44}, indoor).detail =~ "forecast"
    end

    test "speaks in the event's own terms, not one generic sentence" do
      poll = build(%{archetype: "decision", outcome_kind: "decided"})
      # A fundraiser: a gathering that DECLARES an amount outcome, which is
      # what one is since `drive` was removed (UX-AUDIT-9, Sep 20 2026). The
      # hello reads the OUTCOME, not the shape, which is why it needed no
      # change of its own.
      fund = build(%{archetype: "gathering", outcome_kind: "amount"})

      assert hello(%{days_to_go: nil}, poll).detail =~ "The aim is the group settling it"
      assert hello(%{days_to_go: nil}, fund).detail =~ "The aim is the total getting where it needs to be"
    end

    test "is a FIRST word — it stops once the event is no longer new" do
      old = build(%{inserted_at: aged(30)})
      refute hello(%{days_to_go: 44}, old)
    end

    test "never arrives after the event has already happened" do
      refute hello(%{days_to_go: -1})
    end

    test "survives a build with no timestamp rather than raising" do
      refute hello(%{days_to_go: 44}, build(%{inserted_at: nil}))
    end
  end

  # ── the last word ──────────────────────────────────────────────────────────

  describe "closing/3" do
    test "says how it went, with the outcome reading and who came" do
      c =
        closing(%{
          days_to_go: -1,
          counts: %{going: 12},
          outcome: %{line: "Ready", kind: "ready", met?: true}
        })

      assert c.id == "closing"
      assert c.title == "How Sunday Roast went"
      # "Ready." leading the morning after read like a status (walk, Journey 15).
      refute c.detail =~ "Ready."
      assert c.detail =~ "12 said they were coming"
      assert c.detail =~ "Run it again"
    end

    test "a kept door says who came, and who said yes and didn't" do
      c = closing(%{days_to_go: -1, counts: %{going: 3}, came: 4, no_shows: 1, outcome: nil})
      assert c.detail =~ "4 came · 1 said yes but didn't come."
    end

    test "a number is a record worth keeping, met or not" do
      c =
        closing(%{
          days_to_go: -1,
          counts: %{going: 40},
          outcome: %{line: "£420 of £500 · 84% of the way", kind: "amount", met?: false}
        })

      assert c.detail =~ "£420 of £500"
    end

    test "but it does not recite an unfinished checklist at an event that is over" do
      # "1 of 3 ready" the morning after is a nag about something nobody can
      # do anything about any more.
      c =
        closing(%{
          days_to_go: -1,
          counts: %{going: 5},
          outcome: %{line: "1 of 3 ready", kind: "ready", met?: false}
        })

      refute c.detail =~ "1 of 3"
      assert c.detail =~ "5 said they were coming"
    end

    # WALK-LOG journey 6: the morning after a night whose door counted who
    # walked in, the wrap still said how many had said yes.
    test "says who came when the door counted them" do
      c = closing(%{days_to_go: -1, counts: %{going: 6}, came: 7, outcome: %{line: "Ready", kind: "ready", met?: true}})
      assert c.detail =~ "7 came."
      refute c.detail =~ "said they were coming"
    end

    test "does not speak before the event" do
      refute closing(%{days_to_go: 0, counts: %{going: 12}})
      refute closing(%{days_to_go: 3, counts: %{going: 12}})
    end

    test "stops once it would have lost track rather than kept it" do
      assert closing(%{days_to_go: -Watchers.closing_days(), counts: %{going: 2}})
      refute closing(%{days_to_go: -(Watchers.closing_days() + 1), counts: %{going: 2}})
    end

    test "never fires on a recurring page — the next occurrence is the wrap" do
      weekly = build(%{lifecycle: "recurring", lifecycle_param: "weekly"})
      refute closing(%{days_to_go: -1, counts: %{going: 6}}, weekly)
    end

    test "still says something when there is no outcome reading to give" do
      c = closing(%{days_to_go: -1, counts: %{going: 0}})
      assert is_binary(c.detail) and c.detail != ""
    end

    test "carries a button, not just words" do
      assert closing(%{days_to_go: -1, counts: %{going: 3}}).proposal.verb == "reuse_fork"
    end
  end

  describe "the reuse verb" do
    test "exists, is labelled for a host, and can never run by itself" do
      assert "reuse_fork" in Manager.verbs()
      assert Manager.label("reuse_fork") == "Run it again"

      refute Manager.auto_eligible?("reuse_fork"),
             "making a new event is a host's decision even when Mimi has everything else"
    end

    test "is the owner's alone, even on a co-host's desk" do
      # `manager_act` gates on host?/2 and `fork_event` on owner?/2, and both
      # reach Reuse.fork/3 — so without this the desk row was a way around
      # the owner check the channel states outright.
      assert Manager.owner_only?("reuse_fork")

      # THE FLOOR: `call_off` left it on Sep 16 2026 (owner ruling). Calling an
      # event off destroys nothing and can be put back on, and any host may do
      # it from Settings too – so a co-host's desk row may as well.
      refute Manager.owner_only?("call_off")

      for v <- Manager.verbs() -- ["reuse_fork"] do
        refute Manager.owner_only?(v), "#{v} became owner-only by accident"
      end
    end

    test "and the family it hangs off is not one Mimi can be handed" do
      # Two locks: the verb is not auto-eligible, and "hello" is not an act
      # family, so `Manager.acts?/2` is false for it whatever the switches say.
      refute "hello" in Manager.act_families()
      refute Manager.acts?(%{"act" => %{"on" => true, "hello" => true}}, "hello")
    end
  end

  # ── delivery ───────────────────────────────────────────────────────────────

  describe "the desk actually shows it" do
    defp desk(build, facts), do: EventBrief.desk_from(build, facts, 1, nil, nil, @today)

    test "the first word survives the just_created filter" do
      # `just_created` and `always_on` strip every concern that is not a shape
      # proposal. The hello lands on exactly those pages, so without this it
      # would be computed and never rendered.
      d = desk(build(), %{days_to_go: 44, counts: %{responded: 0, going: 0}})

      assert d["phase"] == "just_created"
      assert Enum.any?(d["concerns"], &(&1["id"] == "hello")),
             "the manager's first word was filtered out of the phase it exists for"
    end

    test "the desk and the digest apply the SAME rule" do
      # `Care.sweep/2` used to skip this filter entirely, which only stayed
      # invisible while the two saw the same events. They no longer do.
      c = fn family -> %{id: family, family: family, severity: :attention} end
      all = [c.("hello"), c.("shape"), c.("weather"), c.("asks")]

      for quiet <- ["just_created", "always_on"] do
        kept = EventBrief.visible_for_phase(all, quiet) |> Enum.map(& &1.family)
        assert kept == ["hello", "shape"], "#{quiet} let through #{inspect(kept)}"
      end

      for loud <- ["closing_in", "day_of", "deciding", "driving"] do
        assert length(EventBrief.visible_for_phase(all, loud)) == 4
      end

      # Once it's over, the page's tidies are no job (walk, Journey 14).
      assert EventBrief.visible_for_phase(all, "after") |> Enum.map(& &1.family) == ["hello", "weather", "asks"]
    end

    test "the first word is not a thing to sort" do
      # `concern_row/2` marks any concern at :attention or above urgent, and
      # urgent means three things at once: leads the desk, takes the primary
      # slot, counts toward the badge. Applied to the arc, that turned a
      # brand new event's honest "1 thing to sort" (send the link) into "2".
      #
      # So the invariant is NOT that the badge is zero — `just_created_rows`
      # marks the share row urgent on purpose, and a new event really does
      # have one job. It is that the hello never JOINS that set.
      d = desk(build(), %{days_to_go: 44, counts: %{responded: 0, going: 0}})

      urgent = d["rows"] |> Enum.filter(&(&1["urgent"] == true)) |> Enum.map(& &1["id"])

      assert urgent == ["share"], "saying hello is not a job for the host"
      assert d["badge"] == 1
      assert d["headline"] == "1 thing to sort"

      hello = Enum.find(d["rows"], &(&1["id"] == "hello"))
      assert hello, "the first word should still be on the desk"
      assert hello["urgent"] == false
      refute hello["primary"] == true
    end

    test "and it never leads — the phase's own rows come first" do
      d = desk(build(), %{days_to_go: 44, counts: %{responded: 0, going: 0}})
      ids = Enum.map(d["rows"], & &1["id"])

      assert hd(ids) == "share", "the thing to DO leads; the thing Mimi says follows"
      assert List.last(ids) == "hello"
    end

    test "the last word's button asks before it makes an event" do
      # Two doors into one Reuse.fork/3 — this row and the event details
      # sheet's "Run it again". The confirm's words ride on the row so the
      # two cannot describe the same operation differently.
      d =
        desk(build(%{lifecycle_param: "2026-09-03"}), %{
          days_to_go: -1,
          counts: %{responded: 6, going: 6}
        })

      action = Enum.find(d["wrap"], &(&1["id"] == "closing"))["action"]

      assert action["verb"] == "reuse_fork"
      assert action["owner_only"] == true
      assert action["confirm"]["title"] == "Run it again?"
      assert action["confirm"]["ok"] == "Make a copy"
    end

    test "every other verb still runs on the tap" do
      for v <- Manager.verbs() -- ["reuse_fork"] do
        refute Manager.confirm(v), "#{v} grew a confirm nobody asked for"
      end
    end

    test "the last word is Done's, not a thing that needs you" do
      # Owner, Sep 29 2026: how it went lives under Done with its Run it
      # again – never in Needs you, so never on the home.
      d =
        desk(build(%{lifecycle_param: "2026-09-03"}), %{
          days_to_go: -1,
          counts: %{responded: 6, going: 6}
        })

      assert d["phase"] == "after"
      assert hd(d["rows"])["id"] == "thanks"
      refute "closing" in Enum.map(d["rows"], & &1["id"])
      assert [%{"id" => "closing", "urgent" => false}] = d["wrap"]
    end

    test "and the quiet is still quiet — nothing else got let through with it" do
      d = desk(build(), %{days_to_go: 44, counts: %{responded: 0, going: 0}})
      families = d["concerns"] |> Enum.map(& &1["family"]) |> Enum.uniq()

      assert Enum.all?(families, &(&1 in ["hello", "shape"])),
             "just_created should still suppress the condition watchers"
    end
  end
end
