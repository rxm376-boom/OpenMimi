defmodule Autogenesis.ApproveAnywhereTest do
  @moduledoc """
  ASSISTANT-BLUEPRINT §3.6–§3.8 (Sep 21 2026): stopping or sending one of
  Mimi's queued sends from an email, the one morning brief, what waits on a
  host across events, and a host's usual setup carried to a new event.
  """
  use ExUnit.Case

  import Phoenix.ConnTest

  alias Autogenesis.{Intents, Jobs, Manager, MimiDefaults, OpenDecisions, Repo, Sandbox}
  alias Autogenesis.Workers.HostBrief

  @endpoint AutogenesisWeb.Endpoint

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "anywhere-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Party", icon: "🎉"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(6) |> Date.to_iso8601())
    %{build: Sandbox.get_build!(build.id), owner: owner}
  end

  defp held(build) do
    {:new, row} =
      Intents.hold(build, %{
        key: "concern:coverage:x",
        job: "coverage",
        title: "Nobody's bringing dessert",
        words: "Can someone grab dessert?",
        audience: "everyone",
        concern_id: "coverage:x",
        due_at: DateTime.add(DateTime.utc_now(), 3600, :second) |> DateTime.truncate(:second)
      })

    row
  end

  describe "the email link" do
    test "opening it changes nothing; the button on the page stops it", %{build: build, owner: owner} do
      row = held(build)
      "/d/" <> token = URI.parse(AutogenesisWeb.DecisionController.url_for(build.id, row.id, owner.id)).path

      page = build_conn() |> get("/d/#{token}") |> html_response(200)
      assert page =~ "Can someone grab dessert?"
      assert page =~ "Stop it"
      # A mail scanner's GET: still queued.
      assert Intents.get(build.id, row.key).state == "held"

      done = build_conn() |> post("/d/#{token}", %{"op" => "stop"}) |> html_response(200)
      assert done =~ "Stopped"
      assert Intents.get(build.id, row.key).state == "stopped"

      again = build_conn() |> get("/d/#{token}") |> html_response(200)
      assert again =~ "Already dealt with"
    end

    test "a forged or foreign link does nothing", %{build: build} do
      row = held(build)
      page = build_conn() |> post("/d/not-a-token", %{"op" => "stop"}) |> html_response(200)
      assert page =~ "Already dealt with" or page =~ "expired"
      assert Intents.get(build.id, row.key).state == "held"
    end
  end

  describe "the morning brief" do
    test "one thing on one event opens that decision" do
      b = %{id: 1, title: "Party"}
      assert {"Nobody's bringing dessert", %{"open" => "decision", "concern" => "coverage:x"}} =
               HostBrief.compose([{b, ["Nobody's bringing dessert"], %{"concern" => "coverage:x"}}], 0)
    end

    test "several events become one message, and says what Mimi did" do
      a = %{id: 1, title: "Party"}
      b = %{id: 2, title: "Trivia"}
      {line, data} = HostBrief.compose([{a, ["Dessert", "Rides"], %{}}, {b, ["4 maybes"], %{}}], 3)
      assert line =~ "3 things need you"
      assert line =~ "Party: Dessert"
      assert line =~ "Trivia: 4 maybes"
      assert line =~ "Mimi sent 3 messages"
      assert data["open"] == "bell"
    end

    # WALK-LOG journey 3: three young events made "7 things need you", four of
    # them Mimi's hello – a note with nothing to do – while the bell's strip
    # beside it said 3.
    test "a note is never counted as something that needs the host" do
      a = %{id: 1, title: "Taco Night"}
      b = %{id: 2, title: "Book Club"}
      {line, _} = HostBrief.compose([{a, ["Cal asked you something"], %{"notes" => []}}, {b, [], %{"notes" => ["I'll help keep Book Club going"]}}], 0)
      assert line == "Cal asked you something"
    end

    test "a morning of notes only says nothing needs the host" do
      b = %{id: 2, title: "Book Club"}
      {line, data} = HostBrief.compose([{b, [], %{"notes" => ["I'll help keep Book Club going"]}}], 1)
      # One event's brief goes out under it, so its name is not said twice.
      assert line == "Nothing needs you today – I'll help keep Book Club going. Mimi sent 1 message since yesterday."
      assert data["open"] == "bell"

      {line, _} =
        HostBrief.compose(
          [{b, [], %{"notes" => ["I'll help keep Book Club going"]}}, {%{id: 3, title: "Dinner"}, [], %{"notes" => ["Hi"]}}],
          0
        )

      assert line == "Nothing needs you today – Book Club: I'll help keep Book Club going · Dinner: Hi"
    end

    test "nothing to say is nothing sent" do
      assert HostBrief.compose([], 0) == nil
    end
  end

  test "the bell's strip lists what waits on a host, per event", %{build: build, owner: owner} do
    held(build)
    OpenDecisions.remember(build.id, 2, "4 maybes – ask them to decide?", "maybes:5")

    # The first one's id rides along, so a tap opens THAT decision.
    assert [%{"build_id" => id, "needs" => 2, "top" => "4 maybes – ask them to decide?", "top_id" => "maybes:5", "held_count" => 1}] =
             OpenDecisions.for_user(owner.id)
    assert id == build.id
  end

  test "a host's usual setup starts their next event", %{build: build, owner: owner} do
    {:ok, _} = Jobs.set(build, "watch:maybes", "handle", owner.id)
    # ASKING-PLAN: the countdown – and with it the asks – rides along too.
    {:ok, _} = Jobs.set(build, "arc", "off", owner.id)
    {:ok, _} = Autogenesis.Words.set(build, "maybes.ask", "Still thinking? Let us know by Friday.")
    {:ok, _} = Autogenesis.Answers.save(build, %{"q" => "Dress code?", "a" => "Come as you are."})

    {:ok, summary} = MimiDefaults.save_from(build, owner.id)
    assert summary["handled"] >= 1
    assert summary["answers"] == 1

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, next} = Sandbox.create_build(%{prompt: "again", raw_code: raw, owner_id: owner.id, title: "Next", icon: "🎉"})
    {:ok, _} = Sandbox.set_lifecycle(next.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())

    assert :applied = MimiDefaults.apply(next.id, owner.id, "test")
    next = Sandbox.get_build!(next.id)
    assert Manager.acts?(Manager.settings_for(next), "maybes")
    refute Autogenesis.AutoChase.on?(next.id)
    assert Autogenesis.Words.text(next, "maybes.ask", %{}) == "Still thinking? Let us know by Friday."
    assert Enum.any?(Autogenesis.Answers.approved(next), &(&1["q"] == "Dress code?"))

    {:ok, nil} = MimiDefaults.clear(owner.id)
    assert MimiDefaults.get(owner.id) == nil
  end
end
