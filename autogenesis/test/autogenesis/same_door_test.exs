defmodule Autogenesis.SameDoorTest do
  @moduledoc """
  ONE DOOR, EVERY BOX (AskDoors, owner Sep 29 2026; held to it Sep 30).
  The desk and Make it yours ask Mimi through one vocabulary, and neither
  ever answers "go and do it over there":

    * a sentence on the desk's "Watch it" with no trigger ("add PB sandwiches
      to the lunch description") comes back as the desk's own edit card,
      carrying the host's words – never a sentence sending them elsewhere;
    * the builder's note hands the desk its part through the reply's one-tap
      handoff, taught from the AskDoors table – never hand-written
      directions to screens and buttons.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Repo, Sandbox, Watch}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} = Accounts.register_user(%{email: "door-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
    ast = %{"initial_screen" => "home", "state" => %{}, "actions" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "Sandwiches from 12:30."}]}}}
    {:ok, build} = Sandbox.create_build(%{prompt: "cleanup", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Beach Clean-up"})
    %{owner: owner, build: Sandbox.get_build!(build.id)}
  end

  defp reader(shape), do: fn _system, _user, _tool, _opts -> {:ok, shape, %{}} end
  defp router(decision), do: fn _system, _user, _tool -> {:ok, decision, %{input_tokens: 0, output_tokens: 0}} end

  test "no trigger on the desk: the desk's edit card with the host's words", %{owner: owner, build: build} do
    words = "add PB sandwiches to the lunch description"

    assert {:ok, reply} =
             Watch.preview(build, owner.id, words,
               tool_call: reader(%{"kind" => "none"}),
               router_call: router(%{"kind" => "now"})
             )

    assert reply["kind"] == "edit_now"
    assert reply["edit"] == words
    refute Map.has_key?(reply, "token"), "nothing is held: the tap is the page edit itself"
  end

  test "an automation being changed is not turned into a page edit", %{owner: owner, build: build} do
    assert {:error, msg} =
             Watch.preview(build, owner.id, "add PB sandwiches to the lunch description",
               tool_call: reader(%{"kind" => "none"}),
               router_call: router(%{"kind" => "now"}),
               replaces: "auto:scheduled:1"
             )

    refute msg =~ "Make it yours"
  end

  test "the note is taught the desk's part from AskDoors, not directions" do
    src = Autogenesis.SourceText.read!("lib/autogenesis/ai.ex")
    assert src =~ "\#{Autogenesis.AskDoors.desk_words()}"
    refute src =~ "People, the menu on their row"
    refute src =~ "ask for it in Make it yours"

    router = Autogenesis.SourceText.read!("lib/autogenesis/automation_router.ex")
    refute router =~ "ask for it in Make it yours"
  end

  # The router's "this event doesn't track that" answer once sent the host to
  # a "✨ Improve button" that no longer exists (stress pass, Sep 30 2026).
  test "a sentence Mimi can't watch for says so, and points nowhere" do
    msg = Autogenesis.Notifications.evolve_app_msg()
    refute msg =~ "Improve"
    refute msg =~ ~r/\bapp\b/
    refute msg =~ "global notifications"
  end
end
