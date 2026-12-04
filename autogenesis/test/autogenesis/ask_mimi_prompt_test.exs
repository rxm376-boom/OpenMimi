defmodule Autogenesis.AskMimiPromptTest do
  @moduledoc """
  LLM-CALLS-PLAN C (owner, Sep 25 2026): what Ask Mimi is sent, and how many
  times.

    * TWO CACHED SECTIONS – the first identical for every event and host (so
      the cache shares it), the second this event's;
    * the cards taught as `propose` calls, not as `[[markers]]` the agent was
      then told never to write, and the old answer-only rules gone;
    * the page described from its SCREENS (it was "humanist styling" and
      nothing else on every current event);
    * A CARD ENDS THE QUESTION – no second round only to say "offered".
  """
  use ExUnit.Case

  alias Autogenesis.{AskMimi, Repo, RuntimeLLM, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "askp-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    %{owner: owner}
  end

  @page %{
    "initial_screen" => "home",
    "state" => %{},
    "screens" => %{
      "home" => %{
        "type" => "Page",
        "children" => [
          %{"type" => "Heading", "content" => "Pool Party"},
          %{"type" => "Rsvp", "title" => "Are you in?"},
          %{"type" => "Section", "title" => "What to bring", "children" => [%{"type" => "Checklist"}]}
        ]
      },
      "after" => %{"type" => "Page", "children" => [%{"type" => "PhotoGallery", "title" => "The night"}]}
    }
  }

  defp event(owner, title) do
    {:ok, b} = Sandbox.create_build(%{prompt: title, raw_code: Jason.encode!(@page), owner_id: owner.id, title: title})
    {:ok, _} = Sandbox.set_lifecycle(b.id, "dated", Date.utc_today() |> Date.add(9) |> Date.to_iso8601())
    Sandbox.get_build!(b.id)
  end

  defp opts(build, owner?) do
    [
      app_title: build.title,
      lifecycle: {build.lifecycle, build.lifecycle_param},
      is_owner: owner?,
      is_host: true,
      brief: "── EVENT BRIEF ──\n#{build.title} is in 9 days.\n",
      manager_actions: ["change", "blast", "remind", "details", "close_rsvp"],
      fact_build: build,
      today: Date.utc_today()
    ]
  end

  describe "two cached sections" do
    test "the first is the same for every event and every host; the second is the event's", %{owner: owner} do
      a = event(owner, "Pool Party")
      b = event(owner, "Book Club")

      [%{text: static_a, cache: true}, %{text: event_a, cache: true}] = RuntimeLLM.agent_blocks(@page, %{"n" => 1}, opts(a, true))
      [%{text: static_b, cache: true}, %{text: event_b, cache: true}] = RuntimeLLM.agent_blocks(@page, %{"n" => 2}, opts(b, false))

      assert static_a == static_b
      refute static_a =~ "Pool Party"
      refute static_a =~ "Book Club"

      assert event_a =~ ~s("Pool Party")
      assert event_b =~ ~s("Book Club")
      assert event_a =~ "OWNS the event"
      assert event_b =~ "CO-HOST"
      # The host's kinds, and only theirs – a co-host edits the page too
      # (UX-AUDIT-12, owner Sep 26 2026).
      assert event_a =~ "change, blast, remind, details, close_rsvp, edit – no others."
      assert event_b =~ "change, blast, remind, details, close_rsvp, edit – no others."
    end

    test "the static section is sent first, both marked for the cache", %{owner: owner} do
      blocks = RuntimeLLM.agent_blocks(@page, %{}, opts(event(owner, "Pool Party"), true))
      [first, second] = Autogenesis.AI.Provider.build_system_blocks(blocks)

      assert first["text"] == RuntimeLLM.agent_static()
      assert first["cache_control"] == %{"type" => "ephemeral"}
      assert second["cache_control"] == %{"type" => "ephemeral"}
    end
  end

  describe "what the agent is taught" do
    test "cards are propose calls, never markers; the old answer-only rules are gone" do
      static = RuntimeLLM.agent_static()

      refute static =~ "[["
      assert static =~ ~s{propose(blast, "<audience> | <message>")}
      assert static =~ ~s{propose(close_rsvp, "")}
      assert static =~ "the `change` card"

      refute static =~ "You cannot change anything"
      refute static =~ "At most ONE marker"
      refute static =~ "at most TWO actions"
      assert static =~ "WRITE YOUR SHORT ANSWER FIRST, THEN PROPOSE"
    end

    # Owner, Sep 30 2026: "remind" and "automation" were one button taught as
    # two, and the remind card said it never messages guests.
    test "one card for what runs by itself, and the feature list is examples" do
      static = RuntimeLLM.agent_static()

      refute static =~ "propose(automation"
      refute static =~ "It never messages guests"
      assert static =~ "anything that runs by itself"
      assert static =~ "never as a post in the group chat"
      assert static =~ "is EXAMPLES, not the whole list"
      assert static =~ "a carpool"
      # The stand-ins refused "text everyone" and blasted one guest when the
      # card said so; and "the `change` card card" read twice.
      refute static =~ "texting a phone number"
      refute static =~ "for particular guests"
      refute static =~ "card card"
    end

    test "the event's own cards come in its section, as propose calls too", %{owner: owner} do
      b = event(owner, "Pool Party")
      [_, %{text: event}] = RuntimeLLM.agent_blocks(@page, %{}, opts(b, true))

      refute event =~ "[["
      assert event =~ "propose(change, \"key=value; key=value\")"
      assert event =~ "CURRENT FACTS (what the `change` card is written against)"
    end

    test "to_propose reads the three shapes" do
      assert RuntimeLLM.to_propose("[[blast: everyone | Hi]]") == ~s{propose(blast, "everyone | Hi")}
      assert RuntimeLLM.to_propose("tap [[close_rsvp]]") == ~s{tap propose(close_rsvp, "")}
      assert RuntimeLLM.to_propose("those are [[change:]] cards") == "those are the `change` card cards"
    end
  end

  describe "what is on the page" do
    test "is read from the screens: Plans first, Memories last, each block named" do
      summary = RuntimeLLM.summarize_ast(@page)

      assert summary =~ ~s(The page is titled: "Pool Party".)
      assert summary =~ "The Plans page (what guests open) shows:"
      assert summary =~ ~s{The RSVP (going / maybe / can't, the counts, who's coming) titled "Are you in?".}
      assert summary =~ ~s(A section titled "What to bring".)
      assert summary =~ "The Memories page (once it has happened) shows:"
      assert summary =~ ~s(A photo gallery titled "The night".)

      [plans, memories] = Regex.run(~r/Plans page.*Memories page/s, summary) |> then(fn [m] -> String.split(m, "Memories") end)
      assert plans =~ "RSVP"
      refute memories =~ "RSVP"
    end
  end

  describe "a card ends the question" do
    setup %{owner: owner} do
      build = event(owner, "Pool Party")

      ctx = %{
        build: build,
        user_id: owner.id,
        owner?: true,
        allowed: ["close_rsvp", "change", "blast"],
        card_ctx: %{build: build, owner?: true, today: Date.utc_today(), user_id: owner.id}
      }

      on_exit(fn -> Application.delete_env(:autogenesis, :ask_stream_fixture) end)
      %{ctx: ctx}
    end

    defp model_answers(turns) do
      calls = :counters.new(1, [])

      Application.put_env(:autogenesis, :ask_stream_fixture, fn _system, _messages ->
        n = :counters.get(calls, 1)
        :counters.add(calls, 1, 1)
        Enum.at(turns, n) || {:ok, %{blocks: [%{"type" => "text", "text" => "(no more turns)"}], stop: "end_turn"}}
      end)

      calls
    end

    defp tool(name, input), do: %{"type" => "tool_use", "id" => "tu_#{System.unique_integer([:positive])}", "name" => name, "input" => input}

    test "words then a card: ONE round, the words are the answer and the card goes to the desk", %{ctx: ctx} do
      calls =
        model_answers([
          {:ok, %{blocks: [%{"type" => "text", "text" => "You're nearly full – here's the card to stop RSVPs."}, tool("propose", %{"kind" => "close_rsvp", "arg" => ""})], stop: "tool_use"}}
        ])

      assert {:ok, %{text: text, actions: [card]}} = AskMimi.run([%{text: "s", cache: true}], [], "close it", ctx)
      assert :counters.get(calls, 1) == 1
      assert text == "You're nearly full – here's the card to stop RSVPs."
      assert card["kind"] == "close_rsvp"
    end

    test "a refused card says why, in the same single round", %{ctx: ctx} do
      calls =
        model_answers([
          # The day it is already on – the server refuses, in its own words.
          {:ok, %{blocks: [%{"type" => "text", "text" => "Moving it."}, tool("propose", %{"kind" => "change", "arg" => "date=#{ctx.build.lifecycle_param}"})], stop: "tool_use"}}
        ])

      assert {:ok, %{text: text, actions: []}} = AskMimi.run([%{text: "s", cache: true}], [], "move it to the 5th", ctx)
      assert :counters.get(calls, 1) == 1
      assert text == "Moving it.\n\nThat's already how it is."
    end

    test "a look-up still gets its second round – the model has to read the answer", %{ctx: ctx} do
      calls =
        model_answers([
          {:ok, %{blocks: [%{"type" => "text", "text" => "Let me check."}, tool("look_up_people", %{"group" => "going"})], stop: "tool_use"}},
          {:ok, %{blocks: [%{"type" => "text", "text" => "Nobody yet."}], stop: "end_turn"}}
        ])

      assert {:ok, %{text: text, lookups: 1}} = AskMimi.run([%{text: "s", cache: true}], [], "who's going?", ctx)
      assert :counters.get(calls, 1) == 2
      assert text =~ "Nobody yet."
    end

    test "a card with no words gets the round it needs to say them", %{ctx: ctx} do
      calls =
        model_answers([
          {:ok, %{blocks: [tool("propose", %{"kind" => "close_rsvp", "arg" => ""})], stop: "tool_use"}},
          {:ok, %{blocks: [%{"type" => "text", "text" => "Here's the card."}], stop: "end_turn"}}
        ])

      assert {:ok, %{text: "Here's the card.", actions: [_]}} = AskMimi.run([%{text: "s", cache: true}], [], "close it", ctx)
      assert :counters.get(calls, 1) == 2
    end
  end
end
