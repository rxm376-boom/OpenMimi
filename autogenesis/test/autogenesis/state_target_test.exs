defmodule Autogenesis.StateTargetTest do
  @moduledoc """
  A "$state."-prefixed action TARGET must land on the bare state path.

  THE BUG. The doctrine says a bare target writes $state ("club_name"), so
  "$state.club_name" is the wrong-but-obvious spelling — and put_target/3 sent
  every "$"-prefixed target down the FLAT branch, because "$local.x" genuinely
  has to stay flat for split_local_writes/1 to peel it off. The result was a
  top-level key literally named "$state.club_name" that no reader ever looks at:
  the resolver strips the prefix and deep_gets ["club_name"].

  Nothing errored. The write simply evaporated.

  It was not only a model typo — AstRepair.synthesize_editinline_saves EMITTED
  this target, so an EditInline using the documented `bind` self-save form got a
  working pencil, a working editor, and a value that snapped back on every
  submit. That path had no coverage anywhere: all 38 EditInline nodes across the
  template corpus hand-write an explicit action, and run-club is the first to
  use `bind`.

  Reads move with writes here — fixing put_target alone would make
  increment_number write nested and read flat, resetting to the default on every
  tap, which is worse than being consistently broken.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor

  defp run(action, state \\ %{}) do
    {new_state, _effects} = ActionExecutor.execute(action, state, %{})
    Map.drop(new_state, ["$context"])
  end

  describe "update_state target spellings" do
    test "a bare target writes the state key" do
      state = run(%{"type" => "update_state", "target" => "club_name", "value" => "North"})
      assert state["club_name"] == "North"
    end

    test "a $state.-prefixed target writes the SAME key, not a flat junk one" do
      state =
        run(%{"type" => "update_state", "target" => "$state.club_name", "value" => "North"})

      assert state["club_name"] == "North"
      refute Map.has_key?(state, "$state.club_name")
    end

    test "a $state.-prefixed dotted target still writes nested" do
      state =
        run(%{"type" => "update_state", "target" => "$state.profile.name", "value" => "Ada"})

      assert state["profile"]["name"] == "Ada"
      refute Map.has_key?(state, "$state.profile.name")
    end

    test "$local. targets stay FLAT — split_local_writes depends on it" do
      state = run(%{"type" => "update_state", "target" => "$local.draft", "value" => "x"})

      assert state["$local.draft"] == "x"
      refute Map.has_key?(state, "draft")
    end
  end

  describe "reads follow writes" do
    test "increment_number round-trips through a $state.-prefixed target" do
      action = %{"type" => "increment_number", "target" => "$state.count"}

      state = run(action, %{"count" => 5})
      assert state["count"] == 6

      # ...and again, on the state the previous run produced: a write that
      # landed somewhere the read can't see would sit at 6 forever.
      assert run(action, state)["count"] == 7
    end

    test "toggle_boolean round-trips through a $state.-prefixed target" do
      action = %{"type" => "toggle_boolean", "target" => "$state.open"}

      state = run(action, %{"open" => false})
      assert state["open"] == true
      assert run(action, state)["open"] == false
    end

    test "array_push appends to the bare key" do
      state =
        run(
          %{"type" => "array_push", "target" => "$state.items", "value_source" => %{"id" => "a"}},
          %{"items" => []}
        )

      # A pattern match, not an equality: this test is about WHERE the row
      # landed, and the platform also stamps the author onto it.
      assert [%{"id" => "a"}] = state["items"]
      refute Map.has_key?(state, "$state.items")
    end
  end

  describe "AstRepair.synthesize_editinline_saves" do
    # EditInline's `bind` is the sanctioned self-save form: declare the durable
    # path and the platform generates the host-gated write. It must generate a
    # target the executor can actually land.
    @ast %{
      "state" => %{"club_name" => "Riverside Run Club"},
      "actions" => %{},
      "screens" => %{
        "manage" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "EditInline",
              "value" => "$state.club_name",
              "bind" => "$state.club_name",
              "field" => "Club name"
            }
          ]
        }
      }
    }

    test "synthesizes a host-gated write on the BARE path" do
      repaired = Autogenesis.AstRepair.repair_all(@ast)
      node = hd(repaired["screens"]["manage"]["children"])

      action_id = node["action_id"]
      assert is_binary(action_id), "EditInline got no synthesized action_id"
      refute Map.has_key?(node, "bind"), "bind should be consumed by the synthesis"

      action = repaired["actions"][action_id]
      assert action["type"] == "update_state"
      # A co-host fixes the event's words too (CRUD-PLAN §7.1).
      assert action["host_only"] == true
      refute Map.has_key?(action, "owner_only")
      assert action["value_source"] == "$action_payload.value"

      assert action["target"] == "club_name",
             "synthesized target must be the bare state path, got #{inspect(action["target"])}"
    end

    test "the synthesized action actually changes the value it edits" do
      repaired = Autogenesis.AstRepair.repair_all(@ast)
      node = hd(repaired["screens"]["manage"]["children"])
      action = repaired["actions"][node["action_id"]]

      {new_state, _} =
        ActionExecutor.execute(
          Map.put(action, "payload", %{"field" => "Club name", "value" => "Northside Run Club"}),
          repaired["state"],
          %{}
        )

      assert new_state["club_name"] == "Northside Run Club"
    end

    test "is idempotent and never overwrites an authored action" do
      authored =
        put_in(@ast, ["actions"], %{
          "rename" => %{"type" => "update_state", "target" => "club_name", "value_source" => "x"}
        })
        |> put_in(["screens", "manage", "children", Access.at(0), "action_id"], "rename")

      repaired = Autogenesis.AstRepair.repair_all(authored)
      node = hd(repaired["screens"]["manage"]["children"])

      assert node["action_id"] == "rename"
      assert repaired["actions"]["rename"]["value_source"] == "x"

      # A second pass must not re-synthesize alongside the authored action.
      twice = Autogenesis.AstRepair.repair_all(repaired)
      assert hd(twice["screens"]["manage"]["children"])["action_id"] == "rename"
      assert Map.keys(twice["actions"]) == Map.keys(repaired["actions"])
    end
  end
end
