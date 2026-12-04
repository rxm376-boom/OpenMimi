defmodule Autogenesis.AiDoorTest do
  @moduledoc """
  AI-DOOR-PLAN (Sep 22 2026): the AI door learns phases, adds wait for the
  host once guests have the event, and every model call is Sonnet.

  Pure where it can be; each describe names the step it pins.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.NodeIdentity

  # ── step 1: models ─────────────────────────────────────────────────────────

  describe "one platform model" do
    test "every lane reads the one setting – there is no second default" do
      model = Autogenesis.AI.Provider.platform_model()
      assert model == "claude-sonnet-5"
      assert Autogenesis.AI.Provider.claude_model() == model
      assert Autogenesis.AI.intake_model(:generate) == model
      assert Autogenesis.AI.intake_model(:evolve) == model
    end

    test "no Haiku model id is left anywhere in lib" do
      hits =
        Path.wildcard("lib/**/*.ex")
        |> Enum.filter(&(File.read!(&1) =~ "claude-haiku-4"))

      assert hits == [], "Haiku ids still in: #{inspect(hits)}"
    end

    test "helper calls are priced at the platform model's rates" do
      # 1000 in × $3/M + 100 out × $15/M
      assert Autogenesis.AI.Cost.helper_micro_usd(1_000, 100) == 4_500
      assert Autogenesis.NotificationRequest.cost_micro_usd(1_000, 100) == 4_500
    end

    test "a call's patience follows the answer it may write" do
      assert Autogenesis.AI.default_timeout(max_tokens: 100) == 20_000
      assert Autogenesis.AI.default_timeout(max_tokens: 8_192) > 120_000
      assert Autogenesis.AI.default_timeout([]) >= 20_000
    end
  end

  # ── step 1: Ask Mimi pays for its context once per question ──────────────

  describe "Ask Mimi caching" do
    test "the newest message carries the cache mark, earlier ones do not" do
      msgs = [
        %{"role" => "user", "content" => "who hasn't paid?"},
        %{"role" => "assistant", "content" => [%{"type" => "tool_use", "id" => "t1", "name" => "look_up_people", "input" => %{}}]},
        %{"role" => "user", "content" => [%{"type" => "tool_result", "tool_use_id" => "t1", "content" => "2: Ana, Bo"}]}
      ]

      [first, second, last] = Autogenesis.AskMimi.cache_tail(msgs)
      assert first == hd(msgs)
      assert second == Enum.at(msgs, 1)
      assert [%{"type" => "tool_result", "cache_control" => %{"type" => "ephemeral"}}] = last["content"]
    end

    test "a plain first question becomes one cached text block" do
      [only] = Autogenesis.AskMimi.cache_tail([%{"role" => "user", "content" => "hi"}])
      assert only["content"] == [%{"type" => "text", "text" => "hi", "cache_control" => %{"type" => "ephemeral"}}]
    end

    test "the system prompt is sent as a cached block" do
      assert [%{"cache_control" => %{"type" => "ephemeral"}}] =
               Autogenesis.AI.Provider.build_system_blocks("the event's context")
    end

    # LLM-CALLS-PLAN A: one switch, off on dev – no mark anywhere.
    test "with caching off nothing is marked: the system, its blocks, or the conversation" do
      Application.put_env(:autogenesis, :prompt_cache, false)
      on_exit(fn -> Application.delete_env(:autogenesis, :prompt_cache) end)

      assert [%{"type" => "text", "text" => "ctx"} = only] = Autogenesis.AI.Provider.build_system_blocks("ctx")
      refute Map.has_key?(only, "cache_control")

      blocks = Autogenesis.AI.Provider.build_system_blocks([%{text: "static", cache: true}, %{text: "event"}])
      refute Enum.any?(blocks, &Map.has_key?(&1, "cache_control"))

      [only] = Autogenesis.AskMimi.cache_tail([%{"role" => "user", "content" => "hi"}])
      assert only["content"] == [%{"type" => "text", "text" => "hi"}]
    end
  end

  # ── step 1: intake stops teaching the retired shapes ──────────────────────

  describe "intake teaching" do
    test "neither prompt names goal, drive or log as something to pick" do
      for mode <- [:generate, :evolve] do
        prompt = Autogenesis.Intake.__system_prompt__(mode)
        refute prompt =~ ~r/^\s+drive\s{2,}/m, "#{mode}: drive is still taught as an archetype"
        refute prompt =~ ~r/^\s+log\s{2,}IT JUST RUNS/m, "#{mode}: log is still taught"
        refute prompt =~ ~r/^\s+goal\s{2,}The page orbits/m, "#{mode}: goal is still taught"
        refute prompt =~ "goal AND drive"
        refute prompt =~ "dated | recurring | goal"
      end
    end

    test "a fundraiser is taught as an occasion whose outcome is the money" do
      prompt = Autogenesis.Intake.__system_prompt__(:generate)
      assert prompt =~ "money to RAISE"
      assert prompt =~ "A TARGET IS NOT A TIME SHAPE"
    end

    test "intake no longer offers a deadline fact" do
      assert Autogenesis.Intake.__clean_fact_change__(%{"deadline" => "2026-10-01"}) == nil

      assert Autogenesis.Intake.__clean_fact_change__(%{"date" => "2026-10-01", "deadline" => "2026-10-02"}) ==
               %{"date" => "2026-10-01"}
    end
  end

  # ── step 2: one phase contract, and an AI add lands on the host's tab ─────

  # COMPONENT-CONTRACT-PLAN §1 (Sep 24 2026): two pages, each its own screen –
  # Plans is the initial_screen, Memories the screen "after". A block lives on
  # one page; there is no `placement`. The old three-phase contract (a `phase`
  # prop, notes, the day page) is gone too.
  describe "one page contract" do
    test "the builder's catalog teaches the two pages in every lane" do
      for mode <- [:generate, :evolve, :fix] do
        catalog = Autogenesis.AI.__prompt_catalog__(mode)
        assert catalog =~ "TWO PAGES – PLANS AND MEMORIES", "#{mode} lane is not taught the pages"
        assert catalog =~ ~s(the screen named "after")
        refute catalog =~ ~s("placement")
        refute catalog =~ "PHASES — WHEN A SECTION MATTERS"
      end
    end

    test "no lane teaches a tab bar" do
      for mode <- [:generate, :evolve, :fix] do
        catalog = Autogenesis.AI.__prompt_catalog__(mode)
        refute catalog =~ "EVENT SHELL NAV", "#{mode} still teaches the pinned bar"
        refute catalog =~ ~s("nav": {"items"), "#{mode} still shows a nav example"
        refute Autogenesis.ComponentReference.reference_block() =~ "NavBar{"
      end
    end

    test "the Section line names no placement, and no longer the retired phase" do
      block = Autogenesis.ComponentReference.reference_block()
      refute block =~ "placement"
      refute block =~ "phase(before|during|after|always)"
      refute "phase" in Autogenesis.Builds.Draft.style_props()
      refute "placement" in Autogenesis.Builds.Draft.style_props()
    end

    test "a model-written placement is dropped, not kept as a key nothing reads" do
      ast = %{
        "ui" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "Section", "title" => "A", "placement" => %{"after" => %{"position" => 2}}},
            %{"type" => "Section", "title" => "B"}
          ]
        }
      }

      [a, b] = Autogenesis.PropEnumRepair.repair(ast)["ui"]["children"]
      refute Map.has_key?(a, "placement")
      assert b["title"] == "B"
    end

    test "the move/hide rung and the add rung read the same teaching" do
      teaching = Autogenesis.EventPages.teaching()
      assert Autogenesis.StructuralEdit.__system_prompt__() =~ teaching
      assert Autogenesis.ScopedEdit.__system_prompt__() =~ teaching
    end

    test "the tab note names the page in the host's words, and nothing without one" do
      assert Autogenesis.EventPages.tab_note("after") =~ "MEMORIES PAGE"
      assert Autogenesis.EventPages.tab_note("after") =~ ~s(the screen named "after")
      assert Autogenesis.EventPages.tab_note("before") =~ "PLANS PAGE"
      assert Autogenesis.EventPages.tab_note("") == ""
      assert Autogenesis.EventPages.tab_note("during") == ""
    end
  end

  describe "which page an AI add went to" do
    defp two_pages(plans, memories),
      do:
        NodeIdentity.stamp(%{
          "initial_screen" => "home",
          "screens" => %{
            "home" => %{"type" => "Page", "children" => plans},
            "after" => %{"type" => "Page", "children" => memories}
          }
        })

    defp photos(title), do: section(title, %{"children" => [%{"type" => "PhotoGallery"}]})

    test "the new blocks are counted on the page they landed on; old ones are not" do
      old = two_pages([section("Where"), section("Bring")], [section("Thanks")])
      new = old |> update_in(["screens", "after", "children"], &(&1 ++ [photos("Photos")])) |> NodeIdentity.stamp()
      assert Autogenesis.EventPages.added_to(old, new) == %{"after" => 1}

      new = old |> update_in(["screens", "home", "children"], &(&1 ++ [section("Menu"), section("Rides")])) |> NodeIdentity.stamp()
      assert Autogenesis.EventPages.added_to(old, new) == %{"before" => 2}
    end

    test "an unchanged page, or an unreadable one, added nothing" do
      old = two_pages([section("Where")], [])
      assert Autogenesis.EventPages.added_to(old, old) == %{}
      assert Autogenesis.EventPages.added_to(Jason.encode!(old), Jason.encode!(old)) == %{}
      assert Autogenesis.EventPages.added_to("not json", "{") == %{}
    end

    test "a block with no page named goes where its content belongs" do
      ast = two_pages([], [])
      assert Autogenesis.EventPages.page_for_node(ast, photos("Photos")) == "after"
      assert Autogenesis.EventPages.page_for_node(ast, section("Menu")) == "before"
      assert Autogenesis.EventPages.page_for_node(ast, %{"type" => "Rsvp"}) == "before"
    end

    test "a node-op path names its page, for the funnel" do
      ast = two_pages([section("Where")], [])
      assert Autogenesis.EventPages.page_of_path(ast, ["screens", "home", "children", 0]) == "before"
      assert Autogenesis.EventPages.page_of_path(ast, ["screens", "after", "children", 0]) == "after"
      assert Autogenesis.EventPages.page_of_path(ast, ["screens", "manage", "children", 0]) == "inner"
      assert Autogenesis.EventPages.page_of_path(ast, ["audiences", "external", "screens", "after", "children", 0]) == "after"
      assert Autogenesis.EventPages.page_of_path(ast, ["actions"]) == nil
    end

    test "each page's screen: Plans is the initial screen, Memories the screen \"after\"" do
      ast = two_pages([section("Where")], [])
      assert Autogenesis.EventPages.screen_for(ast, "before") == "home"
      assert Autogenesis.EventPages.screen_for(ast, "after") == "after"

      plans_only = Map.update!(ast, "screens", &Map.delete(&1, "after"))
      assert Autogenesis.EventPages.screen_for(plans_only, "after") == nil
      refute Autogenesis.EventPages.after?(plans_only)
    end
  end

  # ── step 3: ideas know their phase ────────────────────────────────────────

  describe "phase-aware ideas" do
    alias Autogenesis.{CapabilityCards, PagePhase, Shape, SuggestionCandidates}

    test "a card's phase is the page's own reading of the component it adds" do
      assert CapabilityCards.phase("photo_wall") == "after"
      assert CapabilityCards.phase("guestbook") == "after"
      assert CapabilityCards.phase("day_of") == "during"
      assert CapabilityCards.phase("date_poll") == "before"
      assert CapabilityCards.phase("rsvp_plus_ones") == "before"
      assert CapabilityCards.phase("settle_up") == "after"
      assert CapabilityCards.phase("bring_list") == "before"
      # Nothing about time: any time.
      assert CapabilityCards.phase("spin_wheel") == nil
      assert CapabilityCards.phase("no_such_card") == nil
    end

    test "every card's phase agrees with PagePhase – there is no second opinion" do
      for card <- CapabilityCards.all(), match?({:component, _}, card.capability), card.id != "bring_list" do
        {:component, type} = card.capability
        expected = PagePhase.phases_for_type(type)
        phase = CapabilityCards.phase(card.id)
        assert (expected == nil and phase == nil) or phase in expected, "#{card.id}: #{inspect(phase)} vs #{inspect(expected)}"
      end
    end

    test "the cap keeps the best idea of each phase before filling by rank" do
      ideas =
        for {card, phase} <- [{"a", "before"}, {"b", "before"}, {"c", "before"}, {"d", "before"}, {"e", nil}, {"f", "before"}, {"g", "after"}],
            do: %{"card" => card, "phase" => phase}

      kept = Shape.spread_phases(ideas, 4) |> Enum.map(& &1["card"])
      # a (best before), e (best any-time), g (best after) are guaranteed;
      # the last slot goes by rank; the ranking order is kept.
      assert kept == ~w(a b e g)
    end

    test "the Ideas list carries each idea's phase" do
      build = %{
        raw_code: Jason.encode!(%{"ui" => %{"type" => "Page", "children" => [%{"type" => "Section", "title" => "Hi", "children" => [%{"type" => "Text", "content" => "x"}]}]}}),
        lifecycle: "dated",
        archetype: "gathering"
      }

      ideas = Shape.additions_for(build, wants_only: true)
      assert ideas != []
      assert Enum.all?(ideas, &Map.has_key?(&1, "phase"))
      assert Enum.any?(ideas, &(&1["phase"] == "after")), "no After idea made the cut: #{inspect(Enum.map(ideas, & &1["card"]))}"
    end

    test "the edit box's hints are grouped by the tab they belong on" do
      by_phase = SuggestionCandidates.by_phase(lifecycle: {"dated", "2026-10-10"}, existing_ast: %{"ui" => %{"type" => "Page", "children" => []}})
      assert "Add a photo wall for after" in by_phase["after"]
      refute "Add a photo wall for after" in by_phase["before"]
      assert "Add a day-of schedule" in by_phase["during"]
      assert "Remind everyone the night before" in by_phase["before"]
    end

    test "the page-wide candidates are unchanged in shape: plain phrases" do
      assert Enum.all?(SuggestionCandidates.for_generation(lifecycle: {"dated", nil}), &is_binary/1)
    end
  end

  # ── step 1: a host's per-phase arrangement survives a full rewrite ────────

  defp page(children), do: %{"ui" => %{"type" => "Page", "children" => children}}

  defp section(title, extra \\ %{}),
    do: Map.merge(%{"type" => "Section", "title" => title, "children" => [%{"type" => "Text", "content" => title <> " body"}]}, extra)

  defp find(ast, title), do: Enum.find(ast["ui"]["children"], &(&1["title"] == title))

  describe "the arrangement across a full rewrite" do
    test "a rewrite that drops a section's phase gets it back" do
      old = NodeIdentity.stamp(page([section("Where"), section("Photos", %{"phase" => "after"})]))
      # The model's rewrite: same sections, reworded body, phase gone.
      new =
        NodeIdentity.stamp(
          page([
            section("Where"),
            %{"type" => "Section", "title" => "Photos", "children" => [%{"type" => "Text", "content" => "New words"}]}
          ])
        )

      out = NodeIdentity.reassociate(old, new)
      assert find(out, "Photos")["phase"] == "after"
      assert find(out, "Where")["phase"] == nil
    end

    test "placement is no longer carried across a rewrite" do
      old = NodeIdentity.stamp(page([section("Photos", %{"placement" => %{"before" => %{"state" => "hidden"}}})]))
      new = NodeIdentity.stamp(page([%{"type" => "Section", "title" => "Photos", "children" => [%{"type" => "Text", "content" => "New words"}]}]))
      refute Map.has_key?(find(NodeIdentity.reassociate(old, new), "Photos"), "placement")
    end
  end
end
