defmodule Autogenesis.VoteTest do
  @moduledoc """
  One vote per person, as a platform guarantee rather than as something every
  page has to get right.

  WHAT THIS CLOSES. The Poll doctrine said "a tap fires action_id with {id} so
  your action bumps that option's votes (array_increment_field)", and
  game-night followed it exactly. An increment cannot tell who tapped it, so
  one person tapping twice made the bar read two — the claim-steal shape one
  component over, a write addressed by WHAT rather than by WHO, and closed the
  same way: the match is the enforcement point.

  `vote` is react's twin. Keyed on (poll, caller): first tap records, the same
  option again withdraws, a different option replaces. `created_by` is stamped
  from $context server-side, so a client cannot vote as somebody else.

  These run the REAL executor. The array form needs no Repo, which is the
  whole of why the tests below can be pure; the collection form shares one
  decision function with it (`vote_outcome/3`) and differs only in where the
  row is written.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{ActionExecutor, ActionShapeValidator, CapabilityRegistry}

  defp ctx(caller), do: %{"caller_id" => caller, "build_id" => 1}

  # Named `cast` rather than `tap`: Kernel.tap/2 exists, and a helper
  # whose name shadows a Kernel one has cost a run here before.
  defp cast(state, caller, option, extra \\ %{}) do
    action =
      Map.merge(
        %{
          "type" => "vote",
          "target" => "votes",
          "choice" => "$action_payload.id",
          "payload" => %{"id" => option}
        },
        extra
      )

    {new_state, _effects} = ActionExecutor.execute(action, state, ctx(caller))
    new_state
  end

  defp rows(state), do: Map.get(state, "votes", [])

  describe "one vote per person" do
    test "the first tap records it, with the voter stamped from $context" do
      [row] = %{"votes" => []} |> cast("u1", "werewolf") |> rows()

      assert row["choice"] == "werewolf"
      # Not from the payload: a client cannot vote as somebody else.
      assert row["created_by"] == "u1"
      assert is_binary(row["id"])
    end

    test "the same option again withdraws it" do
      state = %{"votes" => []} |> cast("u1", "werewolf") |> cast("u1", "werewolf")

      assert rows(state) == []
    end

    test "a different option replaces it, and the row count never grows" do
      state = %{"votes" => []} |> cast("u1", "werewolf") |> cast("u1", "codenames")

      assert [%{"choice" => "codenames"}] = rows(state)
    end

    test "somebody else gets their own row" do
      state = %{"votes" => []} |> cast("u1", "werewolf") |> cast("u2", "werewolf")

      assert length(rows(state)) == 2
      assert Enum.map(rows(state), & &1["created_by"]) == ["u1", "u2"]
    end

    test "THE DEFECT: one person tapping twice is never two votes" do
      # The old shape incremented a counter, so this read 2.
      after_one = %{"votes" => []} |> cast("u1", "werewolf")
      after_two = cast(after_one, "u1", "werewolf")

      assert length(rows(after_one)) == 1
      assert rows(after_two) == []
      # …and three taps land back on one, not on three.
      assert length(rows(cast(after_two, "u1", "werewolf"))) == 1
    end
  end

  describe "scoping" do
    test "a poll_id keeps two questions on one page apart" do
      state =
        %{"votes" => []}
        |> cast("u1", "a", %{"poll_id" => "p1", "payload" => %{"id" => "a"}})
        |> cast("u1", "b", %{"poll_id" => "p2", "payload" => %{"id" => "b"}})

      assert length(rows(state)) == 2
    end

    test "without one, a caller has a single vote on the page" do
      state = %{"votes" => []} |> cast("u1", "a") |> cast("u1", "b")

      assert [%{"choice" => "b"}] = rows(state)
    end

    test "the field names are the page's own when it says so" do
      [row] =
        %{"votes" => []}
        |> cast("u1", "x", %{"choice_field" => "pick_id", "poll_field" => "question"})
        |> rows()

      assert row["pick_id"] == "x"
      assert Map.has_key?(row, "question")
    end
  end

  describe "refusals" do
    test "an anonymous viewer changes nothing" do
      {state, _} =
        ActionExecutor.execute(
          %{"type" => "vote", "target" => "votes", "choice" => "a"},
          %{"votes" => []},
          %{"build_id" => 1}
        )

      assert rows(state) == []
    end

    test "an empty choice changes nothing" do
      state = cast(%{"votes" => []}, "u1", "")

      assert rows(state) == []
    end
  end

  describe "the vocabulary knows about it" do
    test "vote is a declared action" do
      assert "vote" in CapabilityRegistry.actions()
    end

    test "its two homes are an either-or, so neither key means a silent no-op" do
      # With NEITHER collection nor target, no executor clause matches and the
      # write does nothing — which is exactly what that table exists to catch.
      groups = ActionShapeValidator.either_or_keys()["vote"]

      assert groups == [~w(collection target)]
    end
  end
end
