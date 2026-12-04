defmodule Autogenesis.DeferredClearRepairTest do
  @moduledoc """
  WALK-LOG journey 4: Taco Night's "I'm bringing it" emptied the note in its
  first step and then told the host "<name> is bringing <the note>" – read
  empty, delivered as "Bo is bringing 0". A clear a later step still reads
  moves to the end of the sequence.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.AstRepair
  alias Autogenesis.AstRepair.Forms

  # The page's own action, as generated.
  @bring_it %{
    "type" => "sequence",
    "open_to" => "everyone",
    "steps" => [
      %{
        "type" => "collection_insert",
        "collection" => "brings",
        "clear_bind" => ["$local.what_draft"],
        "value_source" => %{"what" => "$local.what_draft", "name" => "$context.caller_name"}
      },
      %{"type" => "notify", "to" => "$owner", "message" => "$context.caller_name is bringing $local.what_draft"},
      %{"type" => "show_toast", "message" => "You are on the list – thank you!"}
    ]
  }

  defp ast(action), do: %{"actions" => %{"bring_it" => action}}

  test "a clear a later step reads is moved after every reader" do
    steps = Forms.defer_clears_read_later(ast(@bring_it))["actions"]["bring_it"]["steps"]

    refute Map.has_key?(hd(steps), "clear_bind")
    assert List.last(steps) == %{"type" => "clear_state", "target" => "$local.what_draft"}
    assert Enum.at(steps, 1)["type"] == "notify"
  end

  test "a clear nothing later reads stays where it was" do
    quiet = put_in(@bring_it, ["steps", Access.at(1), "message"], "Someone signed up")
    steps = Forms.defer_clears_read_later(ast(quiet))["actions"]["bring_it"]["steps"]

    assert hd(steps)["clear_bind"] == ["$local.what_draft"]
    refute Enum.any?(steps, &(&1["type"] == "clear_state"))
  end

  test "a longer name is not mistaken for the cleared one" do
    other = put_in(@bring_it, ["steps", Access.at(1), "message"], "$local.what_draft_2 is open")
    steps = Forms.defer_clears_read_later(ast(other))["actions"]["bring_it"]["steps"]
    assert hd(steps)["clear_bind"] == ["$local.what_draft"]
  end

  test "a sentence a person reads prints a blank as blank; a condition keeps its 0" do
    state = %{"what" => ""}
    assert Autogenesis.ActionExecutor.inject_text("Bo is bringing $state.what", state) == "Bo is bringing "
    assert Autogenesis.ActionExecutor.inject_state_into_string("$state.what > 1", state) == "0 > 1"
  end

  test "it is idempotent, and it runs in the repair pipeline" do
    once = Forms.defer_clears_read_later(ast(@bring_it))
    assert Forms.defer_clears_read_later(once) == once

    src = Autogenesis.SourceText.read!("lib/autogenesis/ast_repair.ex")
    assert src =~ ~s|{"defer_clears_read_later", &Autogenesis.AstRepair.Forms.defer_clears_read_later/1}|
    repaired = AstRepair.repair_all(Map.merge(%{"initial_screen" => "home", "screens" => %{}}, ast(@bring_it)))
    assert List.last(repaired["actions"]["bring_it"]["steps"])["type"] == "clear_state"
  end
end
