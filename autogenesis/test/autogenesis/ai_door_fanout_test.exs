defmodule Autogenesis.AiDoorFanoutTest do
  @moduledoc """
  AI-DOOR-PLAN step 5 — one sentence, several adds.

  Through the REAL pipeline: intake answered by its fixture, the add rung's
  planner by `:tool_call_fixture`, the add jobs run by hand (Oban's queues
  are off in test, so they are inserted and then performed here). Not async:
  both fixtures are application env.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Builds, Intake, NodeIdentity, PendingAdds, Repo, Sandbox}
  alias Autogenesis.Builds.Draft
  alias Autogenesis.Workers.AdditionRunner

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :intake_fixture)
      Application.delete_env(:autogenesis, :tool_call_fixture)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "aifan-#{unique}@example.com"})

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

    where_nid = hd(ast["screens"]["home"]["children"])["nid"]

    # The planner answers each request with its own section, so the two adds
    # are told apart by what they put on the page.
    Application.put_env(:autogenesis, :tool_call_fixture, fn
      "scoped_addition", _system, user ->
        {title, words} =
          if user =~ "photo", do: {"Photos", "Photos land here."}, else: {"Run of show", "Doors at seven."}

        {:ok,
         %{
           "decision" => "build",
           "anchor_nid" => where_nid,
           "position" => "after",
           "subtree" => %{"type" => "Section", "title" => title, "children" => [%{"type" => "Text", "content" => words}]},
           "summary" => "Added #{title}"
         }, %{input_tokens: 10, output_tokens: 10}}

      _tool, _system, _user ->
        {:error, :no_fixture}
    end)

    %{build: build, owner: owner}
  end

  @two [
    %{"request" => "add a run of show for the day", "label" => "A run of show"},
    %{"request" => "add a photo wall for after", "label" => "A photo wall"}
  ]

  defp intake_splits(additions, scope \\ "scoped") do
    Application.put_env(:autogenesis, :intake_fixture, fn :evolve, _prompt, _opts ->
      %{"decision" => "proceed", "edit_scope" => scope, "additions" => additions}
    end)
  end

  defp queued_jobs(build) do
    Repo.all(from j in Oban.Job, where: j.worker == "Autogenesis.Workers.AdditionRunner")
    |> Enum.filter(&(&1.args["build_id"] == build.id))
  end

  describe "intake's list" do
    test "two or more usable pairs, deduplicated, capped at the queue's limit" do
      five = for n <- 1..5, do: %{"request" => "add thing #{n}", "label" => "Thing #{n}"}
      assert length(Intake.__clean_additions__(five)) == 4
      assert Intake.__clean_additions__(@two ++ @two) == @two
    end

    # AI-DOOR audit (Sep 29 2026): ONE addition goes on the add queue too –
    # it re-reads the page as it lands and frees the host's box at once.
    test "one addition is an addition too, and junk is nothing" do
      assert Intake.__clean_additions__([hd(@two)]) == [hd(@two)]
      assert Intake.__clean_additions__("add two things") == []
      assert Intake.__clean_additions__([%{"label" => "no request"}, 7]) == []
    end

    test "a missing label falls back to the request's own words" do
      [a, _] = Intake.__clean_additions__([%{"request" => "add a quiz"}, %{"request" => "add a poll", "label" => "A poll"}])
      assert a["label"] == "add a quiz"
    end

    test "the edit prompt teaches when to split and when not to" do
      prompt = Intake.__system_prompt__(:evolve)
      assert prompt =~ "ADDITIONS — \"additions\""
      assert prompt =~ "one thing with several parts"
      assert prompt =~ "purely ADDING"
    end
  end

  describe "the edit fans out" do
    test "the host's sentence becomes that many adds, in the tab they were on, each landing in the draft", %{build: build} do
      intake_splits(@two)
      Draft.start(build.id)
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_builds_#{build.owner_id}")

      args = %{
        "build_id" => build.id,
        "prompt" => "add a run of show for the day and a photo wall for after",
        "draft" => true,
        "audience" => "internal",
        "phase_tab" => "after"
      }

      assert :ok = Builds.run_evolution(args, 1, 1)

      # The spinner clears at once; the adds show their own progress.
      assert_received {:draft_evolution_persisted, id} when id == build.id
      assert Enum.map(PendingAdds.list(build.id), & &1["label"]) |> Enum.sort() == ["A photo wall", "A run of show"]

      jobs = queued_jobs(build)
      assert length(jobs) == 2
      assert Enum.all?(jobs, &(&1.args["phase_tab"] == "after"))

      for job <- jobs, do: assert(:ok = AdditionRunner.perform(job))

      draft = Draft.ast_json(Draft.get(build.id))
      assert draft =~ "Photos land here." and draft =~ "Doors at seven."
      refute Sandbox.get_build!(build.id).raw_code =~ "Photos land here.", "an edit-mode add went live"

      # Each page is its own screen (COMPONENT-CONTRACT-PLAN §1): the model
      # anchors each add on a page, and the platform writes no placement.
      {:ok, ast} = Jason.decode(draft)
      refute draft =~ ~s("placement")
      assert length(ast["screens"]["home"]["children"]) >= 2
      assert PendingAdds.list(build.id) == []
    end

    # WALK-LOG journey 7: live, the two adds ran AT ONCE, both re-read the same
    # draft, both spent seconds in the voice pass, and the second write
    # replaced the first – the schedule was announced as landed and was
    # nowhere. The jobs above run one after the other, so they never saw it.
    test "two adds landing at the same moment both end up in the draft", %{build: build} do
      intake_splits(@two)
      Draft.start(build.id)
      planner = Application.get_env(:autogenesis, :tool_call_fixture)

      # The voice pass is the slow step between the re-read and the write.
      Application.put_env(:autogenesis, :tool_call_fixture, fn
        "page_copy", _system, _user ->
          Process.sleep(300)
          {:ok, %{"copy" => %{}}, %{input_tokens: 1, output_tokens: 1}}

        tool, system, user ->
          planner.(tool, system, user)
      end)

      args = %{
        "build_id" => build.id,
        "prompt" => "add a run of show for the day and a photo wall for after",
        "draft" => true,
        "audience" => "internal",
        "phase_tab" => "after"
      }

      assert :ok = Builds.run_evolution(args, 1, 1)
      jobs = queued_jobs(build)
      assert length(jobs) == 2

      jobs
      |> Enum.map(fn job -> Task.async(fn -> AdditionRunner.perform(job) end) end)
      |> Enum.each(&assert(:ok = Task.await(&1, 10_000)))

      draft = Draft.ast_json(Draft.get(build.id))
      assert draft =~ "Photos land here.", "the photo wall was lost"
      assert draft =~ "Doors at seven.", "the run of show was lost"

      # And their words did not share keys.
      {:ok, ast} = Jason.decode(draft)
      keys = for [_, k] <- Regex.scan(~r/"\$state\.(_c\d+)"/, draft), do: k
      assert length(keys) == length(Enum.uniq(keys))
      assert ast["state"] |> Map.take(keys) |> map_size() == length(keys)
    end

    test "Mimi's or the platform's own prompts never fan out", %{build: build} do
      intake_splits(@two)
      Draft.start(build.id)

      assert :ok =
               Builds.run_evolution(
                 %{"build_id" => build.id, "prompt" => "x", "draft" => true, "audience" => "internal", "source" => "manager"},
                 1,
                 1
               )

      assert queued_jobs(build) == []
    end

    test "a split that could not all start at once runs as one edit instead", %{build: build} do
      intake_splits(@two)
      Draft.start(build.id)
      for n <- 1..3, do: PendingAdds.claim(build.id, "Busy #{n}")

      assert :ok = Builds.run_evolution(%{"build_id" => build.id, "prompt" => "x", "draft" => true, "audience" => "internal"}, 1, 1)
      assert queued_jobs(build) == []
    end

    # The decision alone: a "full" edit would go to the builder, which this
    # suite must never reach over the network.
    test "an edit intake called a change to what is there is never split", %{build: build} do
      ok = [fan_out: true]
      assert {:fan_out, @two} = Autogenesis.AI.__fan_out__(%{edit_scope: "scoped", additions: @two}, build.id, ok)
      assert Autogenesis.AI.__fan_out__(%{edit_scope: "full", additions: @two}, build.id, ok) == nil
      assert Autogenesis.AI.__fan_out__(%{edit_scope: "rehaul", additions: @two}, build.id, ok) == nil
      assert Autogenesis.AI.__fan_out__(%{edit_scope: "scoped", additions: []}, build.id, ok) == nil
      # Anything but the host's own words.
      assert Autogenesis.AI.__fan_out__(%{edit_scope: "scoped", additions: @two}, build.id, []) == nil
      # AI-DOOR audit: a pinned ask is the host's own words too – "add a photo
      # wall below this" is an add, told which block "this" is.
      assert {:fan_out, @two} = Autogenesis.AI.__fan_out__(%{edit_scope: "scoped", additions: @two}, build.id, fan_out: true, target_nid: "abc")
    end
  end
end
