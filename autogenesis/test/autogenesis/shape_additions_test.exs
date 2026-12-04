defmodule Autogenesis.ShapeAdditionsTest do
  @moduledoc """
  ONE-PASS — the chip rail's proposer.

  `Shape.additions_for/2` must be the DESK'S list with the tidies dropped, not
  a second opinion about what a page needs. So these pin the relationship to
  `watch/3` rather than re-asserting the archetype table: every addition it
  returns is one `watch/3` proposed, with a real card behind it.

  Pure — no DB, no model, no brief.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Shape, Archetype, CapabilityCards}

  # The synthetic build shape `watch/3` already accepts on two of its three
  # paths: a map, not a struct.
  defp build(attrs) do
    Map.merge(
      %{
        id: 1,
        title: "Taco Night",
        prompt: "taco night friday",
        raw_code: empty_page(),
        lifecycle: "dated",
        lifecycle_param: "2026-10-02",
        archetype: nil,
        cost_per_person: nil
      },
      attrs
    )
  end

  # A gathering that IS missing something. The food words plus an Rsvp on the
  # page are what `{"claims", {:when, :food_with_guests}}` asks for, and the
  # RSVP is the half that says these are guests rather than customers.
  defp potluck_without_a_list do
    build(%{
      archetype: "gathering",
      title: "Friendsgiving",
      prompt: "friendsgiving potluck, everyone brings a dish",
      raw_code:
        Jason.encode!(%{
          "initial_screen" => "home",
          "state" => %{},
          "screens" => %{
            "home" => %{
              "type" => "Page",
              "nid" => "aaaaaaaa",
              "children" => [%{"type" => "Rsvp", "nid" => "bbbbbbbb", "title" => "Coming?"}]
            }
          }
        })
    })
  end

  defp empty_page do
    Jason.encode!(%{
      "initial_screen" => "home",
      "state" => %{},
      "screens" => %{
        "home" => %{"type" => "Page", "nid" => "aaaaaaaa", "children" => []}
      }
    })
  end

  # Walk, Journey 33 (Oct 3 2026): on the night the desk led with set-up
  # ideas above "It's today" and Check people in. They wait out the event's
  # own days – every day of a trip – and come back after (a mirrored pair).
  describe "the night is not for ideas" do
    test "none on the day, the same ideas the day before" do
      b = potluck_without_a_list()
      shape? = &match?(%{proposal: %{topic: "shape"}}, &1)

      before = Autogenesis.Watchers.concerns(%{days_to_go: 1, days_to_end: 1}, b, Date.utc_today())
      assert Enum.any?(before, shape?)

      on_the_day = Autogenesis.Watchers.concerns(%{days_to_go: 0, days_to_end: 0}, b, Date.utc_today())
      refute Enum.any?(on_the_day, shape?)

      day_two = Autogenesis.Watchers.concerns(%{days_to_go: -1, days_to_end: 1}, b, Date.utc_today())
      refute Enum.any?(day_two, shape?)
    end
  end

  describe "it is the desk's list, minus the tidies" do
    test "every addition corresponds to an :add concern watch/3 emitted" do
      b = potluck_without_a_list()

      from_watch =
        %{}
        |> Shape.watch(b, Date.utc_today())
        |> Enum.filter(&(get_in(&1, [:proposal, :kind]) == :add))
        |> Enum.map(&get_in(&1, [:proposal, :card]))
        |> Enum.sort()

      # RESTATED Sep 16 2026 (owner): the rail offers GAPS and WANTS, and the
      # invariant that mattered survives the change — no second opinion about
      # what a page NEEDS. A chip that claims the page needs something carries
      # the desk's evidence sentence as `why`, and EVERY such chip is one
      # `watch/3` proposed. A want carries no `why` because it claims nothing,
      # so it cannot disagree with the desk about anything.
      from_rail =
        b
        |> Shape.additions_for()
        |> Enum.filter(&(&1["why"] not in [nil, ""]))
        |> Enum.map(& &1["card"])
        |> Enum.sort()

      assert from_rail == from_watch
      assert "bring_list" in from_rail
    end

    test "a want never carries a why, and a gap always does" do
      for a <- Shape.additions_for(potluck_without_a_list()) do
        assert Map.has_key?(a, "why"),
               "every chip declares the key, so the client can tell the two apart"
      end

      gaps = potluck_without_a_list() |> Shape.additions_for() |> Enum.filter(&(&1["why"]))
      assert Enum.map(gaps, & &1["card"]) == ["bring_list"]
    end

    # THE HOLE THE WANTS HALF CLOSED, Sep 16 2026. `expects("gathering")` asks
    # for an Rsvp `:always`, but `card_for/1` has no "Rsvp" entry, so a page
    # missing one proposed NOTHING as a gap — pinned here, and recorded in
    # ONE-PASS-PLAN as "there is no capability card for add an RSVP".
    #
    # There is. `rsvp_plus_ones` reads as a plus-ones card from its title, and
    # its PROMPT is "Add the Rsvp component near the top: going / maybe /
    # can't with a plus-ones count per person and the live headcount." The
    # note was wrong about the card, not about the gap. As a WANT it now
    # reaches exactly the page that needs it — and `already_there?` withholds
    # it from every page that already has an Rsvp, which is all six shells.
    test "a page with no RSVP is offered one, as a want" do
      cards = build(%{archetype: "gathering"}) |> Shape.additions_for() |> Enum.map(& &1["card"])
      assert "rsvp_plus_ones" in cards

      # Still not a GAP: no evidence sentence, because watch/3 never proposed
      # it. The card resolution stays watch's alone.
      rsvp = build(%{archetype: "gathering"}) |> Shape.additions_for()
             |> Enum.find(&(&1["card"] == "rsvp_plus_ones"))

      assert rsvp["why"] == nil
    end

    test "a page that HAS an Rsvp is not offered another" do
      refute "rsvp_plus_ones" in
               (potluck_without_a_list() |> Shape.additions_for() |> Enum.map(& &1["card"]))
    end

    test "no tidies leak through" do
      b = potluck_without_a_list()
      # Every entry is a card, and a tidy has no card.
      for a <- Shape.additions_for(b) do
        assert CapabilityCards.all() |> Enum.any?(&(&1.id == a["card"]))
      end
    end
  end

  describe "what a chip carries" do
    test "the card's own outcome words, plus the desk's reason" do
      [first | _] = Shape.additions_for(potluck_without_a_list())

      card = Shape.card(first["card"])
      assert first["title"] == card.title
      assert first["blurb"] == card.blurb
      assert first["icon"] == card.icon
      # The reason is what a bare title cannot carry.
      assert is_binary(first["why"]) and first["why"] != ""
    end

    test "a title is an OUTCOME, never a component name" do
      for a <- Shape.additions_for(potluck_without_a_list()) do
        refute a["title"] =~ ~r/^(Rsvp|NextUp|DatePoll|List|Table|Chart)$/
      end
    end
  end

  describe "it reads the archetype" do
    test "a page that already satisfies an expectation stops being offered it" do
      missing = potluck_without_a_list()

      satisfied =
        Map.put(
          missing,
          :raw_code,
          Jason.encode!(%{
            "initial_screen" => "home",
            "state" => %{"dishes" => []},
            "claims" => %{
              "source" => "dishes",
              "item" => "dish",
              # via_spec/1 requires source + key + who; a pointer missing any
              # of the three does not parse, and the page reads as having no
              # claim list at all.
              "via" => %{
                "source" => "dishes",
                "key" => "course_id",
                "who" => "name",
                "who_key" => "user_id"
              }
            },
            "screens" => %{
              "home" => %{
                "type" => "Page",
                "nid" => "aaaaaaaa",
                "children" => [%{"type" => "Rsvp", "nid" => "bbbbbbbb", "title" => "Coming?"}]
              }
            }
          })
        )

      assert "bring_list" in (missing |> Shape.additions_for() |> Enum.map(& &1["card"]))

      refute "bring_list" in (satisfied |> Shape.additions_for() |> Enum.map(& &1["card"])),
             "a declared claims pointer should satisfy the expectation"
    end

    test "no archetype means no archetype rules, and it does not raise" do
      assert is_list(Shape.additions_for(build(%{archetype: nil, lifecycle: nil})))
    end

    test "a cost with nothing to settle it is proposed" do
      b = build(%{archetype: "gathering", cost_per_person: 1500})
      assert "settle_up" in (b |> Shape.additions_for() |> Enum.map(& &1["card"]))
    end

    test "a tbd date with no poll is proposed" do
      b = build(%{archetype: "decision", lifecycle: "tbd", lifecycle_param: nil})
      cards = b |> Shape.additions_for() |> Enum.map(& &1["card"])
      assert "date_poll" in cards
    end
  end

  describe "wants — what the host might want, not only what the page lacks" do
    # THE BUG THIS HALF FIXES: the rail shipped as gaps only, and a good shell
    # is missing nothing, so a freshly composed event offered its host NOTHING
    # on the day they made it. The client had always said "Want any of these?".

    test "a page with no gaps still offers the host something" do
      b = build(%{archetype: "gathering"})
      gaps = %{} |> Shape.watch(b, Date.utc_today()) |> Enum.filter(&(get_in(&1, [:proposal, :kind]) == :add))

      assert gaps == [], "this fixture is only interesting while it has no gaps"
      assert length(Shape.additions_for(b)) > 0, "a complete page offered the host nothing"
    end

    test "the rail is capped, so the catalog is a suggestion and not a wall" do
      assert length(CapabilityCards.all()) > 20, "the catalog is big enough for the cap to matter"

      for a <- Archetype.all() do
        assert length(Shape.additions_for(build(%{archetype: a}))) <= 6
      end
    end

    test "it is deterministic — the same event shows the same rail twice" do
      b = build(%{archetype: "gathering"})
      assert Shape.additions_for(b) == Shape.additions_for(b)
    end

    # FOUR CARDS ARE INCOHERENT rather than merely unwanted, and each has a
    # gate in watch/3 that a want must not route around.
    test "a date poll is not offered to an event whose day is already set" do
      dated = build(%{archetype: "gathering", lifecycle: "dated", lifecycle_param: "2026-10-02"})
      tbd = build(%{archetype: "decision", lifecycle: "tbd", lifecycle_param: nil})

      refute "date_poll" in (dated |> Shape.additions_for() |> Enum.map(& &1["card"]))
      assert "date_poll" in (tbd |> Shape.additions_for() |> Enum.map(& &1["card"]))
    end

    test "live weather is offered outdoors and on a trip, never to an indoor or online event" do
      # A page that already has the cards ranked above weather, so the cap of
      # six is not what decides it.
      full =
        ~s({"initial_screen":"home","state":{"items":[]},"actions":{"claim":{"type":"array_push","target":"items","unique_by":"id"}},"screens":{"home":{"type":"Page","children":[) <>
          ~s({"type":"Rsvp","title":"In?"},{"type":"Waitlist"},{"type":"Settlement"},{"type":"Agenda"},{"type":"Leaderboard"},) <>
          ~s({"type":"PhotoGallery"},{"type":"Guestbook"},{"type":"MediaCard"}]}}})

      cards = fn attrs -> attrs |> Map.put(:raw_code, full) |> build() |> Shape.additions_for() |> Enum.map(& &1["card"]) end

      # The mirrored pair: the same gathering, only the setting moves.
      assert "weather" in cards.(%{archetype: "gathering", setting: "outdoor"})
      refute "weather" in cards.(%{archetype: "gathering", setting: "indoor"})
      refute "weather" in cards.(%{archetype: "gathering", setting: "unknown"})

      # A trip wants the forecast wherever the nights are spent; online, nobody is anywhere.
      assert "weather" in cards.(%{archetype: "trip", setting: "indoor"})
      refute "weather" in cards.(%{archetype: "gathering", setting: "outdoor", channel: "virtual"})
    end

    test "'the next one' is not offered to a page with no cadence to project from" do
      dated = build(%{archetype: "gathering", lifecycle: "dated"})
      refute "next_up" in (dated |> Shape.additions_for() |> Enum.map(& &1["card"]))
    end

    test "a bring list is never proposed to a page that already has one" do
      # The one the plan names. `already_there?` cannot see it — a claim list
      # is Lists and Selects, not a component called BringList — so the
      # pointer has to answer.
      satisfied =
        build(%{
          archetype: "gathering",
          raw_code:
            Jason.encode!(%{
              "initial_screen" => "home",
              # holder OR via, never just holder_key — `Claims.spec/1` returns
              # nil without one and the page then reads as having no claim
              # list at all. (Which is how this test first failed.)
              "claims" => %{
                "source" => "items",
                "item" => "label",
                "holder" => "who",
                "holder_key" => "who_id"
              },
              "state" => %{"items" => [%{"id" => "a", "label" => "Salad", "who" => ""}]},
              "screens" => %{
                "home" => %{"type" => "Page", "nid" => "aaaaaaaa", "children" => []}
              }
            })
        })

      refute "bring_list" in (satisfied |> Shape.additions_for() |> Enum.map(& &1["card"]))
    end

    test "a want makes no claim about the page, so it carries no why" do
      for a <- Shape.additions_for(build(%{archetype: "gathering"})) do
        assert a["why"] == nil
        assert is_binary(a["title"]) and is_binary(a["blurb"])
      end
    end
  end

  describe "a card is never offered for a component the page already has" do
    # FOUND Sep 16 2026 by simulating the flow on a freshly composed event.
    # `card_for/1` maps BOTH "NextUp" and "epochs" to the single `next_up`
    # card, and the series shell ships WITH a NextUp and deliberately WITHOUT
    # epochs — so the one chip a fresh series offered was `next_up`, whose
    # prompt is "Lead the first screen with a NextUp block…". It landed a
    # SECOND NextUp, raised no validator error, and left epochs undeclared.

    defp series_with(children) do
      build(%{
        archetype: "series",
        lifecycle: "recurring",
        lifecycle_param: "weekly:fri",
        raw_code:
          Jason.encode!(%{
            "initial_screen" => "home",
            "state" => %{},
            "screens" => %{
              "home" => %{"type" => "Page", "nid" => "aaaaaaaa", "children" => children}
            }
          })
      })
    end

    test "a recurring page with NO NextUp is still offered one" do
      cards =
        series_with([%{"type" => "Text", "nid" => "bbbbbbbb", "content" => "hi"}])
        |> Shape.additions_for()
        |> Enum.map(& &1["card"])

      assert "next_up" in cards, "the rule this guard sits in front of must still fire"
    end

    test "a recurring page that ALREADY has NextUp is offered nothing to duplicate it" do
      b = series_with([%{"type" => "NextUp", "nid" => "bbbbbbbb", "title" => "The next one"}])

      # The concern is still RAISED — the desk should keep saying that epochs
      # are undeclared. It is the CHIP that must not appear, because the card
      # behind it installs a block the page already has.
      assert Enum.any?(Shape.watch(%{}, b, Date.utc_today()), fn c ->
               get_in(c, [:proposal, :card]) == "next_up"
             end),
             "the underlying concern should be unchanged"

      refute "next_up" in (b |> Shape.additions_for() |> Enum.map(& &1["card"])),
             "offering next_up to a page with a NextUp adds a duplicate and fixes nothing"
    end

    test "the guard only speaks for component cards, never for the rest" do
      # A card that installs an action, a pointer or a recipe cannot be tested
      # against the component list, so it must pass through untouched.
      for c <- CapabilityCards.all(), not match?({:component, _}, c.capability) do
        assert Shape.card(c.id) != nil
      end

      b = build(%{archetype: "gathering", cost_per_person: 1500})
      assert "settle_up" in (b |> Shape.additions_for() |> Enum.map(& &1["card"]))
    end
  end

  # The desk's Ideas (Sep 17 2026): every gap is already a desk row, so the
  # desk asks for the wants alone, minus what is building or turned down.
  describe "the desk's Ideas" do
    test "wants_only carries no gaps — those are desk rows already" do
      b = potluck_without_a_list()
      assert Enum.any?(Shape.additions_for(b), & &1["why"]), "fixture has no gap — it proves nothing"

      ideas = Shape.additions_for(b, wants_only: true)
      assert ideas != []
      refute Enum.any?(ideas, & &1["why"])
    end

    test "a want that duplicates a gap is still withheld" do
      b = potluck_without_a_list()
      gap_cards = b |> Shape.additions_for() |> Enum.filter(& &1["why"]) |> Enum.map(& &1["card"])

      for a <- Shape.additions_for(b, wants_only: true), do: refute(a["card"] in gap_cards)
    end

    test "a skipped card is not offered, and the next one takes its place" do
      b = build(%{archetype: "gathering"})
      [first | _] = ideas = Shape.additions_for(b, wants_only: true)

      after_skip = Shape.additions_for(b, wants_only: true, skip: [first["card"]])
      refute first["card"] in Enum.map(after_skip, & &1["card"])
      # Skipped INSIDE the cap: the list stays full rather than shrinking.
      assert length(after_skip) == length(ideas)
    end
  end

  describe "it cannot take a page down" do
    test "an unusable page returns an empty rail, not an error" do
      for code <- [nil, "", "bad_code", "{not json"] do
        assert Shape.additions_for(build(%{raw_code: code})) == []
      end
    end

    test "every archetype can be asked, and none raises" do
      for a <- Archetype.all() do
        assert is_list(Shape.additions_for(build(%{archetype: a})))
      end
    end
  end
end
