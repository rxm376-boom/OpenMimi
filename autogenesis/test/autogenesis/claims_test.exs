defmodule Autogenesis.ClaimsTest do
  @moduledoc """
  SKELETON §1: the declared bring-list pointer, its validator, the mechanical
  inference that lifts old pages onto it, and the three platform readers it
  replaces (the brief's unclaimed rows, the coverage watcher, Level 3's
  "add a bring list" card). All pure — no DB.

  The three regressions pinned here are the ones the heuristics shipped with
  for months: potluck was invisible to the brief, gift-exchange reported an
  entirely unclaimed wishlist as fully claimed, and Level 3 proposed a bring
  list to the potluck template.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Claims, ClaimsRepair, ClaimsValidator, EventBrief, Shape, Templates, Watchers}

  # ── spec/1 ─────────────────────────────────────────────────────────────────

  describe "spec/1" do
    test "normalizes the one-per-row shape and defaults the item field" do
      # `holder_key` (GOOD-CASE §0) is nil until the page declares which field
      # holds the claimer's identity, and is part of the normalized shape
      # whether it is declared or not.
      assert Claims.spec(%{"claims" => %{"source" => "jobs", "holder" => "claimed_by"}}) ==
               %{
                 source: "jobs",
                 item: "item",
                 needed: nil,
                 category: nil,
                 holder: "claimed_by",
                 holder_key: nil,
                 diet: nil,
                 via: nil,
                 # DAYS-AND-SLOTS-PLAN §B6: when each item happens – nil until
                 # the page declares it.
                 at: nil
               }
    end

    test "normalizes the quota shape, defaulting via.match to the row's id" do
      spec =
        Claims.spec(%{
          "claims" => %{
            "source" => "courses",
            "item" => "label",
            "needed" => "needed",
            "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name"}
          }
        })

      assert spec.via ==
               %{source: "dishes", key: "course_id", who: "name", who_key: nil, diet: nil, match: "id", qty: nil}
      assert spec.holder == nil
    end

    test "is nil without a pointer, without a source, and without a claim shape" do
      assert Claims.spec(%{}) == nil
      assert Claims.spec(%{"claims" => %{"source" => ""}}) == nil
      assert Claims.spec(%{"claims" => %{"source" => "jobs", "item" => "title"}}) == nil
    end

    test "a page declaring both holder and via still reads, holder winning" do
      # Malformed — the validator reports it. But a build that already shipped
      # this way must not go silent, so the read picks one deterministically.
      spec =
        Claims.spec(%{
          "claims" => %{
            "source" => "jobs",
            "holder" => "claimed_by",
            "via" => %{"source" => "fills", "key" => "job_id", "who" => "name"}
          }
        })

      assert spec.holder == "claimed_by"
      assert spec.via == nil
    end
  end

  # ── the read ───────────────────────────────────────────────────────────────

  describe "parse_items/3, one-per-row" do
    setup do
      spec = Claims.spec(%{"claims" => %{"source" => "jobs", "item" => "title", "holder" => "claimed_by", "category" => "room"}})

      rows = [
        %{"title" => "Dishes", "room" => "Kitchen", "claimed_by" => "Sam"},
        %{"title" => "Vacuum", "room" => "Lounge", "claimed_by" => ""},
        %{"title" => "Bins", "room" => "Kitchen", "claimed_by" => nil},
        %{"title" => "", "room" => "Kitchen", "claimed_by" => "Ana"}
      ]

      %{items: Claims.parse_items(rows, [], spec)}
    end

    test "a non-empty holder is a claim; a blank one is not", %{items: items} do
      assert Enum.map(items, &{&1.item, &1.claimed?}) == [{"Dishes", true}, {"Vacuum", false}, {"Bins", false}]
      assert Enum.map(items, & &1.holders) == [["Sam"], [], []]
    end

    test "a row with no label is dropped", %{items: items} do
      assert length(items) == 3
    end

    test "open/1 and open_count/1 count what is still short", %{items: items} do
      assert Enum.map(Claims.open(items), & &1.item) == ["Vacuum", "Bins"]
      assert Claims.open_count(items) == 2
    end

    test "the legacy claimed boolean still counts as held" do
      spec = Claims.spec(%{"claims" => %{"source" => "w", "item" => "item", "holder" => "claimed_by_name"}})
      [row] = Claims.parse_items([%{"item" => "Kettle", "claimed_by_name" => "", "claimed" => true}], [], spec)
      assert row.claimed?
    end
  end

  describe "parse_items/3, quota" do
    setup do
      spec =
        Claims.spec(%{
          "claims" => %{
            "source" => "courses",
            "item" => "label",
            "needed" => "needed",
            "category" => "id",
            "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name"}
          }
        })

      courses = [
        %{"id" => "mains", "label" => "Mains", "needed" => 2},
        %{"id" => "sides", "label" => "Sides", "needed" => 3},
        %{"id" => "dessert", "label" => "Dessert", "needed" => 1}
      ]

      dishes = [
        %{"course_id" => "mains", "name" => "Ana", "dish" => "Roast chicken", "dietary" => ""},
        %{"course_id" => "dessert", "name" => "Ben", "dish" => "Tart", "dietary" => ""}
      ]

      %{items: Claims.parse_items(courses, dishes, spec)}
    end

    test "fills are counted against the row's needed count", %{items: items} do
      assert Enum.map(items, &{&1.item, &1.have, &1.needed, &1.claimed?}) == [
               {"Mains", 1, 2, false},
               {"Sides", 0, 3, false},
               {"Dessert", 1, 1, true}
             ]
    end

    test "a partly-filled row is still open, and the shortfall is summed", %{items: items} do
      assert Enum.map(Claims.open(items), & &1.item) == ["Mains", "Sides"]
      # 1 short on mains, 3 short on sides
      assert Claims.open_count(items) == 4
    end

    # WALK-LOG Journey 31: two nets of firewood counted as one.
    test "with via.qty a fill counts what it covers; without it, one each" do
      via = %{"source" => "f", "key" => "line_id", "who" => "name"}
      rows = [%{"id" => "wood", "label" => "Firewood", "needed" => 4}]
      fills = [%{"line_id" => "wood", "name" => "Omar", "qty" => 2}, %{"line_id" => "wood", "name" => "Bea", "qty" => "junk"}]

      counted = Claims.spec(%{"claims" => %{"source" => "kit", "item" => "label", "needed" => "needed", "via" => Map.put(via, "qty", "qty")}})
      plain = Claims.spec(%{"claims" => %{"source" => "kit", "item" => "label", "needed" => "needed", "via" => via}})

      assert [%{have: 3}] = Claims.parse_items(rows, fills, counted)
      assert [%{have: 2}] = Claims.parse_items(rows, fills, plain)

      # …and the write-time quota counts the same way: 3 of 4 in is still open.
      refute Claims.quota_reached?(counted, rows, fills, %{"line_id" => "wood", "qty" => 1})
      assert Claims.quota_reached?(counted, rows, fills ++ [%{"line_id" => "wood", "qty" => 1}], %{"line_id" => "wood"})
    end

    test "needed defaults to one per row when the field is missing or junk" do
      spec = Claims.spec(%{"claims" => %{"source" => "c", "item" => "l", "needed" => "n", "via" => %{"source" => "f", "key" => "c_id", "who" => "name"}}})
      items = Claims.parse_items([%{"id" => "1", "l" => "A"}, %{"id" => "2", "l" => "B", "n" => "oops"}], [], spec)
      assert Enum.map(items, & &1.needed) == [1, 1]
    end

    test "text carries the fills' own fields, taken_text only what is in", %{items: items} do
      # The diet word lives on the dish, not the course label — this is the
      # read coverage depends on.
      assert Claims.text(items) =~ "Roast chicken"
      assert Claims.taken_text(items) =~ "Tart"
      # Sides has nothing in, so it contributes nothing to taken_text.
      refute Claims.taken_text(items) =~ "Sides"
    end
  end

  # ── the validator ──────────────────────────────────────────────────────────

  # DOCTRINE-AUDIT §10a. The dish side of the diet question. A guest's need is
  # the Rsvp's and is a fact about a PERSON; these are facts about a PLATE, and
  # the vocabulary inverts (a guest is "nut_allergy", a dish is "nut_free").
  describe "claims.diet — what the dish is" do
    defp diet_spec(where) do
      via = %{"source" => "dishes", "key" => "course_id", "who" => "name"}
      via = if where == :via, do: Map.put(via, "diet", "dietary"), else: via
      c = %{"source" => "courses", "item" => "label", "needed" => "needed", "via" => via}
      c = if where == :top, do: Map.put(c, "diet", "dietary"), else: c
      Claims.spec(%{"claims" => c})
    end

    test "the field is read from via, and tolerantly from the top level too" do
      assert diet_spec(:via)[:diet] == "dietary"
      assert diet_spec(:top)[:diet] == "dietary"
      assert diet_spec(:none)[:diet] == nil
    end

    test "tags come off what is actually CLAIMED, never an empty slot" do
      courses = [%{"id" => "m", "label" => "Main", "needed" => 1}, %{"id" => "p", "label" => "Pud", "needed" => 1}]
      dishes = [%{"course_id" => "m", "name" => "Ana", "dish" => "Pie", "dietary" => ["vegan"]}]

      items = Claims.parse_items(courses, dishes, diet_spec(:via))

      assert Enum.map(items, & &1.diet) == [["vegan"], []]
      assert MapSet.to_list(Claims.taken_diet(items)) == ["vegan"]
    end

    test "a one-per-row list carries them on the row" do
      spec = Claims.spec(%{"claims" => %{"source" => "jobs", "item" => "title", "holder" => "who", "diet" => "suits"}})

      rows = [
        %{"title" => "Salad", "who" => "Ana", "suits" => ["vegan"]},
        %{"title" => "Bread", "who" => "", "suits" => ["vegetarian"]}
      ]

      # The unclaimed loaf contributes nothing — nobody is bringing it.
      assert MapSet.to_list(Claims.taken_diet(Claims.parse_items(rows, [], spec))) == ["vegan"]
    end

    test "the row's shape is read tolerantly and unknown words are dropped" do
      courses = [%{"id" => "m", "label" => "Main", "needed" => 1}]

      tags = fn v ->
        dishes = [%{"course_id" => "m", "name" => "A", "dish" => "D", "dietary" => v}]
        Claims.taken_diet(Claims.parse_items(courses, dishes, diet_spec(:via))) |> Enum.sort()
      end

      assert tags.(["Vegetarian", "nut free"]) == ["nut_free", "vegetarian"]
      assert tags.("Gluten-Free, vegan") == ["gluten_free", "vegan"]
      assert tags.(["definitely-not-a-diet"]) == []
      assert tags.(nil) == []
    end

    test "the validator checks it against the schema of the row that carries it" do
      base = %{
        "state" => %{"courses" => [], "dishes" => []},
        "schemas" => %{"dishes" => %{"fields" => %{"course_id" => "text", "name" => "text", "dietary" => "text"}}}
      }

      ok = Map.put(base, "claims", %{
        "source" => "courses", "item" => "label",
        "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name", "diet" => "dietary"}
      })

      assert ClaimsValidator.validate(ok) == :ok

      bad = put_in(ok, ["claims", "via", "diet"], "nope")
      assert {:error, [msg]} = ClaimsValidator.validate(bad)
      assert msg =~ ~s|"via.diet" names field "nope"|

      assert {:error, [m2]} = ClaimsValidator.validate(put_in(ok, ["claims", "via", "diet"], 7))
      assert m2 =~ ~s|"via.diet" must be a non-empty field name|
    end

    # The pick control over the DISH vocabulary is the one dietary input a page
    # may build, and NeedsRepair — which exists to delete hand-rolled GUEST
    # needs inputs — cannot tell them apart on shape alone. The pointer is what
    # tells them apart, so the pair below must flip on the declaration.
    test "NeedsRepair spares the control that feeds a DECLARED diet field" do
      ast = fn declared ->
        via = %{"source" => "dishes", "key" => "course_id", "who" => "name"}
        via = if declared, do: Map.put(via, "diet", "dietary"), else: via

        %{
          "local" => %{"diet_draft" => []},
          "state" => %{"courses" => [], "dishes" => []},
          "claims" => %{"source" => "courses", "item" => "label", "via" => via},
          "actions" => %{
            "add" => %{
              "type" => "collection_insert",
              "collection" => "dishes",
              "value_source" => %{"dish" => "$local.dish_draft", "dietary" => "$local.diet_draft"}
            }
          },
          "screens" => %{
            "home" => %{
              "children" => [
                %{
                  "type" => "MultiSelect",
                  "nid" => "n1",
                  "bind" => "$local.diet_draft",
                  "options" => ["vegetarian", "vegan", "gluten_free", "nut_free"]
                }
              ]
            }
          }
        }
      end

      kept = Autogenesis.NeedsRepair.repair(ast.(true))
      assert get_in(kept, ["screens", "home", "children"]) != []
      assert Autogenesis.NeedsRepair.detect(ast.(true)) == []

      eaten = Autogenesis.NeedsRepair.repair(ast.(false))
      assert get_in(eaten, ["screens", "home", "children"]) == []
    end

  end

  # The guard used to COUNT "$local.<key>" occurrences against
  # 1 + length(value_source fields). clear_bind is part of the same pattern
  # and is not in that sum, so the repair never fired on a correctly-written
  # insert -- which is the only kind the doctrine teaches. Sites, not counts.
  describe "NeedsRepair fires on the whole insert pattern" do
      defp guest_diet_ast(opts) do
        action = %{
          "type" => "collection_insert",
          "collection" => "guests",
          "value_source" => %{"name" => "$local.name_draft", "diet" => "$local.diet_draft"}
        }

        action = if opts[:clear], do: Map.put(action, "clear_bind", ["$local.diet_draft"]), else: action

        btn = %{"type" => "Button", "label" => "Save", "action_id" => "add"}
        btn = if opts[:requires], do: Map.put(btn, "requires", ["$local.diet_draft"]), else: btn

        picker = %{
          "type" => "MultiSelect",
          "nid" => "n1",
          "bind" => "$local.diet_draft",
          "options" => ["vegetarian", "vegan", "gluten-free", "nut-free"]
        }

        kids = [picker, btn]
        kids = if opts[:elsewhere], do: kids ++ [%{"type" => "Text", "content" => "$local.diet_draft"}], else: kids

        %{
          "local" => %{"diet_draft" => [], "name_draft" => ""},
          "state" => %{"guests" => []},
          "actions" => %{"add" => action},
          "screens" => %{"home" => %{"children" => kids}}
        }
      end

      test "a clear_bind (and a requires) no longer blocks it" do
        for opts <- [[], [clear: true], [clear: true, requires: true]] do
          ast = guest_diet_ast(opts)
          out = Autogenesis.NeedsRepair.repair(ast)
          kids = get_in(out, ["screens", "home", "children"])

          assert Autogenesis.NeedsRepair.detect(ast) == ["diet_draft"], inspect(opts)
          refute Enum.any?(kids, &(&1["type"] == "MultiSelect")), inspect(opts)
          assert Map.keys(get_in(out, ["actions", "add", "value_source"])) == ["name"]
          # A submit left requiring a control that is gone never enables again.
          refute Enum.any?(kids, &Map.has_key?(&1, "requires"))
          refute Map.has_key?(get_in(out, ["actions", "add"]), "clear_bind")
          refute Map.has_key?(Map.get(out, "local"), "diet_draft")
        end
      end

      test "a reference outside the pattern is intent and is left alone" do
        ast = guest_diet_ast(clear: true, elsewhere: true)

        assert Autogenesis.NeedsRepair.detect(ast) == []
        assert Autogenesis.NeedsRepair.repair(ast) == ast
      end

      test "detect/1 and repair/1 cannot disagree" do
        for opts <- [[], [clear: true], [clear: true, requires: true], [clear: true, elsewhere: true]] do
          ast = guest_diet_ast(opts)
          detected = Autogenesis.NeedsRepair.detect(ast) != []
          changed = Autogenesis.NeedsRepair.repair(ast) != ast
        assert detected == changed, "#{inspect(opts)}: detect=#{detected} repaired=#{changed}"
      end
    end
  end

  describe "ClaimsValidator" do
    defp ast(claims), do: %{"state" => %{"jobs" => [], "fills" => []}, "claims" => claims}

    test "a well-formed pointer of either shape passes" do
      assert ClaimsValidator.validate(ast(%{"source" => "jobs", "item" => "title", "holder" => "claimed_by"})) == :ok

      assert ClaimsValidator.validate(
               ast(%{"source" => "jobs", "item" => "title", "via" => %{"source" => "fills", "key" => "job_id", "who" => "name"}})
             ) == :ok
    end

    test "no pointer at all is fine" do
      assert ClaimsValidator.validate(%{"state" => %{}}) == :ok
    end

    test "refuses a page declaring neither claim shape" do
      {:error, [msg]} = ClaimsValidator.validate(ast(%{"source" => "jobs", "item" => "title"}))
      assert msg =~ "needs \"holder\""
    end

    test "refuses a page declaring both" do
      {:error, [msg]} =
        ClaimsValidator.validate(ast(%{"source" => "jobs", "holder" => "h", "via" => %{"source" => "fills", "key" => "k", "who" => "w"}}))

      assert msg =~ "not both"
    end

    test "refuses a binding as the source, and an unknown list" do
      {:error, [a]} = ClaimsValidator.validate(ast(%{"source" => "$state.jobs", "holder" => "h"}))
      assert a =~ "BARE key"

      {:error, [b]} = ClaimsValidator.validate(ast(%{"source" => "nope", "holder" => "h"}))
      assert b =~ "not a seeded state key"
    end

    test "refuses an incomplete via, and an unknown via source" do
      {:error, errs} = ClaimsValidator.validate(ast(%{"source" => "jobs", "via" => %{"source" => "fills", "key" => "k"}}))
      assert Enum.any?(errs, &(&1 =~ "via.who"))

      {:error, errs2} =
        ClaimsValidator.validate(ast(%{"source" => "jobs", "via" => %{"source" => "ghost", "key" => "k", "who" => "w"}}))

      assert Enum.any?(errs2, &(&1 =~ "via.source"))
    end

    test "checks named fields against the schema when the source declares one" do
      tree = %{
        "schemas" => %{"wishes" => %{"fields" => %{"item" => "text", "claimed_by_name" => "text"}}},
        "claims" => %{"source" => "wishes", "item" => "item", "holder" => "nope"}
      }

      {:error, [msg]} = ClaimsValidator.validate(tree)
      assert msg =~ ~s(names field "nope")
    end

    test "a non-map pointer is refused rather than ignored" do
      {:error, [msg]} = ClaimsValidator.validate(%{"claims" => "jobs"})
      assert msg =~ "must be a map"
    end
  end

  # ── the inference ──────────────────────────────────────────────────────────

  describe "ClaimsRepair" do
    test "re-derives the pointer every bring-list template declares" do
      for slug <- ~w(potluck chore-chart gift-exchange carpool-crew day-of event-rsvp date-poll) do
        ast = Templates.get_by_slug(slug)["ast"]
        declared = Map.fetch!(ast, "claims")
        inferred = ast |> Map.delete("claims") |> ClaimsRepair.repair() |> Map.get("claims")

        # "diet" is a DECLARATION, not a shape: it names which field holds dish
        # tags, and a seeded-empty fills list carries no values to read it off.
        # Inference leaves it out on purpose (this module's rule is that an
        # ambiguous read stays undeclared), so it is compared out here and
        # asserted properly in the test below.
        # Map.update/4 INSERTS its default when the key is absent, which quietly
        # gave every one-per-row template a "via" => nil and made two identical
        # maps unequal. Touch "via" only when it is really there.
        drop_diet = fn
          %{"via" => %{} = v} = p -> %{Map.delete(p, "diet") | "via" => Map.delete(v, "diet")}
          %{} = p -> Map.delete(p, "diet")
          other -> other
        end

        want = drop_diet.(declared)

        assert inferred == want,
               "#{slug}: inferred #{inspect(inferred)}, expected #{inspect(want)}"
      end
    end

    test "a DECLARED pointer keeps its diet field through a repair" do
      ast = Templates.get_by_slug("potluck")["ast"]
      assert get_in(ast, ["claims", "via", "diet"]) == "dietary"

      # A declared pointer is authoritative and is never re-inferred, so the
      # field the coverage watcher reads must still be there afterwards.
      assert ast |> ClaimsRepair.repair() |> get_in(["claims", "via", "diet"]) == "dietary"
    end

    test "reads row fields from the actions when the list is seeded empty" do
      # chore-chart's "jobs" seeds [], so the only place its field names exist
      # is the value_source of the action that adds a job.
      ast = %{
        "state" => %{"jobs" => []},
        "actions" => %{
          "create_job" => %{"type" => "array_add", "target" => "jobs", "value_source" => %{"title" => "x", "claimed_by" => ""}}
        }
      }

      assert ClaimsRepair.repair(ast)["claims"] == %{"source" => "jobs", "item" => "title", "holder" => "claimed_by"}
    end

    test "stays quiet on a page with no bring list" do
      for slug <- ~w(bake-sale expense-splitter group-vote book-club secret-ballot fundraiser) do
        ast = Templates.get_by_slug(slug)["ast"]
        refute Map.has_key?(ClaimsRepair.repair(ast), "claims"), "#{slug} should not infer a claims pointer"
      end
    end

    test "never infers over a platform component's own rows" do
      ast = %{
        "schemas" => %{"rsvps" => %{"fields" => %{"name" => "text", "claimed_by" => "text"}}},
        "actions" => %{"a" => %{"type" => "collection_insert", "collection" => "rsvps", "value_source" => %{"claimed_by" => ""}}}
      }

      refute Map.has_key?(ClaimsRepair.repair(ast), "claims")
    end

    test "a holder field nobody writes is not a claim list" do
      ast = %{"state" => %{"jobs" => [%{"title" => "A", "claimed_by" => "someone"}]}, "actions" => %{}}
      refute Map.has_key?(ClaimsRepair.repair(ast), "claims")
    end

    test "is idempotent and never overwrites a declared pointer" do
      ast = Templates.get_by_slug("potluck")["ast"]
      assert ClaimsRepair.repair(ast) == ast
      once = ast |> Map.delete("claims") |> ClaimsRepair.repair()
      assert ClaimsRepair.repair(once) == once
    end

    test "every pointer it infers across the corpus validates" do
      for %{"slug" => slug, "ast" => ast} <- Templates.corpus() do
        case ast |> Map.delete("claims") |> ClaimsRepair.repair() do
          %{"claims" => _} = repaired ->
            assert ClaimsValidator.validate(repaired) == :ok, "#{slug} inferred an invalid pointer"

          _ ->
            :ok
        end
      end
    end
  end

  # ── the three regressions ──────────────────────────────────────────────────

  describe "the heuristics this pointer retires" do
    @potluck_state %{
      "courses" => [
        %{"id" => "mains", "label" => "Mains", "needed" => 2},
        %{"id" => "dessert", "label" => "Dessert", "needed" => 1}
      ],
      "dishes" => [%{"course_id" => "dessert", "name" => "Ben", "dish" => "Tart", "dietary" => ""}]
    }

    test "potluck was invisible to the brief and now is not" do
      # The old heuristic scanned for a holder-shaped field; potluck's dishes
      # carry "name", which is not one, so it reported nothing at all.
      assert EventBrief.unclaimed(@potluck_state) == []

      items = Claims.items_from(Templates.get_by_slug("potluck")["ast"], @potluck_state, nil)
      assert Enum.map(Claims.open(items), & &1.item) == ["Mains"]
    end

    test "gift-exchange reported an unclaimed wishlist as fully claimed" do
      # "owner_name" was in the heuristic's field list and "claimed_by_name"
      # was not, so every wish looked held by its owner.
      state = %{
        "wishes" => [
          %{"item" => "Kettle", "owner_name" => "Ana", "claimed_by_name" => "", "claimed" => false},
          %{"item" => "Socks", "owner_name" => "Ben", "claimed_by_name" => "Cy", "claimed" => true}
        ]
      }

      assert EventBrief.unclaimed(state) == []

      items = Claims.items_from(Templates.get_by_slug("gift-exchange")["ast"], state, nil)
      assert Enum.map(Claims.open(items), & &1.item) == ["Kettle"]
    end

    test "Level 3 no longer proposes a bring list to the potluck template" do
      ast = Templates.get_by_slug("potluck")["ast"]

      build = %{
        id: 1,
        title: "Potluck",
        prompt: "a potluck dinner with friends",
        raw_code: Jason.encode!(ast),
        cost_per_person: nil,
        lifecycle: "dated"
      }

      ids = Shape.watch(%{counts: %{going: 8}, open_questions: []}, build, Date.utc_today()) |> Enum.map(& &1.id)
      refute "shape:add:bring_list" in ids
    end
  end

  # ── coverage, sharpened ────────────────────────────────────────────────────

  describe "Watchers.coverage/3 over the pointer" do
    defp coverage_facts(state) do
      items = Claims.items_from(Templates.get_by_slug("potluck")["ast"], state, nil)
      %{needs: %{"vegetarian" => 2}, claim_items: Enum.map(items, & &1.text), claims: items}
    end

    defp titles(facts), do: Watchers.coverage(facts, %{title: "Potluck"}, nil) |> Enum.map(& &1.title)

    test "fires when vegetarians are coming and nothing meatless is in" do
      assert titles(coverage_facts(@potluck_state)) == ["2 vegetarian coming – nothing vegetarian on the list"]
    end

    test "goes quiet once someone actually brings one" do
      state =
        update_in(@potluck_state["dishes"], &(&1 ++ [%{"course_id" => "mains", "name" => "Cy", "dish" => "Veggie lasagne", "dietary" => "vegetarian"}]))

      assert titles(coverage_facts(state)) == []
    end

    test "an EMPTY slot labelled vegetarian does not count as covered" do
      # The whole point of taken_text: the old whole-haystack match read the
      # course label and called the need met before anyone brought anything.
      state = update_in(@potluck_state["courses"], &(&1 ++ [%{"id" => "veg", "label" => "Vegetarian main", "needed" => 1}]))
      assert titles(coverage_facts(state)) == ["2 vegetarian coming – nothing vegetarian on the list"]
    end

    test "with no pointer it is still the old whole-haystack match" do
      facts = %{needs: %{"vegetarian" => 1}, claim_items: ["Veggie chilli"], claims: []}
      assert titles(facts) == []
    end
  end

  # ── the release guard (Sep 2026) ───────────────────────────────────────────

  # A RELEASE clears the holder field back to empty, and its precondition is
  # OWNERSHIP rather than emptiness. Eight of the eleven releases in the corpus
  # shipped with NO guard at all, so any guest could free a row they did not
  # hold; and two of the three that carried one omitted `own_field`, which
  # resolves to "created_by" — a column a row written by array_update does not
  # have — so the server refused the row's own holder while the renderer hid
  # the control from the one person allowed to press it.
  #
  # The round trip is the real test: strip the guard off the nine templates
  # that carry one, repair, and require the result to equal the SHIPPED file.
  # The expected output is a real template rather than a fixture.

  defp corpus_ast(slug),
    do: Enum.find(Templates.corpus(), &(&1["slug"] == slug))["ast"]

  defp unguard(m) when is_map(m), do: Map.drop(m, ["own_only", "own_field"])

  defp unguard_controls(n, id) when is_map(n) do
    n = if n["action_id"] == id, do: unguard(n), else: n

    n =
      case n["actions"] do
        l when is_list(l) ->
          Map.put(n, "actions", Enum.map(l, fn
            e when is_map(e) -> if e["action_id"] == id, do: unguard(e), else: e
            e -> e
          end))

        _ ->
          n
      end

    Map.new(n, fn {k, v} -> {k, unguard_controls(v, id)} end)
  end

  defp unguard_controls(l, id) when is_list(l), do: Enum.map(l, &unguard_controls(&1, id))
  defp unguard_controls(v, _id), do: v

  # ONLY the named action, and only the controls that fire it — which is
  # exactly the shape the defect had. Stripping every action would also take
  # own_only off writes that legitimately carry it (leaving-do's mark_done,
  # gift-exchange's delete_wish), which the repair is right not to restore.
  defp strip_release(ast, id) do
    acts =
      Map.new(ast["actions"], fn
        {^id, a} ->
          a =
            case a["steps"] do
              l when is_list(l) ->
                Map.put(a, "steps", Enum.map(l, fn s -> if is_map(s), do: unguard(s), else: s end))

              _ ->
                unguard(a)
            end

          {id, a}

        other ->
          other
      end)

    ast
    |> Map.put("actions", acts)
    |> Map.put("screens", unguard_controls(ast["screens"], id))
  end

  describe "the release guard" do
    test "a stripped release is restored exactly as the corpus ships it" do
      releases = [
        {"bar-crawl", "unclaim_job"},
        {"cipher-night", "unclaim_spread"},
        {"date-poll", "unclaim_item"},
        {"day-of", "unclaim_block"},
        {"event-rsvp", "unclaim_item"},
        {"gift-exchange", "unclaim_wish"},
        {"match-day", "drop_job"},
        {"move-day", "unclaim_job"},
        {"leaving-do", "drop_job"},
        {"family-grocery-list", "unclaim_item"},
        {"trip-planner", "unclaim_item"}
      ]

      for {slug, id} <- releases do
        ast = corpus_ast(slug)

        assert ClaimsRepair.repair(strip_release(ast, id)) == ast,
               "#{slug}/#{id} was not restored to what the corpus ships"
      end
    end

    test "the guard rewrites no shipped template" do
      # Scoped to the GUARD, not to repair/1 as a whole: this module also
      # INFERS a pointer for a page that never declared one, which is its
      # long-standing job and legitimately changes the tree. What must not
      # change is anybody's authorization.
      #
      # DAYS-AND-SLOTS-PLAN §B8: nor what an appointment board DECLARES – the
      # repair's `who_key` on a board names who booked it (a read for the
      # reminders), which moves no authorization, so it is set aside here.
      for t <- Templates.corpus() do
        repaired = ClaimsRepair.repair(t["ast"])

        assert Map.delete(without_board_who(repaired), "claims") == Map.delete(without_board_who(t["ast"]), "claims"),
               "#{t["slug"]}: the release guard rewrote an action or a control"
      end
    end

    test "the guard follows a DECLARATION, never an inference" do
      # An inferred pointer is the platform's guess about what a list is for,
      # made from field names and action shapes. An authorization boundary must
      # not move on a guess — so the same tree is guarded when it declares and
      # untouched when it does not, and that is the only variable here.
      base = %{
        "state" => %{
          "jobs" => [%{"id" => "j1", "title" => "Book the table", "claimed_by" => "", "claimed_by_name" => ""}]
        },
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{
                "type" => "List",
                "data_source" => "$state.jobs",
                "template" => %{
                  "type" => "ListRow",
                  "title" => "$j.title",
                  "actions" => [%{"action_id" => "unclaim", "label" => "Hand it back"}]
                }
              }
            ]
          }
        },
        "actions" => %{
          "claim" => %{
            "type" => "array_update",
            "target" => "jobs",
            "match" => %{"id" => "$action_payload", "claimed_by_name" => ""},
            "update_payload" => %{
              "claimed_by" => "$context.caller_id",
              "claimed_by_name" => "$context.caller_name"
            }
          },
          "unclaim" => %{
            "type" => "array_update",
            "target" => "jobs",
            "match_key" => "id",
            "match_value" => "$action_payload",
            "update_payload" => %{"claimed_by" => "", "claimed_by_name" => ""}
          }
        }
      }

      undeclared = ClaimsRepair.repair(base)

      # The identity field IS inferable here, so nothing but the missing
      # declaration can be what holds the guard back.
      assert undeclared["claims"]["holder_key"] == "claimed_by"
      refute undeclared["actions"]["unclaim"]["own_only"]
      assert undeclared["screens"] == base["screens"]

      declared = ClaimsRepair.repair(Map.put(base, "claims", undeclared["claims"]))

      assert declared["actions"]["unclaim"]["own_only"] == true
      assert declared["actions"]["unclaim"]["own_field"] == "claimed_by"

      row_action =
        declared["screens"]["home"]["children"]
        |> hd()
        |> get_in(["template", "actions"])
        |> hd()

      assert row_action["own_only"] == true
      assert row_action["own_field"] == "claimed_by"
    end

    test "it is idempotent" do
      ast = corpus_ast("move-day")
      once = ClaimsRepair.repair(strip_release(ast, "unclaim_job"))
      assert ClaimsRepair.repair(once) == once
    end

    test "with no inferable identity field it stamps NOTHING" do
      # Stamping own_only with no own_field is precisely how the bug this
      # repair removes gets manufactured, so the absence must be respected.
      ast =
        corpus_ast("move-day")
        |> strip_release("unclaim_job")
        |> Map.put("claims", %{"source" => "jobs", "item" => "title", "holder" => "claimed_by_name"})

      # Drop the CLAIM action too, or with_identity recovers holder_key from it.
      ast = Map.put(ast, "actions", Map.drop(ast["actions"], ["claim_job"]))
      repaired = ClaimsRepair.repair(ast)

      refute repaired["claims"]["holder_key"]
      refute repaired["actions"]["unclaim_job"]["own_only"]
    end

    test "a host-gated release is left alone" do
      # A host clearing a row is looking straight at it — the opposite case
      # from a guest who cannot see who holds what.
      ast = corpus_ast("showcase-day")
      repaired = ClaimsRepair.repair(strip_release(ast, "clear_slot"))
      refute repaired["actions"]["clear_slot"]["own_only"]
    end

    test "a declared own_field is never overwritten" do
      ast =
        corpus_ast("move-day")
        |> strip_release("unclaim_job")
        |> put_in(["actions", "unclaim_job", "own_field"], "some_other_column")

      repaired = ClaimsRepair.repair(ast)
      assert repaired["actions"]["unclaim_job"]["own_field"] == "some_other_column"
    end

    test "a write that is not a release is untouched" do
      # leaving-do's mark_done writes `done`, not the holder.
      ast = corpus_ast("leaving-do")
      repaired = ClaimsRepair.repair(strip_release(ast, "drop_job"))
      assert repaired["actions"]["mark_done"] == ast["actions"]["mark_done"]
    end
  end

  defp without_board_who(%{"type" => "SlotBoard"} = node),
    do: node |> Map.delete("who_key") |> Map.new(fn {k, v} -> {k, without_board_who(v)} end)

  defp without_board_who(%{} = m), do: Map.new(m, fn {k, v} -> {k, without_board_who(v)} end)
  defp without_board_who(l) when is_list(l), do: Enum.map(l, &without_board_who/1)
  defp without_board_who(other), do: other
end
