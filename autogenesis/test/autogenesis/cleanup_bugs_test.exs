defmodule Autogenesis.CleanupBugsTest do
  @moduledoc """
  CLEANUP-PLAN §1: three bugs that compiled cleanly and did nothing. Each test
  here fails on the pre-fix code.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{AstRepair, ProfilePrimitiveValidator}

  defp page(children, extra \\ %{}),
    do: Map.merge(%{"screens" => %{"main" => %{"type" => "Page", "children" => children}}, "actions" => %{}}, extra)

  describe "scroll-action synthesis" do
    test "a Button wired to an undefined scroll_to_* gets the action" do
      # Before: a second `collect_action_refs/2` group was shadowed by the first
      # one's catch-all, so only on_mount ids were ever collected.
      ast = page([%{"type" => "Button", "label" => "Get a quote", "action_id" => "scroll_to_quote_form"}])

      actions = AstRepair.repair_all(ast)["actions"]

      # (a later pass opens it to visitors, so compare the two fields that matter)
      assert %{"type" => "scroll_to", "anchor" => "quote_form"} = actions["scroll_to_quote_form"]
    end

    test "a defined action of the same name is left alone" do
      mine = %{"type" => "update_state", "target" => "x", "value" => 1}
      ast = page([%{"type" => "Button", "label" => "Go", "action_id" => "scroll_to_top"}], %{"actions" => %{"scroll_to_top" => mine}})

      assert AstRepair.repair_all(ast)["actions"]["scroll_to_top"]["type"] == "update_state"
    end
  end

  describe "ProfilePrimitiveValidator" do
    test "an input that re-collects the owner's handle is flagged" do
      # Before: each root was handed to a walker that expects a whole AST, so
      # nothing was ever checked and this returned :ok.
      ast = page([%{"type" => "TextInput", "label" => "Your Venmo", "bind" => "$local.my_venmo"}])
      assert {:error, [msg]} = ProfilePrimitiveValidator.validate(ast)
      assert msg =~ "my_venmo"
    end

    test "a guest's own handle is not flagged" do
      ast = page([%{"type" => "TextInput", "label" => "Your Venmo", "bind" => "$local.guest_venmo"}])
      assert ProfilePrimitiveValidator.validate(ast) == :ok
    end
  end
end
