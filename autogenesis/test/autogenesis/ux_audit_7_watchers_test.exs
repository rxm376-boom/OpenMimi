defmodule Autogenesis.UxAudit7WatchersTest do
  @moduledoc """
  The desk row UX-AUDIT-7 added, as a PURE function over facts – no database,
  because that is what a watcher is.

  TWO OTHER ROWS WERE TESTED HERE AND ARE GONE (owner, Sep 19 2026):
  `unseen_change/3` and `drifted_regulars/3` both named guests to a host on the
  strength of what they had done with a MESSAGE – opened it, or not. SEND-PLAN
  §1 rules that out, scoped: what a guest ANSWERED still reaches the host,
  what they did with a message never does. See the note in `watchers.ex`.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Watchers

  @today ~D[2026-09-10]

  defp facts(over \\ %{}), do: Map.merge(%{title: "Supper Club", days_to_go: 3}, over)

  defp broken(faults), do: Watchers.render_broken(facts(%{render_faults: faults}), %{}, @today)

  defp fault(component, path, kind, sessions),
    do: %{component: component, path: path, kind: kind, sessions: sessions, reports: sessions, last_at: nil}

  describe "render_broken/3 (M4)" do
    test "the host is told, urgently, which section and how often it has failed" do
      row = broken([fault("Agenda", "0.2", "crash", 3)])

      assert row.severity == :urgent
      assert row.about == :hosts
      assert row.title =~ "Agenda"

      # THE NUMBER IS SESSIONS, AND IT IS SAID AS SESSIONS (SEND-PLAN §12).
      # This asserted "3 people", which was both a disclosure – a count of
      # guests opening the event, moving as they do – and a mislabel of the
      # field, since one guest opening three times is three sessions. It
      # contradicted the privacy test at the foot of this describe; that one
      # governs.
      assert row.detail =~ "3 times"
    end

    test "its own family, so it is neither auto-acted nor hidden from a co-host" do
      row = broken([fault("Agenda", "0.2", "crash", 2)])

      assert row.family == "render"
      assert row.proposal.kind == :none
      refute row.family in Autogenesis.Manager.act_families()
    end

    test "a second broken section is counted on the same row rather than raising a second" do
      row = broken([fault("Agenda", "0.2", "crash", 2), fault("BringList", "0.5", "unknown", 2)])

      assert row.title =~ "1 more section"
    end

    test "an unknown component says so in words a host can act on" do
      row = broken([fault("SeatingPlan", "1.0", "unknown", 2)])

      assert row.detail =~ "a part this version of Mimi can't draw"
      assert row.detail =~ "Make it yours"
    end

    test "silence when nothing is broken" do
      assert broken([]) == nil
      assert Watchers.render_broken(facts(), %{}, @today) == nil
    end

    test "a section that fails IS about the event, not about a guest" do
      # The privacy rule (SEND-PLAN §1) is about what a GUEST did with a
      # message. A block that will not draw is a fact about the host's own
      # page, and this row carries no member key, no name and no count of
      # people – only of SESSIONS – which is what keeps it on the right side
      # of that line.
      row = broken([fault("Agenda", "0.2", "crash", 4)])

      refute Map.has_key?(row, :people)
      refute row.detail =~ "hasn't"
      refute row.detail =~ "opened"
    end
  end
end
