defmodule Autogenesis.FifthFollowupWalksTest do
  @moduledoc """
  The fourth and fifth follow-up walks of Oct 10–11 2026 (Journeys 48–51:
  Morrow Archive, Harbour Studio, Cedar & Ink, Stillwater;
  MANUAL-LIFECYCLE-AUDIT-2026-10-09's last two sections): the server's half.

    * F36 – a fresh Yard Sale listing never recorded what it started with,
      so Run it again could not offer "Start full again".
    * F41 – a lot marked paid, reopened and won by somebody else read Paid
      for the new winner, who owed nothing.
    * F42 – the auction's NextUp on the host's Manage page hid Date & place
      from the public page that had none.
    * F43 – After called an open lot's high bid "the bid that took it".
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{ActionExecutor, InsertTemplates}
  alias Autogenesis.ActionExecutor.Values

  defp template(slug), do: "priv/templates/#{slug}.json" |> File.read!() |> Jason.decode!() |> Map.fetch!("ast")

  defp run(ast, id, state, ctx, payload \\ nil) do
    action = ast["actions"][id] |> Map.put("payload", payload)
    ActionExecutor.execute(action, state, Map.put(ctx, "ast", ast))
  end

  describe "F36 – a listing remembers what it started with" do
    setup do
      {:ok, ast: template("yard-sale"), host: %{"caller_id" => 1, "is_owner" => true, "is_host" => true}}
    end

    test "the ordinary listing form writes qty_start beside qty_left", %{ast: ast, host: host} do
      payload = %{"name" => "Walnut lounge chair", "price" => 95, "qty_left" => 1, "category" => "Furniture"}
      {state, _} = run(ast, "add_item", %{"items" => []}, host, payload)
      assert [%{"qty_left" => 1, "qty_start" => 1}] = state["items"]
    end

    test "+1 raises the baseline too, so Start full again never takes stock away", %{ast: ast, host: host} do
      state = %{"items" => [%{"id" => "lamp", "qty_left" => 2, "qty_start" => 2}]}
      {state, _} = run(ast, "restock", state, host, %{"id" => "lamp"})
      assert [%{"qty_left" => 3, "qty_start" => 3}] = state["items"]
    end
  end

  describe "F41 – a Paid mark belongs to the winner it was marked for" do
    setup do
      ast = template("silent-auction")
      lot = %{"id" => "vessel", "title" => "Salt-glaze vessel", "min_bid" => 50, "high_bid" => 0,
              "high_bidder_id" => "", "high_bidder_name" => "", "status" => "open", "paid" => false}

      {:ok,
       ast: ast,
       state: %{"lots" => [lot], "bids" => [], "bidding_open" => true},
       host: %{"caller_id" => 1, "is_owner" => true, "is_host" => true}}
    end

    defp bid(ast, state, who, name, amount) do
      ctx = %{"caller_id" => who, "caller_name" => name, "local_state" => %{"selected_lot_id" => "vessel", "bid_amount" => amount}}
      run(ast, "place_bid", state, ctx)
    end

    defp lot(state), do: hd(state["lots"])

    defp owed(ast, state, who) do
      state
      |> Map.put("$context", %{"caller_id" => who})
      |> Values.recompute_derived_keys(ast)
      |> Map.get("my_owed")
    end

    test "close, mark paid, reopen, a new winner: the new winner owes; who paid stays on the row",
         %{ast: ast, state: state, host: host} do
      {state, _} = bid(ast, state, "guest:bea", "Bea", 120)
      {state, _} = run(ast, "close_lot", state, host, %{"id" => "vessel", "title" => "Salt-glaze vessel", "winner_id" => "guest:bea", "winner_name" => "Bea"})
      assert owed(ast, state, "guest:bea") == 120

      {state, _} = run(ast, "mark_paid", state, host, %{"id" => "vessel", "winner_name" => "Bea", "amount" => 120})
      assert %{"paid" => true, "paid_by" => "Bea", "paid_amount" => 120} = lot(state)
      assert owed(ast, state, "guest:bea") == 0

      {state, _} = run(ast, "reopen_lot", state, host, "vessel")
      # Reopening alone settles nothing new: the same winner is still paid.
      assert lot(state)["paid"] == true

      {state, _} = bid(ast, state, "guest:alex", "Alex", 150)
      assert %{"paid" => false, "paid_by" => "Bea", "paid_amount" => 120, "high_bidder_id" => "guest:alex"} = lot(state)

      {state, _} = run(ast, "close_lot", state, host, %{"id" => "vessel", "title" => "Salt-glaze vessel", "winner_id" => "guest:alex", "winner_name" => "Alex"})
      assert owed(ast, state, "guest:alex") == 150
      assert owed(ast, state, "guest:bea") == 0
    end

    test "the lead changing on a paid lot tells the owner who had paid" do
      steps = get_in(template("silent-auction"), ["actions", "place_bid"]) |> inspect()
      assert steps =~ ~s("condition" => "$state.current_lot.paid")
      assert steps =~ "$state.current_lot.paid_by had paid for"
      assert steps =~ ~s("to" => "$owner")
    end

    test "Reopen asks first, and Mark paid sends who and how much", %{ast: ast} do
      row = get_in(ast, ["screens", "manage", "children"]) |> inspect()
      assert row =~ "it stops being marked paid"
      assert row =~ ~s("winner_name" => "$ml.high_bidder_name")
    end
  end

  describe "a conditional with one branch" do
    test "runs its on_true with no on_false, and does nothing when false" do
      action = %{
        "type" => "conditional",
        "condition" => "$state.paid",
        "on_true" => [%{"type" => "update_state", "target" => "told", "value_source" => "yes"}]
      }

      assert {%{"told" => "yes"}, _} = ActionExecutor.execute(action, %{"paid" => true, "told" => ""}, %{})
      assert {%{"told" => ""}, _} = ActionExecutor.execute(action, %{"paid" => false, "told" => ""}, %{})
    end
  end

  describe "F43 – After counts what sold" do
    test "the recap is the sold lots at their price, with money formatted; open lots are said apart" do
      after_page = get_in(template("silent-auction"), ["screens", "after"]) |> inspect()
      refute after_page =~ ~s("source" => "$state.bids")
      assert after_page =~ ~s("value" => "$state.raised | currency")
      assert after_page =~ ~s("trailing" => "$won.high_bid | currency")
      assert after_page =~ ~s("visible_when" => "$state.open_lot_count > 0")
    end
  end

  describe "the checkout's changed-price line says the money" do
    @checkout %{
      "type" => "checkout",
      "cart" => "$local.cart",
      "line_match_field" => "item_id",
      "line_qty_field" => "qty",
      "stock" => "items",
      "stock_match_key" => "id",
      "stock_field" => "qty_left",
      "stock_price_field" => "price",
      "record_to" => "claims",
      "total_field" => "total"
    }

    test "with no event currency, in the buyer's own – what their page shows" do
      state = %{"items" => [%{"id" => "chair", "name" => "Walnut chair", "price" => 70, "qty_left" => 1}], "claims" => []}
      cart = [%{"id" => "l1", "item_id" => "chair", "name" => "Walnut chair", "price" => 95, "qty" => 1}]
      # A shop holds stock only for a real name and an email (owner, Oct 12 2026).
      ctx = %{"caller_id" => "guest:riley", "caller_name" => "Riley", "caller_email" => "riley@example.com",
              "caller_currency" => "USD", "local_state" => %{"cart" => cart}}

      {_, effects} = ActionExecutor.execute(@checkout, state, ctx)
      assert Enum.any?(effects, &match?({:toast, "Prices changed since you added them – your order came to $70.", "info"}, &1))
    end
  end

  describe "Run it again brings an auction's unsold lots" do
    setup do
      {:ok, ast: template("silent-auction")}
    end

    test "the auction's lot list is read off its host add", %{ast: ast} do
      assert [%{source: "lots", fresh: fresh}] = Autogenesis.Lots.specs(ast)
      assert fresh == %{"high_bid" => 0, "high_bidder_id" => "", "high_bidder_name" => "", "status" => "open", "paid" => false}
    end

    test "sold lots stay behind; an open lot comes back as posted", %{ast: ast} do
      lots = [
        %{"id" => "a", "title" => "Salt-glaze vessel", "min_bid" => 50, "high_bid" => 150, "high_bidder_id" => "guest:alex",
          "high_bidder_name" => "Alex", "status" => "sold", "paid" => true, "paid_by" => "Bea", "paid_amount" => 120},
        %{"id" => "b", "title" => "Botanical print", "description" => "A fern study", "min_bid" => 30, "high_bid" => 60,
          "high_bidder_id" => "guest:bea", "high_bidder_name" => "Bea", "status" => "open", "paid" => false}
      ]

      assert Autogenesis.Lots.unsold_count(ast, %{"lots" => lots}) == 1

      assert %{"lots" => [print]} = Autogenesis.Lots.carry_unsold(%{"lots" => lots}, ast)
      assert print == %{"id" => "b", "title" => "Botanical print", "description" => "A fern study", "min_bid" => 30,
                        "high_bid" => 0, "high_bidder_id" => "", "high_bidder_name" => "", "status" => "open", "paid" => false}
    end

    test "a page with no host-added bid list has no lots" do
      refute Enum.any?(Autogenesis.Lots.specs(template("yard-sale")))
      refute Enum.any?(Autogenesis.Lots.specs(template("book-club")))
    end
  end

  describe "a leaderboard's numbers" do
    test "the host may set money or plain; only on a leaderboard" do
      set = fn node, props ->
        ast = %{"screens" => %{"main" => %{"type" => "Page", "children" => [Map.put(node, "nid", "n1")]}}}
        {:ok, out} = Autogenesis.Builds.Draft.apply_node_op(ast, "set_style", ["screens", "main", "children", 0], node["type"], Map.put(props, "nid", "n1"))
        hd(out["screens"]["main"]["children"])
      end

      assert set.(%{"type" => "Leaderboard", "source" => "$state.lots"}, %{"value_format" => "currency"})["value_format"] == "currency"
      refute Map.has_key?(set.(%{"type" => "Leaderboard", "source" => "$state.lots"}, %{"value_format" => "euros"}), "value_format")
      refute Map.has_key?(set.(%{"type" => "List", "data_source" => "$state.lots"}, %{"value_format" => "currency"}), "value_format")
    end
  end

  describe "F42 – one Date & place per page" do
    defp ids(ast), do: %{raw_code: Jason.encode!(ast)} |> InsertTemplates.palette_for() |> Map.new(&{&1["id"], &1})

    test "the auction's Manage NextUp no longer hides the tile from its public page" do
      offered = ids(template("silent-auction"))
      assert %{"one_per_page" => "NextUp"} = offered["next_up"]
    end

    test "a page per screen, each with one: not offered" do
      ast = %{"screens" => %{"a" => %{"type" => "Page", "children" => [%{"type" => "NextUp"}]},
                             "b" => %{"type" => "Page", "children" => [%{"type" => "NextUp"}]},
                             "sheet" => %{"type" => "Page", "present" => "sheet", "children" => []}}}
      refute Map.has_key?(ids(ast), "next_up")
    end
  end
end
