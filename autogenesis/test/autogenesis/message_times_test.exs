defmodule Autogenesis.MessageTimesTest do
  @moduledoc """
  EVERY ONE OF MIMI'S MESSAGES CAN BE RETIMED (owner, Sep 26 2026,
  UX-AUDIT-12 M2: "we provide now the defaults and they should be able to
  edit any timing"). What these pin: a countdown line moves to another day
  and another time, relative to the event, and its words stay true ("is in 5
  days"); an ask keeps its day on the asking row and its time here; the sweep
  sends at the host's time and not before; Coming up's "Change the time" and
  "Back to Mimi's time" are the doors; nothing moves somewhere it makes no
  sense.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{MessageTimes, Plan, Repo, Rsvps, Sandbox}
  alias Autogenesis.Workers.LifecycleSweeper
  alias AutogenesisWeb.BuildChannel.Mimi

  describe "the pure pieces" do
    test "how soon, said the countdown's way" do
      assert MessageTimes.how_soon(0) == "today"
      assert MessageTimes.how_soon(1) == "tomorrow"
      assert MessageTimes.how_soon(7) == "a week away"
      assert MessageTimes.how_soon(5) == "in 5 days"
    end

    test "the host's days replace the defaults; a moment the event lacks stays absent" do
      times = %{"arc" => %{"d7" => %{"days" => 5, "minute" => 1080}, "d0" => %{"minute" => 480}}}
      weekly = [{"d1", 1, nil}, {"d0", 0, nil}]

      assert [{"d1", 1, nil}, {"d0", 0, nil}] = MessageTimes.apply_days(weekly, times)
      assert {"d7", 5, _} = Enum.find(MessageTimes.apply_days(LifecycleSweeper.milestones_for(%{lifecycle: "dated"}), times), &(elem(&1, 0) == "d7"))

      assert MessageTimes.minute(times, "d7", 600) == 1080
      assert MessageTimes.minute(times, "d1", 600) == 600
      assert MessageTimes.minute(times, "ask:last", 600) == 600
    end

    test "the countdown sends on the host's day, and not before the host's minute" do
      event_day = ~D[2026-10-10]
      times = %{"arc" => %{"d7" => %{"days" => 5, "minute" => 18 * 60}}}
      milestones = MessageTimes.apply_days(LifecycleSweeper.milestones_for(%{lifecycle: "dated"}), times)

      assert [{"d7:2026-10-10", _}] = LifecycleSweeper.due_milestones(event_day, ~D[2026-10-05], MapSet.new(), milestones)
      assert [] = LifecycleSweeper.due_milestones(event_day, ~D[2026-10-03], MapSet.new(), milestones)

      refute LifecycleSweeper.in_slot?("d7", %{}, ~N[2026-10-05 17:59:00], times)
      assert LifecycleSweeper.in_slot?("d7", %{}, ~N[2026-10-05 18:00:00], times)
    end
  end

  describe "against the database" do
    setup :event

    test "a moved day-before line waits for the host's time, then says the right thing", ctx do
      build = ctx.make.(1, 20)
      {:ok, _} = MessageTimes.move_minute(build.id, "d1", 18 * 60)

      LifecycleSweeper.sweep_dated([build], at(~T[12:00:00]))
      assert messages(build, ctx.going) == []

      LifecycleSweeper.sweep_dated([build], at(~T[18:05:00]))
      assert [line] = messages(build, ctx.going)
      assert line =~ "Quiz night is tomorrow"
    end

    test "a week-out line moved to five days before goes then, saying so", ctx do
      build = ctx.make.(5, 20)
      {:ok, _} = MessageTimes.move_countdown(build.id, "d7", Date.add(Date.utc_today(), 5), Date.utc_today(), 9 * 60)

      LifecycleSweeper.sweep_dated([build], at(~T[12:00:00]))
      assert Enum.any?(messages(build, ctx.going), &(&1 =~ "Quiz night is in 5 days"))
    end

    test "an ask waits for the host's time, unstamped, then goes", ctx do
      build = ctx.make.(1, 20)
      {:ok, _} = MessageTimes.move_ask(build.id, "last", 18 * 60)

      LifecycleSweeper.sweep_dated([build], at(~T[12:00:00]))
      assert messages(build, ctx.silent) == []
      refute "chase:last:#{Date.add(Date.utc_today(), 1)}" in fired(build)

      LifecycleSweeper.sweep_dated([build], at(~T[18:05:00]))
      assert [line] = messages(build, ctx.silent)
      assert line =~ "Last call for Quiz night"
    end

    test "Coming up's Change the time moves a countdown line, and Back to Mimi's time puts it back", ctx do
      build = ctx.make.(10, 2)
      facts = Autogenesis.EventBrief.build(build.id, today: Date.utc_today())
      event_day = Date.add(Date.utc_today(), 10)
      key = "arc:d7:#{event_day}"

      line = coming(build, ctx.owner, facts, key)
      assert "move" in line["can"]
      refute "unmove" in line["can"]
      assert line["words"] =~ "is a week away"

      target = DateTime.new!(Date.add(event_day, -5), ~T[18:00:00], "Etc/UTC")
      assert :ok = Mimi.move(build, facts, ctx.owner.id, key, DateTime.to_iso8601(target))

      moved = coming(build, ctx.owner, facts, key)
      assert moved["at"] == DateTime.to_iso8601(target)
      assert moved["words"] =~ "is in 5 days"
      assert moved["moved"] == true and "unmove" in moved["can"]
      assert [%{"job" => "arc", "moment" => "d7"}] = funnel(build, "message_time_moved")

      assert :ok = Mimi.unmove(build, facts, ctx.owner.id, key)
      back = coming(build, ctx.owner, facts, key)
      assert back["words"] =~ "is a week away"
      refute back["moved"]
    end

    test "a line never moves somewhere it makes no sense", ctx do
      build = ctx.make.(10, 2)
      facts = Autogenesis.EventBrief.build(build.id, today: Date.utc_today())
      event_day = Date.add(Date.utc_today(), 10)
      after_it = DateTime.new!(Date.add(event_day, 2), ~T[10:00:00], "Etc/UTC")

      assert {:error, msg} = Mimi.move(build, facts, ctx.owner.id, "arc:d7:#{event_day}", DateTime.to_iso8601(after_it))
      assert msg =~ "before the event"
      assert {:error, "That time has already passed."} = Mimi.move(build, facts, ctx.owner.id, "arc:d7:#{event_day}", "2020-01-01T10:00:00Z")
    end

    test "an ask's line moves its day on the asking row and its time here", ctx do
      # 20-day runway, had for 5: the halfway ask is in five days.
      build = ctx.make.(15, 5)
      facts = Autogenesis.EventBrief.build(build.id, today: Date.utc_today())

      %{"key" => key, "moment" => moment} =
        build
        |> Plan.coming(facts, Autogenesis.Jobs.list(build, ctx.owner.id), viewer: ctx.owner.id)
        |> Map.get("dated")
        |> Enum.find(&(&1["job"] == "chase" and &1["moment"] == "halfway"))

      new_day = Date.add(Date.utc_today(), 8)
      assert :ok = Mimi.move(build, facts, ctx.owner.id, key, DateTime.to_iso8601(DateTime.new!(new_day, ~T[17:30:00], "Etc/UTC")))

      assert %{"before" => _} = Autogenesis.AskSchedule.shifts(Autogenesis.AutoChase.get(build.id))[moment]
      assert MessageTimes.minute(MessageTimes.get(build.id), "ask:halfway", 600) == 17 * 60 + 30

      moved = build |> Plan.coming(facts, Autogenesis.Jobs.list(build, ctx.owner.id), viewer: ctx.owner.id) |> Map.get("dated") |> Enum.find(&(&1["job"] == "chase" and &1["moment"] == "halfway"))
      assert moved["at"] == DateTime.to_iso8601(DateTime.new!(new_day, ~T[17:30:00], "Etc/UTC"))

      assert :ok = Mimi.unmove(build, facts, ctx.owner.id, moved["key"])
      assert MessageTimes.get(build.id)["ask"] == %{}
      refute Map.has_key?(Autogenesis.AskSchedule.shifts(Autogenesis.AutoChase.get(build.id)), "halfway")
    end

    test "Mimi's message card: time, words, a switch, the asks, the countdown (UX-AUDIT-12 H2)", ctx do
      build = ctx.make.(10, 2)
      card = fn arg -> Autogenesis.HostCard.card("message", arg, build) end

      assert {:ok, %{"kind" => "message", "line" => "arc.d1", "op" => "time", "minute" => 1080}} = card.("line=arc.d1; time=6pm")
      assert {:ok, %{"op" => "time", "minute" => 1110}} = card.("line=ask.last; time=18:30")

      assert {:ok, %{"op" => "words", "text" => words}} = card.("line=arc.d7; words=📅 {title} is {how_soon} – parking; bring cash")
      assert words =~ "parking; bring cash"
      assert {:error, _} = card.("line=arc.d7; words=Hi {nobody}")

      assert {:ok, %{"line" => "asks", "op" => "off"}} = card.("line=asks; off")
      assert :same = card.("line=countdown; on")
      assert {:ok, %{"line" => "countdown", "op" => "off"}} = card.("line=countdown; off")
      assert {:error, _} = card.("line=arc.nope; off")

      later = Date.utc_today() |> Date.add(5) |> Date.to_iso8601()
      assert {:ok, %{"op" => "at", "at" => at}} = card.("line=arc.d7; at=#{later}T18:00")
      assert {:ok, _} = MessageTimes.set_line(build, "arc.d7", {:at, Date.from_iso8601!(String.slice(at, 0, 10)), 18 * 60})
      assert MessageTimes.days(MessageTimes.get(build.id), "d7") == 5
      assert MessageTimes.when_label(build, "arc.d7") == "5 days before, 6 PM"

      # Through the marker parser, for a co-host too.
      ctx_card = %{build: build, owner?: false, today: Date.utc_today(), user_id: nil}
      assert %{"kind" => "message"} = AutogenesisWeb.BuildChannel.Editing.card_for("message", "line=arc.d1; off", ["message"], ctx_card)
    end

    test "Mimi can reach the countdown's switch – and is told this event's messages", ctx do
      build = ctx.make.(10, 2)
      tool = fn job -> Autogenesis.AskMimi.run_tool(%{"name" => "set_job", "input" => %{"job" => job, "position" => "off"}}, %{build: build, user_id: ctx.owner.id}) end

      assert {_, %{"kind" => "job", "id" => "arc", "to" => "off"}} = tool.("countdown")
      # The asks' old job name lands on the countdown too, not on nothing.
      assert {_, %{"id" => "arc"}} = tool.("chase")

      sheet = Autogenesis.RuntimeLLM.message_sheet(build)
      assert sheet =~ "arc.d7 · A week out · a week before, 10 AM · on"
      assert sheet =~ "The countdown: on"
      refute Autogenesis.RuntimeLLM.agent_static() =~ "handle the chase"
    end

    test "the new events are allowed funnel events" do
      for e <- ~w(message_time_moved message_time_reset), do: assert(e in Autogenesis.Funnel.events(), e)
    end
  end

  # ── helpers ───────────────────────────────────────────────────────────────

  defp at(time), do: DateTime.new!(Date.utc_today(), time, "Etc/UTC")

  defp coming(build, owner, facts, key) do
    build
    |> Plan.coming(facts, Autogenesis.Jobs.list(build, owner.id), viewer: owner.id)
    |> Map.get("dated")
    |> Enum.find(&(&1["key"] == key))
  end

  defp event(_ctx) do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    user = fn tag ->
      {:ok, u} = Autogenesis.Accounts.register_user(%{email: "times-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
      u
    end

    owner = user.("owner")
    going = user.("going")
    silent = user.("silent")

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})

    make = fn days_out, days_had ->
      {:ok, build} = Sandbox.create_build(%{prompt: "quiz", raw_code: raw, owner_id: owner.id, title: "Quiz night", icon: "🎈"})
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(days_out) |> Date.to_iso8601())
      Sandbox.Store.put_quiet(build.id, "care_swept", %{"for" => Date.to_iso8601(Date.utc_today())})
      Sandbox.Store.put_quiet(build.id, "auto_chase", %{"had" => Date.to_iso8601(Date.add(Date.utc_today(), -days_had))})
      build = build.id |> Sandbox.get_build!() |> Ecto.Changeset.change(start_time: "19:00") |> Repo.update!()

      for u <- [going, silent], do: Repo.insert!(%Sandbox.Collaborator{build_id: build.id, user_id: u.id, cohost: false})
      {:ok, _} = Rsvps.set(build.id, to_string(going.id), %{"status" => "going"})
      build
    end

    {:ok, make: make, owner: owner, going: going, silent: silent}
  end

  defp messages(build, user) do
    Repo.all(from d in "notification_deliveries", where: d.build_id == ^build.id and d.user_id == ^user.id and d.topic == "app", select: d.message)
  end

  defp funnel(build, event) do
    Repo.all(from f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props)
  end

  defp fired(build) do
    case Sandbox.Store.get_raw(build.id, "lifecycle_fired", nil) do
      %{"keys" => keys} -> keys
      _ -> []
    end
  end
end
