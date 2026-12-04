defmodule Autogenesis.AiDoorDraftsTest do
  @moduledoc """
  AI-DOOR-PLAN step 4 — anything Mimi writes waits for the host once guests
  have the event.

  The add lane runs FOR REAL here: the planner's model call is answered by
  `:tool_call_fixture`, so plan → splice → land is exercised end to end with
  no network (the happy path `addition_runner_test` could not reach). Not
  async: the fixture is application env.
  """
  use ExUnit.Case

  alias Autogenesis.{EventBrief, GuestsHaveIt, NodeIdentity, PendingAdds, Repo, Sandbox}
  alias Autogenesis.Builds.Draft
  alias Autogenesis.Workers.AdditionRunner

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :tool_call_fixture)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "aidraft-#{unique}@example.com"})

    ast =
      NodeIdentity.stamp(%{
        "initial_screen" => "home",
        "state" => %{},
        "actions" => %{},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "Section", "title" => "Where", "children" => [%{"type" => "Text", "content" => "At Rosa's"}]}]
          }
        }
      })

    {:ok, build} =
      Sandbox.create_build(%{prompt: "dinner", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Dinner", icon: "🍝"})

    Application.put_env(:autogenesis, :tool_call_fixture, fn
      "scoped_addition", _system, _user ->
        {:ok,
         %{
           "decision" => "build",
           "anchor_nid" => hd(ast["screens"]["home"]["children"])["nid"],
           "position" => "after",
           "subtree" => %{"type" => "Section", "title" => "Photos", "children" => [%{"type" => "Text", "content" => "Photos land here."}]},
           "summary" => "Added a photos section"
         }, %{input_tokens: 10, output_tokens: 10}}

      _tool, _system, _user ->
        {:error, :no_fixture}
    end)

    %{build: build, owner: owner}
  end

  defp run_add(build, owner, opts \\ []) do
    {:ok, rec} = PendingAdds.claim(build.id, "A photo wall", "photo_wall", auto: Keyword.get(opts, :auto, false))

    assert :ok =
             AdditionRunner.perform(%Oban.Job{
               args: %{"build_id" => build.id, "pending_id" => rec["id"], "prompt" => "Add a photo wall", "owner_id" => owner.id}
             })

    rec
  end

  defp live_has_photos?(build), do: Sandbox.get_build!(build.id).raw_code =~ "Photos land here."
  defp draft_has_photos?(build), do: (Draft.ast_json(Draft.get(build.id)) || "") =~ "Photos land here."

  defp guest_opens(build), do: GuestsHaveIt.mark(Sandbox.get_build!(build.id), nil, "link")

  describe "who counts as having the event" do
    test "the owner's own opens never count; a guest's first open does, once", %{build: build, owner: owner} do
      refute GuestsHaveIt.mark(build, owner.id, "account")
      refute GuestsHaveIt.seen?(build.id)

      assert guest_opens(build)
      assert GuestsHaveIt.seen?(build.id)
      first = Sandbox.get_build!(build.id).first_outside_open_at

      # Set once: a later open neither moves it nor reports a first.
      refute guest_opens(build)
      assert Sandbox.get_build!(build.id).first_outside_open_at == first
    end

    test "a co-host's open does not count", %{build: build} do
      {:ok, cohost} = Autogenesis.Accounts.register_user(%{email: "aidraft-co-#{System.os_time(:microsecond)}@example.com"})
      :ok = Sandbox.add_member(build, cohost.id, "invite")
      {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

      refute GuestsHaveIt.mark(Sandbox.get_build!(build.id), cohost.id, "account")
      refute GuestsHaveIt.seen?(build.id)
    end

    # UX-AUDIT-11 (owner, Sep 24 2026): nothing on the page is live until
    # saved – before guests have the event too. Only the host's own say-so
    # lets an add through: "let Mimi shape the page", or "Save now" on the way
    # out of edit mode.
    test "where Mimi's words go", %{build: build} do
      assert GuestsHaveIt.target(build.id) == :draft
      guest_opens(build)
      assert GuestsHaveIt.target(build.id) == :draft
      assert GuestsHaveIt.target(build.id, auto: true) == :live
      assert GuestsHaveIt.target(build.id, consented: true) == :live
    end

    test "Mimi's own add joins an open draft rather than landing live under it", %{build: build} do
      Draft.start(build.id)
      assert GuestsHaveIt.target(build.id, auto: true) == :draft
    end

    test "a host mid-edit gets it in their session even before guests", %{build: build} do
      Draft.start(build.id)
      assert GuestsHaveIt.target(build.id) == :draft
    end
  end

  describe "an accepted idea" do
    test "before guests have the event, it waits in the draft too", %{build: build, owner: owner} do
      run_add(build, owner)
      refute live_has_photos?(build), "an add went live before Save"
      assert draft_has_photos?(build)
      assert Draft.waiting(Draft.get(build.id)) == ["A photo wall"]
    end

    test "once guests have it, it waits in the draft and the owner is told", %{build: build, owner: owner} do
      guest_opens(build)
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")

      rec = run_add(build, owner)

      refute live_has_photos?(build), "Mimi's words reached the live page"
      assert draft_has_photos?(build)
      assert Draft.waiting(Draft.get(build.id)) == ["A photo wall"]
      assert PendingAdds.list(build.id) == []

      assert_received {:addition_landed, _, %{"id" => id, "lane" => "draft"}}
      assert id == rec["id"]
      assert_received {:draft_evolved, %{quiet: true}}
      refute_received {:build_evolved, _}
    end

    test "Mimi's own add still lands live – the switch is the host's consent", %{build: build, owner: owner} do
      guest_opens(build)
      Autogenesis.Manager.set(build, %{"shape" => %{"on" => true, "add" => true}})
      run_add(build, owner, auto: true)
      assert live_has_photos?(build)
    end

    test "an add the host let through on leaving edit mode lands live", %{build: build, owner: owner} do
      guest_opens(build)
      {:ok, rec} = PendingAdds.claim(build.id, "A photo wall", "photo_wall")
      PendingAdds.allow_live(build.id, [rec["id"]])

      :ok =
        AdditionRunner.perform(%Oban.Job{
          args: %{"build_id" => build.id, "pending_id" => rec["id"], "prompt" => "Add a photo wall", "owner_id" => owner.id}
        })

      assert live_has_photos?(build)
    end
  end

  describe "the desk row that replaced the floating bar" do
    test "the owner is asked to look; nobody else sees it", %{build: build, owner: owner} do
      guest_opens(build)
      run_add(build, owner)

      rows = EventBrief.desk(build.id, viewer: owner.id)["rows"]
      row = Enum.find(rows, &(&1["id"] == "unpublished"))
      assert row["title"] == "A photo wall is waiting in your edits"
      assert %{"kind" => "draft"} = row["action"]
      # WALK-LOG journey 7: the desk counts "From 4 minutes ago" itself, so it
      # keeps time while the desk is open – the row sends when, and the rest.
      assert {:ok, _, _} = DateTime.from_iso8601(row["action"]["since"])
      assert row["detail"] == "From just now – " <> row["action"]["after_since"]

      assert row["label"] == "Look"
      assert row["urgent"] == true

      refute Enum.any?(EventBrief.desk(build.id)["rows"], &(&1["id"] == "unpublished"))
    end

    test "plain unsaved edits get the plain row, and it goes with the draft", %{build: build, owner: owner} do
      Draft.start(build.id)
      Draft.put_ast(build.id, Sandbox.get_build!(build.id).raw_code, "evolve")

      row = Enum.find(EventBrief.desk(build.id, viewer: owner.id)["rows"], &(&1["id"] == "unpublished"))
      assert row["title"] == "Your edits aren't live yet"

      Draft.clear(build.id)
      refute Enum.any?(EventBrief.desk(build.id, viewer: owner.id)["rows"], &(&1["id"] == "unpublished"))
    end

    # WALK-LOG journey 6: "A day-of schedule is waiting in your edits" the day
    # after – urgent, and worded as if it could still go out in time.
    test "after the event the waiting edit is not urgent, and says it never went live", %{build: build, owner: owner} do
      {:ok, _} =
        build
        |> Ecto.Changeset.change(lifecycle: "dated", lifecycle_param: "2026-09-10")
        |> Repo.update()

      Draft.start(build.id)
      Draft.put_ast(build.id, Sandbox.get_build!(build.id).raw_code, "evolve")
      Draft.note_waiting(build.id, "A day-of schedule")

      before = Enum.find(EventBrief.desk(build.id, viewer: owner.id, today: ~D[2026-09-09])["rows"], &(&1["id"] == "unpublished"))
      assert before["title"] == "A day-of schedule is waiting in your edits"
      assert before["urgent"] == true

      after_ = Enum.find(EventBrief.desk(build.id, viewer: owner.id, today: ~D[2026-09-11])["rows"], &(&1["id"] == "unpublished"))
      assert after_["title"] == "A day-of schedule never went live"
      assert after_["urgent"] == false
      assert after_["detail"] =~ "the event is over"
    end
  end
end
