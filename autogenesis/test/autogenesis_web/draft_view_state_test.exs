defmodule AutogenesisWeb.DraftViewStateTest do
  # WALK-LOG journey 6: the host's page shows their waiting edits, but its
  # state came from the published event – so the day-of schedule Mimi had
  # drafted drew with no title and a blank "Add to schedule" button. The draft
  # view now carries the draft's own starting values for keys the live event
  # does not have; what people wrote always wins.
  #
  # WALK-LOG journey 7 refined the WORDS (`_cN`): after an AI edit the draft
  # renumbers them and Save publishes the draft's (clearing the live ones), so
  # the view reads the draft's – a guestbook drew under "Host tools" otherwise.
  # A draft of hand edits keeps the live numbering, and the live words stand.
  use ExUnit.Case

  alias Autogenesis.{NodeIdentity, Repo, Sandbox}
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel.Support

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "draftview-#{unique}@example.com"})

    live =
      NodeIdentity.stamp(%{
        "initial_screen" => "home",
        "state" => %{"_c1" => "What we still need", "items" => []},
        "actions" => %{},
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Section", "title" => "$state._c1", "children" => []}]}}
      })

    {:ok, build} =
      Sandbox.create_build(%{prompt: "dinner", raw_code: Jason.encode!(live), owner_id: owner.id, title: "Dinner", icon: "🍝"})

    %{build: build, live: live}
  end

  defp drafted(live) do
    live
    |> put_in(["state", "_c2"], "Taco night schedule")
    |> put_in(["state", "_c1"], "Renumbered words")
    |> update_in(["screens", "home", "children"], &(&1 ++ [%{"type" => "Section", "title" => "$state._c2", "children" => []}]))
  end

  @payload %{state: %{"_c1" => "What we still need", "items" => [%{"label" => "Salsa"}]}}

  test "a drafted section's words reach the host; the live data wins; after an AI edit the draft's words do", %{build: build, live: live} do
    Draft.start(build.id)
    Draft.put_ast(build.id, Jason.encode!(drafted(live)), "evolve")

    payload = Map.put(@payload, :ast, live)
    view = Support.apply_draft_view(payload, Sandbox.get_build!(build.id), true, true)

    assert view.state["_c2"] == "Taco night schedule"
    assert view.state["_c1"] == "Renumbered words"
    assert view.state["items"] == [%{"label" => "Salsa"}]

    # Nobody but the owner sees any of it.
    assert Support.apply_draft_view(payload, Sandbox.get_build!(build.id), false, true) == payload
  end

  # UX-AUDIT-11 H1: outside edit mode the owner sees the LIVE event – a draft
  # existing (one of Mimi's ideas, a card tapped on the desk) is not the owner
  # editing. They learn it is waiting; the page is not swapped.
  test "outside the edit session the owner gets the live page and the draft's status", %{build: build, live: live} do
    Draft.start(build.id)
    Draft.put_ast(build.id, Jason.encode!(drafted(live)), "evolve")
    Draft.note_waiting(build.id, "A day-of schedule")

    payload = Map.put(@payload, :ast, live)
    view = Support.apply_draft_view(payload, Sandbox.get_build!(build.id), true, false)

    assert view.ast == live
    assert view.state == payload.state
    assert %{"active" => true, "has_changes" => true, "waiting" => ["A day-of schedule"]} = view.draft
  end

  test "a draft of hand edits keeps the live words", %{build: build, live: live} do
    Draft.start(build.id)
    Draft.put_ast(build.id, Jason.encode!(drafted(live)), "insert")

    view = Support.apply_draft_view(Map.put(@payload, :ast, live), Sandbox.get_build!(build.id), true, true)

    assert view.state["_c2"] == "Taco night schedule"
    assert view.state["_c1"] == "What we still need"
  end
end
