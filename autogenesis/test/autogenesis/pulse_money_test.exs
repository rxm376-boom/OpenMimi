defmodule Autogenesis.PulseMoneyTest do
  @moduledoc """
  A HEADCOUNT TARGET IS NOT MONEY.

  `money_keys/1` reads the two declarations that can carry a number — the
  `amount` outcome's running total and the host's `goal_target` — but
  `goal_target` is kind-agnostic by design (`Outcome.target_number/1` has an
  explicit headcount branch), so a page declaring "30 of 30 committed" had both
  its tokens formatted through `Money` and read "£30 of £30" on the home rail,
  the share card and the desk. A `goal` lifecycle defaults through the `drive`
  archetype to an `amount` outcome, so that was the DEFAULT path for exactly
  the "it only runs if 30 of us commit" shape.

  The resolver runs inside the state write path and must not load a build to
  find out, so the kind is INDEXED beside the currency — same reason, same
  place. These tests pin the rule and the back-compatible fallback.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Pulse

  defp spec(kind), do: %{"template" => "x", "money" => ["raised", "goal"], "kind" => kind}

  describe "money_for/1" do
    test "an amount outcome's numbers are money" do
      assert Pulse.money_for(spec("amount")) == ["raised", "goal"]
    end

    test "a headcount goal is a count of people" do
      assert Pulse.money_for(spec("headcount")) == []
    end

    test "so is every other kind" do
      for k <- ~w(ready decided kept), do: assert(Pulse.money_for(spec(k)) == [])
    end

    test "a build indexed before the kind existed keeps its formatting" do
      # The alternative — defaulting to "not money" — would silently un-format
      # every live amount goal until its next persist. This direction heals the
      # same way and breaks nothing in the meantime.
      assert Pulse.money_for(%{"template" => "x", "money" => ["raised"]}) == ["raised"]
    end

    test "a spec with no money list is not money" do
      assert Pulse.money_for(%{"template" => "x", "kind" => "amount"}) == []
      assert Pulse.money_for(nil) == []
    end
  end

  describe "what the rail actually renders" do
    test "the same template reads as people or as money, by kind alone" do
      state = %{"headcount" => 28, "goal" => 30}
      tpl = "$state.headcount of $state.goal committed"

      assert Pulse.resolve(tpl, state, money: [], currency: "GBP") ==
               "28 of 30 committed"

      assert Pulse.resolve(tpl, state, money: ["headcount", "goal"], currency: "GBP") =~ "£"
    end
  end
end
