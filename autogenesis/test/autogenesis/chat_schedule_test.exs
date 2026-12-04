defmodule Autogenesis.ChatScheduleTest do
  @moduledoc """
  Owner, Sep 25 2026: the desk's one-way "Message people" goes; a host
  schedules a message from inside the CHAT instead, and the chat quiets
  itself for anybody who said no. Also: every scheduled send's time can be
  changed by hand, and a paused alert shows as paused in the preview.
  """
  use ExUnit.Case

  alias Autogenesis.{BuildMessages, ChatDelivery, Intents, Plan, Repo, Rsvps, Sandbox, ScheduledMessages}
  alias AutogenesisWeb.BuildChannel.Mimi

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")
    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Party", icon: "🎉"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(10) |> Date.to_iso8601())
    build = Sandbox.get_build!(build.id)
    facts = Autogenesis.EventBrief.build(build.id, today: Date.utc_today())

    %{build: build, owner: owner, facts: facts}
  end

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
    u
  end

  defp in_hours(h), do: DateTime.utc_now() |> DateTime.add(h * 3600, :second) |> DateTime.truncate(:second)

  defp schedule_chat(build, owner, text, at \\ nil) do
    {:ok, row} =
      ScheduledMessages.create(build, owner.id, %{"message" => text, "anchor" => "at", "at" => DateTime.to_iso8601(at || in_hours(30)), "channel" => "chat"})

    row
  end

  defp coming_line(ctx, key, viewer \\ nil) do
    viewer = viewer || ctx.owner

    ctx.build
    |> Plan.coming(ctx.facts, Autogenesis.Jobs.list(ctx.build, viewer.id), viewer: viewer.id)
    |> Map.get("dated")
    |> Enum.find(&(&1["key"] == key))
  end

  describe "a message scheduled in the chat" do
    test "is the hosts' until it goes: in the chat's list, in Coming up and in the preview", ctx do
      row = schedule_chat(ctx.build, ctx.owner, "Parking is on Oak St")
      assert row.channel == "chat"
      # The chat is its own audience.
      assert row.audience == "everyone"

      assert [%{"key" => key, "body" => "Parking is on Oak St", "state" => "planned"}] = ScheduledMessages.chat_json(ctx.build)
      assert key == "send:#{row.id}"

      line = coming_line(ctx, key)
      assert line["channel"] == "chat"
      assert line["audience"] == "the group chat"
      assert Enum.sort(line["can"]) == Enum.sort(~w(stop edit move send_now delete))
      assert line["by"] == "you"

      run = Plan.run(ctx.build, ctx.facts, Autogenesis.Jobs.list(ctx.build, ctx.owner.id))
      assert Enum.any?(run["items"], &(&1["key"] == key and &1["state"] == "planned"))

      # Nothing is in the chat yet – a guest never sees it early.
      assert BuildMessages.list(ctx.build.id, []).messages == []
    end

    test "its words and its time change by hand, from Coming up's own controls", ctx do
      row = schedule_chat(ctx.build, ctx.owner, "See you soon")
      key = "send:#{row.id}"
      later = in_hours(50)

      assert :ok = Mimi.edit(ctx.build, ctx.facts, ctx.owner.id, key, "See you Saturday", false)
      assert :ok = Mimi.move(ctx.build, ctx.facts, ctx.owner.id, key, DateTime.to_iso8601(later))

      line = coming_line(ctx, key)
      assert line["words"] == "See you Saturday"
      assert line["at"] == DateTime.to_iso8601(later)

      # A time already gone is refused in words.
      assert {:error, "That time has already passed."} = Mimi.move(ctx.build, ctx.facts, ctx.owner.id, key, DateTime.to_iso8601(in_hours(-1)))
    end

    test "an event-anchored one becomes a fixed time once the host picks one", ctx do
      {:ok, row} = ScheduledMessages.create(ctx.build, ctx.owner.id, %{"message" => "Morning!", "anchor" => "morning_of", "channel" => "chat"})
      at = in_hours(20)
      assert {:ok, moved} = ScheduledMessages.reschedule(ctx.build.id, row.id, DateTime.to_iso8601(at))
      assert moved.anchor == "at"
      assert moved.at == at
    end

    test "Send now posts it in the chat as the host", ctx do
      row = schedule_chat(ctx.build, ctx.owner, "We're on!")
      assert :ok = Mimi.send_now(ctx.build, ctx.facts, ctx.owner.id, "send:#{row.id}")

      assert [posted] = BuildMessages.list(ctx.build.id, []).messages
      assert posted.body == "We're on!"
      assert posted.user_id == ctx.owner.id
      assert ScheduledMessages.chat_json(ctx.build) == []
    end

    test "the sweep posts it at its time, through the chat's own door", ctx do
      row = schedule_chat(ctx.build, ctx.owner, "Doors open")
      # Due a minute ago.
      row |> Ecto.Changeset.change(%{at: in_hours(0) |> DateTime.add(-60, :second)}) |> Repo.update!()

      assert %{sent: 1} = ScheduledMessages.sweep()
      assert [%{body: "Doors open"}] = BuildMessages.list(ctx.build.id, []).messages
    end

    test "a writer who is no longer a host does not speak for the event later", ctx do
      stranger = user("stranger")
      {:ok, row} = ScheduledMessages.create(ctx.build, stranger.id, %{"message" => "Hi", "anchor" => "at", "at" => DateTime.to_iso8601(in_hours(1)), "channel" => "chat"})
      row |> Ecto.Changeset.change(%{at: in_hours(0) |> DateTime.add(-60, :second)}) |> Repo.update!()

      ScheduledMessages.sweep()
      assert BuildMessages.list(ctx.build.id, []).messages == []
      assert Repo.get!(ScheduledMessages, row.id).cancelled_reason == "not_host"
    end

    test "Delete takes it back for good", ctx do
      row = schedule_chat(ctx.build, ctx.owner, "Oops")
      key = "send:#{row.id}"
      assert :ok = Mimi.delete(ctx.build, ctx.facts, ctx.owner.id, key)
      assert coming_line(ctx, key) == nil
      assert ScheduledMessages.chat_json(ctx.build) == []
      # And it cannot be switched back on.
      assert {:error, _} = ScheduledMessages.set_enabled(ctx.build.id, row.id, true)
    end

    # Review, Sep 25 2026: a scheduled message goes out under its WRITER's
    # name, so a co-host may stop one but never reword, re-time, send or
    # delete it – and every line says who wrote it.
    test "a co-host can stop a host's scheduled message but not put words in their mouth", ctx do
      cohost = user("cohost")
      :ok = Sandbox.add_member(ctx.build, cohost.id, "invite")
      {:ok, _} = Sandbox.set_cohost(ctx.build.id, cohost.id, true)

      row = schedule_chat(ctx.build, ctx.owner, "Parking is on Oak St")
      key = "send:#{row.id}"

      theirs = coming_line(ctx, key, cohost)
      assert theirs["by"] == "host"
      assert is_binary(theirs["by_name"])
      assert theirs["can"] == ~w(stop)
      assert theirs["editable"] == false

      for {op, result} <- [
            edit: Mimi.edit(ctx.build, ctx.facts, cohost.id, key, "Parking is anywhere", false),
            move: Mimi.move(ctx.build, ctx.facts, cohost.id, key, DateTime.to_iso8601(in_hours(40))),
            send_now: Mimi.send_now(ctx.build, ctx.facts, cohost.id, key),
            delete: Mimi.delete(ctx.build, ctx.facts, cohost.id, key)
          ] do
        assert {:error, msg} = result, "#{op} went through for a co-host"
        assert msg =~ "Only the host who wrote it"
      end

      stored = Repo.get!(ScheduledMessages, row.id)
      assert stored.message == "Parking is on Oak St"
      assert stored.at == row.at
      assert is_nil(stored.sent_at) and is_nil(stored.cancelled_at)
      assert BuildMessages.list(ctx.build.id, []).messages == []

      # Stopping is the team's: anyone hosting may keep a message from going.
      assert :ok = Mimi.stop(ctx.build, ctx.facts, cohost.id, key)
      assert coming_line(ctx, key, cohost)["can"] == ~w(resume)
      assert :ok = Mimi.resume(ctx.build, ctx.facts, cohost.id, key)

      # And the writer still owns it.
      assert :ok = Mimi.edit(ctx.build, ctx.facts, ctx.owner.id, key, "Parking is on Elm St", false)
      assert Repo.get!(ScheduledMessages, row.id).message == "Parking is on Elm St"
    end

    # Review, Sep 25 2026: "Send now" and the minute sweep both read a row as
    # not sent, so the send is CLAIMED in one conditional write – whoever
    # comes second finds it taken and sends nothing.
    test "one row is sent once, however many callers reach it", ctx do
      row = schedule_chat(ctx.build, ctx.owner, "Once only")
      stale = row

      assert :ok = ScheduledMessages.claim(row)
      assert :taken = ScheduledMessages.claim(stale)

      off = schedule_chat(ctx.build, ctx.owner, "Switched off")
      {:ok, _} = ScheduledMessages.set_enabled(ctx.build.id, off.id, false)
      assert :taken = ScheduledMessages.claim(off)

      # Send now after the sweep claimed it posts nothing.
      due = schedule_chat(ctx.build, ctx.owner, "Doors open")
      assert :ok = ScheduledMessages.claim(due)
      ScheduledMessages.send_now(ctx.build, due.id)
      assert BuildMessages.list(ctx.build.id, []).messages == []
    end

    test "a Stop from Coming up shows in the chat's list as switched off", ctx do
      row = schedule_chat(ctx.build, ctx.owner, "Maybe later")
      assert :ok = Mimi.stop(ctx.build, ctx.facts, ctx.owner.id, "send:#{row.id}")
      assert [%{"state" => "stopped"}] = ScheduledMessages.chat_json(ctx.build)
    end
  end

  describe "the composer's own Later" do
    test "still lands in Alerts, to its audience", ctx do
      {:ok, row} = ScheduledMessages.create(ctx.build, ctx.owner.id, %{"message" => "Bring a coat", "anchor" => "at", "at" => DateTime.to_iso8601(in_hours(5)), "audience" => "going"})
      assert row.channel == "alerts"
      assert row.audience == "going"
      assert ScheduledMessages.chat_json(ctx.build) == []
      assert coming_line(ctx, "send:#{row.id}")["audience"] == "everyone coming"
    end
  end

  describe "moving one of Mimi's queued acts" do
    test "changes its time – and the countdown's lines offer it too (UX-AUDIT-12)", ctx do
      {:new, row} =
        Intents.hold(ctx.build, %{key: "concern:c:1", job: "coverage", title: "Dessert", words: "Can someone grab dessert?", concern_id: "c:1", due_at: in_hours(3)})

      assert "move" in coming_line(ctx, "concern:c:1")["can"]
      nine = in_hours(9)
      assert :ok = Mimi.move(ctx.build, ctx.facts, ctx.owner.id, "concern:c:1", DateTime.to_iso8601(nine))
      assert Repo.get!(Intents.Intent, row.id).due_at == nine

      # Owner, Sep 26 2026: "they should be able to edit any timing".
      dated = Plan.coming(ctx.build, ctx.facts, Autogenesis.Jobs.list(ctx.build, ctx.owner.id))["dated"]
      assert Enum.any?(dated, &(&1["kind"] == "scheduled"))
      for l <- dated, l["kind"] == "scheduled", do: assert("move" in l["can"])
    end
  end

  describe "the chat goes quiet for anyone who said no" do
    test "they are in the chat's quiet set until they change their answer; hosts never are", ctx do
      no = user("no")
      yes = user("yes")
      {:ok, _} = Rsvps.set(ctx.build.id, to_string(no.id), %{"status" => "no"})
      {:ok, _} = Rsvps.set(ctx.build.id, to_string(yes.id), %{"status" => "going"})
      {:ok, _} = Rsvps.set(ctx.build.id, to_string(ctx.owner.id), %{"status" => "no"})

      quiet = ChatDelivery.quiet_keys(ctx.build.id)
      assert MapSet.member?(quiet, to_string(no.id))
      refute MapSet.member?(quiet, to_string(yes.id))
      refute MapSet.member?(quiet, to_string(ctx.owner.id))

      # A host's post, which reaches everyone even in a crowd, still skips them.
      targets =
        ChatDelivery.push_targets(%{accounts: [ctx.owner.id, no.id, yes.id], sender_key: to_string(ctx.owner.id), sender_host?: true, muted: quiet, crowd?: false})

      assert targets == [yes.id]

      # They change their mind: nothing to switch back.
      {:ok, _} = Rsvps.set(ctx.build.id, to_string(no.id), %{"status" => "maybe"})
      refute MapSet.member?(ChatDelivery.quiet_keys(ctx.build.id), to_string(no.id))
    end
  end

  describe "a paused alert in the preview" do
    test "stays listed, marked paused", ctx do
      {:ok, rule} =
        %Autogenesis.Notifications.Rule{}
        |> Ecto.Changeset.change(%{user_id: ctx.owner.id, build_id: ctx.build.id, topic: "event", params: %{"build_id" => ctx.build.id}, display_text: "When 10 are going", trigger_clauses: [%{"path" => "going", "op" => "gte", "value" => 10}]})
        |> Repo.insert()

      on = Mimi.run(ctx.build, ctx.facts, ctx.owner.id, "refresh")
      assert %{"paused" => false, "then" => "Mimi tells you"} = Enum.find(on["if_only"], &(&1["when"] == "When 10 are going"))

      {:ok, _} = Autogenesis.Notifications.set_rule_enabled(rule.id, ctx.owner.id, false)
      off = Mimi.run(ctx.build, ctx.facts, ctx.owner.id, "refresh")
      assert %{"paused" => true} = Enum.find(off["if_only"], &(&1["when"] == "When 10 are going"))
    end
  end
end
