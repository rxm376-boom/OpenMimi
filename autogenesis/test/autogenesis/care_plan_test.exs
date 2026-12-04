defmodule Autogenesis.CarePlanTest do
  @moduledoc """
  CARE-PLAN §1 (needs) + §2 (conditions) — the pure pieces: the vocabulary
  and its normalization, the aggregate, the needs_target mirror detection,
  the privacy gate on the payload, the hand-rolled-input repair, the facet
  scope, and the brief's needs lines. No DB.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{CapabilityPolicy, EventBrief, GuestPrivacy, Needs, NeedsRepair, Rsvps, Sandbox}

  describe "Needs.normalize/aggregate/summary" do
    test "keeps only the closed vocabulary, trims the note, drops blanks" do
      n =
        Needs.normalize(%{
          "dietary" => ["vegetarian", "vegetarian", "keto", :nut_allergy],
          "access" => ["step_free", "wheelchair"],
          "note" => "  severe – no cross-contamination  "
        })

      assert n == %{
               "dietary" => ["vegetarian", "nut_allergy"],
               "access" => ["step_free"],
               "note" => "severe – no cross-contamination"
             }

      assert Needs.normalize(%{"dietary" => [], "note" => "   "}) == %{}
      assert Needs.normalize(nil) == %{}
      refute Needs.any?(%{"dietary" => ["keto"]})
      assert Needs.any?(%{"note" => "x"})
    end

    test "aggregate counts keys across people; summary reads in vocabulary order" do
      counts =
        Needs.aggregate([
          %{"dietary" => ["vegetarian"]},
          %{"dietary" => ["vegetarian", "nut_allergy"], "access" => ["step_free"]},
          %{},
          nil
        ])

      assert counts == %{"vegetarian" => 2, "nut_allergy" => 1, "step_free" => 1}
      assert Needs.summary(counts) == "2 vegetarian · 1 nut allergy · 1 step-free access"
      assert Needs.summary(%{}) == nil
    end

    test "the vocabulary the client renders carries labels for both groups" do
      vocab = Needs.vocabulary()
      assert Enum.any?(vocab, &(&1["key"] == "gluten_free" and &1["label"] == "Gluten-free"))
      assert Enum.any?(vocab, &(&1["group"] == "access" and &1["key"] == "sign_language"))
    end
  end

  describe "the facet is mediated" do
    test "dietary/access/needs_note live in the needs group with a mediated scope" do
      assert CapabilityPolicy.group_for("dietary") == :needs
      assert CapabilityPolicy.group_for("access") == :needs
      assert CapabilityPolicy.scope_for(:needs, "dietary") == :mediated
    end
  end

  describe "needs_target (the counts mirror)" do
    test "only a seeded top-level key an Rsvp names is a target" do
      ast = %{
        "state" => %{"needs" => %{}, "headcount" => 0},
        "ui" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "Rsvp", "headcount_target" => "headcount", "needs_target" => "needs"},
            %{"type" => "Rsvp", "needs_target" => "unseeded"}
          ]
        }
      }

      assert Rsvps.needs_targets(ast) == ["needs"]
      assert Rsvps.headcount_targets(ast) == ["headcount"]
    end
  end

  describe "the RSVP payload's needs" do
    test "gate_rsvp keeps counts for everyone and people for hosts only" do
      build = %Sandbox.Build{id: 1, guest_privacy: "open", owner_id: 7, title: "Potluck"}

      payload = %{
        "needs" => %{
          "counts" => %{"vegetarian" => 1},
          "people" => [%{"key" => "tok1", "name" => "Priya", "dietary" => ["vegetarian"]}],
          "mine" => nil
        },
        "going" => [],
        "maybe" => [],
        "no" => [],
        "not_responded" => []
      }

      host = GuestPrivacy.gate_rsvp(payload, build, "7")
      assert length(host["needs"]["people"]) == 1

      guest = GuestPrivacy.gate_rsvp(payload, build, "tok2")
      assert guest["needs"]["counts"] == %{"vegetarian" => 1}
      assert guest["needs"]["people"] == []
    end
  end

  describe "EventBrief needs lines" do
    test "the brief counts only admitted going/maybe answers and names people for hosts" do
      build = %{
        title: "Potluck",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        capacity: nil,
        rsvp_closed: false,
        rsvp_deadline: nil
      }

      rows = [
        %{member_key: "1", status: "going", plus_ones: 0, approval: nil, needs: %{"dietary" => ["vegetarian"]}},
        %{
          member_key: "2",
          status: "maybe",
          plus_ones: 0,
          approval: nil,
          needs: %{"access" => ["step_free"], "note" => "wheelchair"}
        },
        %{member_key: "3", status: "no", plus_ones: 0, approval: nil, needs: %{"dietary" => ["vegan"]}},
        %{member_key: "4", status: "going", plus_ones: 0, approval: "pending", needs: %{"dietary" => ["kosher"]}}
      ]

      facts =
        EventBrief.assemble(build, %{}, %{}, rows, 4, ~D[2026-11-19], names: %{"1" => "Priya", "2" => "Lee"})

      assert facts.needs == %{"vegetarian" => 1, "step_free" => 1}
      assert Enum.any?(EventBrief.lines(facts), &(&1 == "Needs: 1 vegetarian · 1 step-free access"))
      block = EventBrief.prompt_block(facts)
      assert block =~ "Priya: Vegetarian"
      assert block =~ "Lee: Step-free access (wheelchair)"
      refute block =~ "kosher"
    end
  end

  describe "NeedsRepair" do
    @hand_rolled %{
      "state" => %{"guests" => []},
      "local" => %{"name" => "", "diet" => [], "dish" => ""},
      "actions" => %{
        "join" => %{
          "type" => "array_push",
          "target" => "guests",
          "value_source" => %{"name" => "$local.name", "diet" => "$local.diet", "dish" => "$local.dish"}
        }
      },
      "ui" => %{
        "type" => "Page",
        "children" => [
          %{"type" => "TextInput", "bind" => "$local.name", "nid" => "n1"},
          %{
            "type" => "MultiSelect",
            "bind" => "$local.diet",
            "nid" => "n2",
            "options" => [%{"value" => "vegetarian", "label" => "Vegetarian"}, "Vegan", "Gluten-free", "None"]
          },
          %{"type" => "TextInput", "bind" => "$local.dish", "nid" => "n3"},
          %{"type" => "Button", "action_id" => "join", "label" => "Join"}
        ]
      }
    }

    test "removes the dietary pick control, its value_source field and its local seed" do
      assert NeedsRepair.detect(@hand_rolled) == ["diet"]
      out = NeedsRepair.repair(@hand_rolled)
      types = Enum.map(out["ui"]["children"], & &1["type"])
      assert types == ["TextInput", "TextInput", "Button"]
      refute Map.has_key?(out["actions"]["join"]["value_source"], "diet")
      assert out["actions"]["join"]["value_source"]["dish"] == "$local.dish"
      refute Map.has_key?(out["local"], "diet")
      assert NeedsRepair.detect(out) == []
    end

    test "leaves a control alone when the stored field is read back or the draft is read elsewhere" do
      read_back =
        put_in(
          @hand_rolled,
          ["ui", "children"],
          @hand_rolled["ui"]["children"] ++
            [
              %{
                "type" => "List",
                "data_source" => "$state.guests",
                "template" => %{"type" => "Text", "content" => "$item.diet"}
              }
            ]
        )

      assert NeedsRepair.repair(read_back) == read_back

      gated =
        put_in(
          @hand_rolled,
          ["ui", "children"],
          @hand_rolled["ui"]["children"] ++
            [%{"type" => "Text", "content" => "Thanks", "visible_when" => "$local.diet"}]
        )

      assert NeedsRepair.repair(gated) == gated
    end

    test "a pick control with one dietary word is not a dietary input" do
      one = put_in(@hand_rolled, ["ui", "children", Access.at(1), "options"], ["Vegan", "Spicy", "Mild"])
      assert NeedsRepair.detect(one) == []
    end

    test "no routable template hand-rolls a dietary input" do
      for t <- Autogenesis.Templates.corpus() do
        ast = t["ast"] || t
        assert NeedsRepair.detect(ast) == [], "#{t["slug"]} still hand-rolls a dietary input"
      end
    end
  end

  describe "Conditions (pure)" do
    alias Autogenesis.Conditions

    test "event_date / in_window / outdoors" do
      dated = %{lifecycle: "dated", lifecycle_param: "2026-11-20", setting: "outdoor"}
      assert Conditions.event_date(dated, ~D[2026-11-15]) == ~D[2026-11-20]
      assert Conditions.days_to_go(dated, ~D[2026-11-15]) == 5
      assert Conditions.in_window?(dated, ~D[2026-11-15])
      refute Conditions.in_window?(dated, ~D[2026-11-01])
      refute Conditions.in_window?(dated, ~D[2026-11-21])
      assert Conditions.outdoors?(dated)
      refute Conditions.outdoors?(%{setting: "indoor"})
      refute Conditions.outdoors?(%{})

      weekly = %{lifecycle: "recurring", lifecycle_param: "weekly:thu"}
      assert Conditions.event_date(weekly, ~D[2026-09-01]) == ~D[2026-09-03]
      assert Conditions.event_date(%{lifecycle: "tbd", lifecycle_param: nil}, ~D[2026-09-01]) == nil
    end

    test "lines: rain and daylight speak only for outdoor events; a holiday always" do
      facts = %{
        "weather" => %{"label" => "Rain, 70% chance of rain, high 68°F", "date" => "2026-11-21", "precip_chance" => 70},
        "daylight" => %{"sunset" => "17:40", "dark_at_start" => true, "dark_before_end" => true, "minutes_of_light_at_start" => -20},
        "collisions" => %{"kind" => "holiday", "name" => "Thanksgiving Day"}
      }

      outdoor = Conditions.lines(facts, %{setting: "outdoor"})
      assert "Forecast for Sat: Rain, 70% chance of rain, high 68°F" in outdoor
      assert "Sunset is 5:40 PM – it will be dark by the start" in outdoor
      assert "It's Thanksgiving Day that day" in outdoor

      indoor = Conditions.lines(facts, %{setting: "indoor"})
      assert "Forecast for Sat: Rain, 70% chance of rain, high 68°F" in indoor
      refute Enum.any?(indoor, &String.starts_with?(&1, "Sunset"))
      assert Conditions.lines(%{}, %{}) == []
    end

    test "no pin, no readers — every reader is nil, never a raise" do
      build = %{id: 1, lifecycle: "dated", lifecycle_param: "2026-11-20", location: %{"name" => "Sam's"}, setting: "outdoor"}
      assert Conditions.weather(build, ~D[2026-11-19]) == nil
      assert Conditions.daylight(build, ~D[2026-11-19]) == nil
      assert Conditions.air(build, ~D[2026-11-20]) == nil
      assert Conditions.collisions(build, ~D[2026-11-19]) == nil
      assert Conditions.compute(build, ~D[2026-11-19]) == %{}
    end
  end

  describe "the desk reads conditions and needs" do
    test "rain on an outdoor event is an urgent heads-up row; needs get a row; indoors is quiet" do
      build = %{
        title: "Picnic",
        lifecycle: "dated",
        lifecycle_param: "2026-11-20",
        setting: "outdoor",
        capacity: nil,
        rsvp_closed: false,
        rsvp_deadline: nil
      }

      conditions = %{"weather" => %{"label" => "Rain, 70% chance of rain", "date" => "2026-11-20", "precip_chance" => 70}}
      rows = [%{member_key: "1", status: "going", plus_ones: 0, approval: nil, needs: %{"dietary" => ["vegan"]}}]
      facts = EventBrief.assemble(build, %{}, %{}, rows, 3, ~D[2026-11-17], conditions: conditions)
      desk = EventBrief.desk_from(build, facts, 3, [], %{}, ~D[2026-11-17])
      ids = Enum.map(desk["rows"], & &1["id"])
      assert "weather:rain:70" in ids
      weather = Enum.find(desk["rows"], &(&1["id"] == "weather:rain:70"))
      assert weather["urgent"]
      assert weather["action"]["topic"] == "weather"
      assert "needs" in ids

      indoor = EventBrief.assemble(Map.put(build, :setting, "indoor"), %{}, %{}, rows, 3, ~D[2026-11-17], conditions: conditions)
      desk2 = EventBrief.desk_from(Map.put(build, :setting, "indoor"), indoor, 3, [], %{}, ~D[2026-11-17])
      refute Enum.any?(Enum.map(desk2["rows"], & &1["id"]), &String.starts_with?(&1, "weather"))
      # the forecast is still a line to know
      assert "conditions" in Enum.map(desk2["rows"], & &1["id"])
    end
  end

  describe "Watchers (pure)" do
    alias Autogenesis.Watchers

    @outdoor %{title: "Picnic", setting: "outdoor", lifecycle: "dated", lifecycle_param: "2026-11-20", capacity: nil, rsvp_closed: false, rsvp_deadline: nil}

    test "weather: bands, chat vs blast, outdoors only, Mimi's voice" do
      facts = %{conditions: %{"weather" => %{"precip_chance" => 72, "date" => "2026-11-21", "label" => "Rain", "high" => 66, "unit" => "°F"}}, chat_count: 0}
      [c] = Watchers.concerns(facts, @outdoor)
      assert c.id == "weather:rain:70"
      assert c.severity == :urgent
      assert c.proposal.kind == :blast
      assert c.proposal.voice == :mimi
      assert c.title == "72% chance of rain Saturday"
      assert c.proposal.draft =~ "umbrella"

      [chat] = Watchers.concerns(Map.put(facts, :chat_count, 4), @outdoor)
      assert chat.proposal.kind == :chat

      [mild] = Watchers.concerns(put_in(facts, [:conditions, "weather", "precip_chance"], 55), @outdoor)
      assert mild.id == "weather:rain:50" and mild.severity == :attention

      assert Watchers.concerns(facts, Map.put(@outdoor, :setting, "indoor")) == []
      assert Watchers.concerns(put_in(facts, [:conditions, "weather", "precip_chance"], 20), @outdoor) == []
    end

    test "heat and air, daylight" do
      hot = %{conditions: %{"weather" => %{"high" => 94, "unit" => "°F", "date" => "2026-11-20"}}, chat_count: 0}
      [c] = Watchers.concerns(hot, @outdoor)
      assert c.id == "heat:94" and c.family == "weather"

      smoky = %{conditions: %{"air" => %{"aqi" => 150, "category" => "Unhealthy"}}, chat_count: 1}
      [a] = Watchers.concerns(smoky, @outdoor)
      assert a.id == "air:aqi" and a.severity == :urgent and a.proposal.kind == :chat

      dark = %{conditions: %{"daylight" => %{"sunset" => "17:40", "dark_at_start" => true, "minutes_of_light_at_start" => -30}}}
      [d] = Watchers.concerns(dark, @outdoor)
      assert d.id == "daylight" and d.proposal.kind == :details
      assert d.title == "Dark by the start – sunset is 5:40 PM"
      assert Watchers.concerns(dark, Map.put(@outdoor, :setting, "indoor")) == []
    end

    # THE FLOOR (Sep 2026). The host declared a number below which the event
    # does not happen, and a moment to judge it by. One watcher, two moments:
    # words while there is still time, the act once there is not. Silent on
    # every event without a floor, which is nearly all of them.
    test "shortfall: silent unless BOTH a floor and a deadline are declared" do
      base = %{
        id: 1, title: "Bowling", outcome_kind: "headcount", outcome_target: "12",
        outcome_floor: nil, rsvp_deadline: nil, lifecycle: "dated", lifecycle_param: nil,
        archetype: "gathering", cost_currency: nil, cancelled_at: nil, setting: "indoor"
      }

      facts = %{counts: %{going: 3}}
      today = ~D[2026-09-11]

      assert Watchers.shortfall(facts, base, today) == []
      assert Watchers.shortfall(facts, %{base | outcome_floor: "10"}, today) == []
      assert Watchers.shortfall(facts, %{base | rsvp_deadline: "2026-09-20"}, today) == []

      both = %{base | outcome_floor: "10", rsvp_deadline: "2026-09-20"}
      assert [%{family: "shortfall"}] = Watchers.shortfall(facts, both, today)

      # Above the floor, and once it is off, there is nothing to say.
      assert Watchers.shortfall(%{counts: %{going: 11}}, both, today) == []
      assert Watchers.shortfall(facts, %{both | cancelled_at: ~U[2026-09-10 00:00:00Z]}, today) == []
    end

    test "shortfall: words before the deadline, the act after it" do
      build = %{
        id: 1, title: "Bowling", outcome_kind: "headcount", outcome_target: "12",
        outcome_floor: "10", rsvp_deadline: "2026-09-20", lifecycle: "dated",
        lifecycle_param: nil, archetype: "gathering", cost_currency: nil,
        cancelled_at: nil, setting: "indoor"
      }

      facts = %{counts: %{going: 7}}

      # Nine days out: there is still time, so the proposal is WORDS, and they
      # go to the people who have not answered.
      [ahead] = Watchers.shortfall(facts, build, ~D[2026-09-11])
      assert ahead.severity == :attention
      assert ahead.proposal.kind == :blast
      assert ahead.proposal.audience == "not_responded"
      assert ahead.proposal.draft =~ "3 more people"
      refute ahead.proposal.draft =~ "cancel"

      # Two days out it is urgent, and the same row.
      [near] = Watchers.shortfall(facts, build, ~D[2026-09-18])
      assert near.severity == :urgent
      assert near.proposal.kind == :blast

      # Past it there is nothing left to fix, so the proposal is the ACT.
      [after_] = Watchers.shortfall(facts, build, ~D[2026-09-22])
      assert after_.severity == :urgent
      assert after_.proposal.kind == :act
      assert after_.proposal.verb == "call_off"
      assert after_.proposal.confirm["ok"] == "Call it off"

      # One decision, not a daily nag: the id does not move with the day.
      [later] = Watchers.shortfall(facts, build, ~D[2026-09-30])
      assert later.id == after_.id
    end

    # People and money take the SAME path — Outcome normalises both into
    # {at, floor, short?} — and only the units and the words differ.
    test "shortfall: an amount event is the same rule in money" do
      drive = %{
        id: 2, title: "The house", outcome_kind: "amount", outcome_target: "800",
        # UX-AUDIT-9: a fundraiser is a DATED event that declares an amount
        # outcome. The floor is judged by the RSVP deadline every other event
        # uses, now that a drive has no deadline of its own.
        outcome_floor: "800", rsvp_deadline: "2026-09-14", lifecycle: "dated",
        lifecycle_param: "2026-09-14", archetype: "gathering", cost_currency: "GBP",
        cancelled_at: nil, setting: "indoor"
      }

      # A goal drive has no RSVP; its deadline is the lifecycle's own.
      [ahead] = Watchers.shortfall(%{amount_at: 640}, drive, ~D[2026-09-11])
      assert ahead.title =~ "£160"
      assert ahead.proposal.draft =~ "chip in"

      [done] = Watchers.shortfall(%{amount_at: 640}, drive, ~D[2026-09-20])
      assert done.proposal.verb == "call_off"
      # Softer than a cancellation: a fund that fell short was not called off
      # by anybody, it just did not get there.
      assert done.proposal.args["reason"] =~ "didn't reach £800"
      refute done.proposal.args["reason"] =~ "Not enough of us"

      assert Watchers.shortfall(%{amount_at: 900}, drive, ~D[2026-09-20]) == []
    end

    test "coverage: a need with nothing matching on the bring list — only when there IS a list" do
      facts = %{needs: %{"vegetarian" => 2, "nut_allergy" => 1}, claim_items: ["Sam's chili", "Priya cornbread", "Nut-free brownies"]}
      [c] = Watchers.concerns(facts, @outdoor)
      assert c.id == "coverage:vegetarian"
      assert c.severity == :attention
      assert c.proposal.kind == :blast and c.proposal.topic == "needs" and c.proposal.voice == :host
      assert c.title == "2 vegetarian coming – nothing vegetarian on the list"
      refute c.proposal.draft =~ "Priya"

      covered = Map.put(facts, :claim_items, ["Veggie lasagna", "Nut-free brownies"])
      assert Watchers.concerns(covered, @outdoor) == []
      assert Watchers.concerns(Map.put(facts, :claim_items, []), @outdoor) == []
    end

    # The match used to be String.contains?, so a row that said it was NOT
    # vegetarian read as a vegetarian dish and the watcher went SILENT with
    # four vegetarians coming. Silence is this watcher's worst failure, so
    # each pair below must flip: the negated form speaks, the plain form does
    # not. A synonym that is itself a negative claim ("no nuts", "nut-free")
    # must keep counting as coverage -- the lookback starts before the phrase.
    test "coverage: a NEGATED mention is not coverage" do
      speaks = fn items ->
        f = %{needs: %{"vegetarian" => 4}, claim_items: items}
        Enum.map(Watchers.concerns(f, @outdoor), & &1.id)
      end

      assert speaks.(["Roast turkey - not vegetarian"]) == ["coverage:vegetarian"]
      assert speaks.(["Cheese board, non-vegetarian"]) == ["coverage:vegetarian"]
      assert speaks.(["Veggie wellington"]) == []

      # Clause-scoped: a negation must not reach past punctuation, and the
      # rows are one haystack joined with "|", so it must not cross rows.
      assert speaks.(["Chilli - no meat, vegetarian friendly"]) == []
      assert speaks.(["Turkey - not vegetarian", "Veggie chilli"]) == []
    end

    test "coverage: negative-form synonyms still count, and walnuts do not" do
      nuts = fn items ->
        f = %{needs: %{"nut_allergy" => 1}, claim_items: items}
        Enum.map(Watchers.concerns(f, @outdoor), & &1.id)
      end

      assert nuts.(["Nut-free brownies"]) == []
      assert nuts.(["Brownies - contains no nuts"]) == []
      assert nuts.(["Walnut brownies"]) == ["coverage:nut_allergy"]

      dairy = %{needs: %{"dairy_free" => 2}, claim_items: ["Mash - no dairy"]}
      assert Watchers.concerns(dairy, @outdoor) == []
    end

    # DOCTRINE-AUDIT §10a. With claims.diet declared the watcher stops reading
    # words and reads what the dish SAID it was. Two things only tags can do:
    # see a vegetarian dish nobody described ("Sweet potato casserole"), and
    # work at all on a page not written in English.
    test "coverage: declared dish tags answer the need" do
      spec =
        Autogenesis.Claims.spec(%{
          "claims" => %{
            "source" => "courses",
            "item" => "label",
            "needed" => "needed",
            "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name", "diet" => "dietary"}
          }
        })

      courses = [%{"id" => "m", "label" => "Main", "needed" => 1}]

      speaks = fn dishes, need ->
        items = Autogenesis.Claims.parse_items(courses, dishes, spec)
        facts = %{needs: %{need => 3}, claim_items: Enum.map(items, & &1.item), claims: items}
        Enum.map(Watchers.concerns(facts, @outdoor), & &1.id)
      end

      casserole = [%{"course_id" => "m", "name" => "A", "dish" => "Sweet potato casserole", "dietary" => ["vegetarian"]}]
      french = [%{"course_id" => "m", "name" => "A", "dish" => "Tarte aux legumes", "dietary" => ["vegetarian"]}]

      assert speaks.(casserole, "vegetarian") == []
      assert speaks.(french, "vegetarian") == []

      # A vegan dish feeds a vegetarian and someone off dairy; not the reverse.
      vegan = [%{"course_id" => "m", "name" => "A", "dish" => "Pie", "dietary" => ["vegan"]}]
      assert speaks.(vegan, "vegetarian") == []
      assert speaks.(vegan, "dairy_free") == []
      veg = [%{"course_id" => "m", "name" => "A", "dish" => "Cheese pie", "dietary" => ["vegetarian"]}]
      assert speaks.(veg, "vegan") == ["coverage:vegan"]

      # The allergy inversion: the guest is nut_allergy, the dish is nut_free.
      assert speaks.([%{"course_id" => "m", "name" => "A", "dish" => "Brownies", "dietary" => ["nut_free"]}], "nut_allergy") == []
      assert speaks.([%{"course_id" => "m", "name" => "A", "dish" => "Brownies"}], "nut_allergy") == ["coverage:nut_allergy"]
    end

    # Once ANY claimed row carries a tag the page is using the vocabulary, so a
    # dish that tagged nothing must not answer a need through its own NAME.
    test "coverage: tags are authoritative once the page is using them" do
      spec =
        Autogenesis.Claims.spec(%{
          "claims" => %{
            "source" => "courses",
            "item" => "label",
            "needed" => "needed",
            "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name", "diet" => "dietary"}
          }
        })

      courses = [%{"id" => "m", "label" => "Main", "needed" => 1}, %{"id" => "p", "label" => "Pud", "needed" => 1}]

      ids = fn dishes, need ->
        items = Autogenesis.Claims.parse_items(courses, dishes, spec)
        facts = %{needs: %{need => 2}, claim_items: Enum.map(items, & &1.item), claims: items}
        Enum.map(Watchers.concerns(facts, @outdoor), & &1.id)
      end

      liar = %{"course_id" => "m", "name" => "B", "dish" => "Vegetarian-style gravy", "dietary" => []}
      real = %{"course_id" => "p", "name" => "C", "dish" => "Sorbet", "dietary" => ["vegan"]}

      # The gravy's NAME says vegetarian and its tags say nothing — but the
      # sorbet is vegan, and a vegan pudding does feed a vegetarian.
      assert ids.([liar, real], "vegetarian") == []
      assert ids.([liar, real], "gluten_free") == ["coverage:gluten_free"]

      # Nothing tagged anywhere: the words answer again, for every page that
      # declares no diet field and every build that predates it.
      assert ids.([%{"course_id" => "m", "name" => "B", "dish" => "Veggie wellington"}], "vegetarian") == []
    end

    # " gf" carried a leading space to avoid matching inside a word, which made
    # detection depend on WHERE in the row the label sat: "GF stuffing" (first
    # thing on the row) was missed and "sage and gf stuffing" was found.
    test "coverage: a label is found wherever it sits in the row" do
      gf = fn items ->
        f = %{needs: %{"gluten_free" => 2}, claim_items: items}
        Enum.map(Watchers.concerns(f, @outdoor), & &1.id)
      end

      assert gf.(["GF stuffing"]) == []
      assert gf.(["Sage and gf stuffing"]) == []
      assert gf.(["Roast potatoes"]) == ["coverage:gluten_free"]
    end

    test "access: a need with no mention in the details or page → tell the host, name the guest to the host only" do
      facts = %{needs: %{"step_free" => 1}, needs_people: [%{name: "Lee", access: ["step_free"], dietary: []}], page_text: "Bring a dish and a smile", details_line: "7 PM · at Sam's"}
      [c] = Watchers.concerns(facts, @outdoor)
      assert c.id == "access:step_free" and c.about == ["Lee"] and c.proposal.kind == :details
      assert c.detail =~ "Lee"

      mentioned = Map.put(facts, :page_text, "Ground floor, no stairs — step-free from the street.")
      assert Watchers.concerns(mentioned, @outdoor) == []
    end

    test "questions in the chat, holiday collisions, and the headline" do
      facts = %{open_questions: [%{id: 9, from: "Ann", body: "Is there parking nearby?"}], conditions: %{"collisions" => %{"kind" => "holiday", "name" => "Thanksgiving Day", "date" => "2026-11-26"}}}
      cs = Watchers.concerns(facts, @outdoor)
      # FACTS-HANDOFF §3: the concern id carries its SOURCE now, because a
      # question reaches the host from two places and a page row id and a chat
      # message id can be the same string. A row with no `source` at all — which
      # is every caller before that pass — reads as chat.
      assert Enum.map(cs, & &1.id) == ["questions:chat:9", "collision:2026-11-26"]
      assert hd(cs).proposal.kind == :chat
      assert List.last(cs).severity == :info
      assert Watchers.headline(cs) == "1 thing to sort"
      assert Watchers.headline([]) == "On track"
      assert Watchers.headline(cs, 2) == "3 things to sort"
    end
  end

  describe "the desk is a view over the concerns" do
    test "concern rows lead, carry the proposal as the action, and set the headline; the push leads with them" do
      # UX-AUDIT-8 H1: a time and a place, because this test is about the weather
      # and coverage concerns leading, and an event three days out with no
      # address now outranks both - correctly, and not what is being pinned here.
      build = %{title: "Picnic", setting: "outdoor", lifecycle: "dated", lifecycle_param: "2026-11-20", capacity: nil, rsvp_closed: false, rsvp_deadline: nil, start_time: "18:00", location: %{"name" => "The park"}, arrival_note: "By the gate"}
      conditions = %{"weather" => %{"precip_chance" => 75, "date" => "2026-11-20", "label" => "Rain, 75% chance of rain", "high" => 60, "unit" => "°F"}}
      rows = [%{member_key: "1", status: "going", plus_ones: 0, approval: nil, needs: %{"dietary" => ["vegan"]}}]
      state = %{"dishes" => [%{"name" => "Chili", "claimed_by" => "Sam"}]}
      facts = EventBrief.assemble(build, %{}, state, rows, 3, ~D[2026-11-17], conditions: conditions)
      desk = EventBrief.desk_from(build, facts, 3, [], %{}, ~D[2026-11-17])

      ids = Enum.map(desk["rows"], & &1["id"])
      assert Enum.take(ids, 2) == ["weather:rain:70", "coverage:vegan"]
      weather = hd(desk["rows"])
      assert weather["action"]["kind"] == "blast" and weather["action"]["voice"] == "mimi"
      assert weather["urgent"] and weather["label"] == "Heads-up"
      # the old phase row for the same situation is not doubled
      refute "weather" in ids
      assert desk["headline"] =~ "things to sort"
      assert desk["care"]["weather"] == false
      assert Enum.map(desk["concerns"], & &1["id"]) == ["weather:rain:70", "coverage:vegan"]

      assert EventBrief.push_body(facts, build) =~ "75% chance of rain"
      assert EventBrief.prompt_block(facts) =~ "CONCERNS"
    end
  end
end
