defmodule Autogenesis.MimiQueueTest do
  @moduledoc """
  ASSISTANT-BLUEPRINT §3–§4 (Sep 21 2026): the one queue every send Mimi
  makes by herself passes through, the pacing that times it, the one owner
  of a job's position, and the plan the desk's Coming up is drawn from.
  """
  use ExUnit.Case

  alias Autogenesis.{Care, Intents, Jobs, Manager, Pacing, Plan, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel.Mimi

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "queue-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw = ~s({"initial_screen":"home","state":{"headcount":0},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Party", icon: "🎉"})
    {:ok, build} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(5) |> Date.to_iso8601())
    %{build: Sandbox.get_build!(build.id), owner: owner}
  end

  describe "pacing" do
    test "a seat waits ten minutes at any hour; a message to everyone waits for the morning", %{build: build} do
      # 23:30 UTC on an event with no zone and no captured offset: the
      # event's clock IS UTC.
      now = ~U[2026-10-01 23:30:00Z]

      assert Pacing.due_at(build, "waitlist", now) == ~U[2026-10-01 23:40:00Z]
      # An hour's hold would land after 21:00, so it waits for 08:00.
      assert Pacing.due_at(build, "coverage", now) == ~U[2026-10-02 08:00:00Z]
      # Inside the hours, it is just the hold.
      assert Pacing.due_at(build, "coverage", ~U[2026-10-01 10:00:00Z]) == ~U[2026-10-01 11:00:00Z]
    end

    test "the plan for tomorrow goes at five, or as soon as it can once five has passed", %{build: build} do
      assert Pacing.due_at(build, "roundup", ~U[2026-10-01 09:00:00Z]) == ~U[2026-10-01 17:00:00Z]
      assert Pacing.due_at(build, "roundup", ~U[2026-10-01 19:00:00Z]) == ~U[2026-10-01 19:00:00Z]
    end
  end

  describe "the queue" do
    test "an act is queued once; a stop is final and the sender's gate hears it", %{build: build, owner: owner} do
      attrs = %{key: "concern:x:1", job: "coverage", title: "Dessert", words: "Can someone grab dessert?", concern_id: "x:1", due_at: DateTime.add(DateTime.utc_now(), 3600, :second) |> DateTime.truncate(:second)}

      assert {:new, row} = Intents.hold(build, attrs)
      assert row.state == "held"
      # The watcher fires again on the next change: nothing new.
      assert {:known, same} = Intents.hold(build, %{attrs | words: "fresher words"})
      assert same.id == row.id
      assert same.words == "fresher words"

      assert {:ok, _} = Intents.stop(build, "concern:x:1", %{}, owner.id)
      assert {:known, stopped} = Intents.hold(build, attrs)
      assert stopped.state == "stopped"

      assert {:ok, back} = Intents.resume(build, "concern:x:1")
      assert back.state == "held"
    end

    test "a countdown line can be rewritten or stopped before its moment exists", %{build: build, owner: owner} do
      key = "arc:d1:2026-12-01"
      assert Intents.gate(build, key) == :go

      assert {:ok, _} = Intents.edit(build, key, "  Tomorrow! Bring a chair.  ", %{job: "arc", title: "Tomorrow"}, owner.id)
      assert Intents.gate(build, key) == {:go, "Tomorrow! Bring a chair."}

      assert {:ok, _} = Intents.stop(build, key, %{job: "arc"}, owner.id)
      assert Intents.gate(build, key) == :stop

      # Undoing the stop keeps the host's words.
      assert {:ok, _} = Intents.resume(build, key)
      assert Intents.gate(build, key) == {:go, "Tomorrow! Bring a chair."}
    end

    test "a send reported by its sender lands in Done", %{build: build} do
      assert {:ok, _} = Intents.record_sent(build, "chase:day_before:2026-12-01", %{job: "chase", title: "A reminder", words: "Coming?", recipients: 4})
      assert [%{job: "chase", state: "sent", recipients: 4}] = Intents.sent(build.id)
    end

    test "a queued act whose reason went away is skipped, with the reason", %{build: build} do
      {:new, row} =
        Intents.hold(build, %{key: "concern:gone:1", job: "coverage", title: "x", words: "y", concern_id: "gone:1", due_at: DateTime.utc_now() |> DateTime.truncate(:second)})

      assert Care.run_intent(row) == :skipped
      assert %{state: "skipped", result: "No longer needed"} = Intents.get(build.id, "concern:gone:1")
    end

    test "execute sends the host's rewrite, not the draft, and keeps the send's id", %{build: build} do
      c = %{
        id: "roundup:abc",
        family: "roundup",
        severity: :attention,
        title: "Send everyone the plan for tomorrow",
        proposal: %{kind: :blast, audience: "coming", draft: "The draft", topic: "roundup", voice: :host}
      }

      assert {:ok, %{broadcast_id: "bid-1"}} = Care.execute(build, c, Manager.settings_for(build), %{}, words: "The host's words", broadcast_id: "bid-1", quiet: true)
      assert [%{detail: %{"message" => "The host's words"}} | _] = Autogenesis.AutomationLog.recent(build.id, "care", 5)
    end
  end

  describe "jobs" do
    test "handing one job over does not hand over the others", %{build: build, owner: owner} do
      # The waitlist job exists only where there is a cap (WALK-LOG journey 3).
      build = build |> Ecto.Changeset.change(capacity: 12) |> Repo.update!()
      jobs = Jobs.list(build, owner.id)
      assert %{"position" => "ask", "positions" => ["off", "ask", "handle"]} = Enum.find(jobs, &(&1["id"] == "watch:waitlist"))

      assert {:ok, "ask"} = Jobs.set(build, "watch:waitlist", "handle", owner.id)
      jobs = Jobs.list(build, owner.id)
      assert %{"position" => "handle"} = Enum.find(jobs, &(&1["id"] == "watch:waitlist"))
      # "questions" read "on unless off" under the master; turning the master
      # on for the waitlist must not have quietly handed it over.
      assert %{"position" => "ask"} = Enum.find(jobs, &(&1["id"] == "watch:questions"))
    end

    # WALK-LOG journey 3: a taco night with no floor, target or cap listed
    # "Not enough to go ahead", "You hit the number" and "Seats opening up".
    test "a job with nothing to measure is not listed until its fact is set", %{build: build, owner: owner} do
      ids = fn b -> b |> Jobs.list(owner.id) |> Enum.map(& &1["id"]) end
      bare = ids.(build)
      for id <- ~w(watch:shortfall watch:met watch:waitlist), do: refute(id in bare, id)

      set =
        build
        |> Ecto.Changeset.change(capacity: 12, outcome_kind: "headcount", outcome_target: "10", outcome_floor: "4")
        |> Repo.update!()

      for id <- ~w(watch:shortfall watch:met watch:waitlist), do: assert(id in ids.(set), id)
    end

    # ASKING-PLAN: the asks are part of the countdown – one job, on by
    # default, and pausing it pauses them.
    test "the asks go with the countdown: no job of their own, on by default, off with it", %{build: build, owner: owner} do
      ids = Enum.map(Jobs.list(build, owner.id), & &1["id"])
      refute "watch:chase" in ids
      refute "chase" in Manager.act_families()

      arc = Enum.find(Jobs.list(build, owner.id), &(&1["id"] == "arc"))
      assert arc["positions"] == ~w(off on)
      assert arc["detail"] =~ "hasn't answered"
      assert Autogenesis.AutoChase.on?(build.id)

      assert {:ok, "on"} = Jobs.set(build, "arc", "off", owner.id)
      refute Autogenesis.AutoChase.on?(build.id)
      assert {:ok, "off"} = Jobs.set(build, "arc", "on", owner.id)
      assert Autogenesis.AutoChase.on?(build.id)
    end

    test "off pauses the watcher and takes the job back", %{build: build, owner: owner} do
      {:ok, _} = Jobs.set(build, "watch:coverage", "handle", owner.id)
      {:ok, "handle"} = Jobs.set(build, "watch:coverage", "off", owner.id)
      assert "coverage" in Autogenesis.Running.paused_families(build.id)
      refute Manager.acts?(Manager.settings_for(build), "coverage")
    end

    test "a guard has no Off", %{build: build, owner: owner} do
      announce = Enum.find(Jobs.list(build, owner.id), &(&1["id"] == "watch:announce"))
      assert announce["positions"] == ["ask", "handle"]
      assert {:error, _} = Jobs.set(build, "watch:announce", "off", owner.id)
    end

    test "nothing handed over means the lane never queues work", %{build: build, owner: owner} do
      refute Jobs.any_handed_over?(build.id)
      {:ok, _} = Jobs.set(build, "watch:weather", "handle", owner.id)
      assert Jobs.any_handed_over?(build.id)
    end
  end

  describe "the plan" do
    test "Coming up lists the countdown with its keys, and a stop from the desk reaches the sender", %{build: build, owner: owner} do
      facts = Autogenesis.EventBrief.build(build.id)
      jobs = Jobs.list(build, owner.id)
      %{"dated" => dated} = Plan.coming(build, facts, jobs)

      d1 = Enum.find(dated, &String.starts_with?(&1["key"], "arc:d1:"))
      assert d1["by"] == "countdown"
      assert "stop" in d1["can"]
      assert d1["always"] == true

      assert :ok = Mimi.stop(build, facts, owner.id, d1["key"])
      assert Intents.gate(build, d1["key"]) == :stop

      %{"dated" => again} = Plan.coming(build, facts, jobs)
      assert %{"state" => "stopped", "can" => ["resume"]} = Enum.find(again, &(&1["key"] == d1["key"]))
    end

    # WALK-LOG journey 7: "Nothing scheduled yet" above a Preview showing four
    # scheduled messages, all more than two weeks out.
    test "an empty fortnight names the first message after it", %{build: build, owner: owner} do
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(30) |> Date.to_iso8601())
      build = Sandbox.get_build!(build.id)
      facts = Autogenesis.EventBrief.build(build.id)

      %{"coming" => coming} = Mimi.desk_parts(build, %{"rows" => []}, facts, nil, owner.id)
      assert coming["dated"] == []
      assert %{"at" => at} = coming["first_later"]
      {:ok, at, _} = DateTime.from_iso8601(at)
      assert DateTime.diff(at, DateTime.utc_now(), :day) >= 14

      # A fortnight with something in it sends no first_later: the list says it.
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(5) |> Date.to_iso8601())
      build = Sandbox.get_build!(build.id)
      %{"coming" => soon} = Mimi.desk_parts(build, %{"rows" => []}, Autogenesis.EventBrief.build(build.id), nil, owner.id)
      assert soon["dated"] != []
      refute Map.has_key?(soon, "first_later")
    end

    # WALK-LOG journey 7: a stop from the preview's detail card was counted as
    # a desk stop.
    test "a stop says which door it came from", %{build: build, owner: owner} do
      import Ecto.Query
      facts = Autogenesis.EventBrief.build(build.id)
      %{"dated" => dated} = Plan.coming(build, facts, Jobs.list(build, owner.id))
      d1 = Enum.find(dated, &String.starts_with?(&1["key"], "arc:d1:"))

      assert :ok = Mimi.stop(build, facts, owner.id, d1["key"], "preview")

      doors =
        Repo.all(from f in "funnel_events", where: f.build_id == ^build.id and f.event == "mimi_intent_stopped", select: f.props)
        |> Enum.map(&(&1["door"]))

      assert doors == ["preview"]
    end

    # WALK-LOG journey 3: "Mimi adds the time and place." sat under the
    # week-out line, which goes as written – only the day before and the day
    # itself get them.
    test "only the lines that get the time and place say so", %{build: build, owner: owner} do
      arc = fn build ->
        facts = Autogenesis.EventBrief.build(build.id)
        %{"dated" => dated} = Plan.coming(build, facts, Jobs.list(build, owner.id))
        Enum.filter(dated, &String.starts_with?(&1["key"] || "", "arc:"))
      end

      assert Enum.find(arc.(build), &String.starts_with?(&1["key"], "arc:d1:"))["note"] == "Mimi adds the time and place."

      # Nine days out, the week-out line is two days away.
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(9) |> Date.to_iso8601())
      d7 = Enum.find(arc.(Sandbox.get_build!(build.id)), &String.starts_with?(&1["key"], "arc:d7:"))
      assert d7, "the week-out line is in Coming up"
      assert d7["note"] == nil
    end

    # WALK-LOG journey 3: stopping a countdown line the host had rewritten
    # showed it as "the countdown" until it was resumed.
    test "a stopped line the host rewrote still shows, and is labelled as, the host's words", %{build: build, owner: owner} do
      facts = Autogenesis.EventBrief.build(build.id)
      jobs = Jobs.list(build, owner.id)
      %{"dated" => dated} = Plan.coming(build, facts, jobs)
      d1 = Enum.find(dated, &String.starts_with?(&1["key"], "arc:d1:"))

      assert {:ok, _} = Intents.edit(build, d1["key"], "Tomorrow! Bring a chair.", %{job: "arc", title: d1["title"]}, owner.id)
      assert :ok = Mimi.stop(build, facts, owner.id, d1["key"])

      %{"dated" => again} = Plan.coming(build, facts, jobs)

      assert %{"state" => "stopped", "edited" => true, "words" => "Tomorrow! Bring a chair."} =
               Enum.find(again, &(&1["key"] == d1["key"]))
    end

    # WALK-LOG journey 7: "How your event runs" showed the week-out message of
    # an event 30 days away with Change the words and Turn it off – and both
    # answered "That's already gone.", because the controls only looked two
    # weeks ahead.
    test "a line the replay shows past the desk's fortnight can be changed and stopped", %{build: build, owner: owner} do
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(30) |> Date.to_iso8601())
      build = Sandbox.get_build!(build.id)
      facts = Autogenesis.EventBrief.build(build.id)
      jobs = Jobs.list(build, owner.id)

      run = Plan.run(build, facts, jobs)
      d7 = Enum.find(run["items"], &String.starts_with?(&1["key"] || "", "arc:d7:"))
      assert d7, "the week-out line is in the replay"
      refute Enum.find(Plan.coming(build, facts, jobs)["dated"], &(&1["key"] == d7["key"])), "and past Coming up's fortnight"

      assert :ok = Mimi.edit(build, facts, owner.id, d7["key"], "One week to go!", false)
      assert :ok = Mimi.stop(build, facts, owner.id, d7["key"])
      assert Intents.gate(build, d7["key"]) == :stop
    end

    test "a key the plan does not know is refused", %{build: build, owner: owner} do
      facts = Autogenesis.EventBrief.build(build.id)
      assert {:error, _} = Mimi.stop(build, facts, owner.id, "arc:d1:1999-01-01")
    end

    test "Needs you drops a row whose act is already queued", %{build: build} do
      rows = [%{"id" => "coverage:vegan", "title" => "x", "action" => %{"kind" => "blast"}}, %{"id" => "share", "title" => "y", "action" => %{"kind" => "share"}}]
      coming = %{"dated" => [%{"key" => "concern:coverage:vegan"}]}
      assert [%{"id" => "share"}] = Mimi.needs(rows, coming, build)
    end

    # Owner, Sep 25 2026: no "Good to know" – a row with nothing to do is not
    # on the desk, and not in the assistant's brief.
    test "Needs you leaves out a row that asks nothing of the host", %{build: build} do
      rows = [%{"id" => "yours:9:x", "title" => "When 5 people are going"}, %{"id" => "share", "title" => "y", "action" => %{"kind" => "share"}}]
      assert [%{"id" => "share"}] = Mimi.needs(rows, %{"dated" => []}, build)

      assert Autogenesis.EventBrief.only_to_know?(%{proposal: nil}, %{})
      refute Autogenesis.EventBrief.only_to_know?(%{proposal: %{kind: :chat, topic: "q", draft: nil, voice: :mimi}}, %{})
      # A vote row with no vote to open has nothing to tap either.
      assert Autogenesis.EventBrief.only_to_know?(%{proposal: %{kind: :open_poll}}, %{})
    end

    test "the handling card counts what Mimi does herself" do
      jobs = [
        %{"id" => "watch:maybes", "position" => "handle", "positions" => ~w(off ask handle)},
        %{"id" => "watch:coverage", "position" => "ask", "positions" => ~w(off ask handle)},
        %{"id" => "arc", "position" => "on", "positions" => ~w(off on)}
      ]

      assert %{"handle" => 1, "ask" => 1, "all" => false} = Plan.handling(jobs)
    end
  end

  describe "handle it all means all" do
    test "the maybes are their own job, with words ready" do
      facts = %{days_to_go: 3, counts: %{maybe: 4, going: 10}, title: "Friendsgiving", words: %{}}
      c = Autogenesis.Watchers.maybes(facts, %{}, ~D[2026-10-01])
      assert c.family == "maybes"
      assert c.proposal.draft =~ "Friendsgiving"
      assert "maybes" in Manager.act_families()
    end

    test "names are asked of exactly the people bringing the unnamed guests" do
      facts = %{guest_names: "required", guests_owing: [%{key: "u1", name: "Sam", missing: 2}], days_to_go: 2, title: "Party", words: %{}}
      c = Autogenesis.Watchers.guest_names(facts, %{}, ~D[2026-10-01])
      assert %{kind: :act, verb: "send_blast", args: %{"keys" => ["u1"], "text" => text}} = c.proposal
      assert text =~ "names"
    end

    test "a send to named people never reaches anyone off the event", %{build: build} do
      assert {:error, :nobody_to_remind} = Manager.run(build, "send_blast", %{"text" => "Hi", "keys" => ["stranger-token"]})
    end

    test "every new job has words the host can change" do
      for id <- ~w(maybes.ask transport.ask asks.ask guests.ask) do
        assert Autogenesis.Words.entry(id), "#{id} missing from Words"
      end
    end
  end

  test "a message names who it reaches – on the row when a handful, behind See who when more", %{build: build} do
    facts = %{
      people_by_answer: %{"going" => ["Ana", "Ben"], "maybe" => ["Priya", "Jon", "Ama", "Lee"]},
      outstanding: [%{name: "Sam"}],
      names: %{"k1" => "Dev"}
    }

    assert Plan.who("maybe", facts) == %{"names" => ["Priya", "Jon", "Ama", "Lee"], "more" => 0}
    assert Plan.who("everyone coming", facts)["names"] == ["Ana", "Ben"]
    assert Plan.who("whoever hasn't answered", facts)["names"] == ["Sam"]
    assert Plan.who(nil, facts, ["k1"])["names"] == ["Dev"]
    # Everyone on the event is not a list the platform should spell out.
    assert Plan.who("everyone", facts) == nil

    [row] = Mimi.needs([%{"id" => "maybes:1", "action" => %{"kind" => "blast", "audience" => "maybe", "draft" => "Decide?"}}], %{"dated" => []}, build, facts)
    assert row["to"] == "Priya, Jon, Ama and Lee"
    assert row["who"]["names"] == ["Priya", "Jon", "Ama", "Lee"]

    assert Map.has_key?(Autogenesis.EventBrief.build(build.id), :people_by_answer)
  end

  # Walk, Journey 35: "1 of 2 haven't answered … To Guest and Guest" – the
  # brief never carried the names the row is addressed by – and the unpaid
  # nudge read "To everyone" over a send to the unpaid only.
  test "a row to exactly the people who owe something names them, and says who it reaches", %{build: build} do
    {:ok, dana} = Autogenesis.Participants.add_named(build.id, "Dana Whitfield")
    {:ok, theo} = Autogenesis.Participants.add_named(build.id, "Theo Lindqvist")
    for p <- [dana, theo], do: {:ok, _} = Autogenesis.Rsvps.set(build.id, p.token, %{"status" => "going"})

    facts = Autogenesis.EventBrief.build(build.id)
    assert facts.names[dana.token] == "Dana Whitfield"

    send = %{"kind" => "act", "verb" => "send_blast", "args" => %{"keys" => [dana.token, theo.token], "text" => "Quick one"}}
    [row] = Mimi.needs([%{"id" => "asks:x", "action" => send}], %{"dated" => []}, build, facts)
    assert row["to"] == "Dana Whitfield and Theo Lindqvist"

    unpaid = %{"kind" => "blast", "audience" => "unpaid", "draft" => "Chip in?"}
    [row] = Mimi.needs([%{"id" => "check:unpaid", "action" => unpaid}], %{"dated" => []}, build, facts)
    assert row["to"] == "whoever hasn't paid"
  end

  test "the change notice's key follows what it will say" do
    a = Autogenesis.Announce.intent_key(%{draft: "Moved to Saturday"})
    assert a == Autogenesis.Announce.intent_key(%{draft: "Moved to Saturday"})
    refute a == Autogenesis.Announce.intent_key(%{draft: "Moved to Sunday"})
    assert Autogenesis.Announce.intent_key(nil) == nil
  end
end
