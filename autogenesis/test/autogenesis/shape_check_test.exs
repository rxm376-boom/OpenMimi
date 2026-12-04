defmodule Autogenesis.ShapeCheckTest do
  @moduledoc """
  CHECKBACK-PLAN §3 — the follow-up that notices a page change Mimi dispatched
  and never got.

  Two halves, deliberately separate. `decide/4` is the whole behaviour as a
  pure function, so every branch is pinned without Oban or a database. Then
  `AutomationLog.any_since?/3` against the real table, because the question it
  answers ("did a change land AFTER this dispatch") is one an in-memory stub
  cannot get wrong for you — and its `ok: true` half is load-bearing: the
  give-up row is the SAME kind, so a reader that ignored the column would read
  every failure as a success.
  """
  use ExUnit.Case

  alias Autogenesis.{AutomationLog, Repo, Sandbox}
  alias Autogenesis.Workers.ShapeCheck

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp account(prefix) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email:
          "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    user
  end

  defp event(owner) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "taco night",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Taco Night"
      })

    build
  end

  describe "decide/4 — the whole decision" do
    test "a landed change ends it, whatever else is true" do
      assert ShapeCheck.decide(true, false, 1, 1) == :done
      # Precedence: landing beats an in-flight job AND beats the give-up that
      # an exhausted try count would otherwise produce.
      assert ShapeCheck.decide(true, true, 1, 1) == :done
      assert ShapeCheck.decide(true, false, ShapeCheck.max_tries(), ShapeCheck.max_checks()) ==
               :done
    end

    test "nothing landed and an evolve is still in flight: ask again, never dispatch" do
      assert ShapeCheck.decide(false, true, 1, 1) == {:rearm, 2}
      assert ShapeCheck.decide(false, true, 1, ShapeCheck.max_checks() - 1) ==
               {:rearm, ShapeCheck.max_checks()}
    end

    test "still in flight after the last check: stop asking rather than duplicate the block" do
      assert ShapeCheck.decide(false, true, 1, ShapeCheck.max_checks()) == :done
      # And a try still being available does not override that — a second
      # dispatch on top of one that may yet land is the worse failure.
      assert ShapeCheck.decide(false, true, 1, ShapeCheck.max_checks() + 3) == :done
    end

    test "nothing landed, nothing running: dispatch once more" do
      assert ShapeCheck.decide(false, false, 1, 1) == {:dispatch, 2}
    end

    test "the second dispatch is the last one, ever" do
      assert ShapeCheck.decide(false, false, ShapeCheck.max_tries(), 1) == :give_up
      assert ShapeCheck.decide(false, false, ShapeCheck.max_tries() + 1, 1) == :give_up
    end

    test "the bounds are the two documented numbers" do
      assert ShapeCheck.max_tries() == 2
      assert ShapeCheck.max_checks() == 6
    end
  end

  describe "any_since?/3 — did a page change land after the dispatch" do
    setup do
      owner = account("shapecheck")
      %{build: event(owner), owner: owner}
    end

    test "a successful row after the dispatch is a landing", %{build: b, owner: o} do
      AutomationLog.record("manager_shape", %{
        build_id: b.id,
        user_id: o.id,
        detail: %{"summary" => "Added a bring list"}
      })

      since = DateTime.add(DateTime.utc_now(), -60)
      assert AutomationLog.any_since?(b.id, "manager_shape", since)
    end

    test "a row from BEFORE the dispatch does not answer for it", %{build: b, owner: o} do
      AutomationLog.record("manager_shape", %{
        build_id: b.id,
        user_id: o.id,
        detail: %{"summary" => "Added a bring list last week"}
      })

      # The dispatch happened after that row: the window has to exclude it, or
      # every card after the first one reads as landed immediately.
      since = DateTime.add(DateTime.utc_now(), 60)
      refute AutomationLog.any_since?(b.id, "manager_shape", since)
    end

    test "THE GIVE-UP ROW IS NOT A LANDING", %{build: b, owner: o} do
      # Same kind, ok: false. This is the negative control the whole design
      # rests on — if it passes as a landing, a failed add silences itself.
      AutomationLog.record("manager_shape", %{
        build_id: b.id,
        user_id: o.id,
        ok: false,
        detail: %{"summary" => "Couldn't add a bring list"}
      })

      since = DateTime.add(DateTime.utc_now(), -60)
      refute AutomationLog.any_since?(b.id, "manager_shape", since)
    end

    test "another kind of row is not a page change", %{build: b, owner: o} do
      AutomationLog.record("care", %{
        build_id: b.id,
        user_id: o.id,
        detail: %{"title" => "Told the group about the rain"}
      })

      since = DateTime.add(DateTime.utc_now(), -60)
      refute AutomationLog.any_since?(b.id, "manager_shape", since)
    end

    test "another event's change is not this event's", %{owner: o} do
      other = event(o)

      AutomationLog.record("manager_shape", %{
        build_id: other.id,
        user_id: o.id,
        detail: %{"summary" => "Added a bring list"}
      })

      since = DateTime.add(DateTime.utc_now(), -60)
      mine = event(o)
      refute AutomationLog.any_since?(mine.id, "manager_shape", since)
    end

    test "a nonsense build id is false, not a crash" do
      refute AutomationLog.any_since?(nil, "manager_shape", DateTime.utc_now())
      refute AutomationLog.any_since?(1, "manager_shape", :not_a_datetime)
    end
  end
end
