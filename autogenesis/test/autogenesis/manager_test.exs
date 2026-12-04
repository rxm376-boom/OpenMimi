defmodule Autogenesis.ManagerTest do
  @moduledoc "MANAGER-PLAN §1–§2: the two switches, the closed verbs, the act watchers."
  use ExUnit.Case

  alias Autogenesis.{Manager, Repo, Sandbox, Watchers}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "mgr-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw = ~s({"initial_screen":"home","state":{"headcount":0},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Party", icon: "🎉"})
    {:ok, build} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(5) |> Date.to_iso8601())
    %{build: build}
  end

  test "both switches are off by default and gate every family", %{build: build} do
    s = Manager.settings_for(build)
    refute s["act"]["on"]
    refute s["shape"]["on"]
    # Families read "on" underneath, but the master gate wins.
    assert s["act"]["waitlist"]
    refute Manager.acts?(s, "waitlist")
    refute Manager.shapes?(s, "add")

    {:ok, s} = Manager.set(build, %{"act" => %{"on" => true}, "shape" => %{"on" => true, "add" => false}})
    assert Manager.acts?(s, "waitlist")
    assert Manager.acts?(s, "questions")
    # Chase needs its approved words even with the master on.
    refute Manager.acts?(s, "chase")
    refute Manager.shapes?(s, "add")
    assert Manager.shapes?(s, "tidy")

    # Weather/coverage write through Care and read back here.
    {:ok, s} = Manager.set(build, %{"act" => %{"weather" => true}})
    assert Manager.acts?(s, "weather")
    assert Autogenesis.Care.settings_for(build)["weather"]
  end

  test "shortfall can be handed over, and starts closed", %{build: build} do
    # It sat in @act_families with no read and no write, so acts?/2 was
    # false forever whatever the host chose.
    {:ok, s} = Manager.set(build, %{"act" => %{"on" => true}})
    refute s["act"]["shortfall"]
    refute Manager.acts?(s, "shortfall")

    {:ok, s} = Manager.set(build, %{"act" => %{"shortfall" => true}})
    assert Manager.acts?(s, "shortfall")

    {:ok, s} = Manager.set(build, %{"act" => %{"shortfall" => false}})
    refute Manager.acts?(s, "shortfall")
  end

  test "the verb table is closed and the date is never auto" do
    assert "set_when" in Manager.verbs()
    refute Manager.auto_eligible?("set_when")
    assert Manager.auto_eligible?("rsvp_close")
    assert Manager.label("admit_next") == "Let them in"
    assert {:error, :unknown_verb} = Manager.run(%{id: 1, owner_id: 1, title: "x", raw_code: nil}, "delete_everything", %{})
  end

  test "rsvp_close / rsvp_open run as the platform and log", %{build: build} do
    assert {:ok, "Closed RSVPs"} = Manager.run(build, "rsvp_close", %{})
    assert Sandbox.get_build!(build.id).rsvp_closed
    assert {:ok, "Reopened RSVPs"} = Manager.run(build, "rsvp_open", %{})
    refute Sandbox.get_build!(build.id).rsvp_closed
    assert [%{"summary" => "Reopened RSVPs", "auto" => false} | _] = Manager.recent_log(build.id)
  end

  # (quiet_since retired with ASKING-PLAN – the asks' schedule sends what it
  # proposed, and the desk's own "haven't answered" row tells the host.)
  test "seat_opened proposes an act; questions answers from the details" do
    b = %{id: 1, rsvp_closed: false, start_time: "19:00", end_time: nil, location: %{"name" => "Sam's"}}

    assert %{family: "waitlist", proposal: %{kind: :act, verb: "admit_next"}} =
             Watchers.seat_opened(%{spots_left: 2, waiting: 3}, b, ~D[2026-09-03])

    assert Watchers.seat_opened(%{spots_left: 0, waiting: 3}, b, ~D[2026-09-03]) == nil

    refute function_exported?(Watchers, :quiet_since, 3)

    # ASSISTANT-BLUEPRINT §3.4: the answer is one the host SAVED, picked for
    # this question and cached (`answer_matches`) – not keyword matching.
    asked = %{id: "r1", collection: "questions", source: :page, body: "what time does it start?"}
    q = Watchers.questions(%{open_questions: [asked], answer_matches: %{"page:r1" => "It's on Sun, Sep 6, at 7 PM."}}, b, ~D[2026-09-03])
    assert %{proposal: %{kind: :act, verb: "answer_question", args: %{"text" => text}}} = q
    assert text =~ "Mimi here"
    assert text =~ "7 PM"

    other = Watchers.questions(%{open_questions: [%{asked | body: "can I bring my dog?"}]}, b, ~D[2026-09-03])
    assert %{proposal: %{kind: :act, verb: "answer_question", draft: nil}} = other
  end
end
