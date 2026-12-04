defmodule Autogenesis.FollowupWalksTest do
  @moduledoc """
  The follow-up walks of Oct 10 2026 (Journeys 42–43, Ember Kitchen and Clay
  House; MANUAL-LIFECYCLE-AUDIT-2026-10-09's updated-code section): the
  server's half of what they found.

    * F17 – a dish 86'd after it went in the cart still checked out.
    * F18 – a guest who claimed their receipt on a new device got the event
      back without their orders.
    * F19 – cancelling a paid ticket took it off the board.
    * F22 – once the timed ending put the page on Memories, the desk still
      said "It's today" and chased answers.
    * F23 – "Run it again" brought the pop-up back with no menu.
    * F26 – None at the top kept a band where the drawing had been.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, ActionExecutor, Epochs, EventBrief, Ground, Identity, Repo, Sandbox, Stock}
  alias Autogenesis.Builds.StateServer

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  defp place_order(ast), do: get_in(ast, ["actions", "place_order"])

  @menu [
    %{"id" => "ramen", "name" => "Squash ramen", "price_num" => 16, "available" => false},
    %{"id" => "dumplings", "name" => "Ginger dumplings", "price_num" => 8, "available" => true},
    %{"id" => "fritters", "name" => "Apple fritters", "price_num" => 6, "available" => true}
  ]

  @cart [
    %{"id" => "l1", "item_id" => "ramen", "name" => "Squash ramen", "price_num" => 16, "qty" => 1},
    %{"id" => "l2", "item_id" => "dumplings", "name" => "Ginger dumplings", "price_num" => 8, "qty" => 2}
  ]

  describe "F17 – an 86'd dish does not check out" do
    test "the order is refused, the dish leaves the cart, the rest stays, and the buyer is told which" do
      ast = template("food-truck")
      state = %{"menu" => @menu, "orders" => [], "taking_orders" => true}
      ctx = %{"caller_id" => "guest:iris", "ast" => ast, "local_state" => %{"cart" => @cart, "buyer_name" => "Iris", "pickup_pick" => "6:30 PM"}}

      {after_state, effects} = ActionExecutor.execute(place_order(ast), state, ctx)

      assert after_state["orders"] == []
      assert [%{"item_id" => "dumplings"}] = after_state["$local.cart"]
      assert Enum.any?(effects, &match?({:toast, "Squash ramen just sold out, so it's out of your order" <> _, "warning"}, &1))
      refute Enum.any?(effects, &match?({:toast, "Ticket's in!" <> _, _}, &1)), "nothing after the checkout runs"
    end

    test "with nothing 86'd the same cart is an order, priced from the page" do
      ast = template("food-truck")
      menu = Enum.map(@menu, &Map.put(&1, "available", true))
      ctx = %{"caller_id" => "guest:iris", "ast" => ast, "local_state" => %{"cart" => @cart, "buyer_name" => "Iris", "pickup_pick" => "6:30 PM"}}

      {after_state, _} = ActionExecutor.execute(place_order(ast), %{"menu" => menu, "orders" => []}, ctx)

      assert [%{"total" => total}] = after_state["orders"]
      assert total == 32.0
    end
  end

  describe "F18 – a claim on a new device carries the orders" do
    test "the page state and the event's records move from the old device's token to the new one" do
      {:ok, host} = Accounts.register_user(%{email: "kitchen-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
      {:ok, b} = Sandbox.create_build(%{prompt: "pop-up", raw_code: Jason.encode!(template("food-truck")), owner_id: host.id, title: "Ember Kitchen"})
      old = "guest:" <> Ecto.UUID.generate()
      new = "guest:" <> Ecto.UUID.generate()

      order = %{"id" => "o1", "created_by" => old, "customer_token" => old, "total" => 22, "paid" => true}
      other = %{"id" => "o2", "created_by" => "guest:someone", "total" => 6, "paid" => false}
      {:ok, _} = StateServer.update_on(b.id, "internal", fn _ -> s = %{"orders" => [order, other]}; {s, s} end)
      Autogenesis.Collections.insert(b.id, "reviews", %{"id" => "r1", "stars" => 5, "created_by" => old})

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{b.id}")
      AutogenesisWeb.BuildChannel.Access.reclaim_guest(b.id, old, new)

      {:ok, stored} = StateServer.update_on(b.id, "internal", fn s -> {s, s} end)
      assert [%{"created_by" => ^new, "customer_token" => ^new}, %{"created_by" => "guest:someone"}] = stored["orders"]
      assert [%{"created_by" => ^new}] = Autogenesis.Collections.list(b.id, "reviews")
      assert_receive {:app_state_changed, "internal", %{"orders" => _}}
    end

    test "only guest tokens move – nothing else is walked for" do
      assert Identity.carry_device(1, "pending:abc", "guest:x") == 0
      assert Identity.carry_device(1, "guest:x", "42") == 0
      assert Identity.carry_device(1, "guest:x", "guest:x") == 0
    end
  end

  describe "F19 – a cancelled ticket stays on the board" do
    test "cancel marks the order instead of removing it, and it stops counting" do
      ast = template("food-truck")
      paid = %{"id" => "o1", "created_by" => "guest:tessa", "total" => 6, "paid" => true, "status" => "received", "lines" => []}
      ctx = %{"caller_id" => 1, "is_owner" => true, "is_host" => true, "ast" => ast}
      action = get_in(ast, ["actions", "cancel_order"]) |> Map.put("payload", paid)

      {after_state, _} = ActionExecutor.execute(action, %{"orders" => [paid], "menu" => []}, ctx)

      assert [%{"id" => "o1", "cancelled" => true, "paid" => true}] = after_state["orders"]
      assert after_state["order_count"] == 0
    end

    test "nothing it holds is owed or sold" do
      orders = [%{"id" => "o1", "paid" => false, "cancelled" => true, "lines" => [%{"item_id" => "a", "qty" => 2}]}]
      assert Autogenesis.Orders.unpaid(template("bake-sale"), %{"orders" => orders}, nil) == 0
      assert %{sold: 0, orders: 0} = Stock.summary(template("bake-sale"), %{"orders" => orders, "items" => []}, nil)
    end
  end

  describe "F22 – the desk ends when the page does" do
    test "a one-day event past its end time is over on the desk too" do
      now = NaiveDateTime.utc_now()
      # The first minute of the UTC day has no earlier minute to have ended in.
      if now.hour > 0 or now.minute > 0 do
        build = %{
          title: "Ember Kitchen",
          lifecycle: "dated",
          lifecycle_param: Date.to_iso8601(Date.utc_today()),
          start_time: "00:00",
          end_time: "00:01",
          capacity: nil,
          rsvp_closed: false,
          rsvp_deadline: nil
        }

        facts = EventBrief.assemble(build, %{}, %{}, [], 1, Date.utc_today())
        assert facts.finished_today
        assert facts.when_line == "It ended earlier today"
        assert EventBrief.phase(build, facts, 1, Date.utc_today()) == "after"
        assert Autogenesis.Watchers.over?(facts)
      end
    end

    test "before the end time it is still the day" do
      build = %{
        title: "Ember Kitchen",
        lifecycle: "dated",
        lifecycle_param: Date.to_iso8601(Date.utc_today()),
        start_time: "23:58",
        end_time: "23:59",
        capacity: nil,
        rsvp_closed: false,
        rsvp_deadline: nil
      }

      facts = EventBrief.assemble(build, %{}, %{}, [], 1, Date.utc_today())
      refute facts.finished_today
      assert EventBrief.phase(build, facts, 1, Date.utc_today()) == "day_of"
    end

    test "every shop's Memories page keeps a host's door to the orders" do
      for slug <- ~w(food-truck bake-sale yard-sale) do
        after_page = get_in(template(slug), ["screens", "after", "children"])

        assert Enum.any?(after_page, &match?(%{"type" => "Button", "action_id" => "open_manage", "visible_when" => "$context.is_host"}, &1)),
               "#{slug}'s Memories page has no way back to the orders"
      end
    end
  end

  describe "F23 – a copy keeps the menu" do
    test "the menu a checkout prices from is the host's plan" do
      ast = template("food-truck")
      assert Stock.price_lists(ast) == ["menu"]
      assert "menu" in Epochs.host_plan(ast)
    end
  end

  describe "F26 – None at the top is nothing at the top" do
    test "the art ground keeps the room and drops the band" do
      theme = %{"accent" => "#485D4C", "accent2" => "#C48E70", "surface" => "warm", "mode" => "light"}
      build = %{id: "evt_clay_house", raw_code: Jason.encode!(%{"theme" => theme})}

      assert %{"kind" => "art", "band" => band} = Ground.for_build(build)
      assert is_binary(band)

      assert %{"kind" => "art", "svg" => svg, "band" => nil} = Ground.for_build(Map.put(build, :motif_variant, "none"))
      assert is_binary(svg)
    end
  end
end
