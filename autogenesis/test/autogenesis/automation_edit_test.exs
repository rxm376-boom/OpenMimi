defmodule Autogenesis.AutomationEditTest do
  @moduledoc """
  AUTOMATIONS (owner, Sep 25 2026) — an automation that changes the page:
  planned once at setup, replayed with no model call when it fires, carried
  into an open draft, reconciled when the page has moved on, and named on the
  desk when even that cannot place it. The model is always a stub (`:planner`).
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{AutomationEdit, Repo, Sandbox, StructuralEdit, TargetedEdit}
  alias Autogenesis.Builds.Draft

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # A header whose words live in a content seed, a line of literal text, and
  # a section with a nid – the three shapes an edit meets.
  @page %{
    "ui" => %{
      "type" => "Page",
      "nid" => "n0",
      "children" => [
        %{"type" => "Heading", "nid" => "n1", "text" => "$state._c0"},
        %{"type" => "Text", "nid" => "n2", "content" => "Bring a chair"},
        %{"type" => "Section", "nid" => "n3", "title" => "Bring list", "children" => []}
      ]
    },
    "state" => %{"_c0" => "Game night"}
  }

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp event(page \\ @page) do
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "edit-#{unique()}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "game night", raw_code: Jason.encode!(page), owner_id: owner.id, title: "Game night"})

    Sandbox.Store.put(build.id, "app_state", %{"_c0" => "Game night"})
    build
  end

  defp header_plan(words),
    do: %{"lane" => "targeted", "edits" => [%{"nid" => "n1", "type" => "Heading", "set" => %{"text" => words}}], "summary" => "Header now reads #{words}", "intent" => "change the header to #{words}"}

  defp live_page(build), do: Jason.decode!(Sandbox.get_build!(build.id).raw_code)
  defp live_state(build), do: Sandbox.Store.get_raw(build.id, "app_state", %{})

  describe "replaying a plan against a tree" do
    test "words in a content seed are a state write; literal words change on the node" do
      edits = [
        %{"nid" => "n1", "type" => "Heading", "set" => %{"text" => "We're full!"}},
        %{"nid" => "n2", "type" => "Text", "set" => %{"content" => "No chairs needed"}}
      ]

      assert {:ok, edited, content} = TargetedEdit.replay(@page, edits)
      assert content == %{"_c0" => "We're full!"}
      # The seed binding stays where it was; the literal is replaced.
      assert get_in(edited, ["ui", "children", Access.at(0), "text"]) == "$state._c0"
      assert get_in(edited, ["ui", "children", Access.at(1), "content"]) == "No chairs needed"
    end

    test "a node that is gone, or is now another kind of block, makes the plan stale" do
      assert TargetedEdit.replay(@page, [%{"nid" => "n9", "type" => "Heading", "set" => %{"text" => "x"}}]) == :stale
      assert TargetedEdit.replay(@page, [%{"nid" => "n2", "type" => "Heading", "set" => %{"text" => "x"}}]) == :stale
    end

    test "an op plan hides a section, and a delete already done is not a failure" do
      assert {:ok, edited} = StructuralEdit.replay(@page, [%{"op" => "set_style", "nid" => "n3", "props" => %{"hidden" => true}}])
      assert get_in(edited, ["ui", "children", Access.at(2), "hidden"]) == true

      assert {:ok, same} = StructuralEdit.replay(@page, [%{"op" => "delete", "nid" => "n9"}])
      assert same == @page

      assert StructuralEdit.replay(@page, [%{"op" => "set_style", "nid" => "n9", "props" => %{"hidden" => true}}]) == :stale
    end
  end

  describe "planning" do
    test "the lanes' plan is kept with the host's words; a request they cannot express is refused in words" do
      build = event()
      planner = fn json, intent ->
        # The planner reads the page with its words inlined.
        assert json =~ "Game night"
        assert intent == "change the header to We're full"
        {:ok, Map.delete(header_plan("We're full"), "intent")}
      end

      assert {:ok, plan} = AutomationEdit.plan(build, "change the header to We're full", planner: planner)
      assert plan["intent"] == "change the header to We're full"
      assert plan["lane"] == "targeted"

      assert {:error, msg} = AutomationEdit.plan(build, "make it feel nicer", planner: fn _, _ -> :escalate end)
      assert msg =~ "Say exactly what should change"
      refute msg =~ "—"
    end

    # Stress set 5 (Sep 30 2026): "once 20 are going, hide the countdown and
    # change the big title to We're full!" kept only the title. The reader
    # puts each separate change on its own line; each is planned in its own
    # lane, and the fire applies both.
    @hide %{"lane" => "structural", "ops" => [%{"op" => "set_style", "nid" => "n3", "props" => %{"hidden" => true}}], "summary" => "Hid the bring list."}

    test "separate changes on separate lines: each planned in its own lane, fired together" do
      build = event()

      planner = fn _json, intent ->
        case intent do
          "hide the bring list" -> {:ok, @hide}
          "change the header to We're full!" -> {:ok, Map.delete(header_plan("We're full!"), "intent")}
        end
      end

      assert {:ok, plan} = AutomationEdit.plan(build, "hide the bring list\nchange the header to We're full!", planner: planner)
      assert plan["lane"] == "parts"
      assert Enum.map(plan["parts"], & &1["lane"]) == ["structural", "targeted"]
      assert plan["summary"] == "Hid the bring list. Header now reads We're full!"

      id = AutomationEdit.save(build.id, plan, "When 20 people are going")
      assert AutomationEdit.run(build.id, id, planner: fn _, _ -> flunk("no model call on a plain fire") end) == :ok
      assert get_in(live_page(build), ["ui", "children", Access.at(2), "hidden"]) == true
      assert live_state(build)["_c0"] == "We're full!"
    end

    test "a part no lane can express refuses the whole sentence, never half of it" do
      build = event()
      planner = fn _json, intent -> if intent == "hide the bring list", do: {:ok, @hide}, else: :escalate end

      assert {:error, _} = AutomationEdit.plan(build, "hide the bring list\nmake it feel nicer", planner: planner)
    end

    test "a part that no longer lands makes the whole edit stale" do
      gone = %{"lane" => "targeted", "edits" => [%{"nid" => "n9", "type" => "Heading", "set" => %{"text" => "x"}}]}
      assert AutomationEdit.replay(@page, %{"lane" => "parts", "parts" => [@hide, gone]}) == :stale
    end
  end

  # THE WORDS OF A NEW BLOCK (stress pass, Sep 30 2026): "the day after, add a
  # thank-you note at the top" planned an inserted text block – and the
  # palette's text block says "Write something here.", which would have gone
  # live on the guests' page with nobody in edit mode to type over it.
  describe "a new block's words" do
    @insert [%{"op" => "insert", "template_id" => "text", "before_nid" => "n1"}]

    defp new_text(edited),
      do: edited |> Map.get("state") |> Map.drop(Map.keys(@page["state"])) |> Map.values() |> Enum.filter(&is_binary/1)

    test "the fire puts the words planned at setup over the placeholder" do
      plan = %{"lane" => "structural", "ops" => @insert, "fill" => %{"Write something here." => "Thank you all for coming!"}}
      assert {:ok, edited, %{}} = AutomationEdit.replay(@page, plan)
      assert new_text(edited) == ["Thank you all for coming!"]
    end

    test "a new block with no words planned is never shipped" do
      assert AutomationEdit.replay(@page, %{"lane" => "structural", "ops" => @insert}) == :stale
    end

    test "planning writes the words now, and the row says them" do
      build = event()

      Application.put_env(:autogenesis, :tool_call_fixture, fn
        "structural_ops", _system, _user ->
          {:ok, %{"decision" => "edit", "ops" => @insert, "summary" => "Added a thank-you note at the top."}, %{input_tokens: 0, output_tokens: 0}}

        "new_block_words", _system, user ->
          assert user =~ "THESE ARE NEW BLOCKS"
          assert user =~ "new1: Write something here."
          {:ok, %{"copy" => %{"new1" => "Thank you all for coming!"}, "summary" => "Wrote the note."}, %{input_tokens: 0, output_tokens: 0}}

        _other, _system, _user ->
          {:ok, %{"decision" => "escalate", "summary" => "Not a copy or style change."}, %{input_tokens: 0, output_tokens: 0}}
      end)

      on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)

      assert {:ok, plan} = AutomationEdit.plan(build, "the day after, add a thank-you note at the top")
      assert plan["lane"] == "structural"
      assert plan["fill"] == %{"Write something here." => "Thank you all for coming!"}
      assert plan["summary"] =~ "“Thank you all for coming!”"
    end
  end

  describe "firing" do
    test "the live page changes with no model call: the seed as state, a literal in the tree" do
      build = event()
      plan = %{header_plan("We're full!") | "edits" => header_plan("We're full!")["edits"] ++ [%{"nid" => "n2", "type" => "Text", "set" => %{"content" => "See you there"}}]}
      id = AutomationEdit.save(build.id, plan, "When 20 people are going")

      assert AutomationEdit.run(build.id, id, planner: fn _, _ -> flunk("no model call on a plain fire") end) == :ok
      assert live_state(build)["_c0"] == "We're full!"
      assert get_in(live_page(build), ["ui", "children", Access.at(1), "content"]) == "See you there"
    end

    test "a page that moved on is reconciled once with the host's words, and the new plan is kept" do
      build = event()
      # Planned against a block that has since been rebuilt under a new nid.
      stale = %{header_plan("We're full!") | "edits" => [%{"nid" => "old", "type" => "Heading", "set" => %{"text" => "We're full!"}}]}
      id = AutomationEdit.save(build.id, stale, "When 20 people are going")

      planner = fn _json, intent ->
        assert intent == stale["intent"]
        {:ok, header_plan("We're full!")}
      end

      assert {:reconciled, _} = AutomationEdit.run(build.id, id, planner: planner)
      assert live_state(build)["_c0"] == "We're full!"
      assert hd(AutomationEdit.get(build.id, id)["edits"])["nid"] == "n1"

      # The next fire is plain again.
      assert AutomationEdit.run(build.id, id, planner: fn _, _ -> flunk("reconciled once") end) == :ok
    end

    test "a scheduled stale edit uses the platform planner without an author present" do
      build = event()
      stale = %{header_plan("We're full!") | "edits" => [%{"nid" => "removed", "type" => "Heading", "set" => %{"text" => "We're full!"}}]}
      id = AutomationEdit.save(build.id, stale, "When 20 people are going")
      owner = self()

      Application.put_env(:autogenesis, :tool_call_fixture, fn name, _system, _content ->
        send(owner, {:platform_replan, name})
        input = %{"decision" => "edit", "summary" => "Updated the title",
                  "edits" => [%{"nid" => "n1", "set" => %{"text" => "We're full!"}}]}
        {:ok, input, %{input_tokens: 2, output_tokens: 1}}
      end)
      on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)

      assert {:reconciled, _} = AutomationEdit.run(build.id, id)
      assert_received {:platform_replan, "targeted_edits"}
      assert live_state(build)["_c0"] == "We're full!"
      assert :ok = AutomationEdit.run(build.id, id)
      refute_received {:platform_replan, _}
    end

    test "when even that finds nothing, it is stuck – named on the desk while something still carries it" do
      page = put_in(@page, ["triggers"], [%{"when" => "$state.x > 1", "do" => [%{"type" => "page_edit", "edit_id" => "PLACEHOLDER"}]}])
      build = event(page)
      stale = %{header_plan("x") | "edits" => [%{"nid" => "gone", "type" => "Heading", "set" => %{"text" => "x"}}]}
      id = AutomationEdit.save(build.id, stale, "When 20 people are going")

      assert {:stuck, _} = AutomationEdit.run(build.id, id, planner: fn _, _ -> :escalate end)

      # Nothing on the event carries this id yet, so the desk says nothing.
      assert AutomationEdit.stuck(build.id) == []

      raw = String.replace(Sandbox.get_build!(build.id).raw_code, "PLACEHOLDER", id)
      {:ok, _} = Sandbox.update_build(Sandbox.get_build!(build.id), %{raw_code: raw})
      assert [%{id: ^id, label: "When 20 people are going"}] = AutomationEdit.stuck(build.id)

      # The desk row, in the watcher's words.
      [row] = Autogenesis.Watchers.own_alert(%{stuck_edits: AutomationEdit.stuck(build.id)}, build, Date.utc_today())
      assert row.title == "Mimi couldn't make a change you asked for"
      assert row.detail =~ "When 20 people are going"
      refute row.detail =~ "—"

      # Deleting it forgets it.
      AutomationEdit.forget(build.id, id)
      assert AutomationEdit.stuck(build.id) == []
    end

    test "the executor queues it only for an automation run, never a tap" do
      build = event()
      jobs = fn -> Repo.aggregate(from(j in Oban.Job, where: j.worker == "Autogenesis.Workers.AutomationEditRunner"), :count) end
      before = jobs.()

      action = %{"type" => "page_edit", "edit_id" => "ed_test"}
      Autogenesis.ActionExecutor.execute(action, %{}, %{"build_id" => build.id, "caller_id" => build.owner_id + 1})
      assert jobs.() == before

      Autogenesis.ActionExecutor.execute(action, %{}, %{"build_id" => build.id, "automation" => true})
      assert jobs.() == before + 1
    end
  end

  describe "an open draft" do
    test "a staged tree gets the same edit, with no undo step of the host's" do
      build = event()
      Draft.start(build.id)
      Draft.put_ast(build.id, Jason.encode!(@page), "node_op")
      undo_before = length(Draft.get(build.id)["undo"] || [])

      id = AutomationEdit.save(build.id, %{"lane" => "targeted", "edits" => [%{"nid" => "n2", "type" => "Text", "set" => %{"content" => "See you there"}}], "summary" => "s", "intent" => "i"})
      assert AutomationEdit.run(build.id, id) == :ok

      staged = Jason.decode!(Draft.ast_json(Draft.get(build.id)))
      assert get_in(staged, ["ui", "children", Access.at(1), "content"]) == "See you there"
      assert length(Draft.get(build.id)["undo"] || []) == undo_before
    end

    test "the host's own retyped words win in the draft, and the edit goes back on top when they save" do
      build = event()
      Draft.start(build.id)
      Draft.put_override(build.id, "_c0", "Host's words")

      id = AutomationEdit.save(build.id, header_plan("We're full!"))
      assert AutomationEdit.run(build.id, id) == :ok

      # The host's draft keeps theirs…
      assert Draft.get(build.id)["state_overrides"]["_c0"] == "Host's words"

      # …their save folds it in…
      Autogenesis.Builds.fold_draft_overrides(build.id, Draft.get(build.id)["state_overrides"], false)
      Draft.clear(build.id)
      assert live_state(build)["_c0"] == "Host's words"

      # …and the automation's edit goes back on top.
      AutomationEdit.after_publish(build.id)
      assert live_state(build)["_c0"] == "We're full!"
    end
  end
end
