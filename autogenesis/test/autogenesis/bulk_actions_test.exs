defmodule Autogenesis.BulkActionsTest do
  @moduledoc """
  A TABLE'S BULK ACTIONS SEND A PAYLOAD THE TREE DOES NOT SHOW.

  `_bulkActionButton` fires `{"ids": [...]}` with the selection, and the
  doctrine has always taught `"match_value":"$action_payload.ids"` for exactly
  that. But an entry is a TYPELESS MAP, indistinguishable in shape from a row
  action, so `ActionShapeValidator` read it as "this control sends nothing" and
  rejected a build for following the doctrine.

  That is the most expensive kind of wrong. A false rejection does not merely
  fail — it goes to `fix_code`, which spends a model call and a whole prefix
  teaching the builder to break working code. Found by a route-test build
  (Sep 2026) whose only real fault was doing what it was told.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionShapeValidator

  defp page(bulk, action) do
    %{
      "initial_screen" => "home",
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "Table",
              "collection" => "results",
              "selectable" => true,
              "bulk_actions" => [bulk],
              "columns" => [%{"header" => "Team", "key" => "name"}]
            }
          ]
        }
      },
      "state" => %{"results" => []},
      "schemas" => %{"results" => %{"name" => "text"}},
      "actions" => %{"wipe" => action}
    }
  end

  defp bulk(over \\ %{}),
    do: Map.merge(%{"label" => "Delete", "action_id" => "wipe", "tone" => "danger"}, over)

  defp delete(match),
    do: %{"type" => "collection_delete", "collection" => "results", "match_key" => "id", "match_value" => match}

  defp errors(ast) do
    case ActionShapeValidator.validate(ast) do
      :ok -> []
      {:error, errs} -> errs
    end
  end

  test "the shape the doctrine teaches is accepted" do
    assert errors(page(bulk(), delete("$action_payload.ids"))) == []
  end

  test "a bulk action reading a key nobody sends is still caught" do
    errs = errors(page(bulk(), delete("$action_payload.chosen")))

    assert Enum.any?(errs, &String.contains?(&1, "$action_payload.chosen")),
           "the check must keep its teeth — it only stops biting the key the platform always provides"
  end

  test "an entry may declare payload keys of its own, and they count" do
    entry = bulk(%{"action_payload" => %{"reason" => "cleanup"}})

    assert errors(page(entry, delete("$action_payload.reason"))) == []
    assert errors(page(entry, delete("$action_payload.ids"))) == []
  end

  # The renderer is the contract here, so pin it from this side too: if the key
  # it sends ever changes, this test names the doctrine and the validator that
  # would both need to move with it.
  test "the renderer still sends the selection under \"ids\"" do
    path = Path.expand("../../../autogenesis_frontend/lib/renderer/ast_renderer.dart", __DIR__)

    if File.exists?(path) do
      src = Autogenesis.SourceText.read!(path)

      assert src =~ ~r/onAction\?\.call\(actionId,\s*\{'ids':\s*selected\.toList\(\)\}\)/,
             "the bulk action's implicit payload changed shape — ActionShapeValidator's " <>
               "bulk_payload/1 and the POWER-TABLE doctrine both name \"ids\""
    end
  end
end
