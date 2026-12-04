defmodule Autogenesis.GroupOnSourceTest do
  @moduledoc """
  The review of Journeys 35–36: a board that groups reads `source`.
  `data_source` is rows already counted, and a `group_by` beside it is
  ignored by both engines – the Meal Train's "Who cooked" was two blank
  numbered rows. The templates were fixed by hand; this is the same repair
  for every page the model writes.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.AstRepair
  alias Autogenesis.AstRepair.Bindings

  defp page(children) do
    %{
      "initial_screen" => "home",
      "state" => %{"meals" => [%{"id" => "m1", "cook_name" => "Rosa"}], "totals" => [%{"label" => "Rosa", "value" => 1}]},
      "actions" => %{},
      "screens" => %{"home" => %{"type" => "Page", "children" => children}}
    }
  end

  defp board(ast), do: hd(ast["screens"]["home"]["children"])

  test "a board grouping a data_source reads it as its source" do
    ast = page([%{"type" => "Leaderboard", "data_source" => "$state.meals", "group_by" => "cook_name"}])

    assert %{"source" => "$state.meals", "group_by" => "cook_name"} = b = board(Bindings.group_on_source(ast))
    refute Map.has_key?(b, "data_source")
    # And it runs as part of the repair pass every model output goes through.
    assert board(AstRepair.repair_all(ast))["source"] == "$state.meals"
  end

  test "a counted data_source, an existing source, and a non-board are left alone" do
    counted = %{"type" => "Leaderboard", "data_source" => "$state.totals"}
    both = %{"type" => "Chart", "data_source" => "$state.totals", "source" => "$state.meals", "group_by" => "cook_name"}
    list = %{"type" => "List", "data_source" => "$state.meals", "group_by" => "cook_name"}

    out = Bindings.group_on_source(page([counted, both, list]))["screens"]["home"]["children"]
    assert out == [counted, both, list]
  end
end
