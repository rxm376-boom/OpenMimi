defmodule Autogenesis.SingleRowSeedTest do
  @moduledoc """
  WALK-LOG journey 7: a full rewrite left the day-of schedule seeded as
  `{"id" => "i1", "title" => "Doors open"}` – one row where the list goes.
  Both engines read a map as an empty list: the schedule and its list each
  said "No schedule yet". The repair makes it the list of one it was.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.AstRepair
  alias Autogenesis.AstRepair.Bindings

  defp page(state, children) do
    %{
      "initial_screen" => "home",
      "state" => state,
      "actions" => %{},
      "screens" => %{"home" => %{"type" => "Page", "children" => children}}
    }
  end

  @row %{"id" => "i1", "title" => "Doors open", "at" => ""}

  test "a row-reading block's seed that is one row becomes a list of it" do
    ast =
      page(%{"schedule" => @row}, [
        %{"type" => "Section", "children" => [%{"type" => "Agenda", "data_source" => "$state.schedule"}]}
      ])

    assert Bindings.wrap_single_row_seeds(ast)["state"]["schedule"] == [@row]
    # And it runs as part of the repair pass every model output goes through.
    assert AstRepair.repair_all(ast)["state"]["schedule"] == [@row]
  end

  test "a keyed map, a list already, and a map nothing reads as rows are left alone" do
    reactions = %{"post1" => %{"👍" => 2}}
    lookup = %{"id" => "x", "nested" => %{"a" => 1}}

    ast =
      page(%{"reactions" => reactions, "items" => [@row], "lookup" => lookup, "profile" => @row}, [
        %{"type" => "ReactionBar", "data_source" => "$state.reactions"},
        %{"type" => "List", "data_source" => "$state.items"},
        %{"type" => "List", "data_source" => "$state.lookup"},
        %{"type" => "Text", "content" => "$state.profile.title"}
      ])

    state = Bindings.wrap_single_row_seeds(ast)["state"]
    assert state["reactions"] == reactions
    assert state["items"] == [@row]
    assert state["lookup"] == lookup
    assert state["profile"] == @row
  end
end
