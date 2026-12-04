defmodule Autogenesis.OutcomeTargetTest do
  @moduledoc """
  STATS-PLAN §2.1 — the outcome's ONE page-facing number.

  Every event has an outcome: `outcome_kind` and `outcome_target` are build
  columns, set at intake or inferred from the shape, and `Autogenesis.Outcome`
  projects how far along the event is from facts the platform already owns.
  None of that ever reached the page. So a builder asked for "a fundraiser
  that needs to hit £500" was told, by the `goal` lifecycle's own line, to
  "seed it into state as a number" — a SECOND copy of the host's target that

    * stops moving the moment the host edits it from the details sheet, and
    * then disagrees with the manager, on the same screen, about the same
      event.

  `goal_target` names the one state key the platform writes that number into.
  The page still computes its own progress from its own running total — one
  fact, one route — it just measures against the platform's number now instead
  of a guess.

  The three seams: the number has to be the SAME one the reading measures
  against, it has to arrive without stamping on a template's unexpanded seed,
  and the page has to be allowed to bind a key it never writes.
  """
  use ExUnit.Case

  alias Autogenesis.{Builds, GoalTargetValidator, Outcome, Pulse, Repo, Sandbox, StateBindingValidator}

  defp prompt, do: Autogenesis.AI.__prompt_catalog__(:generate)

  defp mounted_goal(build, owner) do
    Builds.load_state(Sandbox.get_build!(build.id), owner.id).state["goal"]
  end

  defp build_row(attrs \\ %{}) do
    # A fundraiser: a `gathering` that DECLARES its outcome, which is what one
    # is since `drive` was removed (UX-AUDIT-9, Sep 20 2026). Nothing in this
    # file depended on the shape — `target_number/1` reads `outcome_target`
    # first and only consults the KIND for the headcount fallback — which is
    # the reason the target machinery survived the removal untouched.
    Map.merge(%{outcome_kind: nil, outcome_target: nil, capacity: nil, archetype: "gathering"}, attrs)
  end

  # ── the declaration (pure) ─────────────────────────────────────────────

  describe "Outcome.goal_target/1 — one key, one grammar" do
    test "a bare key, and a tolerated $state. prefix" do
      assert Outcome.goal_target(%{"goal_target" => "goal"}) == "goal"
      assert Outcome.goal_target(%{"goal_target" => " $state.goal "}) == "goal"
    end

    test "a path is not a key, and absence is not an error" do
      assert Outcome.goal_target(%{"goal_target" => "$state.a.b"}) == nil
      assert Outcome.goal_target(%{"goal_target" => "  "}) == nil
      assert Outcome.goal_target(%{}) == nil
      assert Outcome.goal_target(%{"goal_target" => 500}) == nil
    end
  end

  # THE POINT OF THE WHOLE THING. A mirrored target that differed from the
  # measured one would be the exact defect this exists to remove, so it reads
  # the same field with the same fallback the reading uses.
  describe "Outcome.target_number/1 — the same number the reading measures against" do
    test "the host's declared target, currency and all" do
      assert Outcome.target_number(build_row(%{outcome_target: "£500"})) == 500
      assert Outcome.target_number(build_row(%{outcome_target: "500"})) == 500
    end

    test "a headcount event with no target falls back to the capacity — as the reading does" do
      row = build_row(%{outcome_kind: "headcount", capacity: 40})
      assert Outcome.target_number(row) == 40

      progress = Outcome.progress(row, %{counts: %{going: 10}})
      assert progress.of == 40, "the mirror and the reading must name the same number"
    end

    test "no target and not a headcount event: nothing to say" do
      assert Outcome.target_number(build_row(%{outcome_kind: "amount", capacity: 40})) == nil
      assert Outcome.target_number(build_row()) == nil
    end
  end

  describe "Outcome.apply_goal_target/3 — the platform's number wins over the placeholder" do
    setup do
      {:ok,
       ast: %{"goal_target" => "goal", "state" => %{"goal" => 4000, "raised" => 0}},
       state: %{"goal" => 4000, "raised" => 120}}
    end

    test "the host's target replaces whatever the builder seeded", %{ast: ast, state: state} do
      out = Outcome.apply_goal_target(state, ast, build_row(%{outcome_target: "£500"}))
      assert out["goal"] == 500
      assert out["raised"] == 120, "nothing else is touched"
    end

    test "a host who named no target leaves the seed standing", %{ast: ast, state: state} do
      assert Outcome.apply_goal_target(state, ast, build_row()) == state
    end

    test "undeclared, or naming a key that is not seeded, changes nothing", %{state: state} do
      b = build_row(%{outcome_target: "500"})
      assert Outcome.apply_goal_target(state, %{"state" => %{"goal" => 0}}, b) == state

      assert Outcome.apply_goal_target(state, %{"goal_target" => "goal", "state" => %{}}, b) ==
               state
    end
  end

  # ── the build-time check ───────────────────────────────────────────────

  describe "GoalTargetValidator — both halves fail silently without it" do
    test "a seeded number passes; so does no declaration at all" do
      assert :ok = GoalTargetValidator.validate(%{"state" => %{"goal" => 4000}})
      assert :ok = GoalTargetValidator.validate(%{"goal_target" => "goal", "state" => %{"goal" => 4000}})
      assert :ok = GoalTargetValidator.validate(%{"goal_target" => "$state.goal", "state" => %{"goal" => 0}})
    end

    test "an unseeded key: the platform writes into a page that never reads it" do
      assert {:error, [msg]} =
               GoalTargetValidator.validate(%{"goal_target" => "goal", "state" => %{"raised" => 0}})

      assert msg =~ "not a seeded state key"
    end

    test "a seed of the wrong type: the page's own copy changes type underneath it" do
      assert {:error, [msg]} =
               GoalTargetValidator.validate(%{"goal_target" => "goal", "state" => %{"goal" => "£500"}})

      assert msg =~ "writes a NUMBER"
    end

    test "a path, an empty string, and a non-string are each their own message" do
      assert {:error, [p]} = GoalTargetValidator.validate(%{"goal_target" => "$state.a.b", "state" => %{"a" => %{}}})
      assert p =~ "is not a key"

      assert {:error, [e]} = GoalTargetValidator.validate(%{"goal_target" => " ", "state" => %{}})
      assert e =~ "empty string"

      assert {:error, [n]} = GoalTargetValidator.validate(%{"goal_target" => 500, "state" => %{}})
      assert n =~ "bare name of a seeded number"
    end

    test "it is in the suite, so a generation is actually checked" do
      registered =
        Autogenesis.ValidatorSuite.suite()
        |> Enum.flat_map(fn {_cat, entries} -> entries end)

      assert {Autogenesis.GoalTargetValidator, :validate} in registered
    end
  end

  # A key the page SEEDS and never writes is exactly the shape the binding
  # validator exists to flag — so the platform-written set has to know about
  # this one, the way it already knows date_target, slot_target and
  # headcount_target. Without it, every page that used the feature correctly
  # would be told its target is dead.
  test "StateBindingValidator counts the goal target as platform-written" do
    ast = %{
      "initial_screen" => "home",
      "goal_target" => "goal",
      "state" => %{"goal" => 0, "raised" => 0},
      "derived_keys" => %{
        "we_did_it" => %{"from" => "compute", "expression" => "$state.raised >= $state.goal"}
      },
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "ProgressBar", "value" => "$state.raised", "max" => "$state.goal"},
            %{"type" => "Text", "content" => "🎉 We did it", "visible_when" => "$state.we_did_it"}
          ]
        }
      },
      "actions" => %{}
    }

    errors =
      case StateBindingValidator.validate(ast) do
        :ok -> []
        {:error, list} -> list
      end

    refute Enum.any?(errors, &String.contains?(&1, "goal")),
           "the goal target must not read as a dead gate: #{inspect(errors)}"
  end

  # ── the doctrine ───────────────────────────────────────────────────────

  # ==================================================================
  describe "outcome_source — the number the page owns" do
    # The defect it removes: `read("amount", …)` got a fundraiser's CURRENT
    # number by running a regex over the rendered pulse TEXT, so the outcome
    # depended on the word order of a sentence the model wrote, and on there
    # being a pulse at all.
    test "it is a bare seeded key, the same grammar as goal_target" do
      assert Outcome.amount_source(%{"outcome_source" => "pledged"}) == "pledged"
      assert Outcome.amount_source(%{"outcome_source" => "$state.pledged"}) == "pledged"
      assert Outcome.amount_source(%{"outcome_source" => "pot.total"}) == nil
      assert Outcome.amount_source(%{"outcome_source" => "  "}) == nil
      assert Outcome.amount_source(%{}) == nil
    end

    test "the declared number wins over the one scraped from the pulse" do
      build = build_row(%{outcome_kind: "amount", outcome_target: "2000"})

      declared = Outcome.progress(build, %{pulse: nil, amount_at: 1240})
      scraped = Outcome.progress(build, %{pulse: "1240 pledged so far"})

      assert declared.at == 1240
      assert scraped.at == 1240, "the fallback still reads events built before the declaration"
      assert declared.pct == 62
    end

    test "and it is the number, not a sentence about it" do
      build = build_row(%{outcome_kind: "amount", outcome_target: "2000"})

      # The pulse the model wrote reads backwards; the declaration does not care.
      backwards = Outcome.progress(build, %{pulse: "2000 target · 1240 in", amount_at: 1240})

      assert backwards.at == 1240
    end

    test "a money outcome is formatted with the event's currency" do
      build = build_row(%{outcome_kind: "amount", outcome_target: "2000", cost_currency: "GBP"})

      assert Outcome.progress(build, %{pulse: nil, amount_at: 1240}).line == "£1,240 of £2,000"
    end

    test "and with no symbol at all when the event declares no currency" do
      build = build_row(%{outcome_kind: "amount", outcome_target: "2000"})

      assert Outcome.progress(build, %{pulse: nil, amount_at: 1240}).line == "1,240 of 2,000"
    end

    test "the validator catches a source that names nothing" do
      ast = %{"state" => %{"pledged" => 0}, "outcome_source" => "pledged"}

      assert GoalTargetValidator.validate(ast) == :ok
      assert {:error, [msg]} = GoalTargetValidator.validate(%{"state" => %{}, "outcome_source" => "pledged"})
      assert msg =~ "outcome_source"
    end

    # THE ASYMMETRY IS THE POINT, and a route-test build paid a fix_code pass
    # for its absence: the platform WRITES goal_target (so that key must be a
    # seeded state key a recompute cannot clobber) and only READS this one. A
    # fundraiser's running total IS an array_sum over its own pledges, and the
    # reader is `Map.get(state, key)` over the RUNTIME store, into which
    # `Builds.run_on_mount` persists every recomputed derived key.
    test "outcome_source may name a DERIVED key — the sum the page already shows" do
      ast = %{
        "state" => %{"pledges" => []},
        "derived_keys" => %{"raised" => %{"from" => "array_sum", "source" => "pledges", "field" => "amount"}},
        "outcome_source" => "raised"
      }

      assert GoalTargetValidator.validate(ast) == :ok
      assert GoalTargetValidator.validate(Map.put(ast, "outcome_source", "$state.raised")) == :ok
    end

    test "but goal_target may NOT, because the platform writes into it" do
      ast = %{
        "state" => %{"pledges" => []},
        "derived_keys" => %{"raised" => %{"from" => "array_sum", "source" => "pledges", "field" => "amount"}},
        "goal_target" => "raised"
      }

      assert {:error, [msg]} = GoalTargetValidator.validate(ast)
      assert msg =~ "seed"
    end

    # The one derivation that really would read nil forever:
    # `StateProjection.drop_viewer_derived/2` strips a `mine` key and everything
    # chained off it before the mount is stored.
    test "a per-viewer derivation is refused, root and chain alike" do
      ast = %{
        "state" => %{"rows" => []},
        "derived_keys" => %{
          "my_rows" => %{"from" => "mine", "source" => "rows"},
          "my_total" => %{"from" => "array_sum", "source" => "my_rows", "field" => "amount"}
        }
      }

      assert {:error, [root]} = GoalTargetValidator.validate(Map.put(ast, "outcome_source", "my_rows"))
      assert root =~ "PER VIEWER"

      assert {:error, [chained]} = GoalTargetValidator.validate(Map.put(ast, "outcome_source", "my_total"))
      assert chained =~ "PER VIEWER"
    end

    test "a malformed derived_keys map cannot crash the validator" do
      assert GoalTargetValidator.validate(%{
               "state" => %{"raised" => 0},
               "derived_keys" => "junk",
               "outcome_source" => "raised"
             }) == :ok
    end

    # Bound to a boolean first ON PURPOSE: `assert prompt() =~ "..."` prints the
    # whole 400KB catalog into the failure when it does not match, which is how
    # this one announced itself. The message says what is wrong; the haystack
    # never needs to be in the output.
    test "the builder is told to declare it, on every lane and not just a goal" do
      catalog = prompt()

      assert String.contains?(catalog, "outcome_source"),
             "outcome_source is not in the assembled :generate catalog — it is a CONTRACT, " <>
               "so it belongs in the stable doctrine, not in a lifecycle note that is " <>
               "injected only when the lifecycle is already goal"

      assert String.contains?(catalog, "goal_target"),
             "goal_target is not in the assembled catalog"
    end
  end

  # ==================================================================
  describe "the rail says it in money too" do
    # STEP 2. `Outcome` reading a declared number fixed the DESK; the home rail
    # and the share card render the pulse TEXT, which was still resolved raw —
    # so a £2,000 fundraiser announced itself with a bare 1240. The model is
    # never asked for a symbol: the two numbers are already declared, so the
    # platform formats exactly those tokens with the event's own currency.
    @template "$state.raised of $state.goal pledged · $state.backers backers"
    @state %{"raised" => 1240, "goal" => 2000, "backers" => 23}

    test "the money keys come from the two declarations, and nothing else" do
      assert Pulse.money_keys(%{"outcome_source" => "raised", "goal_target" => "goal"}) ==
               ["raised", "goal"]

      assert Pulse.money_keys(%{"goal_target" => "goal"}) == ["goal"]
      assert Pulse.money_keys(%{}) == []
    end

    test "a declared number takes the event's currency; the others are left alone" do
      assert Pulse.resolve(@template, @state, money: ["raised", "goal"], currency: "GBP") ==
               "£1,240 of £2,000 pledged · 23 backers"
    end

    test "with no currency it still groups, because 1,240 is right everywhere" do
      assert Pulse.resolve(@template, @state, money: ["raised", "goal"]) ==
               "1,240 of 2,000 pledged · 23 backers"
    end

    test "a page that declares nothing resolves exactly as it did before" do
      assert Pulse.resolve(@template, @state) == "1240 of 2000 pledged · 23 backers"
      assert Pulse.resolve(@template, @state, []) == "1240 of 2000 pledged · 23 backers"
    end

    test "only the declared key itself is money, never a path through it" do
      state = %{"pot" => %{"raised" => 1240}}

      assert Pulse.resolve("$state.pot.raised in", state, money: ["pot"], currency: "GBP") ==
               "1240 in"
    end

    test "the outcome can still read a formatted pulse, for pages that declare no source" do
      build = build_row(%{outcome_kind: "amount", outcome_target: "2000"})
      formatted = Pulse.resolve(@template, @state, money: ["raised", "goal"], currency: "GBP")

      assert Outcome.progress(build, %{pulse: formatted}).at == 1240
    end
  end

  describe "what the builder is told" do
    test "the outcome vocabulary reaches the model at all" do
      p = prompt()
      assert p =~ "THE OUTCOME"
      # The five kinds are the platform's closed set — a builder that has never
      # heard of them hand-rolls a finish line.
      for kind <- Autogenesis.Outcome.kinds() do
        assert p =~ kind, "the outcome kind #{kind} is never named to the builder"
      end
    end

    test "and where the one number lands" do
      assert String.contains?(prompt(), "goal_target"),
             "goal_target is not in the assembled catalog"
    end

    test "the goal lifecycle no longer tells the builder to bake its own copy" do
      src = Autogenesis.SourceText.read!(Path.expand("../../lib/autogenesis/ai.ex", __DIR__))
      refute src =~ "Seed it into state as a number and bind progress"
    end
  end

  # ── the two ways it lands (DB) ─────────────────────────────────────────

  describe "the mount and the edit" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      ast = %{
        "initial_screen" => "home",
        "goal_target" => "goal",
        "state" => %{"goal" => 4000, "raised" => 0},
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "actions" => %{}
      }

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "goal-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "raise money for the shelter",
          raw_code: Jason.encode!(ast),
          owner_id: owner.id,
          title: "Shelter fund",
          icon: "🐕"
        })

      {:ok, owner: owner, build: build}
    end

    test "the first paint carries the host's target, not the builder's placeholder", %{build: build, owner: owner} do
      # The builder seeded 4000; the host said 500.
      {:ok, _} = Sandbox.set_event_details(build.id, %{"outcome_target" => "500"})
      assert mounted_goal(build, owner) == 500
    end

    test "a host with no target declared leaves the seed alone", %{build: build, owner: owner} do
      assert mounted_goal(build, owner) == 4000
    end

    test "moving the goalposts moves the page", %{build: build, owner: owner} do
      {:ok, _} = Sandbox.set_event_details(build.id, %{"outcome_target" => "500"})
      assert mounted_goal(build, owner) == 500

      # …and now, with a live state row, the details edit rewrites it in place
      # rather than waiting for the next mount.
      {:ok, _} = Sandbox.set_event_details(build.id, %{"outcome_target" => "800"})
      assert Sandbox.Store.get_raw(build.id, "app_state", %{})["goal"] == 800
    end

    # A build nobody has opened has NO app_state row, and the AST seed backing
    # it may still hold unexpanded date macros. Materializing the row here
    # would freeze those as literals — load_state merges the seed UNDER stored
    # state, so "$today+3d" would win forever. The mirror leaves it alone and
    # the mount does the work.
    test "an unopened build is not given a state row", %{build: build} do
      {:ok, _} = Sandbox.set_event_details(build.id, %{"outcome_target" => "500"})
      assert Sandbox.Store.get_raw(build.id, "app_state", nil) in [nil, %{}]
    end
  end

  # ── the corpus shows it ────────────────────────────────────────────────

  test "the exemplars declare it, and every declaration in the corpus is valid" do
    declared =
      Autogenesis.Templates.corpus()
      |> Enum.filter(fn t -> is_binary(get_in(t, ["ast", "goal_target"])) end)

    slugs = Enum.map(declared, & &1["slug"])
    assert "fundraiser" in slugs, "the drive whose whole point is a target must show the feature"

    for t <- declared do
      assert :ok = GoalTargetValidator.validate(t["ast"]), "#{t["slug"]} declares a bad goal_target"
    end
  end
end
