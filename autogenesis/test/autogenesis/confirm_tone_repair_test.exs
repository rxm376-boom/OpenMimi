defmodule Autogenesis.ConfirmToneRepairTest do
  @moduledoc """
  A confirm's button is red only when its tap destroys something
  (ConfirmToneRepair). The page's dialog used to paint every confirm red, so
  "Crown this call as the winner?" asked in the colour of a delete.
  """

  use ExUnit.Case, async: true

  alias Autogenesis.{ConfirmToneRepair, Templates}

  defp page(button, actions) do
    %{"ui" => %{"type" => "Page", "children" => [button]}, "actions" => actions}
  end

  defp confirm_of(ast), do: hd(ast["ui"]["children"])["confirm"]

  test "a removal anywhere in the action's tree is danger" do
    actions = %{
      "drop" => %{"type" => "sequence", "steps" => [%{"type" => "show_toast"}, "really_drop"]},
      "really_drop" => %{"type" => "conditional", "on_true" => [%{"type" => "collection_delete"}]}
    }

    ast = page(%{"type" => "Button", "action_id" => "drop", "confirm" => "Take this off?"}, actions)

    assert confirm_of(ConfirmToneRepair.repair(ast)) == %{"message" => "Take this off?", "tone" => "danger"}
  end

  test "an action that destroys nothing takes the event's accent, and the words stay" do
    actions = %{"crown" => %{"type" => "update_state", "target" => "$state.winner"}}
    confirm = %{"title" => "Crown the winner?", "confirm_label" => "Crown"}
    ast = page(%{"type" => "Button", "action_id" => "crown", "confirm" => confirm}, actions)

    assert confirm_of(ConfirmToneRepair.repair(ast)) == Map.put(confirm, "tone", "accent")
  end

  test "a control that already says danger stays danger; a tone the tree gives is kept" do
    actions = %{"unclaim" => %{"type" => "array_update"}}
    row_action = %{"label" => "Not bringing it", "tone" => "danger", "action_id" => "unclaim", "confirm" => "Off the list?"}
    assert confirm_of(ConfirmToneRepair.repair(page(row_action, actions)))["tone"] == "danger"

    kept = %{"type" => "Button", "action_id" => "unclaim", "confirm" => %{"tone" => "warning"}}
    assert confirm_of(ConfirmToneRepair.repair(page(kept, actions))) == %{"tone" => "warning"}
  end

  test "idempotent, cycle-safe, and actions are never rewritten" do
    actions = %{"a" => %{"type" => "sequence", "steps" => ["b"]}, "b" => %{"type" => "sequence", "steps" => ["a"]}}
    ast = page(%{"type" => "Button", "action_id" => "a", "confirm" => "Sure?"}, actions)
    once = ConfirmToneRepair.repair(ast)

    assert confirm_of(once)["tone"] == "accent"
    assert ConfirmToneRepair.repair(once) == once
    assert once["actions"] == actions
  end

  describe "the shipped templates, materialized" do
    defp confirms(node, acc \\ [])

    defp confirms(%{"confirm" => c} = node, acc) when is_map(c),
      do: node |> Map.delete("confirm") |> confirms([c | acc])

    defp confirms(node, acc) when is_map(node), do: Enum.reduce(Map.values(node), acc, &confirms/2)
    defp confirms(list, acc) when is_list(list), do: Enum.reduce(list, acc, &confirms/2)
    defp confirms(_other, acc), do: acc

    defp tone_for(slug, message) do
      ast = Templates.materialize_ast(Templates.get_by_slug(slug)["ast"])
      c = Enum.find(confirms(ast), &(&1["message"] == message or &1["title"] == message))
      assert c, "#{slug}: no confirm saying #{inspect(message)}"
      c["tone"]
    end

    test "crowning a winner is not a delete; removing an expense is" do
      assert tone_for("game-day", "Crown this call as the winner?") == "accent"
      assert tone_for("expense-splitter", "Remove this expense for everyone? Balances will recalculate.") == "danger"
    end
  end
end
