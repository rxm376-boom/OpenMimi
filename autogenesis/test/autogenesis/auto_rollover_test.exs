defmodule Autogenesis.AutoRolloverTest do
  @moduledoc "EVENTS PIVOT v2: the sweeper rolls recurring epochs over by itself."
  use ExUnit.Case, async: true

  alias Autogenesis.Workers.LifecycleSweeper, as: S

  test "a weekly page is due the day after its occurrence, once" do
    # 2026-09-03 is a Thursday.
    fired = MapSet.new()
    assert S.rollover_due("weekly:thu", ~D[2026-09-04], fired) == ~D[2026-09-03]
    # Not on the day itself (the round is still running) — the previous
    # Thursday is the candidate then, and a page created after it has none.
    assert S.rollover_due("weekly:thu", ~D[2026-09-03], fired) == ~D[2026-08-27]
    assert S.rollover_due("weekly:thu", ~D[2026-09-03], fired, ~D[2026-09-01]) == nil
    # Stamped → never again for that occurrence.
    assert S.rollover_due("weekly:thu", ~D[2026-09-04], MapSet.new(["rollover:2026-09-03"])) == nil
    # Missed a few days of sweeping → still caught within the lookback.
    assert S.rollover_due("weekly:thu", ~D[2026-09-08], fired) == ~D[2026-09-03]
    # But not forever: an occurrence older than the lookback is let go.
    assert S.rollover_due("monthly:15", ~D[2026-10-01], fired) == nil
  end

  test "daily pages roll every day; monthly pages once a month" do
    assert S.rollover_due("daily", ~D[2026-09-04], MapSet.new()) == ~D[2026-09-03]
    assert S.rollover_due("monthly:15", ~D[2026-09-16], MapSet.new()) == ~D[2026-09-15]
    assert S.rollover_due("monthly:15", ~D[2026-09-10], MapSet.new()) == nil
  end

  test "declares? reads the epochs block off a build's stored AST" do
    assert Autogenesis.Epochs.declares?(%{raw_code: ~s({"state":{"a":1},"epochs":{"state":["a"]}})})
    refute Autogenesis.Epochs.declares?(%{raw_code: ~s({"state":{"a":1}})})
    refute Autogenesis.Epochs.declares?(%{raw_code: nil})
  end

  # UX-AUDIT-3 H2: every series has rounds; a declaration only adds the page's
  # own state. A mirrored pair on the lifecycle alone, with no epochs block.
  test "every recurring event has rounds, declared or not" do
    bare = ~s({"state":{"a":1}})

    assert Autogenesis.Epochs.has_rounds?(%{lifecycle: "recurring", raw_code: bare})
    refute Autogenesis.Epochs.has_rounds?(%{lifecycle: "dated", raw_code: bare})
    assert Autogenesis.Epochs.has_rounds?(%{lifecycle: "dated", raw_code: ~s({"state":{"a":1},"epochs":{"state":["a"]}})})
  end
end
