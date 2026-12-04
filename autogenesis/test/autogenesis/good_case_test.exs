defmodule Autogenesis.GoodCaseTest do
  @moduledoc """
  GOOD-CASE §0 and §1 — what Mimi says when nothing is wrong, and who it can
  say it to by name.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Claims, Rsvps, Watchers}

  # ── §1: the roundup ────────────────────────────────────────────────────────

  defp facts(overrides \\ %{}) do
    Map.merge(
      %{
        title: "Friendsgiving",
        days_to_go: 1,
        when_line: "It's tomorrow at 6pm",
        details_line: "Maya's place, 14 Elm St",
        counts: %{going: 9, maybe: 2, no: 1, headcount: 11, responded: 12},
        unclaimed: [{"dishes", ["a dessert", "a salad"]}],
        agenda: [],
        transport_asked: false,
        transport: %{need: 0, driving: 0, seats: 0, answered: 0}
      },
      overrides
    )
  end

  defp build(overrides \\ %{}), do: Map.merge(%{title: "Friendsgiving", lifecycle: "dated"}, overrides)

  defp roundup(f \\ facts(), b \\ build()), do: Watchers.roundup(f, b, ~D[2026-09-05])

  describe "when it fires" do
    test "the day before a dated event" do
      assert [%{family: "roundup"}] = roundup()
    end

    test "not two days out — coverage and transport say that better" do
      assert roundup(facts(%{days_to_go: 2})) == []
      assert roundup(facts(%{days_to_go: 5})) == []
    end

    test "not after it has happened" do
      assert roundup(facts(%{days_to_go: 0})) == []
      assert roundup(facts(%{days_to_go: -1})) == []
    end

    test "not on shapes with no tomorrow to write about" do
      for shape <- ["tbd"] do
        assert roundup(facts(), build(%{lifecycle: shape})) == [], "fired on #{shape}"
      end
    end

    test "the shape is read from FACTS, so the synthetic-build callers agree" do
      # `push_body/1` and `prompt_block/1` hand the watchers a synthetic build
      # (`%{}` and `%{title:, setting:}`). A watcher reading `build.lifecycle`
      # is right on the desk and nil everywhere else, which would have made the
      # tbd exclusion silently inert on exactly those paths.
      for shape <- ["tbd"] do
        assert roundup(facts(%{lifecycle: shape}), %{}) == [], "fired on #{shape} via facts"
      end

      assert [_] = roundup(facts(%{lifecycle: "dated"}), %{})
    end

    test "not without a time to name" do
      assert roundup(facts(%{when_line: nil})) == []
      assert roundup(facts(%{when_line: ""})) == []
    end

    test "not when the host already wrote to them today" do
      assert roundup(facts(%{last_blast: %{message: "see you all", ago: "3h ago"}})) == []
      assert roundup(facts(%{last_blast: %{message: "see you all", ago: "40 min ago"}})) == []
    end

    test "but a blast from days ago does not hold it back" do
      assert [_] = roundup(facts(%{last_blast: %{message: "old news", ago: "4d ago"}}))
    end

    test "not while a change nobody has been told about is outstanding" do
      # A cheerful "here's where we're at" that omits the moved date is not
      # lower priority than the announce row — it is actively misleading.
      assert roundup(facts(%{announce: %{id: "announce:abc", changes: [:when], draft: "we moved"}})) == []
    end
  end

  describe "what it is" do
    test "attention, so Care delivers it — the desk is what makes it unurgent" do
      [c] = roundup()

      # `urgent` and `pushable` are the same lever. :info would have been
      # silent: on the desk, never pushed. The roundup is about TOMORROW, so it
      # keeps :attention and `desk_from` forces urgent: false on the family,
      # exactly as it already does for the arc's hello and closing.
      assert c.severity == :attention
      assert Watchers.rank(c.severity) >= 1
      assert c.family == "roundup"
    end

    test "about everyone — the first concern that is not the host's to-do list" do
      assert [%{about: :everyone}] = roundup()
    end

    test "goes to the people who are coming, never to everyone" do
      [%{proposal: p}] = roundup()

      assert p.audience == "coming"
      assert p.kind == :blast
      assert p.voice == :host
      # A non-responder needs the chase, not tomorrow's plan.
      refute p.audience == "everyone"
      refute p.audience == "not_responded"
    end

    test "the draft carries the time, the place and what is still open" do
      [%{proposal: %{draft: draft}}] = roundup()

      assert draft =~ "It's tomorrow at 6pm"
      assert draft =~ "Maya's place"
      assert draft =~ "a dessert"
      assert draft =~ "a salad"
    end

    test "the draft reads as sentences, not as joined fragments" do
      [%{proposal: %{draft: draft}}] =
        roundup(facts(%{agenda: [%{title: "drinks"}, %{title: "food"}]}))

      # Every line is written without knowing what follows it and several
      # arrive already punctuated or not. These two are the exact defects the
      # first draft shipped with, and only rendering the sentence caught them.
      # The details line arrives WITHOUT terminal punctuation and the agenda
      # line follows it — this is the join that was producing
      # "14 Elm St We start with drinks".
      assert draft =~ "14 Elm St. We start with drinks. Still to sort"
      refute draft =~ "Tomorrow: It's tomorrow"
      refute draft =~ ".."
      refute draft =~ " ."
      assert String.ends_with?(draft, "See you there.")
    end

    test "at d-1 the time line is not prefixed, because it already says tomorrow" do
      [%{proposal: %{draft: draft}}] = roundup()

      assert String.starts_with?(draft, "It's tomorrow at 6pm.")
    end

    test "an event with nothing open still has something to say" do
      [%{proposal: %{draft: draft}}] = roundup(facts(%{unclaimed: []}))

      assert draft =~ "It's tomorrow at 6pm"
      refute draft =~ "Still to sort"
    end

    test "spare seats are offered only when the page asked and someone has room" do
      offered = fn f -> hd(roundup(f)).proposal.draft =~ "spare seats" end

      refute offered.(facts())
      refute offered.(facts(%{transport_asked: true, transport: %{need: 2, driving: 0, seats: 0, answered: 2}}))
      refute offered.(facts(%{transport_asked: true, transport: %{need: 0, driving: 1, seats: 3, answered: 1}}))
      assert offered.(facts(%{transport_asked: true, transport: %{need: 2, driving: 1, seats: 3, answered: 3}}))
    end
  end

  describe "the id is a fingerprint, which is what gives recurring its rule" do
    test "an unchanged event produces the same id twice" do
      # watch_fired delivers one id once, so a weekly event whose Thursday never
      # changes is delivered once and then goes quiet — with no new state.
      assert hd(roundup()).id == hd(roundup()).id
    end

    test "a moved time, a new venue or a new open item makes it a new concern" do
      base = hd(roundup()).id

      refute hd(roundup(facts(%{when_line: "It's tomorrow at 7pm"}))).id == base
      refute hd(roundup(facts(%{details_line: "The park"}))).id == base
      refute hd(roundup(facts(%{unclaimed: [{"dishes", ["a dessert"]}]}))).id == base
    end
  end

  # Until Sep 17 2026 the roundup could never send without a tap. The owner
  # ruled it the host's to hand over – "the plan for tomorrow is something Mimi
  # should obviously be able to do" – so it is a family, off by default.
  describe "it is registered, and sends by itself only when handed over" do
    test "the watcher runs as part of the set" do
      ids = Watchers.concerns(facts(), build()) |> Enum.map(& &1.family)
      assert "roundup" in ids
    end

    test "roundup is an act family, off until the host hands it over" do
      assert "roundup" in Autogenesis.Manager.act_families()
      refute Autogenesis.Manager.acts?(%{"act" => %{"on" => true}}, "roundup")
      assert Autogenesis.Manager.acts?(%{"act" => %{"on" => true, "roundup" => true}}, "roundup")
    end
  end

  describe "the coming audience" do
    test "is a declared audience, so the Blast can address it" do
      assert "coming" in Rsvps.audiences()
    end
  end

  # ── §0: identity on the bring list ─────────────────────────────────────────

  describe "who is on the list" do
    @spec_via %{
      source: "courses",
      item: "item",
      needed: nil,
      category: nil,
      holder: nil,
      via: %{source: "dishes", key: "course_id", who: "name", match: "id"}
    }

    @spec_holder %{
      source: "jobs",
      item: "title",
      needed: nil,
      category: nil,
      holder: "claimed_by",
      via: nil
    }

    test "a quota fill stamped by claim_assign carries its member key" do
      rows = [%{"id" => "c1", "item" => "Dessert"}]
      fills = [%{"course_id" => "c1", "name" => "Jason", "member_key" => "42"}]

      [item] = Claims.parse_items(rows, fills, @spec_via)

      assert item.holders == ["Jason"]
      assert item.people == [%{name: "Jason", key: "42"}]
    end

    test "a fill with no stamp reports no key rather than guessing one" do
      # Matching a name back to the roster is the inference this platform
      # refuses everywhere else, and it breaks the first time two guests are
      # both called Sam.
      rows = [%{"id" => "c1", "item" => "Dessert"}]
      fills = [%{"course_id" => "c1", "name" => "Sam"}]

      [item] = Claims.parse_items(rows, fills, @spec_via)

      assert item.people == [%{name: "Sam", key: nil}]
    end

    test "a one-per-row holder is a name the guest typed, and has no key today" do
      rows = [%{"title" => "Bring ice", "claimed_by" => "Priya"}]

      [item] = Claims.parse_items(rows, [], @spec_holder)

      assert item.holders == ["Priya"]
      assert item.people == [%{name: "Priya", key: nil}]
      assert item.claimed?
    end

    test "an unclaimed row has nobody on it" do
      rows = [%{"title" => "Bring ice"}]

      [item] = Claims.parse_items(rows, [], @spec_holder)

      assert item.people == []
      assert item.holders == []
      refute item.claimed?
    end

    test "holders stays exactly the names, in order, for every existing reader" do
      rows = [%{"id" => "c1", "item" => "Dessert"}]
      fills = [
        %{"course_id" => "c1", "name" => "Jason", "member_key" => "42"},
        %{"course_id" => "c1", "name" => "Ana"}
      ]

      [item] = Claims.parse_items(rows, fills, @spec_via)

      assert item.holders == ["Jason", "Ana"]
      assert item.people == [%{name: "Jason", key: "42"}, %{name: "Ana", key: nil}]
    end
  end


  # ── §0 write side: the DECLARED identity field ─────────────────────────────
  #
  # The plan called for stamping "member_key" in ActionExecutor's write path.
  # The templates say otherwise: eleven of the thirteen claim exemplars ALREADY
  # write $context.caller_id onto the claim row, beside the name. Nothing was
  # missing from the write — what was missing was the pointer's ability to say
  # which field holds it. So this is a declaration, a read and a repair, and
  # the executor is untouched.

  defp spec_one_per_row(overrides \\ %{}) do
    Map.merge(
      %{source: "jobs", item: "title", needed: nil, category: nil, holder: "claimed_by_name", holder_key: "claimed_by", via: nil},
      overrides
    )
  end

  defp spec_quota(via_overrides \\ %{}) do
    %{
      source: "courses",
      item: "item",
      needed: nil,
      category: nil,
      holder: nil,
      holder_key: nil,
      via: Map.merge(%{source: "dishes", key: "course_id", who: "name", who_key: "user_id", match: "id"}, via_overrides)
    }
  end

  describe "the declared identity field" do
    test "a one-per-row claim is keyed by the field the pointer declares" do
      rows = [%{"title" => "Bring ice", "claimed_by_name" => "Priya", "claimed_by" => "42"}]

      [item] = Claims.parse_items(rows, [], spec_one_per_row())

      assert item.holders == ["Priya"]
      assert item.people == [%{name: "Priya", key: "42"}]
    end

    test "a quota fill is keyed by via.who_key when nothing stamped it" do
      rows = [%{"id" => "c1", "item" => "Dessert"}]
      fills = [%{"course_id" => "c1", "name" => "Jason", "user_id" => "42"}]

      [item] = Claims.parse_items(rows, fills, spec_quota())

      assert item.people == [%{name: "Jason", key: "42"}]
    end

    test "a stamped member_key still wins over the declared field" do
      # claim_assign seats somebody: the row it writes is authoritative about
      # who the seat is for.
      rows = [%{"id" => "c1", "item" => "Dessert"}]
      fills = [%{"course_id" => "c1", "name" => "Ana", "user_id" => "7", "member_key" => "42"}]

      [item] = Claims.parse_items(rows, fills, spec_quota())

      assert item.people == [%{name: "Ana", key: "42"}]
    end

    test "a key that is just the name over again is not an identity" do
      rows = [%{"title" => "Bring ice", "claimed_by" => "Priya"}]

      [item] = Claims.parse_items(rows, [], spec_one_per_row(%{holder: "claimed_by", holder_key: "claimed_by"}))

      assert item.people == [%{name: "Priya", key: nil}]
    end

    test "the pointer parses both spellings" do
      assert %{holder: "claimed_by_name", holder_key: "claimed_by"} =
               Claims.spec(%{"claims" => %{"source" => "jobs", "holder" => "claimed_by_name", "holder_key" => "claimed_by"}})

      assert %{via: %{who_key: "user_id"}} =
               Claims.spec(%{
                 "claims" => %{
                   "source" => "courses",
                   "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name", "who_key" => "user_id"}
                 }
               })
    end

    test "holder_key is dropped with the shape it belongs to" do
      assert %{holder_key: nil} =
               Claims.spec(%{
                 "claims" => %{
                   "source" => "courses",
                   "holder_key" => "nonsense",
                   "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name"}
                 }
               })
    end
  end

  defp validate_claims(claims) do
    Autogenesis.ClaimsValidator.validate(%{
      "claims" => claims,
      "state" => %{"jobs" => [], "dishes" => [], "courses" => []}
    })
  end

  describe "the validator on the identity field" do
    test "accepts a declared key beside a declared name" do
      assert :ok =
               validate_claims(%{"source" => "jobs", "item" => "title", "holder" => "claimed_by_name", "holder_key" => "claimed_by"})
    end

    test "rejects the name field and the key field being the same field" do
      assert {:error, errs} =
               validate_claims(%{"source" => "jobs", "item" => "title", "holder" => "claimed_by", "holder_key" => "claimed_by"})

      assert Enum.any?(errs, &String.contains?(&1, "holder_key"))
    end

    test "rejects the same collision inside via" do
      assert {:error, errs} =
               validate_claims(%{
                 "source" => "courses",
                 "via" => %{"source" => "dishes", "key" => "course_id", "who" => "name", "who_key" => "name"}
               })

      assert Enum.any?(errs, &String.contains?(&1, "via.who_key"))
    end

    test "rejects a non-string key" do
      assert {:error, _} = validate_claims(%{"source" => "jobs", "holder" => "claimed_by_name", "holder_key" => 3})
    end
  end

  defp repair_ast(actions, claims) do
    Autogenesis.ClaimsRepair.repair(%{
      "state" => %{"jobs" => [], "wishes" => []},
      "actions" => actions,
      "claims" => claims
    })
  end

  describe "the repair infers the identity field from the page's own claim action" do
    test "fills holder_key in from the step that SETS the holder" do
      ast =
        repair_ast(
          %{
            "claim" => %{
              "type" => "array_update",
              "target" => "jobs",
              "update_payload" => %{"claimed_by" => "$context.caller_id", "claimed_by_name" => "$context.caller_name"}
            }
          },
          %{"source" => "jobs", "item" => "title", "holder" => "claimed_by_name"}
        )

      assert %{"claims" => %{"holder_key" => "claimed_by"}} = ast
    end

    test "ignores the insert that seeds an empty holder, so gift-exchange is not a tie" do
      # The wish INSERT stamps the wish's OWNER with caller_id and seeds
      # "claimed_by_name" empty; only the CLAIM sets a holder. Counting both
      # steps made this ambiguous and declared nothing.
      ast =
        repair_ast(
          %{
            "add" => %{
              "type" => "collection_insert",
              "collection" => "wishes",
              "value_source" => %{
                "owner_id" => "$context.caller_id",
                "owner_name" => "$context.caller_name",
                "claimed_by_id" => "",
                "claimed_by_name" => ""
              }
            },
            "claim" => %{
              "type" => "collection_update",
              "collection" => "wishes",
              "update_payload" => %{"claimed_by_id" => "$context.caller_id", "claimed_by_name" => "$context.caller_name"}
            }
          },
          %{"source" => "wishes", "item" => "item", "holder" => "claimed_by_name"}
        )

      assert %{"claims" => %{"holder_key" => "claimed_by_id"}} = ast
    end

    test "declares nothing when the holder is a typed-in name" do
      ast =
        repair_ast(
          %{"claim" => %{"type" => "array_set_field", "target" => "jobs", "field" => "claimed_by", "value" => "$local.who"}},
          %{"source" => "jobs", "item" => "title", "holder" => "claimed_by"}
        )

      refute Map.has_key?(ast["claims"], "holder_key")
    end

    test "never overwrites a declaration" do
      ast =
        repair_ast(
          %{
            "claim" => %{
              "type" => "array_update",
              "target" => "jobs",
              "update_payload" => %{"claimed_by" => "$context.caller_id", "claimed_by_name" => "$context.caller_name"}
            }
          },
          %{"source" => "jobs", "holder" => "claimed_by_name", "holder_key" => "chosen_by_hand"}
        )

      assert %{"claims" => %{"holder_key" => "chosen_by_hand"}} = ast
    end
  end

  defp strip_identity(%{} = c) do
    c
    |> Map.delete("holder_key")
    |> then(fn m -> if is_map(m["via"]), do: Map.put(m, "via", Map.delete(m["via"], "who_key")), else: m end)
  end

  # A HOST-ASSIGNED holder is a third shape, and the repair deliberately cannot
  # see it. Its evidence rule is narrow on purpose: the SAME step that sets the
  # holder must also write "$context.caller_id" — the self-claim signature. When
  # the HOST hands a row to somebody else the id comes from the payload
  # ("$action_payload.member") and no amount of looking will tell the repair
  # which field is the identity. showcase-day is that shape: an owner_only
  # assign_slot writes presenter_id from the chosen person, and declaring it is
  # what lets the desk name who is presenting.
  #
  # So the invariant is NOT equality. It is: the exemplar may declare a key the
  # repair cannot infer, and must NEVER declare one that CONTRADICTS a key the
  # repair does infer. That keeps the anti-drift value — a wrong declaration
  # where the repair has an opinion still fails — while allowing the shape.
  # A template that declares nothing where the repair DOES infer still fails
  # too: that is a real omission, not a third shape.
  @assigned_not_self_claimed ~w(showcase-day)

  defp assert_identity_agrees(slug, field, declared, inferred) do
    cond do
      declared == inferred ->
        :ok

      is_nil(inferred) and not is_nil(declared) ->
        assert slug in @assigned_not_self_claimed,
               "#{slug}: declares #{field} #{inspect(declared)} but the repair infers nothing. " <>
                 "That is legitimate ONLY when the HOST assigns the row rather than the " <>
                 "claimer taking it — add the slug to @assigned_not_self_claimed here with " <>
                 "the owner_only action that proves it, or fix the claim action so the step " <>
                 "that sets the holder also writes $context.caller_id."

      true ->
        flunk(
          "#{slug}: declares #{field} #{inspect(declared)}, the repair infers #{inspect(inferred)}"
        )
    end
  end

  describe "every exemplar that stores an identity declares it" do
    test "the claim exemplars say exactly what the repair would infer" do
      claim_templates =
        Autogenesis.Templates.corpus()
        |> Enum.map(fn t -> {t["slug"], t["ast"] || %{}} end)
        |> Enum.filter(fn {_slug, ast} -> match?(%{"source" => _}, ast["claims"]) end)

      assert length(claim_templates) > 8

      for {slug, ast} <- claim_templates do
        declared = ast["claims"]
        inferred = Autogenesis.ClaimsRepair.repair(Map.put(ast, "claims", strip_identity(declared)))["claims"]

        assert_identity_agrees(slug, "holder_key", declared["holder_key"], inferred["holder_key"])

        assert_identity_agrees(
          slug,
          "via.who_key",
          get_in(declared, ["via", "who_key"]),
          get_in(inferred, ["via", "who_key"])
        )
      end
    end
  end

  # ── §2: the nudge ──────────────────────────────────────────────────────────

  defp commit_facts(overrides) do
    facts(Map.merge(%{transport_people: [], claims: []}, overrides))
  end

  describe "Commitments" do
    alias Autogenesis.Commitments

    test "a driver with spare seats" do
      f = commit_facts(%{transport_people: [%{key: "42", name: "Jason", mode: "driving", seats: 2}]})

      assert [%{key: "42", name: "Jason", lines: ["you're driving, with 2 spare seats"]}] = Commitments.people(f)
    end

    test "somebody who needs a ride is not a commitment" do
      f = commit_facts(%{transport_people: [%{key: "42", name: "Ana", mode: "need_ride", seats: 0}]})

      assert Commitments.people(f) == []
    end

    test "a claim with no key is not addressable" do
      f = commit_facts(%{claims: [%{item: "Dessert", people: [%{name: "Sam", key: nil}]}]})

      assert Commitments.people(f) == []
    end

    test "one person's driving and claims fold into one entry" do
      f =
        commit_facts(%{
          transport_people: [%{key: "42", name: "Jason", mode: "driving", seats: 0}],
          claims: [
            %{item: "Dessert", people: [%{name: "Jason", key: "42"}]},
            %{item: "Ice", people: [%{name: "Jason", key: "42"}]}
          ]
        })

      assert [%{key: "42", lines: lines}] = Commitments.people(f)
      assert lines == ["you're driving", "you're on Dessert and Ice"]
    end

    test "the message carries their own commitment and the public when and where" do
      f = commit_facts(%{claims: [%{item: "Dessert", people: [%{name: "Jason", key: "42"}]}]})

      [p] = Commitments.drafts(f)

      assert p.text == "Quick reminder – you're on Dessert. It's tomorrow at 6pm. Maya's place, 14 Elm St."
    end

    test "a message never mentions anyone else" do
      f =
        commit_facts(%{
          claims: [
            %{item: "Dessert", people: [%{name: "Jason", key: "42"}]},
            %{item: "Salad", people: [%{name: "Priya", key: "7"}]}
          ]
        })

      drafts = Commitments.drafts(f)

      assert length(drafts) == 2

      for p <- drafts, o <- Enum.reject(drafts, &(&1.key == p.key)) do
        refute String.contains?(p.text, o.name), "#{p.name}'s message names #{o.name}"
      end
    end

    test "more than three items stops being a list to audit" do
      f = commit_facts(%{claims: for(i <- 1..5, do: %{item: "Thing #{i}", people: [%{name: "Jason", key: "42"}]})})

      assert [%{lines: [line]}] = Commitments.people(f)
      assert line == "you're on Thing 1, Thing 2 and Thing 3 and 2 more"
    end
  end

  defp nudge_facts(overrides \\ %{}) do
    facts(
      Map.merge(
        %{
          transport_people: [%{key: "42", name: "Jason", mode: "driving", seats: 2}],
          claims: [%{item: "Dessert", people: [%{name: "Priya", key: "7"}]}]
        },
        overrides
      )
    )
  end

  defp nudge(f \\ nudge_facts(), b \\ build()), do: Watchers.nudge(f, b, ~D[2026-09-05])

  describe "the nudge watcher" do
    test "one row for everybody, the day before" do
      assert [c] = nudge()
      assert c.family == "nudge"
      assert c.severity == :attention
      assert c.title == "Remind 2 people what they're on"
      assert Enum.sort(c.about) == ["42", "7"]
    end

    test "the proposal is one act carrying every person's own words" do
      [c] = nudge()

      assert c.proposal.kind == :act
      assert c.proposal.verb == "nudge_send"
      assert [%{"key" => _, "name" => _, "text" => _}, %{"key" => _}] = c.proposal.args["people"]

      for p <- c.proposal.args["people"] do
        assert String.starts_with?(p["text"], "Quick reminder – ")
      end
    end

    test "the confirm shows the host every message before any of them go" do
      [c] = nudge()
      body = c.proposal.confirm["body"]

      assert String.contains?(body, "Jason")
      assert String.contains?(body, "Priya")
      assert String.contains?(body, "Nobody sees anyone else's")
    end

    test "one person reads as one person" do
      assert [c] = nudge(nudge_facts(%{claims: []}))
      assert c.title == "Remind Jason what they're on"
      assert c.proposal.confirm["ok"] == "Send it"
    end

    test "nothing to remind anyone of, no row" do
      assert nudge(nudge_facts(%{transport_people: [], claims: []})) == []
    end

    test "only the day before, and never on an undated shape" do
      assert nudge(nudge_facts(%{days_to_go: 3})) == []
      assert nudge(nudge_facts(%{lifecycle: "tbd"})) == []
    end

    test "a host's own blast today does NOT suppress it – this is a different message" do
      # `told_recently?` exists because a blast on top of a blast is the same
      # message twice. A private line to one person about their own promise is
      # not that message, and the day the host is busy writing to everyone is
      # exactly the day the dessert gets forgotten.
      assert [_] = nudge(nudge_facts(%{last_blast: %{message: "see you tomorrow", ago: "2h ago"}}))
    end

    test "an untold change outranks it" do
      assert nudge(nudge_facts(%{announce: %{"when" => "moved"}})) == []
    end

    test "the id fingerprints the commitments, so a new claim re-fires and the same ones do not" do
      [a] = nudge()
      [b] = nudge()
      assert a.id == b.id

      [c] = nudge(nudge_facts(%{claims: [%{item: "Salad", people: [%{name: "Priya", key: "7"}]}]}))
      refute c.id == a.id
    end

    test "it is registered, and after the roundup" do
      names = Enum.map(Watchers.watchers(), &inspect/1)
      roundup_at = Enum.find_index(names, &String.contains?(&1, "roundup"))
      nudge_at = Enum.find_index(names, &String.contains?(&1, "nudge"))

      assert is_integer(roundup_at) and is_integer(nudge_at)
      assert nudge_at > roundup_at
    end
  end

  describe "the nudge verb" do
    # Until Sep 17 2026 this was never auto-eligible and in no family. The
    # owner ruled it the host's to hand over: its own family, off by default.
    test "nudge_send runs by itself only when the host hands the nudge family over" do
      assert "nudge_send" in Autogenesis.Manager.verbs()
      assert Autogenesis.Manager.auto_eligible?("nudge_send")
      assert "nudge" in Autogenesis.Manager.act_families()
      refute Autogenesis.Manager.acts?(%{"act" => %{"on" => true}}, "nudge")
      refute Autogenesis.Manager.alert_verb?("nudge_send")
      assert Autogenesis.Manager.label("nudge_send") == "Remind them"
    end
  end

end
