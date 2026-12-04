defmodule Autogenesis.SplitCostsTest do
  @moduledoc """
  SPLIT COSTS BY HAND (TOURNAMENT-AND-MONEY-RULINGS §3, Oct 3 2026).

  Walk, Journey 34: the trip's budget logged who paid and nothing worked out
  who owes whom, and "Split costs" was a Mimi tile – a host working by hand
  could not add it at all. It is a ready design now: the platform's
  Settlement over everyone going, with a costs list of its own, or the
  page's own costs when it already logs them (a trip's budget). The Trip
  Planner has it on its budget and, once anything was logged, after the
  trip.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{InsertTemplates, ValidatorSuite}
  alias Autogenesis.Builds.Draft

  @event %{
    "state" => %{},
    "screens" => %{"main" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}}
  }

  # A page that already logs costs with who paid – the Trip Planner's shape.
  @budget %{
    "state" => %{"expenses" => []},
    "actions" => %{
      "load_expenses" => %{"type" => "collection_query", "collection" => "expenses", "target" => "expenses"},
      "add_spend" => %{
        "type" => "sequence",
        "steps" => [
          %{
            "type" => "collection_insert",
            "collection" => "expenses",
            "value_source" => %{"description" => "$local.d", "amount" => "$local.a", "paid_by" => "$context.caller_id"}
          }
        ]
      }
    },
    "screens" => %{"main" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}}
  }

  defp insert(ast) do
    at = length(get_in(ast, ["screens", "main", "children"]))
    Draft.apply_node_op(ast, "insert", ["screens", "main", "children", at], "split_costs", %{})
  end

  defp find_all(%{"type" => t} = n, t), do: [n | find_all(Map.delete(n, "type"), t)]
  defp find_all(%{} = m, t), do: Enum.flat_map(Map.values(m), &find_all(&1, t))
  defp find_all(l, t) when is_list(l), do: Enum.flat_map(l, &find_all(&1, t))
  defp find_all(_, _), do: []

  test "the tile places it by hand, and not twice" do
    entry = Enum.find(InsertTemplates.palette(), &(&1["id"] == "split_costs"))
    assert entry["tier"] == "instant"

    {:ok, with_one} = insert(@event)
    ids = fn ast -> %{raw_code: Jason.encode!(ast)} |> InsertTemplates.palette_for() |> Enum.map(& &1["id"]) end
    assert "split_costs" in ids.(@event)
    refute "split_costs" in ids.(with_one)
  end

  test "on a page with no costs it brings its own list, and lands without a validator error" do
    base = ValidatorSuite.flat(@event)
    assert {:ok, ast} = insert(@event)
    assert MapSet.difference(ValidatorSuite.flat(ast), base) == MapSet.new()

    [settlement] = find_all(ast, "Settlement")
    assert settlement["members_source"] == "$rsvp.going"
    assert settlement["member_id_field"] == "key"
    "$state." <> costs = settlement["expenses_source"]

    # Logging a cost stamps who paid as an identity, and only they remove it.
    add = Enum.find(Map.values(ast["actions"]), &match?(%{"steps" => [%{"type" => "array_push", "target" => ^costs} | _]}, &1))
    assert get_in(add, ["steps", Access.at(0), "value_source", "paid_by"]) == "$context.caller_id"
    remove = Enum.find(Map.values(ast["actions"]), &match?(%{"type" => "array_remove", "target" => ^costs}, &1))
    assert remove["own_only"] == true and remove["own_field"] == "paid_by"
    assert find_all(ast, "NumberInput") != []
  end

  test "on a page that already logs costs, it splits those – no second list" do
    assert {:ok, ast} = insert(@budget)
    [settlement] = find_all(ast, "Settlement")
    assert settlement["expenses_source"] == "$state.expenses"
    assert find_all(ast, "NumberInput") == []
  end

  test "the Trip Planner splits its budget, and says who owes whom after the trip" do
    tpl = Enum.find(Autogenesis.Templates.corpus(), &(&1["slug"] == "trip-planner"))
    ast = tpl["ast"]

    budget = find_all(ast["screens"]["budget"], "Settlement")
    after_page = find_all(ast["screens"]["after"], "Settlement")
    assert [%{"expenses_source" => "$state.expenses", "members_source" => "$rsvp.going"}] = budget
    assert [_] = after_page

    add = get_in(ast, ["actions", "add_spend", "steps", Access.at(0), "value_source"])
    assert add["paid_by"] == "$context.caller_id"
    assert add["paid_by_name"] == "$context.caller_name"
  end
end
