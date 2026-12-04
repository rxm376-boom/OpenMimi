defmodule Autogenesis.AnswersTest do
  @moduledoc """
  ASSISTANT-BLUEPRINT §3.4 (Sep 21 2026): the answer list. Mimi answers a
  guest only with words the host saved; a model may pick which, never write.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Answers, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "answers-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: raw, owner_id: owner.id, title: "Dinner", icon: "🍝"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(10) |> Date.to_iso8601())
    {:ok, _} = Sandbox.set_event_details(build.id, %{"start_time" => "19:00", "location" => %{"name" => "Rosa's"}})
    %{build: Sandbox.get_build!(build.id)}
  end

  test "the details are suggested as live answers, drawn from the details as they are now", %{build: build} do
    items = Answers.seed(build)
    where = Enum.find(items, &(&1["id"] == "live:where"))
    assert where["state"] == "suggested"
    assert where["text"] =~ "Rosa's"
    # No cost and no arrival note: nothing to say, nothing suggested.
    refute Enum.any?(items, &(&1["id"] == "live:cost"))

    # Suggested is not approved: Mimi may not use it yet.
    assert Answers.approved(build) == []

    Answers.approve_all(build)
    {:ok, _} = Sandbox.set_event_details(build.id, %{"location" => %{"name" => "The Anchor"}})
    moved = Sandbox.get_build!(build.id)
    # The saved answer follows the move – it never says the old place.
    assert Enum.find(Answers.approved(moved), &(&1["id"] == "live:where"))["text"] =~ "The Anchor"
  end

  test "a host's own answer is saved approved, and a dropped suggestion stays dropped", %{build: build} do
    {:ok, a} = Answers.save(build, %{"q" => "Can I bring my dog?", "a" => "Sorry – not this time."}, "desk")
    assert a["state"] == "approved"
    assert Enum.any?(Answers.approved(build), &(&1["text"] == "Sorry – not this time."))

    Answers.seed(build)
    Answers.delete(build, "live:where")
    refute Enum.any?(Answers.seed(build), &(&1["id"] == "live:where"))

    assert {:error, _} = Answers.save(build, %{"q" => "", "a" => "x"})
  end

  test "a paraphrase selects a saved answer and manufactured words cannot reach a guest", %{build: build} do
    {:ok, answer} = Answers.save(build, %{"q" => "Where should I park?", "a" => "Use the back lot."})
    Application.put_env(:autogenesis, :tool_call_fixture, fn "pick_answer", _system, text ->
      selected = if text =~ "leave my car", do: answer["id"], else: "a made-up answer"
      {:ok, %{"answer_id" => selected}, %{}}
    end)
    on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)

    assert {:ok, id} = Answers.match(build, "chat:91", "Where can I leave my car?")
    assert id == answer["id"]
    assert Answers.matched(build, "chat:91") == "Use the back lot."
    assert {:ok, "none"} = Answers.match(build, "chat:92", "Where is dinner?")
  end

  test "a cached pick becomes the words; none means none", %{build: build} do
    {:ok, a} = Answers.save(build, %{"q" => "Is there parking?", "a" => "Yes, behind the building."})
    Sandbox.Store.put_quiet(build.id, "answer_matches", %{"page:r1" => a["id"], "page:r2" => "none"})

    assert Answers.matched(build, "page:r1") == "Yes, behind the building."
    assert Answers.matched(build, "page:r2") == nil
    assert Answers.matched_texts(build, ["page:r1", "page:r2", "page:r3"]) == %{"page:r1" => "Yes, behind the building."}
  end

  test "changing the list forgets the picks – a waiting question is looked at again", %{build: build} do
    Sandbox.Store.put_quiet(build.id, "answer_matches", %{"page:r1" => "none"})
    {:ok, _} = Answers.save(build, %{"q" => "Parking?", "a" => "Behind the building."})
    assert Answers.matched_texts(build, ["page:r1"]) == %{}
    assert Sandbox.Store.get_raw(build.id, "answer_matches", nil) == %{}
  end

  test "the host's usual answers come in without duplicates, and live answers never travel", %{build: build} do
    Answers.adopt(build, [%{"q" => "Dress code?", "a" => "Whatever you like."}, %{"q" => "dress code?", "a" => "dup"}])
    assert Enum.count(Answers.approved(build), &(&1["q"] =~ ~r/dress code/i)) == 1

    Answers.seed(build)
    Answers.approve_all(build)
    assert Enum.all?(Answers.own(build), &(not Map.has_key?(&1, "live")))
  end

  test "chat questions left the desk's list, and are still counted for Shape", %{build: build} do
    facts = Autogenesis.EventBrief.build(build.id)
    assert Map.has_key?(facts, :chat_questions)
    refute Enum.any?(facts.open_questions, &(&1[:source] == :chat))
  end

  # ── the app's side of the contract (Sep 21 2026, second pass) ─────────────

  # MESSAGES-PLAN (owner, Sep 25 2026): a guest's private line is answered in
  # Messages → Guests and is never a desk row – the push already told them.
  test "a private question is not a desk row; a page question beside it still is (the pair)" do
    q = %{id: 7, key: "u-sam", from: "Sam", body: "Can I bring my dog?", source: :private, via: "rsvp_note"}
    page = %{id: "r1", collection: "questions", from: "Ana", body: "Is there parking?", source: :page}
    b = %{title: "Dinner"}

    assert Autogenesis.Watchers.questions(%{open_questions: [q]}, b, ~D[2026-09-11]) == nil

    row = Autogenesis.Watchers.questions(%{open_questions: [q, page]}, b, ~D[2026-09-11])
    assert %{verb: "answer_question"} = row.proposal
    assert row.detail =~ "Is there parking?"
  end

  # With the questions job off there is no pick at all – a suggestion the host
  # did not ask for is a model call and words they did not choose.
  test "matching waits for the questions job (the pair)", %{build: build} do
    {:ok, _} = Answers.save(build, %{"q" => "Parking?", "a" => "Behind the hall."})
    q = [%{id: "r9", collection: "questions", body: "Where do I park?", source: :page}]
    jobs = fn -> Repo.aggregate(from(j in Oban.Job, where: j.worker == "Autogenesis.Workers.AnswerMatch" and fragment("?->>'build_id' = ?", j.args, ^to_string(build.id))), :count) end

    Answers.ensure_matches(build, q)
    assert jobs.() == 0

    Sandbox.Store.put_quiet(build.id, "manager", %{"act" => %{"on" => true, "questions" => true}})
    Answers.ensure_matches(build, q)
    assert jobs.() == 1
  end

  test "Mimi's chat answer says it can be fixed – Fix reaches a chat post by its id", %{build: build} do
    {:ok, row} = Autogenesis.Intents.record_sent(build, "concern:chat-1", %{job: "questions", title: "Answered", words: "At 7."})
    refute Autogenesis.Intents.json(row)["fixable"]

    {:ok, row} = Autogenesis.Intents.mark(row, "sent", %{args: %{"message_id" => 42}})
    assert Autogenesis.Intents.json(row)["fixable"]
  end

  test "Mimi answering the host's own alerts moves through the one job door", %{build: build} do
    owner = build.owner_id
    assert {:ok, "ask"} = Autogenesis.Jobs.set(build, "watch:alerts", "handle", owner)
    assert Autogenesis.Manager.acts?(Autogenesis.Manager.settings_for(build), "alerts")
    # The master went on for this one job and nothing else came with it.
    refute Autogenesis.Manager.acts?(Autogenesis.Manager.settings_for(build), "questions")

    assert {:ok, "handle"} = Autogenesis.Jobs.set(build, "watch:alerts", "ask", owner)
    refute Autogenesis.Manager.acts?(Autogenesis.Manager.settings_for(build), "alerts")
    # It has no Off of its own: that is each alert's pause.
    assert {:error, _} = Autogenesis.Jobs.set(build, "watch:alerts", "off", owner)
    # And an unknown job is still refused.
    assert {:error, _} = Autogenesis.Jobs.set(build, "watch:nothing", "handle", owner)
  end

  # ── one answer, one id (UX-AUDIT-11 H3, Sep 24 2026) ────────────────────

  test "a saved answer's id is a UUID, not a counter that restarts with the server", %{build: build} do
    {:ok, a} = Answers.save(build, %{"q" => "Is there parking?", "a" => "Behind the building."})
    Answers.adopt(build, [%{"q" => "Dress code?", "a" => "Whatever you like."}])
    usual = Enum.find(Answers.approved(build), &(&1["q"] == "Dress code?"))

    for id <- [a["id"], usual["id"]] do
      assert "a:" <> uuid = id
      assert {:ok, _} = Ecto.UUID.cast(uuid)
    end
  end

  test "the repair re-ids a doubled answer, keeps the first, and forgets the picks – on that event only", %{build: build} do
    items = [
      %{"id" => "a:1", "q" => "Parking?", "a" => "Behind the building.", "state" => "approved"},
      %{"id" => "a:1", "q" => "Dogs?", "a" => "Not this time.", "state" => "approved"},
      %{"id" => "live:where", "q" => "Where is it?", "live" => "where", "state" => "approved"},
      %{"id" => "a:2", "q" => "Dress code?", "a" => "Anything.", "state" => "approved"},
      # Derived ids are not counters: left exactly as they are.
      %{"id" => "qa:questions:9", "q" => "Kids?", "a" => "Yes.", "state" => "approved"},
      %{"id" => "qa:questions:9", "q" => "Kids?", "a" => "Yes.", "state" => "approved"}
    ]

    Sandbox.Store.put_quiet(build.id, "answers", %{"items" => items})
    Sandbox.Store.put_quiet(build.id, "answer_matches", %{"page:r1" => "a:1"})

    # A second event with nothing doubled: the negative control.
    {:ok, other} = Sandbox.create_build(%{prompt: "lunch", raw_code: build.raw_code, owner_id: build.owner_id, title: "Lunch", icon: "🥪"})
    clean = [%{"id" => "a:1", "q" => "Parking?", "a" => "Street.", "state" => "approved"}, %{"id" => "a:2", "q" => "Dogs?", "a" => "Yes.", "state" => "approved"}]
    Sandbox.Store.put_quiet(other.id, "answers", %{"items" => clean})
    Sandbox.Store.put_quiet(other.id, "answer_matches", %{"page:r1" => "a:1"})

    # `mix test` has usually just migrated, which leaves the module loaded.
    mig = Autogenesis.Repo.Migrations.ReidDoubledAnswerIds
    unless Code.ensure_loaded?(mig), do: Code.require_file("priv/repo/migrations/20260924120000_reid_doubled_answer_ids.exs")
    # `apply/3`: the module is not known when this file compiles.
    Repo.query!(apply(mig, :repair_sql, []))

    %{"items" => after_items} = Sandbox.Store.get_raw(build.id, "answers", nil)
    assert Enum.map(after_items, & &1["q"]) == Enum.map(items, & &1["q"])
    [parking, dogs, live, dress, qa1, qa2] = after_items
    assert parking["id"] == "a:1"
    assert "a:" <> uuid = dogs["id"]
    assert {:ok, _} = Ecto.UUID.cast(uuid)
    assert dogs["a"] == "Not this time."
    assert {live["id"], dress["id"], qa1["id"], qa2["id"]} == {"live:where", "a:2", "qa:questions:9", "qa:questions:9"}
    assert Sandbox.Store.get_raw(build.id, "answer_matches", nil) == %{}

    assert Sandbox.Store.get_raw(other.id, "answers", nil) == %{"items" => clean}
    assert Sandbox.Store.get_raw(other.id, "answer_matches", nil) == %{"page:r1" => "a:1"}
  end
end
