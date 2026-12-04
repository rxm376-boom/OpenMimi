defmodule Autogenesis.BoundHiddenRepairTest do
  @moduledoc """
  "hidden" is the host's hide switch: the renderer hides a node only when it
  is the literal `true`. The doctrine once taught `"hidden": "$state.done"` as
  the done-state swap, which never hides anything (doctrine test, Sep 30
  2026). `normalize_gating_vocab` folds a BOUND hidden onto `hidden_when`
  and leaves the host's literal switch alone.
  """

  use ExUnit.Case, async: true

  alias Autogenesis.AstRepair.Navigation

  defp page(button) do
    %{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => [button]}}}
  end

  defp button(ast), do: hd(ast["screens"]["home"]["children"])

  test "a bound hidden becomes hidden_when" do
    out = Navigation.normalize_gating_vocab(page(%{"type" => "Button", "label" => "Log", "hidden" => "$state.logged_today"}))

    assert button(out)["hidden_when"] == "$state.logged_today"
    refute Map.has_key?(button(out), "hidden")
  end

  test "the host's literal hide switch is untouched" do
    out = Navigation.normalize_gating_vocab(page(%{"type" => "Button", "label" => "Log", "hidden" => true}))

    assert button(out)["hidden"] == true
    refute Map.has_key?(button(out), "hidden_when")
  end

  test "an authored hidden_when wins over a bound hidden" do
    out =
      Navigation.normalize_gating_vocab(
        page(%{"type" => "Button", "label" => "Log", "hidden" => "$state.a", "hidden_when" => "$state.b"})
      )

    assert button(out)["hidden_when"] == "$state.b"
    refute Map.has_key?(button(out), "hidden")
  end
end
