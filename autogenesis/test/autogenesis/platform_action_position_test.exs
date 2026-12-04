defmodule Autogenesis.PlatformActionPositionTest do
  @moduledoc """
  WHO CAN FIRE IT, NOT WHETHER IT APPEARS.

  `notify_all` is platform-owned, and ActionShapeValidator used to reject it
  ANYWHERE in a tree. That was one rule too blunt, and it disagreed with both
  ends of the platform:

    * The EXECUTOR draws the line by CALLER, not by presence. A direct dispatch
      of notify_all is allowed only for the owner; a trigger's do-list and a
      scheduler's run set "automation" => true and are allowed (metered, for a
      non-owner trip, by privileged_notify_budget_ok?/2).

    * The AUTOMATION ROUTER writes notify_all into the tree ON PURPOSE. "Every
      Friday, tell everyone" lands as actions["auto_act_N"] named only by a
      scheduled_actions entry; "when X, tell everyone" lands in a trigger's do.
      The blanket rule meant the tree the platform itself produced failed the
      platform's own validator — which is why persist/3 had to skip it.

  So POSITION decides. Rejected where a control on the page can reach it;
  allowed where only the runtime can. These tests pin both directions, and the
  four controls at the bottom pin that nothing else moved.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionShapeValidator, as: V

  @source_dir Path.expand("../../priv/templates", __DIR__)

  defp announce, do: %{"type" => "notify_all", "message" => "Doors at 7", "written_by" => "mimi"}

  defp page(action_id) do
    %{"type" => "Page", "children" => [%{"type" => "Button", "label" => "Go", "action_id" => action_id}]}
  end

  # An ordinary, blameless action for the page to point at, so "the UI names
  # SOMETHING" is never what a case is accidentally testing.
  defp innocuous, do: %{"other" => %{"type" => "notify", "message" => "hi"}}

  defp errors(ast) do
    case V.validate(ast) do
      :ok -> []
      {:error, msgs} -> msgs
    end
  end

  defp platform_errors(ast) do
    Enum.filter(errors(ast), &String.contains?(&1, "PLATFORM-OWNED"))
  end

  describe "the runtime can fire it" do
    test "an action named only by scheduled_actions — the router's \"every Friday\" shape" do
      ast = %{
        "ui" => page("other"),
        "actions" => Map.put(innocuous(), "auto_act_1", announce()),
        "scheduled_actions" => [
          %{"id" => "auto_sched_1", "action_id" => "auto_act_1", "every_minutes" => 1440}
        ]
      }

      assert V.validate(ast) == :ok
    end

    test "inline in a `due` trigger — the router's reminder shape" do
      ast = %{
        "ui" => page("other"),
        "actions" => innocuous(),
        "triggers" => [
          %{"due" => %{"collection" => "rsvps", "field" => "at", "within_minutes" => 1440},
            "do" => [announce()]}
        ]
      }

      assert V.validate(ast) == :ok
    end

    test "inline in a `when`, `becomes` or `on_change` trigger" do
      for trig <- [
            %{"when" => "$state.count > 3"},
            %{"collection" => "tasks", "field" => "status", "becomes" => "done"},
            %{"on_change" => "$state.total"}
          ] do
        ast = %{
          "ui" => page("other"),
          "actions" => innocuous(),
          "triggers" => [Map.put(trig, "do", [announce()])]
        }

        assert V.validate(ast) == :ok, "rejected #{inspect(Map.keys(trig))}"
      end
    end

    test "nested inside a scheduled action's sequence" do
      ast = %{
        "ui" => page("other"),
        "actions" =>
          Map.put(innocuous(), "auto_act_2", %{
            "type" => "sequence",
            "steps" => [
              %{"type" => "increment_number", "target" => "$state.n", "amount" => 1},
              announce()
            ]
          }),
        "scheduled_actions" => [%{"id" => "s", "action_id" => "auto_act_2", "every_minutes" => 60}]
      }

      assert V.validate(ast) == :ok
    end
  end

  describe "a control cannot" do
    test "a Button dispatching it directly" do
      ast = %{"ui" => page("announce"), "actions" => %{"announce" => announce()}}
      assert [_] = platform_errors(ast)
    end

    test "reachable through a dispatch case and a conditional branch" do
      ast = %{
        "ui" => page("go"),
        "actions" => %{
          "go" => %{"type" => "dispatch", "match_value" => "$state.k", "cases" => %{"a" => "mid"}},
          "mid" => %{
            "type" => "sequence",
            "steps" => [
              %{"type" => "notify", "message" => "x"},
              %{"type" => "conditional", "condition" => "true", "on_true" => ["deep"]}
            ]
          },
          "deep" => announce()
        }
      }

      assert [_] = platform_errors(ast)
    end

    test "named by on_mount — which runs on every client join, in the joiner's context" do
      ast = %{
        "ui" => page("other"),
        "on_mount" => "boom",
        "actions" => Map.put(innocuous(), "boom", announce())
      }

      assert [_] = platform_errors(ast)
    end

    test "reached from a screens root rather than \"ui\"" do
      ast = %{"screens" => %{"home" => page("announce")}, "actions" => %{"announce" => announce()}}
      assert [_] = platform_errors(ast)
    end

    test "reached from a top-level container the walker has never heard of" do
      # The seed is a DROP of the three automation containers, not a whitelist
      # of UI keys, so an unrecognised place to name an action counts as UI —
      # a false rejection (loud, at generation time), never a false permission.
      ast = %{
        "ui" => page("other"),
        "some_future_bar" => %{"type" => "StickyBar", "children" => [%{"type" => "Button", "action_id" => "announce"}]},
        "actions" => Map.put(innocuous(), "announce", announce())
      }

      assert [_] = platform_errors(ast)
    end
  end

  describe "nothing else moved" do
    test "an unknown action type is still rejected" do
      ast = %{"ui" => page("x"), "actions" => %{"x" => %{"type" => "array_find", "source" => "$state.a"}}}
      refute V.validate(ast) == :ok
    end

    test "a message-less notify is still rejected, INSIDE a trigger too" do
      ast = %{"ui" => page("other"), "actions" => innocuous(),
              "triggers" => [%{"when" => "$state.n > 1", "do" => [%{"type" => "notify"}]}]}

      assert Enum.any?(errors(ast), &String.contains?(&1, "triggers[0].do"))
    end

    test "an ordinary tree still validates" do
      assert V.validate(%{"ui" => page("x"), "actions" => %{"x" => %{"type" => "notify", "message" => "hi"}}}) == :ok
    end

    test "every shipped template still validates" do
      offenders =
        @source_dir
        |> Path.join("*.json")
        |> Path.wildcard()
        |> Enum.map(fn path ->
          ast = path |> Autogenesis.SourceText.read!() |> Jason.decode!() |> Map.get("ast")
          {Path.basename(path), V.validate(ast)}
        end)
        |> Enum.reject(fn {_name, result} -> result == :ok end)

      assert offenders == []
    end
  end
end
