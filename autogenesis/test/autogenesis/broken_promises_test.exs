defmodule Autogenesis.BrokenPromisesTest do
  @moduledoc """
  PRODUCT-FLOW "What we found" – broken product promises. The pure halves:
  checkout prices from the page, the validator asks where they live, and the
  pass's funnel rows are allowed events.

  Not covered here: `AutoChase.send/4` and `Care.act/4` send through the
  executor and the database, and the escalation hands a job to the builds
  queue. `manager_test.exs` covers the quiet row keeping one id.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor.Derivations
  alias Autogenesis.{ActionShapeValidator, Funnel}

  @act %{"line_match_field" => "item_id", "line_price_field" => "price_num"}
  # The device says a penny. The page says otherwise.
  @lines [%{"item_id" => "a", "qty" => 2, "price_num" => 0.01}, %{"item_id" => "b", "qty" => 1, "price_num" => 0.01}]
  @menu [%{"id" => "a", "price_num" => 5}, %{"id" => "b", "price_num" => "$3.50"}]

  describe "checkout prices come from the page" do
    test "a declared price_list" do
      assert {:ok, [5, 3.5], "price_list"} =
               Derivations.checkout_unit_prices(@lines, Map.put(@act, "price_list", "menu"), %{"menu" => @menu}, nil)
    end

    test "stock rows, at stock_price_field" do
      stock = [%{"id" => "a", "cost" => 7}, %{"id" => "b", "cost" => 1}]
      act = Map.merge(@act, %{"stock" => "items", "stock_price_field" => "cost"})

      assert {:ok, [7, 1], "stock"} = Derivations.checkout_unit_prices(@lines, act, %{}, stock)
    end

    test "an older page with no declared list uses the one list holding every item" do
      state = %{"menu" => @menu, "orders" => [], "$context" => %{}}

      assert {:ok, [5, 3.5], "inferred"} = Derivations.checkout_unit_prices(@lines, @act, state, nil)
    end

    test "never the device's price" do
      assert {:unpriced, "none"} = Derivations.checkout_unit_prices(@lines, @act, %{"orders" => []}, nil)

      unknown = @lines ++ [%{"item_id" => "made-up", "price_num" => 1}]

      assert {:unpriced, "price_list"} =
               Derivations.checkout_unit_prices(unknown, Map.put(@act, "price_list", "menu"), %{"menu" => @menu}, nil)

      assert {:unpriced, "price_list"} =
               Derivations.checkout_unit_prices([%{"qty" => 1, "price_num" => 1}], Map.put(@act, "price_list", "menu"), %{"menu" => @menu}, nil)
    end
  end

  test "the validator asks a checkout where its prices live" do
    assert ActionShapeValidator.either_or_keys()["checkout"] == [~w(stock price_list)]
  end

  test "the pass's funnel rows are allowed events" do
    for e <- ~w(chase_capped checkout_settled checkout_refused addition_escalated),
        do: assert(e in Funnel.events(), e)
  end
end
