defmodule Autogenesis.SettleUpTest do
  @moduledoc """
  THE PAYMENTS STILL OPEN, AS THE PAGE SHOWS THEM.

  Review of Journeys 33–34 (Oct 3 2026): the desk's "N transfers still to
  settle" counted the rows of the settle-up's marked-paid list – the payments
  already MADE. A trip where three friends owed the organizer said nothing,
  and every "mark paid" made the number go up. The desk now reads
  `open_transfers/3`, the same sums the Settlement draws (and the Pay check
  already ran): nothing before a cost, a transfer per debt, one fewer for
  each payment marked paid.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.SettleUp

  @node %{
    "type" => "Settlement",
    "members_source" => "$state.members",
    "expenses_source" => "$state.costs",
    "settlements_source" => "$state.settlements",
    "amount_field" => "amount",
    "payer_field" => "paid_by",
    "member_name_field" => "name"
  }

  @ast %{"screens" => %{"home" => %{"type" => "Page", "children" => [@node]}}}

  @members [%{"name" => "Noor"}, %{"name" => "Jules"}, %{"name" => "Marcus"}]

  defp open(costs, paid) do
    SettleUp.open_transfers(%{id: 0}, @ast, %{"members" => @members, "costs" => costs, "settlements" => paid})
  end

  test "nothing logged, nothing open" do
    assert open([], []) == 0
  end

  test "one cost: a transfer per person who owes, one fewer for each marked paid" do
    cabin = [%{"amount" => 90, "paid_by" => "Noor"}]
    assert open(cabin, []) == 2
    assert open(cabin, [%{"from" => "Jules", "to" => "Noor", "amount" => 30}]) == 1

    assert open(cabin, [
             %{"from" => "Jules", "to" => "Noor", "amount" => 30},
             %{"from" => "Marcus", "to" => "Noor", "amount" => 30}
           ]) == 0
  end

  # The renderer's Journey 31 rule, now the server's too: a host who never
  # tapped Going but paid for the cabin is in the split.
  test "whoever paid is in the split, on the roster or not" do
    transfers =
      SettleUp.transfers_for(@node, [%{"name" => "Jules"}, %{"name" => "Marcus"}], [%{"amount" => 90, "paid_by" => "Noor"}], [])

    assert Enum.sort(transfers) == [{"Jules", "Noor"}, {"Marcus", "Noor"}]
  end

  test "a page with no settle-up has nothing open" do
    assert SettleUp.open_transfers(%{id: 0}, %{"screens" => %{}}, %{}) == 0
  end
end
