defmodule Autogenesis.EventPushTest do
  @moduledoc """
  RUNNING-PLAN §2 — the `event` topic rides the event's own change broadcast.

  The push path is invisible when it works and invisible when it does not: an
  alert that quietly falls back to the fifteen-minute poll looks exactly like an
  alert that fired late for some other reason. These are the guards that make
  the difference observable.
  """
  use ExUnit.Case, async: true

  @channel Path.expand("../../lib/autogenesis_web/channels/build_channel.ex", __DIR__)

  # Every message the channel actually broadcasts through the choke point.
  defp broadcast_tags do
    @channel
    |> Autogenesis.SourceText.read!()
    |> then(&Regex.scan(~r/broadcast_build\([^,]+,\s*\{:([a-z_]+)/, &1))
    |> Enum.map(fn [_, tag] -> String.to_atom(tag) end)
    |> Enum.uniq()
  end

  test "every fact-bearing tag is one the channel really sends" do
    # A tag in the list that nothing broadcasts is a push path that never runs.
    orphans = AutogenesisWeb.BuildChannel.fact_bearing_tags() -- broadcast_tags()

    assert orphans == [],
           "listed as fact-bearing but never broadcast: #{inspect(orphans)}"
  end

  test "the messages that are NOT facts about the event stay out of it" do
    # A draft edit and a chat message are not facts. Waking every
    # host alert on a keystroke would be a worse bug than the latency this
    # whole path exists to fix.
    tags = AutogenesisWeb.BuildChannel.fact_bearing_tags()

    for tag <- [:draft_changed, :new_message] do
      refute tag in tags, "#{tag} is not a fact about the event"
    end
  end

  test "the platform's own facts ARE in it" do
    tags = AutogenesisWeb.BuildChannel.fact_bearing_tags()

    for tag <- [:rsvp_changed, :details_changed, :lifecycle_changed] do
      assert tag in tags,
             "#{tag} moves EventFacts, so an alert on it must not wait for the poll"
    end
  end

  test "nothing broadcasts to a build topic around the choke point" do
    # The choke point only works if it is the only door. This is the assertion
    # that would catch a new broadcast added the old way.
    raw =
      @channel
      |> Autogenesis.SourceText.read!()
      |> then(&Regex.scan(~r/Phoenix\.PubSub\.broadcast\(\s*Autogenesis\.PubSub,\s*"build_/, &1))

    assert length(raw) == 1,
           "expected exactly one — the choke point's own broadcast. A second " <>
             "means a build broadcast is bypassing broadcast_build/2, and the " <>
             "push path will not see whatever it carries"
  end

  test "one topic name, so the poll and the push cannot disagree" do
    assert Autogenesis.EventFacts.topic() == "event"
  end

  test "a signal for something that is not a build is a no-op, never a crash" do
    # It rides a broadcast, and a broadcast must never be able to fail a write.
    assert Autogenesis.EventFacts.changed(nil) == :ok
    assert Autogenesis.EventFacts.changed("not an id") == :ok
  end
end
