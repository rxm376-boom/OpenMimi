defmodule Autogenesis.EditFactsTest do
  @moduledoc """
  TIME-SHAPE-PLAN §1 — a fact change typed into the event's edit box.

  The intake reads it out of the words, the draft stages it next to the page
  changes (undoable, dropped on discard), Publish writes it, and a request that
  only changes facts never wakes the page model. The pipeline tests run the
  REAL `Builds.run_evolution` with the intake answered by a fixture that goes
  through the real normalizer — no model anywhere, so a facts-only request
  that reached generation would hang or crash rather than pass.
  """
  use ExUnit.Case

  alias Autogenesis.{AI, Builds, EditFacts, FactChange, Intake, Repo, Sandbox}
  alias Autogenesis.Builds.Draft
  alias AutogenesisWeb.BuildChannel.Hosting

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)

    on_exit(fn ->
      Application.delete_env(:autogenesis, :intake_fixture)
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "editfacts-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw =
      ~s({"initial_screen":"home","state":{"headcount":0},"actions":{},) <>
        ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","headcount_target":"headcount","needs":false}]}}})

    {:ok, build} =
      Sandbox.create_build(%{prompt: "dinner", raw_code: raw, owner_id: owner.id, title: "Dinner", icon: "🍝"})

    today = Date.utc_today()
    day = today |> Date.add(10) |> Date.to_iso8601()
    {:ok, build} = Sandbox.set_lifecycle(build.id, "dated", day)

    %{build: build, owner: owner, today: today, day: day}
  end

  defp iso(today, n), do: today |> Date.add(n) |> Date.to_iso8601()

  describe "the intake normalizer" do
    test "keeps only fact keys, and never reads an empty string as a value" do
      assert Intake.__clean_fact_change__(%{"date" => "2026-12-12", "end_time" => "", "cost" => "  ", "colour" => "red"}) ==
               %{"date" => "2026-12-12"}
    end

    test "\"none\" clears only what can be cleared" do
      assert Intake.__clean_fact_change__(%{"cost" => "none", "end_time" => "None", "place" => "none"}) ==
               %{"cost" => "", "end_time" => ""}
    end

    test "a shape is an object with a known kind, or a bare kind" do
      assert Intake.__clean_fact_change__(%{"shape" => %{"to" => "recurring", "cadence" => "weekly:sat", "date" => ""}}) ==
               %{"shape" => %{"to" => "recurring", "cadence" => "weekly:sat"}}

      assert Intake.__clean_fact_change__(%{"shape" => "tbd"}) == %{"shape" => %{"to" => "tbd"}}
      assert Intake.__clean_fact_change__(%{"shape" => %{"to" => "forever"}}) == nil

      # A RETIRED shape is junk here, exactly like "forever". This line read
      # `"ongoing"` and expected it to normalize — it was written while that
      # shape was still in the vocabulary, and kept passing after `log` went
      # because nothing narrowed the cleaner. `goal` leaving (UX-AUDIT-9,
      # Sep 20 2026) is what finally made the cleaner a real gate.
      for gone <- ~w(goal ongoing) do
        assert Intake.__clean_fact_change__(%{"shape" => gone}) == nil
      end
    end

    test "junk is no fact change, never an error" do
      assert Intake.__clean_fact_change__("move it") == nil
      assert Intake.__clean_fact_change__([1, 2]) == nil
      assert Intake.__clean_fact_change__(%{}) == nil
      assert Intake.__clean_fact_change__(%{"capacity" => %{"n" => 3}}) == nil
    end

    test "the evolve intake returns both halves through the real normalizer" do
      Application.put_env(:autogenesis, :intake_fixture, fn :evolve, _prompt, _opts ->
        %{
          "decision" => "proceed",
          "edit_scope" => "scoped",
          "fact_change" => %{"date" => "2026-12-12", "start_time" => ""},
          "page_request" => "  add a potluck list "
        }
      end)

      assert {:ok, intake} = Intake.run(:evolve, "move it to the 12th and add a potluck list")
      assert intake.fact_change == %{"date" => "2026-12-12"}
      assert intake.page_request == "add a potluck list"
    end

    test "the evolve prompt teaches the split and the schema offers it" do
      prompt = Intake.__system_prompt__(:evolve)
      assert prompt =~ "PLATFORM FACTS — fact_change and page_request"
      assert prompt =~ "run-of-show"
      refute Intake.__system_prompt__(:generate) =~ "fact_change and page_request"
    end
  end

  describe "the page model gets only the page's half" do
    test "facts with nothing left is facts only; with something left, only that" do
      intake = %{fact_change: %{"cost" => "15"}, page_request: ""}
      assert :facts_only = AI.fact_split(intake, "make it $15", detect_facts: true)
      assert Process.get(:gen_fact_change) == %{"cost" => "15"}

      mixed = %{fact_change: %{"date" => "2026-12-12"}, page_request: "add a potluck list"}
      assert {:page, "add a potluck list"} = AI.fact_split(mixed, "move it and add a potluck list", detect_facts: true)
    end

    test "no detection (the platform's own rebuild) or no facts leaves the words alone" do
      Process.delete(:gen_fact_change)
      intake = %{fact_change: %{"cost" => "15"}, page_request: ""}
      assert {:page, "PLATFORM SHAPE CHANGE"} = AI.fact_split(intake, "PLATFORM SHAPE CHANGE", [])
      assert Process.get(:gen_fact_change) == nil

      assert {:page, "bigger header"} = AI.fact_split(%{fact_change: nil, page_request: nil}, "bigger header", detect_facts: true)
      refute EditFacts.detect?("platform")
      refute EditFacts.detect?("manager")
      assert EditFacts.detect?(nil)
    end
  end

  describe "staging in the draft" do
    test "facts stage, count as changes, undo and redo, and die with the draft", %{build: build, today: today} do
      Draft.start(build.id)
      refute Draft.has_changes?(Draft.get(build.id))

      later = iso(today, 20)
      assert {:staged, %{"date" => ^later}, [%{"label" => "Date"}], false} = EditFacts.stage(build, %{"date" => later}, today)
      assert Draft.has_changes?(Draft.get(build.id))

      assert {:staged, facts, lines, false} = EditFacts.stage(build, %{"cost" => "$15"}, today)
      assert facts == %{"date" => later, "cost" => 15}
      assert length(lines) == 2

      assert {:ok, undone, "facts"} = Draft.undo(build.id)
      assert Draft.facts(undone) == %{"date" => later}

      assert {:ok, redone, "facts"} = Draft.redo(build.id)
      assert Draft.facts(redone) == %{"date" => later, "cost" => 15}

      Draft.clear(build.id)
      assert Draft.facts(Draft.get(build.id)) == %{}
    end

    test "asking for what the event already says un-stages it", %{build: build, today: today, day: day} do
      Draft.start(build.id)
      {:staged, _, _, _} = EditFacts.stage(build, %{"date" => iso(today, 20)}, today)

      assert {:staged, facts, [], false} = EditFacts.stage(build, %{"date" => day}, today)
      assert facts == %{}
      refute Draft.has_changes?(Draft.get(build.id))
      assert :same = EditFacts.stage(build, %{"date" => day}, today)
    end

    test "a refusal stages nothing", %{build: build, today: today} do
      Draft.start(build.id)
      assert {:refused, msg} = EditFacts.stage(build, %{"cadence" => "weekly:mon"}, today)
      refute msg =~ "—"
      assert Draft.facts(Draft.get(build.id)) == %{}
    end

    # NO REWRITE FOR A SHAPE (owner, Oct 2 2026; walk Journey 12): choosing
    # Monthly used to queue a whole-page model rewrite and hold Save for two
    # minutes. The platform does the page's part itself.
    test "a shape stages no model rewrite, and the row keeps its shape until Publish", %{build: build, today: today} do
      Draft.start(build.id)

      assert {:staged, %{"shape" => %{"to" => "recurring", "cadence" => "weekly:mon"}}, _lines, false} =
               EditFacts.stage(build, %{"shape" => %{"to" => "recurring", "cadence" => "weekly:mon"}}, today)

      refute Enum.any?(Repo.all(Oban.Job), &(&1.args["build_id"] == build.id and &1.args["shape_rebuild"] == true))
      assert Sandbox.get_build!(build.id).lifecycle == "dated"
    end

    test "back to one day: the draft's page drops its rounds declaration", %{build: build, today: today} do
      ast = build.raw_code |> Jason.decode!() |> Map.put("epochs", %{"state" => ["tonight"]}) |> put_in(["state", "tonight"], "")
      {:ok, series} = Sandbox.update_build(build, %{raw_code: Jason.encode!(ast)})
      {:ok, series} = Sandbox.set_lifecycle(series.id, "recurring", "weekly:mon")
      Draft.start(series.id)

      assert {:staged, _, _, false} = EditFacts.stage(series, %{"shape" => %{"to" => "dated", "date" => iso(today, 9)}}, today)
      staged = Draft.get(series.id)
      refute Map.has_key?(Jason.decode!(staged["ast"]), "epochs")
      assert Draft.facts_page_rebuilt?(staged)
    end

    test "outside a draft it is a proposal with the card's words", %{build: build, today: today} do
      assert {:proposal, %{"capacity" => 20} = change, confirm} = EditFacts.propose(build, %{"capacity" => "20"}, today)
      assert confirm["lines"] == FactChange.describe(build, change)
      assert is_binary(confirm["ok"])
    end
  end

  describe "Publish" do
    test "writes the staged facts, drops them, and answers with the lines", %{build: build, owner: owner, today: today} do
      Draft.start(build.id)
      later = iso(today, 20)
      {:staged, _, _, _} = EditFacts.stage(build, %{"date" => later, "capacity" => "12"}, today)

      result = Hosting.publish_staged_facts(build, Draft.get(build.id), owner.id)

      updated = Sandbox.get_build!(build.id)
      assert updated.lifecycle_param =~ later
      assert updated.capacity == 12
      assert Draft.facts(Draft.get(build.id)) == %{}
      assert result.held == nil
      assert result.rebuild == nil
      assert [_, _] = result.reply["fact_lines"]
      assert Map.has_key?(result.reply, "announce")

      reply = Hosting.with_published_facts({:reply, {:ok, %{published: false}}, :socket}, result)
      assert {:reply, {:ok, %{"fact_lines" => [_, _], :published => true}}, :socket} = reply
    end

    test "a fact it cannot write is held, not lost", %{build: build, owner: owner} do
      Draft.start(build.id)
      # Staged against a shape the event no longer has.
      Draft.put_facts(build.id, %{"cadence" => "weekly:mon"})

      result = Hosting.publish_staged_facts(build, Draft.get(build.id), owner.id)
      assert %{"code" => "invalid", "message" => _} = result.reply["fact_error"]
      assert {%{"cadence" => "weekly:mon"}, false} = result.held

      Draft.clear(build.id)
      {f, r} = result.held
      Draft.restage_facts(build.id, f, r)
      assert Draft.facts(Draft.get(build.id)) == %{"cadence" => "weekly:mon"}
    end

    test "a shape whose page the draft already rebuilt is not rebuilt again", %{build: build, owner: owner, today: today} do
      Draft.start(build.id)
      shape = %{"shape" => %{"to" => "recurring", "cadence" => "weekly:mon"}}
      Draft.put_facts(build.id, FactChange.normalize(build, shape, today) |> elem(1))

      not_yet = Hosting.publish_staged_facts(build, Draft.get(build.id), owner.id, today: today)
      assert not_yet.rebuild == nil, "a shape never asks the model for a page any more"

      {:ok, again} = Sandbox.set_lifecycle(build.id, "dated", iso(today, 10))
      Draft.put_facts(build.id, FactChange.normalize(again, shape, today) |> elem(1))
      Draft.put_ast(build.id, again.raw_code, "evolve", facts_page: true)
      assert Draft.facts_page_rebuilt?(Draft.get(build.id))

      rebuilt = Hosting.publish_staged_facts(again, Draft.get(build.id), owner.id, today: today)
      assert rebuilt.rebuild == nil
      assert Sandbox.get_build!(build.id).lifecycle == "recurring"
    end
  end

  describe "the evolve pipeline" do
    test "a facts-only request stages the fact and runs no page generation", %{build: build, today: today} do
      later = iso(today, 21)

      Application.put_env(:autogenesis, :intake_fixture, fn :evolve, _prompt, opts ->
        # The intake is told the event's facts and today.
        send(self(), {:intake_opts, opts})
        %{"decision" => "proceed", "edit_scope" => "targeted", "fact_change" => %{"date" => later}, "page_request" => ""}
      end)

      Draft.start(build.id)
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_builds_#{build.owner_id}")

      args = %{"build_id" => build.id, "prompt" => "move it to the #{later}", "draft" => true, "audience" => "internal"}
      assert :ok = Builds.run_evolution(args, 1, 1)

      assert_received {:intake_opts, opts}
      assert opts[:event_facts] =~ "EVENT FACTS"
      assert opts[:today] == Date.to_iso8601(FactChange.owner_today(build))

      assert Draft.facts(Draft.get(build.id)) == %{"date" => later}
      assert_received {:edit_facts, _, %{"kind" => "staged", "lines" => [%{"key" => "date"}]}}
      assert_received {:draft_evolution_persisted, id} when id == build.id
      refute_received {:draft_evolved, _}
      refute_received {:build_evolved, _}

      # The page itself is untouched.
      assert Draft.ast_json(Draft.get(build.id)) == nil
    end

    test "outside a draft the same request is a card, and still no generation", %{build: build} do
      Application.put_env(:autogenesis, :intake_fixture, fn :evolve, _prompt, _opts ->
        %{"decision" => "proceed", "fact_change" => %{"cost" => "$15"}, "page_request" => ""}
      end)

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{build.id}")
      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "user_builds_#{build.owner_id}")

      assert :ok = Builds.run_evolution(%{"build_id" => build.id, "prompt" => "make it $15"}, 1, 1)

      assert_received {:edit_facts, _, %{"kind" => "proposal", "change" => %{"cost" => 15}, "confirm" => %{"ok" => _}}}
      assert_received {:draft_evolution_persisted, _}
      assert Draft.get(build.id) == nil
      assert Sandbox.get_build!(build.id).cost_per_person == nil
    end
  end
end
