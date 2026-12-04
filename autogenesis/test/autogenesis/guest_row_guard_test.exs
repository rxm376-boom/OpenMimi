defmodule Autogenesis.GuestRowGuardTest do
  @moduledoc """
  CRUD-PLAN §4A — AN ACTION OPENED TO GUESTS CHANGES ONLY THE CALLER'S ROWS.

  `VisitorGateRepair` opens collection-only actions to link guests and never
  added `own_only` to the ones that update or delete. On a shipped carpool
  page any guest could remove anybody's pickup by sending its id, and a
  managed list's upsert let any guest rewrite anybody's row. The guard lives
  in the executor, so it covers every event that is already live.

  Both directions are pinned: the refusal, and every path that must NOT
  change (members-only actions, the hosting team, your own row, a
  compare-and-set claim, communal counters).
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Collections, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "guestrow-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "carpool",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id
      })

    Collections.insert(build.id, "pickups", %{"id" => "p1", "created_by" => "ana", "who" => "Ana", "seats" => 1})
    Collections.insert(build.id, "pickups", %{"id" => "p2", "created_by" => "bo", "who" => "Bo", "seats" => 3})

    %{build: build}
  end

  defp run(build, action, payload, ctx) do
    ctx = Map.merge(%{"build_id" => build.id}, ctx)
    ActionExecutor.execute(Map.put(action, "payload", payload), %{}, ctx)
  end

  defp ids(build), do: build.id |> Collections.list("pickups") |> Enum.map(& &1["id"]) |> Enum.sort()
  defp row(build, id), do: build.id |> Collections.list("pickups") |> Enum.find(&(&1["id"] == id))

  # carpool-crew `remove_pickup`, verbatim shape.
  @remove %{
    "type" => "collection_delete",
    "collection" => "pickups",
    "match_key" => "id",
    "match_value" => "$action_payload"
  }

  # The managed-list save CollectionFormRepair writes.
  @save %{
    "type" => "collection_upsert",
    "collection" => "pickups",
    "match_key" => "id",
    "match_value" => "$action_payload.id",
    "value_source" => %{"id" => "$action_payload.id", "seats" => "$action_payload.seats", "created_by" => "$action_payload.by"}
  }

  describe "an action opened to guests" do
    test "cannot delete somebody else's row, and says why", %{build: b} do
      {_state, effects} = run(b, @remove, "p2", %{"caller_id" => "ana", "guest_open" => true})
      assert ids(b) == ["p1", "p2"]
      assert Enum.any?(effects, &match?({:toast, "You can only change your own entries.", _}, &1))
    end

    test "can delete the caller's own row", %{build: b} do
      run(b, @remove, "p1", %{"caller_id" => "ana", "guest_open" => true})
      assert ids(b) == ["p2"]
    end

    test "cannot rewrite somebody else's row through an upsert", %{build: b} do
      run(b, @save, %{"id" => "p2", "seats" => 0, "by" => "bo"}, %{"caller_id" => "ana", "guest_open" => true})
      assert row(b, "p2")["seats"] == 3
    end

    test "an upsert on the caller's own row still saves, and cannot re-author it", %{build: b} do
      run(b, @save, %{"id" => "p1", "seats" => 2, "by" => "bo"}, %{"caller_id" => "ana", "guest_open" => true})
      assert row(b, "p1")["seats"] == 2
      assert row(b, "p1")["created_by"] == "ana"
    end

    # set_field is an edit, not a tick (Sep 16 2026).
    test "cannot set a field on somebody else's row, and says why", %{build: b} do
      rename = %{
        "type" => "collection_set_field",
        "collection" => "pickups",
        "match_key" => "id",
        "match_value" => "$action_payload",
        "field" => "who",
        "value" => "Nobody"
      }

      {_state, effects} = run(b, rename, "p2", %{"caller_id" => "ana", "guest_open" => true})
      assert row(b, "p2")["who"] == "Bo"
      assert Enum.any?(effects, &match?({:toast, "You can only change your own entries.", _}, &1))

      run(b, rename, "p1", %{"caller_id" => "ana", "guest_open" => true})
      assert row(b, "p1")["who"] == "Nobody"

      run(b, rename, "p2", %{"caller_id" => "cohost", "guest_open" => true, "is_host" => true})
      assert row(b, "p2")["who"] == "Nobody"
    end

    test "the hosting team may still remove anyone's", %{build: b} do
      run(b, @remove, "p2", %{"caller_id" => "cohost", "guest_open" => true, "is_host" => true})
      assert ids(b) == ["p1"]
    end

    test "a compare-and-set claim on a row the host wrote is untouched", %{build: b} do
      claim = %{
        "type" => "collection_update",
        "collection" => "pickups",
        "match" => %{"id" => "$action_payload", "who" => "Bo"},
        "update_payload" => %{"who" => "Ana"}
      }

      run(b, claim, "p2", %{"caller_id" => "ana", "guest_open" => true})
      assert row(b, "p2")["who"] == "Ana"
    end
  end

  describe "everything the guard must leave alone" do
    test "a members-only action behaves exactly as before", %{build: b} do
      run(b, @remove, "p2", %{"caller_id" => "ana"})
      assert ids(b) == ["p1"]
    end

    test "a communal counter still counts on anyone's row", %{build: b} do
      bump = %{
        "type" => "collection_increment_field",
        "collection" => "pickups",
        "match_key" => "id",
        "match_value" => "$action_payload",
        "field" => "seats"
      }

      run(b, bump, "p2", %{"caller_id" => "ana", "guest_open" => true})
      assert row(b, "p2")["seats"] == 4
    end
  end

  describe "an insert through an upsert" do
    test "stamps the real caller, whatever the payload claims", %{build: b} do
      run(b, @save, %{"id" => "p9", "seats" => 1, "by" => "bo"}, %{"caller_id" => "ana", "guest_open" => true})
      assert row(b, "p9")["created_by"] == "ana"
    end
  end

  # THE CONTROL SAYS WHAT THE EXECUTOR DOES. Walk, Journey 34 (Oct 3 2026): a
  # trip's packing list showed Remove on every line to every friend; the
  # executor held the delete to the guest's own row, so a friend tapping a
  # host's line was refused only after the confirm. The repair now carries the
  # guest default onto a control fired for one row of a list.
  describe "the control fired for a row" do
    defp page(action, button) do
      %{
        "actions" => %{"remove" => action},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "List", "data_source" => "$state.packing", "iterator" => "p", "template" => button},
              %{"type" => "Button", "label" => "Remove", "action_id" => "remove", "action_payload" => "$local.sel.id"}
            ]
          }
        }
      }
    end

    defp controls(ast) do
      [list, detail] = get_in(ast, ["screens", "home", "children"])
      {list["template"], detail}
    end

    @row_button %{"type" => "Button", "label" => "Remove", "action_id" => "remove", "action_payload" => "$p.id"}

    test "an open single-row delete hides on rows that are not yours" do
      action = %{"type" => "collection_delete", "collection" => "packing", "match_key" => "id",
                 "match_value" => "$action_payload", "open_to" => "everyone"}

      {row, detail} = action |> page(@row_button) |> Autogenesis.AstRepair.Forms.propagate_own_only() |> controls()
      assert row["own_only"] == true
      # Off a row the renderer cannot tell whose it is – the executor still guards it.
      refute Map.has_key?(detail, "own_only")
    end

    test "inside a sequence opened to guests, the same" do
      action = %{"type" => "sequence", "open_to" => "everyone", "steps" => [
        %{"type" => "collection_delete", "collection" => "packing", "match_key" => "id", "match_value" => "$action_payload"}
      ]}

      {row, _} = action |> page(@row_button) |> Autogenesis.AstRepair.Forms.propagate_own_only() |> controls()
      assert row["own_only"] == true
    end

    test "members-only, or a compare-and-set claim, stays for everyone" do
      members = %{"type" => "collection_delete", "collection" => "packing", "match_key" => "id", "match_value" => "$action_payload"}
      claim = %{"type" => "collection_update", "collection" => "packing", "open_to" => "everyone",
                "match" => %{"id" => "$action_payload", "claimed_by" => ""}, "values" => %{"claimed_by" => "$context.caller_id"}}

      for action <- [members, claim] do
        {row, _} = action |> page(@row_button) |> Autogenesis.AstRepair.Forms.propagate_own_only() |> controls()
        refute Map.has_key?(row, "own_only")
      end
    end
  end
end
