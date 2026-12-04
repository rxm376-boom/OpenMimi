defmodule Autogenesis.LocalDerivedFreshTest do
  @moduledoc """
  WALK-LOG Journey 31: a derived key built from `$local` is what the action
  dispatching NOW sees. Camping Weekend's claim copied the picked line's name
  (`array_find` over `$local.line_pick`) into the claim, and derived keys only
  recomputed AFTER a dispatch – so every claim saved the pick before it, or
  nothing. Potluck's course and the gathering shell's item copy the same way.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor

  @ast %{
    "derived_keys" => %{
      "picked_label" => %{"from" => "array_find", "source" => "kit", "match_key" => "id", "match_value" => "$local.pick", "field" => "label", "default" => ""}
    },
    "actions" => %{
      "claim" => %{"type" => "array_push", "target" => "claims", "value_source" => %{"line" => "$state.picked_label"}}
    }
  }

  @state %{"kit" => [%{"id" => "wood", "label" => "Firewood"}, %{"id" => "gas", "label" => "Gas"}], "claims" => [], "picked_label" => ""}

  defp claim(state, pick) do
    {s, _} = ActionExecutor.execute(@ast["actions"]["claim"], state, %{"ast" => @ast, "local_state" => %{"pick" => pick}})
    s
  end

  test "the claim saves the line picked for THIS tap, not the one before" do
    s = claim(@state, "wood")
    s = claim(s, "gas")
    assert Enum.map(s["claims"], & &1["line"]) == ["Firewood", "Gas"]
  end
end
