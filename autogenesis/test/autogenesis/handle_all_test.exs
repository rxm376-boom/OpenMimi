defmodule Autogenesis.HandleAllTest do
  @moduledoc """
  "LET MIMI HANDLE IT ALL" (owner, Sep 17 2026) — a shortcut that turns every
  automatic job on, storing nothing of its own; and the change notice it can
  now hand over, which waits for the edits to settle.
  """
  use ExUnit.Case

  alias Autogenesis.{Announce, AutoChase, Manager, Running, Sandbox}
  alias Autogenesis.Workers.AnnounceAuto

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)

    unique = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "handleall-#{unique}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "p",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Taco Night",
        lifecycle: "dated",
        lifecycle_param: Date.to_iso8601(Date.add(Date.utc_today(), 10))
      })

    {:ok, build: build}
  end

  describe "handle_all/2" do
    test "everything Mimi can do by herself is on, from nothing", %{build: build} do
      {:ok, s} = Manager.handle_all(build)

      for f <- Manager.act_families() do
        assert Manager.acts?(s, f), "#{f} is not handed over"
      end

      assert Manager.shapes?(s, "add")
      assert Manager.shapes?(s, "tidy")
    end

    # ASKING-PLAN: the asks are not a family to hand over – they are on by
    # default, and the shortcut turns them back on if the host paused them.
    test "the asks come back on if the host had paused them", %{build: build} do
      {:ok, build} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(Date.utc_today(), 10)))
      {:ok, _} = Running.set_enabled(build, "arc", false)
      refute AutoChase.on?(build.id)
      {:ok, _} = Manager.handle_all(build)
      assert AutoChase.on?(build.id)
    end

    test "a host's own words for the asks are kept", %{build: build} do
      {:ok, _} = Autogenesis.Words.set(build, "ask.last", "Last chance, friend – are you in?")
      {:ok, _} = Manager.handle_all(build)
      assert Autogenesis.Words.text(build, "ask.last", %{"title" => "Taco Night"}) == "Last chance, friend – are you in?"
    end

    test "a co-host's shortcut leaves the page alone – that is the owner's", %{build: build} do
      {:ok, s} = Manager.handle_all(build, owner?: false)
      assert Manager.acts?(s, "weather")
      refute Manager.shapes?(s, "add")
    end

    test "a job the host had paused is turned back on – a paused job cannot act", %{build: build} do
      {:ok, _} = Running.set_enabled(build, "watch:weather", false)
      refute Enum.find(Running.list(build), &(&1.id == "watch:weather")).enabled

      {:ok, _} = Manager.handle_all(build)
      assert Enum.find(Running.list(build), &(&1.id == "watch:weather")).enabled
    end

    test "it is only switches: taking one job back afterwards sticks", %{build: build} do
      {:ok, _} = Manager.handle_all(build)
      {:ok, s} = Manager.set(build, %{"act" => %{"announce" => false}})
      refute Manager.acts?(s, "announce")
      assert Manager.acts?(s, "nudge")
    end
  end

  describe "handle_all_preview/1" do
    # The asks are the countdown's (ASKING-PLAN), on without this switch – so
    # they are not among what it lets Mimi send.
    test "shows the words guests may get", %{build: build} do
      messages = Manager.handle_all_preview(build)
      rows = Enum.map(messages, & &1["row"])

      assert "watch:announce" in rows
      assert "watch:nudge" in rows
      refute "watch:chase" in rows

      # Product copy: en dashes, never em dashes.
      for m <- messages, do: refute(m["text"] =~ "—")
    end
  end

  describe "one countdown message off (Sep 17 2026)" do
    test "a countdown message can be switched off by itself, and back on", %{build: build} do
      assert Autogenesis.Words.on?(build, "arc.d7")
      {:ok, m} = Autogenesis.Words.set_on(build, "arc.d7", false)
      assert m["on"] == false
      refute Autogenesis.Words.on?(build, "arc.d7")
      assert Autogenesis.Words.on?(build, "arc.d1"), "only that one"

      {:ok, _} = Autogenesis.Words.set_on(build, "arc.d7", true)
      assert Autogenesis.Words.on?(build, "arc.d7")
    end

    test "switching one off keeps the host's own words, and changing words keeps it off", %{build: build} do
      {:ok, _} = Autogenesis.Words.set(build, "arc.d1", "{title} is tomorrow, friends")
      {:ok, _} = Autogenesis.Words.set_on(build, "arc.d7", false)
      assert Autogenesis.Words.overrides(build.id)["arc.d1"] == "{title} is tomorrow, friends"

      {:ok, _} = Autogenesis.Words.set(build, "arc.d0", "{title} is today!")
      refute Autogenesis.Words.on?(build, "arc.d7")
    end

    test "a watcher's message goes with its job, not a switch of its own", %{build: build} do
      assert {:error, _} = Autogenesis.Words.set_on(build, "weather.rain", false)
      assert Autogenesis.Words.switchable?("room.rsvp.full")
    end

    test "a room line switched off is not said", %{build: build} do
      {:ok, _} = Autogenesis.Words.set_on(build, "room.rsvp.full", false)
      assert {"rsvp:full", nil} = Autogenesis.Room.line(build, "rsvp", %{going: 10, spots_left: 0})
      assert {"rsvp:spots:3", text} = Autogenesis.Room.line(build, "rsvp", %{going: 7, spots_left: 3})
      assert is_binary(text), "the other lines still speak"
    end
  end

  describe "the plan for tomorrow, handed over" do
    # The plan reaches people, so it goes through the queue: this is the
    # sender the queue runs at its time (`Care.execute/5`), not the direct
    # send that was removed when nothing could reach it (UX-AUDIT-11 L5).
    test "handed over, Care sends the drafted plan to the people coming", %{build: build} do
      concern = %{
        id: "roundup:abc",
        family: "roundup",
        severity: :attention,
        title: "Send everyone the plan for tomorrow",
        proposal: %{kind: :blast, audience: "coming", topic: "roundup", draft: "Tomorrow at 7 – bring a chair.", voice: :host}
      }

      assert {:ok, %{summary: "Sent to everyone coming"}} = Autogenesis.Care.execute(build, concern, %{}, %{})
    end

    test "it is part of Let Mimi handle it all", %{build: build} do
      {:ok, s} = Manager.handle_all(build)
      assert Manager.acts?(s, "roundup")
      assert Enum.any?(Manager.handle_all_preview(build), &(&1["row"] == "watch:roundup"))
    end
  end

  describe "the change notice, handed over" do
    test "off by default, on with the family", %{build: build} do
      refute Announce.auto?(build)
      {:ok, _} = Manager.set(build, %{"act" => %{"on" => true, "announce" => true}})
      assert Announce.auto?(build)
    end

    test "it waits for the edits to settle, then sends once" do
      delay = Announce.auto_delay_s()

      assert :send = AnnounceAuto.decide(true, true, false, delay, delay)
      assert {:wait, 60} = AnnounceAuto.decide(true, true, false, delay - 60, delay)
      # Not handed over, nothing owed, or called off: nothing.
      assert :skip = AnnounceAuto.decide(false, true, false, delay, delay)
      assert :skip = AnnounceAuto.decide(true, false, false, delay, delay)
      assert :skip = AnnounceAuto.decide(true, true, true, delay, delay)
      # No record of the last edit: do not hold a notice back forever.
      assert :send = AnnounceAuto.decide(true, true, false, nil, delay)
    end
  end
end
