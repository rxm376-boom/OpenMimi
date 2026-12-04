defmodule Autogenesis.ArchetypeTest do
  @moduledoc """
  SKELETON §2: the occasion's shape — the enum, the fallback from the time
  shape, the expectations `Shape` reads, and the template corpus's
  categories. All pure — no DB.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archetype, Sandbox.Build, Shape, Templates}

  describe "the vocabulary" do
    # FIVE, and each removal was the same rule read once more strictly.
    # `log` left with `ongoing` (AFTER-PLAN, Sep 17 2026): it was the shape
    # `PagePhase.for_build` pinned to "during" forever, so it had no before
    # and no after, and an occasion that never ends never has an afterlife.
    # `drive` left with `goal` (UX-AUDIT-9, Sep 20 2026): a deadline is not a
    # moment anybody is anywhere for, so it had no before — and one with no
    # deadline sat on "before" for ever, so it had no after either.
    test "five shapes, and the schema is the single source" do
      assert Archetype.all() == ~w(gathering series trip day_of decision)
      assert Archetype.all() == Build.valid_archetypes()
      refute "log" in Archetype.all()
      refute "drive" in Archetype.all()
    end

    test "every shape has a host-facing label and blurb" do
      for a <- Archetype.all() do
        assert is_binary(Archetype.label(a)), "#{a} has no label"
        assert is_binary(Archetype.blurb(a)), "#{a} has no blurb"
      end
    end

    test "valid?/1 refuses anything else" do
      assert Archetype.valid?("series")
      refute Archetype.valid?("social")
      refute Archetype.valid?(nil)
    end
  end

  describe "the fallback from the time shape" do
    test "a declared time shape implies a shape" do
      assert Archetype.from_lifecycle("recurring") == "series"
      assert Archetype.from_lifecycle("tbd") == "decision"
      assert Archetype.from_lifecycle("dated") == "gathering"
      assert Archetype.from_lifecycle("nonsense") == nil
      # SKELETON §5 mapped "ongoing" here to `log`. AFTER-PLAN removed both, so
      # a retired shape reads like any other word the table never knew — which
      # is what a legacy row in flight will hit, and nil is the safe answer.
      assert Archetype.from_lifecycle("ongoing") == nil
      # UX-AUDIT-9 (Sep 20 2026) removed "goal" and `drive` the same way, and
      # a row written before that gets the same safe answer.
      assert Archetype.from_lifecycle("goal") == nil
    end

    test "for_build/1 prefers the declared archetype over the implication" do
      assert Archetype.for_build(%{archetype: "trip", lifecycle: "recurring"}) == "trip"
      assert Archetype.for_build(%{archetype: nil, lifecycle: "recurring"}) == "series"
      assert Archetype.for_build(%{archetype: nil, lifecycle: nil}) == nil
      assert Archetype.for_build(%{archetype: nil, lifecycle: "ongoing"}) == nil
    end
  end

  describe "the time shape a shape implies" do
    # The gallery's details step states the occasion's shape and asks only for
    # its parameter, and this table is where that shape comes from. A shape
    # with no entry would put a template on a form with nothing to answer.
    test "every shape the schema admits resolves to a lifecycle" do
      for a <- Archetype.all() do
        shape = Archetype.lifecycle(a)

        assert shape in Build.valid_lifecycles(),
               "#{a} resolves to #{inspect(shape)}, which is not a lifecycle"
      end

      assert Archetype.lifecycle("nonsense") == nil
    end

    test "and it agrees with from_lifecycle/1, which is the same pairing read backwards" do
      for l <- Build.valid_lifecycles() do
        a = Archetype.from_lifecycle(l)

        assert Archetype.lifecycle(a) == l,
               "from_lifecycle says #{l} means #{a}, but #{a} means " <>
                 "#{inspect(Archetype.lifecycle(a))} — the two tables disagree"
      end
    end

    test "trip and day_of are dated, and nothing maps a lifecycle onto them" do
      assert Archetype.lifecycle("trip") == "dated"
      assert Archetype.lifecycle("day_of") == "dated"
      refute Archetype.from_lifecycle("dated") in ~w(trip day_of)
    end

    test "every offerable template therefore has a shape to state" do
      for %{"slug" => slug, "category" => cat} <- Templates.list_summaries() do
        assert Archetype.lifecycle(cat) != nil,
               "#{slug} declares category #{inspect(cat)}, which resolves to no time shape"
      end
    end

    test "and the summary the gallery reads carries it" do
      for t <- Templates.list_summaries() do
        assert t["time_shape"] == Archetype.lifecycle(t["category"])
      end
    end
  end

  describe "expects/1" do
    test "every expectation names a real component, pointer or lifecycle" do
      # DERIVED, not hand-kept. This used to be a literal list of ten names,
      # so adding an expectation the platform really does declare failed the
      # test for saying something true — the "a measurement that reads a list
      # nobody maintains is a measurement of the list" trap. A component key
      # is valid when the REGISTRY declares it; the pointers are a genuinely
      # closed set with no registry of their own, so they stay named here.
      pointers = ~w(agenda claims pulse epochs poll)
      known = Autogenesis.ComponentReference.component_names() ++ pointers

      for a <- Archetype.all(), {key, req} <- Archetype.expects(a) do
        assert key in known, "#{a} expects unknown key #{key}"
        assert req == :always or match?({:when, _}, req), "#{a}/#{key} has a bad requirement"
      end
    end

    test "an unknown shape expects nothing" do
      assert Archetype.expects("social") == []
      assert Archetype.expects(nil) == []
    end
  end

  describe "Shape reads the archetype" do
    defp watch(ast, extra) do
      build =
        Map.merge(
          %{
            id: 1,
            title: "T",
            prompt: "",
            raw_code: Jason.encode!(ast),
            cost_per_person: nil,
            lifecycle: nil,
            archetype: nil
          },
          extra
        )

      facts = %{counts: %{going: 0}, open_questions: [], archetype: Map.get(extra, :archetype)}
      Shape.watch(facts, build, Date.utc_today()) |> Enum.map(& &1.id)
    end

    test "a recurring series with no NextUp is proposed one" do
      assert "shape:add:next_up" in watch(%{"state" => %{}}, %{
               archetype: "series",
               lifecycle: "recurring"
             })
    end

    test "a series with no cadence is NOT — there is no next occurrence to show" do
      refute "shape:add:next_up" in watch(%{"state" => %{}}, %{
               archetype: "series",
               lifecycle: "ongoing"
             })
    end

    # "a drive with no pulse is proposed the number" WAS HERE and went with
    # the `drive` shape (UX-AUDIT-9, Sep 20 2026). `expects/1` no longer has a
    # clause that asks for a pulse, because a pulse is declared per EVENT and
    # was never a fact about a shape — which is also why nothing had to be
    # re-homed when the shape went.

    test "a trip with no schedule is proposed the day-by-day" do
      assert "shape:add:day_of" in watch(%{"state" => %{}}, %{archetype: "trip"})

      refute "shape:add:day_of" in watch(
               %{
                 "state" => %{"stops" => []},
                 "agenda" => %{"source" => "stops", "at" => "at", "title" => "name"}
               },
               %{archetype: "trip"}
             )
    end

    test "a decision is proposed a DatePoll only when the DATE is what is open" do
      assert "shape:add:date_poll" in watch(%{"state" => %{}}, %{
               archetype: "decision",
               lifecycle: "tbd"
             })

      # A group vote is a decision with nothing date-shaped about it.
      refute "shape:add:date_poll" in watch(%{"state" => %{}}, %{
               archetype: "decision",
               lifecycle: "ongoing"
             })
    end

    test "a gathering wants a bring list only when guests are coming to food" do
      food = %{
        "state" => %{},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "Text", "content" => "dinner and dessert"}]
          }
        }
      }

      with_rsvp =
        put_in(food, ["screens", "home", "children"], [
          %{"type" => "Text", "content" => "dinner and dessert"},
          %{"type" => "Rsvp", "title" => "Coming?"}
        ])

      assert "shape:add:bring_list" in watch(with_rsvp, %{archetype: "gathering"})
      # A bake sale is full of food words and sells rather than gathers.
      refute "shape:add:bring_list" in watch(food, %{archetype: "gathering"})
    end

    test "no archetype means no archetype rules, and the old heuristics still run" do
      ids = watch(%{"state" => %{}}, %{archetype: nil, lifecycle: nil})
      assert ids == []
    end
  end

  describe "the template corpus" do
    test "every template carries a valid archetype" do
      for %{"slug" => slug, "category" => cat} <- Templates.corpus() do
        assert Archetype.valid?(cat), "#{slug} has category #{inspect(cat)}"
      end
    end

    test "the routable exemplars cover every shape" do
      routable = MapSet.new(Templates.routable_slugs())

      shapes =
        Templates.corpus()
        |> Enum.filter(&MapSet.member?(routable, &1["slug"]))
        |> Enum.map(& &1["category"])
        |> MapSet.new()

      for a <- Archetype.all() do
        assert MapSet.member?(shapes, a), "no routable exemplar for the #{a} shape"
      end
    end

    test "the archetype rides the routing catalog line" do
      catalog = Templates.routing_catalog()
      # Contains? with a message, not =~: a failing =~ against the catalog
      # prints the whole 400KB of it into the run.
      for shape <- ["{series}", "{gathering}", "{decision}"] do
        assert String.contains?(catalog, shape), "#{shape} is not in the assembled catalog"
      end
    end
  end

  describe "the classifiable time shapes (ONE-PASS, owner Sep 15 2026)" do
    # THE ROUTER CHANGE BECAME A VOCABULARY CHANGE. Sep 15 2026 took `ongoing`
    # away from intake and left the platform understanding it; AFTER-PLAN
    # (Sep 17) took it away from the platform too, so the two lists agree again
    # and the difference lever is empty. Both halves are pinned below, because
    # "the lists happen to match" and "nothing is withheld" are different
    # claims and only the second one is the design.
    test "ongoing is no longer a platform lifecycle at all" do
      refute "ongoing" in Autogenesis.Intake.classifiable_lifecycles()
      refute "ongoing" in Build.valid_lifecycles()
      assert Archetype.from_lifecycle("ongoing") == nil
    end

    test "what intake may classify is the whole vocabulary, and the lever is empty" do
      classifiable = Autogenesis.Intake.classifiable_lifecycles()
      all = Build.valid_lifecycles()

      # The three shapes the create sheet and the router actually work in.
      # Was four until `goal` went with `drive` (UX-AUDIT-9, Sep 20 2026).
      assert Enum.sort(classifiable) == ~w(dated recurring tbd)
      for lc <- classifiable, do: assert(lc in all, "#{lc} is not a platform lifecycle")
      # Derived, not copied: the difference is the ONLY thing written down, so
      # a new time shape added to the platform is classifiable by default.
      assert Autogenesis.Intake.not_classifiable_lifecycles() == []
      assert Enum.sort(all -- classifiable) ==
               Enum.sort(Autogenesis.Intake.not_classifiable_lifecycles())
    end

    test "every classifiable shape still maps to an archetype" do
      for lc <- Autogenesis.Intake.classifiable_lifecycles() do
        assert Archetype.from_lifecycle(lc) in Archetype.all(),
               "#{lc} classifies to no archetype, so its events get no shape rules"
      end
    end
  end
end
