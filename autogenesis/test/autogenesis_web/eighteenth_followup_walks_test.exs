defmodule AutogenesisWeb.EighteenthFollowupWalksTest do
  @moduledoc """
  The eighteenth follow-up walks (Oct 23 2026, Journeys 77–79 – Mend, Form &
  Fit and Crumb; MANUAL-LIFECYCLE-AUDIT-2026-10-09's eighteenth section): the
  server's half.

    * F59 – a kit list turned weekly repair club kept its trip shape, and its
      moved last Saturday stayed "during", taking Goings, past its 2 AM end.
    * F67 – the club's copy came back with no kit and the template's overline.
    * F103 – a bakery could not rename or reprice a treat already on the table.
  """
  use ExUnit.Case

  alias Autogenesis.{ActionExecutor, Collections, PagePhase, Repo, Sandbox}
  alias Autogenesis.ActionExecutor.Values
  alias Autogenesis.Builds.StateServer

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(prefix) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "#{prefix}-#{unique()}@example.com"})
    u
  end

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  # ── F59 ────────────────────────────────────────────────────────────────

  describe "F59 – a repeat that kept a trip's shape ends at its last meeting" do
    # Friday Oct 23: the weekly Saturday club's last meeting, moved to today,
    # 1–2 AM. It is 1:30 PM.
    @friday ~D[2026-10-23]
    @club %Sandbox.Build{
      archetype: "trip",
      lifecycle: "recurring",
      lifecycle_param: "weekly:sat",
      lifecycle_end: "2026-10-23",
      next_date: "2026-10-23",
      start_time: "01:00",
      end_time: "02:00",
      time_zone: "America/Chicago"
    }

    test "after the last meeting's end, it is after – not two more days of during" do
      assert PagePhase.for_build(@club, today: @friday, now: ~N[2026-10-23 13:30:00]) == "after"
      assert PagePhase.for_build(@club, today: @friday, now: ~N[2026-10-23 01:30:00]) == "during"
    end

    test "a real trip with no declared end keeps its guess" do
      trip = %Sandbox.Build{archetype: "trip", lifecycle: "dated", lifecycle_param: "2026-10-22", start_time: "09:00"}
      assert PagePhase.for_build(trip, today: @friday) == "during"
    end
  end

  # ── F67 ────────────────────────────────────────────────────────────────

  describe "F67 – the club's copy keeps its kit and its words" do
    test "gear rows and the retyped overline come across; pledges do not" do
      owner = user("mend")
      ast = template("gear-locker")
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Mend"})
      state = Map.put(ast["state"], "trip_name", "Repair together")
      StateServer.update(b.id, fn _ -> {state, state} end)

      for {id, name} <- [{"thread", "Cotton repair thread"}, {"zip", "Zip repair kits"}] do
        :ok = Collections.insert(b.id, "gear", %{"id" => id, "name" => name, "qty" => 1, "reorder_at" => 2, "created_by" => to_string(owner.id)})
      end

      :ok = Collections.insert(b.id, "restock_claims", %{"id" => "f1", "item_id" => "zip", "user_id" => "g:nia", "user_name" => "Nia", "created_by" => "g:nia"})

      assert "gear" in Autogenesis.Epochs.host_written(ast)
      assert "trip_name" in Autogenesis.Epochs.host_written(ast)

      {:ok, copy, _} = Autogenesis.Reuse.fork_with(Repo.get!(Sandbox.Build, b.id), owner.id, %{"people" => "none"})
      assert copy.id |> Collections.list("gear") |> Enum.map(& &1["name"]) |> Enum.sort() == ["Cotton repair thread", "Zip repair kits"]
      assert Collections.list(copy.id, "restock_claims") == []
      assert AutogenesisWeb.BuildChannel.Writes.read_app_state(copy.id, "internal")["trip_name"] == "Repair together"
    end
  end

  # ── F103 ───────────────────────────────────────────────────────────────

  describe "F103 – a treat on the table can be corrected in place" do
    test "Edit saves the name and price on the same treat; its stock and orders stand" do
      owner = user("crumb")
      ast = template("bake-sale")
      items = [%{"id" => "cookie", "emoji" => "🍪", "name" => "Cookie box", "price_num" => 8, "qty_left" => 1, "qty_start" => 1}]
      state = Map.merge(ast["state"], %{"items" => items, "orders" => [%{"id" => "o1", "total" => 8, "lines" => [%{"item_id" => "cookie", "price_num" => 8}]}]})
      {:ok, b} = Sandbox.create_build(%{prompt: "p", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Crumb"})
      ctx = %{"build_id" => b.id, "caller_id" => owner.id, "is_owner" => true, "is_host" => true, "ast" => ast, "local_state" => %{"edit_id" => "cookie"}}
      st = state |> Map.put("$local", %{"edit_id" => "cookie"}) |> then(&Values.recompute_derived_keys(&1, ast))

      action = Map.put(ast["actions"]["save_item"], "payload", %{"emoji" => "🍪", "name" => "Brown butter cookie box · six", "price_num" => 9})
      {new, effects} = ActionExecutor.execute(action, st, ctx)

      [cookie] = new["items"]
      assert {cookie["id"], cookie["name"], cookie["price_num"], cookie["qty_left"], cookie["qty_start"]} ==
               {"cookie", "Brown butter cookie box · six", 9, 1, 1}

      assert hd(new["orders"])["total"] == 8
      assert Enum.any?(effects, &match?({:toast, "Saved" <> _, _}, &1))
    end

    test "the bag reads the table's prices, the contract says so" do
      ast = template("bake-sale")
      cart = find_node(ast, &(&1["type"] == "Cart"))
      assert cart["prices_from"] == "$state.items"
      assert cart["item_field"] == "item_id"
      {_, _, _, props} = Enum.find(Autogenesis.ComponentReference.components(), &(elem(&1, 0) == "Cart"))
      assert "prices_from" in props
    end
  end

  defp find_node(%{} = node, pred) do
    if pred.(node), do: node, else: Enum.find_value(Map.values(node), &find_node(&1, pred))
  end

  defp find_node(list, pred) when is_list(list), do: Enum.find_value(list, &find_node(&1, pred))
  defp find_node(_, _), do: nil
end
