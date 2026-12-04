defmodule Autogenesis.UndatedManagerTest do
  @moduledoc """
  SKELETON §3: the manager for events with no date.

  Before this, every undated event fell to the "always_on" phase, which emits
  exactly one activity row and filters the watchers down to shape proposals —
  and `Care.sweep/2` was only ever reached from inside
  `Conditions.in_window?`, which is false forever without a date. A
  fundraiser mid-push and a date poll nobody had voted on had no manager at
  all. Pure — no DB.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.EventBrief

  defp phase(build, facts) do
    EventBrief.phase(build, facts, 5, Date.utc_today())
  end

  describe "the phase machine" do
    test "a decision with no date gets its own phase, not always_on" do
      assert phase(%{lifecycle: "tbd", archetype: "decision"}, %{days_to_go: nil}) == "deciding"
    end

    # "a drive gets its own phase whether or not it has a deadline" WAS HERE,
    # and the phase it asserted — "driving", above every date clause, with or
    # without a day — is the thing UX-AUDIT-9 removed on Sep 20 2026. It made
    # the desk of an open-ended drive permanently a chase: a standing "N
    # haven't answered · Nudge" and a gone-quiet blast, on an event that could
    # never finish. A fundraiser is a dated gathering now and runs the dated
    # arc, which ends.
    test "a fundraiser runs the dated arc rather than a phase of its own" do
      fund = %{lifecycle: "dated", archetype: "gathering", outcome_kind: "amount"}
      refute phase(fund, %{days_to_go: 3}) == "driving"
      assert phase(fund, %{days_to_go: 0}) == "day_of"
    end

    test "the archetype falls back to the one the time shape implies" do
      assert phase(%{lifecycle: "tbd", archetype: nil}, %{days_to_go: nil}) == "deciding"
    end

    test "an ongoing page with nothing to watch is still always_on" do
      assert phase(%{lifecycle: "ongoing", archetype: nil}, %{days_to_go: nil}) == "always_on"
      assert phase(%{lifecycle: "ongoing", archetype: "gathering"}, %{days_to_go: nil}) == "always_on"
    end

    test "the dated arc is untouched" do
      g = %{lifecycle: "dated", archetype: "gathering"}
      assert phase(g, %{days_to_go: 0}) == "day_of"
      assert phase(g, %{days_to_go: 3, counts: %{responded: 4}}) == "closing_in"
      assert phase(g, %{days_to_go: -1}) == "after"
      assert phase(g, %{days_to_go: 30, counts: %{responded: 4}}) == "invited"
    end
  end

  describe "the desk for an undated event" do
    defp desk(build, facts) do
      EventBrief.desk_from(build, facts, 5, nil, nil, Date.utc_today())
    end

    defp row_ids(desk), do: Enum.map(desk["rows"], & &1["id"])

    test "a decision leads with the open date and the people who have not voted" do
      d =
        desk(%{id: 1, title: "Dinner", lifecycle: "tbd", archetype: "decision"}, %{
          days_to_go: nil,
          archetype: "decision",
          counts: %{responded: 3, going: 0},
          not_responded: 4
        })

      assert d["phase"] == "deciding"
      assert d["section"] == "Getting it settled"
      assert "date" in row_ids(d)
      assert "chase" in row_ids(d)
      assert d["chaseable"], "a decision with unanswered people is chaseable"
    end

    # The two "a drive ..." desk tests went with the `driving` phase
    # (UX-AUDIT-9, Sep 20 2026). The pulse they checked for is not lost and
    # was never a fact about the shape: it is declared per event, and a
    # fundraiser on a date shows it on the dated desk like any other headline
    # number.

    test "these phases do NOT suppress the watchers the way always_on does" do
      # The suppression is what made an undated event unmanaged. Only
      # just_created and always_on keep it.
      for {lifecycle, archetype, suppressed?} <- [
            {"tbd", "decision", false},
            {"ongoing", nil, true}
          ] do
        d = desk(%{id: 1, title: "T", lifecycle: lifecycle, archetype: archetype}, %{days_to_go: nil, archetype: archetype})
        phase = d["phase"]

        if suppressed? do
          assert phase == "always_on"
        else
          refute phase == "always_on", "#{lifecycle}/#{archetype} still falls to always_on"
        end
      end
    end

    test "each new phase has its own footnote rather than the always_on one" do
      # `{"goal", "drive"}` was the second pair here and went with the shape
      # (UX-AUDIT-9, Sep 20 2026). `deciding` is the one undated phase left,
      # and it keeps its exemption because it RESOLVES: lock-in gives it a
      # date and the dated arc takes over — which is the thing a drive had no
      # way of ever doing.
      for {lifecycle, archetype} <- [{"tbd", "decision"}] do
        d = desk(%{id: 1, title: "T", lifecycle: lifecycle, archetype: archetype}, %{days_to_go: nil, archetype: archetype})
        refute d["footnote"] =~ "No date, no guest list to chase"
        assert is_binary(d["footnote"])
      end
    end
  end
end
