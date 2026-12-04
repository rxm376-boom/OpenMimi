defmodule Autogenesis.AskMimiTest do
  @moduledoc """
  ASSISTANT-BLUEPRINT §3.5 (Sep 21 2026): Ask Mimi's tools. A card is built by
  the same parser the markers used, so the gates cannot come apart; nothing
  the agent calls sends anything.
  """
  use ExUnit.Case

  alias Autogenesis.{AskMimi, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "ask-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Party", icon: "🎉"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(6) |> Date.to_iso8601())
    build = Sandbox.get_build!(build.id)

    ctx = %{
      build: build,
      user_id: owner.id,
      owner?: true,
      allowed: ["blast", "remind", "close_rsvp", "change"],
      card_ctx: %{build: build, owner?: true, today: Date.utc_today(), user_id: owner.id}
    }

    %{build: build, owner: owner, ctx: ctx}
  end

  # WALK-LOG journey 3: every question that needed a look-up fell back with a
  # 400 – "each thinking block must contain thinking" – because the reader
  # kept a thinking block's start and dropped its deltas, and the next round
  # replays the assistant turn as it was read.
  test "a thinking block is read back whole, with its signature, for the next round" do
    sse = fn map -> "event: x
data: " <> Jason.encode!(map) <> "

" end

    stream = [
      sse.(%{"type" => "content_block_start", "index" => 0, "content_block" => %{"type" => "thinking", "thinking" => "", "signature" => ""}}),
      sse.(%{"type" => "content_block_delta", "index" => 0, "delta" => %{"type" => "thinking_delta", "thinking" => "Look up "}}),
      # A chunk boundary inside an event, as the network delivers them.
      String.slice(sse.(%{"type" => "content_block_delta", "index" => 0, "delta" => %{"type" => "thinking_delta", "thinking" => "who is going."}}), 0, 30),
      String.slice(sse.(%{"type" => "content_block_delta", "index" => 0, "delta" => %{"type" => "thinking_delta", "thinking" => "who is going."}}), 30, 999),
      sse.(%{"type" => "content_block_delta", "index" => 0, "delta" => %{"type" => "signature_delta", "signature" => "sig-abc"}}),
      sse.(%{"type" => "content_block_start", "index" => 1, "content_block" => %{"type" => "tool_use", "id" => "tu_1", "name" => "look_up_people", "input" => %{}}}),
      sse.(%{"type" => "content_block_delta", "index" => 1, "delta" => %{"type" => "input_json_delta", "partial_json" => ~s({"group":"going"})}}),
      sse.(%{"type" => "message_delta", "delta" => %{"stop_reason" => "tool_use"}, "usage" => %{"output_tokens" => 12}})
    ]

    assert %{stop: "tool_use", blocks: [thinking, tool]} = AskMimi.read_stream_for_test(stream)
    assert thinking == %{"type" => "thinking", "thinking" => "Look up who is going.", "signature" => "sig-abc"}
    assert %{"type" => "tool_use", "name" => "look_up_people", "input" => %{"group" => "going"}} = tool
    refute Map.has_key?(tool, "partial")
  end

  test "propose builds the card the marker would have", %{ctx: ctx} do
    assert {_, %{"kind" => "blast", "audience" => "maybe", "message" => "Are you in?"}} =
             AskMimi.run_tool(%{"name" => "propose", "input" => %{"kind" => "blast", "arg" => "maybe | Are you in?"}}, ctx)

    # A card's words get the house's en dash, like the reply's (WALK-LOG journey 4).
    assert {_, %{"kind" => "blast", "message" => "Heads up – rain"}} =
             AskMimi.run_tool(%{"name" => "propose", "input" => %{"kind" => "blast", "arg" => "everyone | Heads up — rain"}}, ctx)

    assert {_, %{"kind" => "close_rsvp"}} = AskMimi.run_tool(%{"name" => "propose", "input" => %{"kind" => "close_rsvp", "arg" => ""}}, ctx)
  end

  test "a kind this host was not offered never becomes a card", %{ctx: ctx} do
    assert {text, nil} = AskMimi.run_tool(%{"name" => "propose", "input" => %{"kind" => "call_off", "arg" => "rain"}}, ctx)
    assert text =~ "can't be offered"
  end

  test "set_job offers only a position this host may choose", %{ctx: ctx} do
    assert {_, %{"kind" => "job", "id" => "watch:maybes", "to" => "handle"}} =
             AskMimi.run_tool(%{"name" => "set_job", "input" => %{"job" => "maybes", "position" => "handle"}}, ctx)

    # ASKING-PLAN: the asks are part of the countdown – "chase", the asks' old
    # job, lands on the countdown (UX-AUDIT-12 H2), an On/Off job: handle = on.
    assert {_, %{"id" => "arc"}} = AskMimi.run_tool(%{"name" => "set_job", "input" => %{"job" => "chase", "position" => "off"}}, ctx)

    assert {_, nil} = AskMimi.run_tool(%{"name" => "set_job", "input" => %{"job" => "hello", "position" => "handle"}}, ctx)
    assert {_, nil} = AskMimi.run_tool(%{"name" => "set_job", "input" => %{"job" => "nonsense", "position" => "off"}}, ctx)
  end

  test "look-ups read the event and never act", %{ctx: ctx} do
    assert {text, nil} = AskMimi.run_tool(%{"name" => "look_up_people", "input" => %{"group" => "going"}}, ctx)
    assert text == "Nobody in that group."

    assert {plan, nil} = AskMimi.run_tool(%{"name" => "look_up_plan", "input" => %{}}, ctx)
    assert plan =~ "COMING UP"
    assert plan =~ "JOBS"
  end

  # WALK-LOG journey 4: a thread of prose-only replies taught the model to
  # promise an alert in words and offer no card. Each earlier reply now says
  # what went with it.
  test "an earlier reply carries the cards that went with it, and only a recorded one" do
    alias AutogenesisWeb.BuildChannel.Editing

    remind = %{"kind" => "remind", "prompt" => "tell me when 20 people RSVP"}
    change = %{"kind" => "change", "change" => %{}, "confirm" => %{"title" => "Move it to Saturday?"}}
    offered = %{"Watching that." => Enum.map([remind, change], &Editing.card_label/1), "Here you go." => []}

    carried = Editing.with_offered("Watching that.", offered)
    assert carried =~ "{platform: cards offered"
    assert carried =~ "remind tell me when 20 people RSVP"
    assert carried =~ "change Move it to Saturday?"

    assert Editing.with_offered("Here you go.", offered) =~ "no card went with this reply"

    # A reply saved before cards were kept gets only what is true of every
    # reply – "none" would be a guess.
    old = Editing.with_offered("Set – you'll hear from me.", offered)
    assert old =~ "its words alone set nothing up"
    refute old =~ "no card went"

    # The backstop: an alert asked for, a card claimed, none offered.
    promised = "I'll watch the forecast. Set as a card – nothing's watching until you tap it."

    assert [%{"kind" => "remind", "prompt" => "if rain goes over 60% tell me"}] =
             AskMimi.alert_backstop([], "if rain goes over 60% tell me", promised, ["remind"])

    assert [%{"kind" => "remind"}] = AskMimi.alert_backstop([], "remind me the night before", promised, ["remind"])

    # Not without every half: a card already there, a question that is not an
    # alert, a reply that claims nothing, or a host who cannot be offered one.
    assert [%{"kind" => "blast"}] = AskMimi.alert_backstop([%{"kind" => "blast"}], "tell me when 20 are going", promised, ["remind"])
    assert [] == AskMimi.alert_backstop([], "tell me who hasn't answered", promised, ["remind"])
    assert [] == AskMimi.alert_backstop([], "tell me when 20 are going", "There's no date yet, so there's nothing to count down to.", ["remind"])
    assert [] == AskMimi.alert_backstop([], "tell me when 20 are going", promised, ["blast"])

    # The host's own words ride on the one alert card a message asked for.
    one = Editing.with_said([remind, %{"kind" => "blast"}], "2 hours before it starts, remind me")
    assert hd(one)["said"] == "2 hours before it starts, remind me"
    refute Map.has_key?(List.last(one), "said")
    two = Editing.with_said([remind, remind], "remind me Friday and the night before")
    refute Enum.any?(two, &Map.has_key?(&1, "said"))

    assert Editing.card_label(%{"kind" => "close_rsvp"}) == "close_rsvp"
    assert Editing.card_label(%{"kind" => "x", "confirm" => "not a map"}) == "x"
  end
end
