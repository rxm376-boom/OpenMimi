defmodule Autogenesis.SecondFollowupWalksTest do
  @moduledoc """
  The second follow-up walks of Oct 10 2026 (Journeys 44–45, Honey & Hearth
  and Wild Fern; MANUAL-LIFECYCLE-AUDIT-2026-10-09's second updated-code
  section): the server's half of what they found.

    * F27 – the buyer's still-open Cancel dialog, confirmed after the host's
      Cancel & restock, put the loaf back a second time (2 left of 1).
    * F28 – a buyer whose paid order was cancelled read "All squared up"
      while the host was told to give the money back.
    * F29 – the unpaid order after the sale ended never reached Needs you:
      its row had no button, and the desk shows only rows that ask.
    * F30 – a booked slot vanished from the booker's own board, with no way
      to give back that one slot.
    * F31 – one guest could take every consultation; the host now sets how
      many slots one person may hold (default: no limit).
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, ActionExecutor, EventBrief, Repo, Sandbox}
  alias Autogenesis.ActionExecutor.Derivations
  alias Autogenesis.Builds.StateServer

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  @loaf %{"id" => "loaf", "name" => "Rosemary sourdough", "qty_left" => 0}
  @order %{
    "id" => "o1",
    "created_by" => "guest:ben",
    "customer_token" => "guest:ben",
    "total" => 8,
    "paid" => false,
    "lines" => [%{"item_id" => "loaf", "qty" => 1}]
  }
  @host %{"caller_id" => 1, "is_owner" => true, "is_host" => true}
  @ben %{"caller_id" => "guest:ben"}

  defp cancel(state, ctx, payload \\ @order) do
    action = get_in(template("bake-sale"), ["actions", "cancel_order"]) |> Map.put("payload", payload)
    ActionExecutor.execute(action, state, ctx)
  end

  defp loaf_left(state), do: hd(state["items"])["qty_left"]

  describe "F27 – one order is cancelled once" do
    test "host first, then the buyer's stale dialog: restocked once, and the buyer is told" do
      state = %{"items" => [@loaf], "orders" => [@order]}

      {state, _} = cancel(state, @host)
      assert loaf_left(state) == 1
      assert [%{"cancelled" => true}] = state["orders"]

      {state, effects} = cancel(state, @ben)
      assert loaf_left(state) == 1
      assert Enum.any?(effects, &match?({:toast, "That order was already cancelled.", _}, &1))
    end

    test "buyer first, then the host: restocked once" do
      {state, _} = cancel(%{"items" => [@loaf], "orders" => [@order]}, @ben)
      {state, _} = cancel(state, @host)
      assert loaf_left(state) == 1
    end

    test "the host twice: restocked once" do
      {state, _} = cancel(%{"items" => [@loaf], "orders" => [@order]}, @host)
      {state, _} = cancel(state, @host)
      assert loaf_left(state) == 1
    end

    test "the lines restocked are the order's own, not the payload's" do
      forged = Map.put(@order, "lines", [%{"item_id" => "loaf", "qty" => 40}])
      {state, _} = cancel(%{"items" => [@loaf], "orders" => [@order]}, @ben, forged)
      assert loaf_left(state) == 1
    end

    test "a paid order cancelled keeps its Paid, so the refund stays on the host's list" do
      paid = Map.put(@order, "paid", true)
      {state, _} = cancel(%{"items" => [@loaf], "orders" => [paid]}, @host, paid)
      assert [%{"cancelled" => true, "paid" => true}] = state["orders"]
    end

    test "an order already gone from a list that removes is a no-op" do
      action = %{
        "type" => "void_order",
        "lines" => "$action_payload.lines",
        "line_match_field" => "item_id",
        "stock" => "items",
        "stock_field" => "qty_left",
        "order_array" => "orders",
        "order_match_value" => "$action_payload.id",
        "payload" => @order
      }

      {state, _} = ActionExecutor.execute(action, %{"items" => [@loaf], "orders" => [@order]}, @host)
      assert state["orders"] == [] and loaf_left(state) == 1
      {state, _} = ActionExecutor.execute(action, state, @host)
      assert loaf_left(state) == 1
    end
  end

  describe "F28 – the buyer is told the money as it stands" do
    defp derive(slug, key, orders, me) do
      ast = template(slug)
      list = if slug == "yard-sale", do: "claims", else: "orders"
      state = %{list => orders, "$context" => %{"caller_id" => me}}
      {:ok, v} = Derivations.compute_derivation(ast["derived_keys"][key], state)
      v
    end

    test "a cancelled paid order is a refund owed, not settled" do
      for slug <- ~w(bake-sale food-truck yard-sale) do
        orders = [%{"id" => "o1", "created_by" => "guest:ada", "total" => 20, "paid" => true, "cancelled" => true}]
        assert derive(slug, "my_refund_owed", orders, "guest:ada") == 20, slug
        assert derive(slug, "my_paid_total", orders, "guest:ada") == 0, slug
      end
    end

    test "a live paid order is settled; another buyer's counts for nothing" do
      orders = [
        %{"id" => "o1", "created_by" => "guest:ada", "total" => 12, "paid" => true},
        %{"id" => "o2", "created_by" => "guest:ben", "total" => 20, "paid" => true, "cancelled" => true}
      ]

      assert derive("bake-sale", "my_paid_total", orders, "guest:ada") == 12
      assert derive("bake-sale", "my_refund_owed", orders, "guest:ada") == 0
    end

    test "'All squared up' shows only with something paid and nothing owed back; the card says when it is" do
      for slug <- ~w(bake-sale food-truck yard-sale) do
        json = Jason.encode!(template(slug))
        assert json =~ ~s("visible_when":"$state.my_paid_total && !$state.my_refund_owed"), slug
        assert json =~ "Cancelled after you paid – ", slug
      end
    end
  end

  describe "F29 – unpaid orders after the sale reach Needs you" do
    test "the row carries See orders, landing on the order list's screen, and survives the desk's filter" do
      {:ok, host} = Accounts.register_user(%{email: "bakery-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
      ast = template("bake-sale")
      {:ok, b} = Sandbox.create_build(%{prompt: "bake sale", raw_code: Jason.encode!(ast), owner_id: host.id, title: "Honey & Hearth"})

      {:ok, b} =
        b
        |> Ecto.Changeset.change(lifecycle: "dated", lifecycle_param: Date.to_iso8601(Date.add(Date.utc_today(), -1)))
        |> Repo.update()

      picked_up = %{"id" => "o2", "created_by" => "guest:ben", "total" => 12, "paid" => false, "status" => "picked up", "lines" => []}
      {:ok, _} = StateServer.update_on(b.id, "internal", fn s -> s = Map.put(s || %{}, "orders", [picked_up]); {s, s} end)

      desk = EventBrief.desk(b.id, viewer: host.id)
      row = Enum.find(desk["rows"], &(&1["id"] == "orders_unpaid"))
      assert row, "no unpaid-orders row on the desk: #{inspect(Enum.map(desk["rows"], & &1["id"]))}"
      assert %{"kind" => "open_orders", "screen" => "manage"} = row["action"]

      needs = AutogenesisWeb.BuildChannel.Mimi.needs(desk["rows"], %{}, b)
      assert Enum.any?(needs, &(&1["id"] == "orders_unpaid"))
    end

    test "a page with no order list to land on keeps the plain line" do
      concern = Autogenesis.Watchers.orders_unpaid(%{orders_unpaid: 1, days_to_go: -1, ended: true}, %{}, nil)
      assert concern.proposal.kind == :none
      landed = Autogenesis.Watchers.orders_unpaid(%{orders_unpaid: 1, days_to_go: -1, ended: true, orders_list: %{screen: "manage"}}, %{}, nil)
      assert landed.proposal.kind == :open_orders
    end
  end

  describe "F30 – a booker keeps their own slot" do
    # Through the real insert path, which refuses a block that brings a
    # validator error.
    defp slots_insert do
      empty = %{"state" => %{}, "screens" => %{"main" => %{"type" => "Page", "children" => []}}}
      {:ok, ast} = Autogenesis.Builds.Draft.apply_node_op(empty, "insert", ["screens", "main", "children", 0], "signup_slots", %{})
      {hd(ast["screens"]["main"]["children"]), ast["actions"]}
    end

    test "the board names its release, and a guest can give back only their own slot" do
      {node, actions} = slots_insert()
      release = actions[node["release_action"]]
      assert release["own_field"] == node["who_key"]

      slots = [
        %{"id" => "s1", "label" => "6:00 PM", "available" => false, "name" => "Leah", "who" => "guest:leah"},
        %{"id" => "s2", "label" => "6:30 PM", "available" => false, "name" => "Sam", "who" => "guest:sam"}
      ]

      key = String.replace_prefix(node["data_source"], "$state.", "")
      run = fn id, ctx, state -> ActionExecutor.execute(Map.put(release, "payload", %{"id" => id}), state, ctx) end

      {state, _} = run.("s1", %{"caller_id" => "guest:leah"}, %{key => slots})
      assert [%{"available" => true, "who" => ""}, %{"available" => false, "who" => "guest:sam"}] = state[key]

      {state, effects} = run.("s2", %{"caller_id" => "guest:leah"}, state)
      assert [_, %{"available" => false, "who" => "guest:sam"}] = state[key]
      assert Enum.any?(effects, &match?({:toast, _, "warning"}, &1))

      {state, _} = run.("s2", %{"caller_id" => 1, "is_owner" => true}, state)
      assert [_, %{"available" => true}] = state[key]
    end
  end

  describe "F31 – the host sets how many slots one person holds" do
    defp board_ast(extra) do
      board =
        Map.merge(
          %{"type" => "SlotBoard", "data_source" => "$state.slots", "book_action" => "take", "who_key" => "who", "nid" => "n_board"},
          extra
        )

      %{"screens" => %{"main" => %{"type" => "Page", "children" => [board]}}, "actions" => %{}}
    end

    @take %{
      "type" => "array_update",
      "target" => "slots",
      "match" => %{"id" => "$action_payload.id", "available" => true},
      "update_payload" => %{"available" => false, "name" => "$context.caller_name", "who" => "$context.caller_id"}
    }

    @held [
      %{"id" => "s1", "available" => false, "who" => "guest:leah"},
      %{"id" => "s2", "available" => true, "who" => ""}
    ]

    defp take(ast, ctx), do: ActionExecutor.execute(Map.put(@take, "payload", %{"id" => "s2"}), %{"slots" => @held}, Map.put(ctx, "ast", ast))

    test "at the limit the next take is refused, and the guest is told why" do
      {state, effects} = take(board_ast(%{"per_person" => 1}), %{"caller_id" => "guest:leah"})
      assert [_, %{"id" => "s2", "available" => true}] = state["slots"]
      assert Enum.any?(effects, &match?({:toast, "You already have one booked – cancel it to pick another.", "warning"}, &1))
    end

    test "under the limit, with no limit, or as a host, it books" do
      for {ast, ctx} <- [
            {board_ast(%{"per_person" => 2}), %{"caller_id" => "guest:leah"}},
            {board_ast(%{}), %{"caller_id" => "guest:leah"}},
            {board_ast(%{"per_person" => 1}), %{"caller_id" => "guest:sam"}},
            {board_ast(%{"per_person" => 1}), %{"caller_id" => 1, "is_owner" => true}}
          ] do
        {state, _} = take(ast, ctx)
        assert [_, %{"id" => "s2", "available" => false}] = state["slots"]
      end
    end

    test "the host's setting is a block prop Make it yours writes, and clears back to no limit" do
      ast = board_ast(%{})
      path = ["screens", "main", "children", 0]
      {:ok, set} = Autogenesis.Builds.Draft.apply_node_op(ast, "set_style", path, "SlotBoard", %{"per_person" => 1, "nid" => "n_board"})
      assert get_in(set, ["screens", "main", "children"]) |> hd() |> Map.get("per_person") == 1
      {:ok, cleared} = Autogenesis.Builds.Draft.apply_node_op(set, "set_style", path, "SlotBoard", %{"per_person" => "", "nid" => "n_board"})
      refute Map.has_key?(hd(get_in(cleared, ["screens", "main", "children"])), "per_person")
    end
  end

  # The third follow-up walks (Journeys 46–47, Juniper Vintage and Linen
  # Studio): F32 See orders landed on Manage's Listings tab; F35 Run it again
  # lost the salon's consultation times.
  describe "F32 – See orders names the ledger itself" do
    test "the row carries the order list's own nid, inside its tab" do
      ast = template("yard-sale") |> Autogenesis.NodeIdentity.stamp()
      ledger = Enum.find(walk(ast["screens"]["manage"]), &(&1["data_source"] == "$state.claims"))
      assert is_binary(ledger["nid"])

      facts = EventBrief.assemble(
          %{title: "Juniper", lifecycle: "dated", lifecycle_param: Date.to_iso8601(Date.utc_today()), start_time: nil, end_time: nil, capacity: nil, rsvp_closed: false, rsvp_deadline: nil},
          ast, %{}, [], 1, Date.utc_today())
      assert facts.orders_list == %{screen: "manage", nid: ledger["nid"]}
    end

    defp walk(%{} = m), do: [m | Enum.flat_map(Map.values(m), &walk/1)]
    defp walk(l) when is_list(l), do: Enum.flat_map(l, &walk/1)
    defp walk(_), do: []
  end

  describe "F35 – a copy keeps the host's appointment times, and nobody on them" do
    test "the slots carry open, with who booked them cleared" do
      {:ok, host} = Accounts.register_user(%{email: "salon-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

      board = %{"type" => "SlotBoard", "data_source" => "$state.slots", "book_action" => "take", "booked_fields" => ["name"], "who_key" => "who", "at_key" => "at"}
      ast = %{"screens" => %{"main" => %{"type" => "Page", "children" => [board]}}, "state" => %{"slots" => []}, "actions" => %{}}
      {:ok, b} = Sandbox.create_build(%{prompt: "salon evening", raw_code: Jason.encode!(ast), owner_id: host.id, title: "Linen Studio"})

      slots = [
        %{"id" => "s1", "label" => "4:30 PM · Consultation", "at" => "2026-10-23T16:30", "available" => false, "name" => "Casey", "who" => "guest:casey"},
        %{"id" => "s2", "label" => "5:00 PM · Consultation", "at" => "2026-10-23T17:00", "available" => true, "name" => "", "who" => ""}
      ]

      {:ok, _} = StateServer.update_on(b.id, "internal", fn s -> s = Map.put(s || %{}, "slots", slots); {s, s} end)
      assert "slots" in Autogenesis.Epochs.host_written(ast)

      {:ok, copy} = Autogenesis.Reuse.fork(Sandbox.get_build!(b.id), host.id)
      {:ok, stored} = StateServer.update_on(copy.id, "internal", fn s -> {s, s} end)

      assert [
               %{"id" => "s1", "label" => "4:30 PM · Consultation", "available" => true, "name" => "", "who" => ""},
               %{"id" => "s2", "label" => "5:00 PM · Consultation", "available" => true}
             ] = stored["slots"]
    end
  end
end
