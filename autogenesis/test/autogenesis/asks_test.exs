defmodule Autogenesis.AsksTest do
  @moduledoc """
  ASKS-PLAN §1. The general form of the per-guest question: the declaration
  (`Asks` + `AsksValidator`), the answer coercion, the host's tally, the one
  writer the host edits through, and the two places an answer must not leak.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Asks, AsksValidator}
  alias Autogenesis.Builds.Draft

  defp q(over \\ %{}),
    do: Map.merge(%{"key" => "shirt_size", "label" => "Shirt size", "kind" => "choice", "options" => ["S", "M", "L"]}, over)

  defp page(asks) do
    %{
      "initial_screen" => "home",
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [%{"type" => "Rsvp", "nid" => "rsvp1", "asks" => asks}]
        }
      }
    }
  end

  defp row(answers, over \\ %{}) do
    Map.merge(
      %{member_key: "m1", status: "going", item_key: "", approval: nil, answers: answers},
      over
    )
  end

  # ==================================================================
  describe "the declaration" do
    test "questions come off the event's own Rsvp, in order" do
      ast = page([q(), q(%{"key" => "song", "label" => "A song", "kind" => "text"})])
      assert Asks.questions(ast) |> Enum.map(& &1["key"]) == ["shirt_size", "song"]
    end

    test "a per-session Rsvp does not carry the event's questions" do
      ast = %{
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "Rsvp", "for" => "$run.id", "asks" => [q()]}]
          }
        }
      }

      assert Asks.questions(ast) == []
    end

    test "a missing label is derived from the key rather than left blank" do
      assert [%{"label" => "Shirt Size"}] = Asks.normalize_questions([q(%{"label" => nil})])
    end

    test "a choice with fewer than two options cannot render, so it is dropped" do
      assert Asks.normalize_questions([q(%{"options" => ["S"]})]) == []
    end

    test "a reserved key, a bad key and a duplicate are all dropped" do
      questions =
        Asks.normalize_questions([
          q(%{"key" => "status"}),
          q(%{"key" => "Shirt Size"}),
          q(%{"key" => "size"}),
          q(%{"key" => "size", "label" => "Second"})
        ])

      assert Enum.map(questions, & &1["key"]) == ["size"]
      assert hd(questions)["label"] == "Shirt size"
    end

    test "the ceiling holds" do
      many = for i <- 1..20, do: q(%{"key" => "q#{i}"})
      assert length(Asks.normalize_questions(many)) == Asks.max_questions()
    end

    test "hidden questions are declared but not asked" do
      questions = Asks.normalize_questions([q(), q(%{"key" => "old", "kind" => "text", "hidden" => true})])

      assert length(questions) == 2
      assert Asks.visible(questions) |> Enum.map(& &1["key"]) == ["shirt_size"]
    end
  end

  # ==================================================================
  describe "answers are coerced to their kind" do
    test "a choice only accepts a declared option" do
      questions = Asks.normalize_questions([q()])
      assert Asks.normalize_answers(%{"shirt_size" => "M"}, questions) == %{"shirt_size" => "M"}
      assert Asks.normalize_answers(%{"shirt_size" => "XXL"}, questions) == %{}
    end

    test "yes_no takes booleans and the words for them" do
      questions = Asks.normalize_questions([q(%{"key" => "shuttle", "kind" => "yes_no", "options" => nil})])

      for {given, want} <- [{true, true}, {"yes", true}, {"true", true}, {false, false}, {"no", false}] do
        assert Asks.normalize_answers(%{"shuttle" => given}, questions) == %{"shuttle" => want}
      end

      assert Asks.normalize_answers(%{"shuttle" => "maybe"}, questions) == %{}
    end

    test "a number is clamped to the declared max" do
      questions = Asks.normalize_questions([q(%{"key" => "kids", "kind" => "number", "max" => 4, "options" => nil})])

      assert Asks.normalize_answers(%{"kids" => 9}, questions) == %{"kids" => 4}
      assert Asks.normalize_answers(%{"kids" => "2"}, questions) == %{"kids" => 2}
      assert Asks.normalize_answers(%{"kids" => -1}, questions) == %{"kids" => 0}
    end

    test "text is scrubbed and capped, and an empty answer is no answer" do
      questions = Asks.normalize_questions([q(%{"key" => "song", "kind" => "text", "options" => nil})])

      assert Asks.normalize_answers(%{"song" => "  Blue\tMonday \n"}, questions) == %{"song" => "Blue Monday"}
      assert Asks.normalize_answers(%{"song" => "   "}, questions) == %{}
      assert String.length(Asks.normalize_answers(%{"song" => String.duplicate("x", 500)}, questions)["song"]) == Asks.text_max()
    end

    test "an answer to a question the page no longer asks is dropped" do
      assert Asks.normalize_answers(%{"gone" => "value"}, Asks.normalize_questions([q()])) == %{}
    end
  end

  # ==================================================================
  describe "who still owes an answer" do
    setup do
      %{questions: Asks.normalize_questions([q(%{"required" => true}), q(%{"key" => "song", "kind" => "text", "options" => nil})])}
    end

    test "missing lists every unanswered question, required or not", %{questions: questions} do
      assert Asks.missing(%{"shirt_size" => "M"}, questions) == ["song"]
      assert Asks.missing(%{}, questions) == ["shirt_size", "song"]
    end

    test "only the required ones decide whether they have answered", %{questions: questions} do
      assert Asks.missing_required(%{"shirt_size" => "M"}, questions) == []
      assert Asks.answered?(%{"shirt_size" => "M"}, questions)
      refute Asks.answered?(%{"song" => "Blue Monday"}, questions)
    end

    test "a hidden required question is never owed by anyone" do
      # (the validator refuses this pairing; the reader must not hang on it
      # if one slips through an older AST)
      questions = Asks.normalize_questions([q(%{"required" => true, "hidden" => true})])
      assert Asks.missing_required(%{}, questions) == []
    end
  end

  # ==================================================================
  describe "the host's read" do
    setup do
      questions =
        Asks.normalize_questions([
          q(),
          q(%{"key" => "kids", "kind" => "number", "options" => nil}),
          q(%{"key" => "shuttle", "kind" => "yes_no", "options" => nil})
        ])

      rows = [
        row(%{"shirt_size" => "M", "kids" => 2, "shuttle" => true}),
        row(%{"shirt_size" => "M", "shuttle" => false}, %{member_key: "m2"}),
        row(%{}, %{member_key: "m3"})
      ]

      %{questions: questions, rows: rows}
    end

    test "a choice tallies per option", %{questions: [choice | _], rows: rows} do
      t = Asks.tally(rows, choice)
      assert t["answered"] == 2
      assert t["of"] == 3
      assert t["counts"] == %{"M" => 2}
      assert Asks.line(rows, choice) == "M 2"
    end

    # THE SHAPE A PAGE CAN BIND. `counts` cannot be one: its key is the answer
    # VALUE (so a yes_no reads "true"), an option nobody picked is absent from
    # it entirely (so a fresh page bound to it renders blank), and an option
    # label with a space in it is not a path the resolver can reach. Three
    # route-test agents hit this in one round and two of them abandoned the
    # `yes_no` the doctrine prescribes to get a key they could name.
    test "the breakdown carries every DECLARED option, in order, zeros included",
         %{questions: [choice | _], rows: rows} do
      t = Asks.tally(rows, choice)

      assert Enum.map(t["breakdown"], &{&1["label"], &1["count"]}) == [{"S", 0}, {"M", 2}, {"L", 0}]
      assert t["counts"] == %{"M" => 2}, "the counts map is exactly what the breakdown fixes"
    end

    test "a question nobody has answered still renders every option at zero",
         %{questions: [choice | _]} do
      t = Asks.tally([], choice)
      assert Enum.map(t["breakdown"], & &1["count"]) == [0, 0, 0]
      assert t["counts"] == %{}
    end

    test "a yes_no breakdown reads Yes/No while its counts stay true/false",
         %{questions: [_, _, yn], rows: rows} do
      t = Asks.tally(rows, yn)

      assert t["counts"] == %{"true" => 1, "false" => 1}
      assert Enum.map(t["breakdown"], &{&1["label"], &1["count"]}) == [{"Yes", 1}, {"No", 1}]
      assert Enum.map(t["breakdown"], & &1["value"]) == [true, false]
    end

    test "an option with a space is unbindable in counts and a row in the breakdown" do
      q = %{"key" => "arriving", "kind" => "choice", "options" => ["Right at the start", "Later on"]}
      t = Asks.tally([row(%{"arriving" => "Later on"})], q)

      assert t["counts"] == %{"Later on" => 1}
      assert Enum.map(t["breakdown"], &{&1["label"], &1["count"]}) == [{"Right at the start", 0}, {"Later on", 1}]
    end

    # A host editing their own options mid-event must not make a live number
    # vanish off the page.
    test "an answered value the host has since un-declared is appended, not dropped" do
      q = %{"key" => "shirt_size", "kind" => "choice", "options" => ["M"]}
      t = Asks.tally([row(%{"shirt_size" => "M"}), row(%{"shirt_size" => "XL"}, %{member_key: "m2"})], q)

      assert Enum.map(t["breakdown"], &{&1["label"], &1["count"]}) == [{"M", 1}, {"XL", 1}]
    end

    test "number and text are untouched — neither has a breakdown",
         %{questions: [_, number | _], rows: rows} do
      refute Map.has_key?(Asks.tally(rows, number), "breakdown")
      refute Map.has_key?(Asks.tally(rows, %{"key" => "note", "kind" => "text"}), "breakdown")
    end

    test "a number totals", %{questions: [_, number | _], rows: rows} do
      assert Asks.tally(rows, number) == %{"answered" => 1, "of" => 3, "total" => 2}
      assert Asks.line(rows, number) == "2 in total"
    end

    test "yes_no counts both ways in host language", %{questions: [_, _, yn], rows: rows} do
      assert Asks.line(rows, yn) in ["Yes 1 · No 1", "No 1 · Yes 1"]
    end

    test "nobody answered means no line, not a zero", %{rows: rows} do
      unanswered = Asks.normalize_questions([q(%{"key" => "song", "kind" => "text", "options" => nil})]) |> hd()
      assert Asks.line(rows, unanswered) == nil
    end

    test "owing names the rows that haven't answered", %{questions: [choice | _], rows: rows} do
      assert Asks.owing(rows, choice) == ["m3"]
    end

    test "people puts names to answers in host language", %{questions: questions, rows: rows} do
      people = Asks.people(rows, questions, %{"m1" => "Ana", "m2" => "Bo"})

      assert [%{"name" => "Ana", "answers" => a}, %{"name" => "Bo"}, %{"name" => "Guest"}] = people
      assert a["shuttle"] == "Yes"
      assert a["kids"] == "2"
    end

    test "and it carries EVERYONE coming, not only the people who answered",
         %{questions: questions, rows: rows} do
      # It used to drop a silent guest, and the host list then worked out who
      # still owed by matching NAMES against the RSVP lists — so two guests
      # called Sam were one person, and no row carried the member key a host
      # needs to answer FOR somebody.
      people = Asks.people(rows, questions, %{"m1" => "Ana", "m2" => "Bo"})

      assert Enum.map(people, & &1["key"]) == ["m1", "m2", "m3"]
      assert Enum.find(people, &(&1["key"] == "m3"))["answers"] == %{}
    end

    test "answers are host-facing STRINGS and raw carries what they render",
         %{questions: questions, rows: rows} do
      # A list prints "Yes"; an editor has to pre-select `true`.
      ana = Asks.people(rows, questions, %{"m1" => "Ana"}) |> hd()

      assert ana["answers"]["shuttle"] == "Yes"
      assert ana["raw"]["shuttle"] == true
      assert ana["answers"]["kids"] == "2"
      assert ana["raw"]["kids"] == 2
    end
  end

  # ==================================================================
  describe "AsksValidator" do
    defp errors(asks) do
      case AsksValidator.validate(page(asks)) do
        :ok -> []
        {:error, errs} -> errs
      end
    end

    test "a good declaration passes" do
      assert AsksValidator.validate(page([q(), q(%{"key" => "song", "kind" => "text", "options" => nil})])) == :ok
    end

    test "no declaration passes" do
      assert AsksValidator.validate(page(nil)) == :ok
    end

    test "a non-list is refused rather than ignored" do
      assert [msg] = errors(%{"shirt_size" => "choice"})
      assert msg =~ "must be a LIST"
    end

    test "each dropped question is reported, not silently lost" do
      assert [msg] = errors([q(%{"key" => "Shirt Size"})])
      assert msg =~ "snake_case"

      assert [msg] = errors([q(%{"key" => "status"})])
      assert msg =~ "reserved"

      assert [msg] = errors([q(), q(%{"label" => "again"})])
      assert msg =~ "declared twice"

      assert [msg] = errors([q(%{"options" => ["S"]})])
      assert msg =~ "at least two"

      # An off-vocabulary kind reports itself AND its now-meaningless options —
      # two real problems with one question, which is what the model needs.
      msgs = errors([q(%{"kind" => "colour"})])
      assert Enum.any?(msgs, &(&1 =~ ~s|"kind" is one of|))
      assert Enum.any?(msgs, &(&1 =~ ~s|"options" only means something|))
    end

    test "a hidden required question is refused — it could never be answered" do
      assert [msg] = errors([q(%{"hidden" => true, "required" => true})])
      assert msg =~ "hidden"
    end

    test "questions on a session Rsvp are refused" do
      ast = %{
        "screens" => %{
          "home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "for" => "$run.id", "asks" => [q()]}]}
        }
      }

      assert {:error, [msg]} = AsksValidator.validate(ast)
      assert msg =~ "per-session"
    end

    test "over the ceiling is refused with the reason" do
      assert [msg] = errors(for i <- 1..(Asks.max_questions() + 2), do: q(%{"key" => "q#{i}"}))
      assert msg =~ "survey"
    end

    test "anything the validator passes survives normalization intact" do
      asks = [q(%{"required" => true}), q(%{"key" => "kids", "kind" => "number", "max" => 4, "options" => nil})]

      assert AsksValidator.validate(page(asks)) == :ok
      assert length(Asks.normalize_questions(asks)) == length(asks)
    end
  end

  # ==================================================================
  describe "the host edits them through the one writer" do
    defp draft_page(node_props) do
      %{
        "screens" => %{
          "home" => %{"type" => "Page", "children" => [Map.merge(%{"type" => "Rsvp", "nid" => "rsvp1"}, node_props)]}
        }
      }
    end

    defp set_asks(ast, value) do
      {:ok, out} =
        Draft.apply_node_op(ast, "set_style", ["screens", "home", "children", 0], "Rsvp", %{"asks" => value, "nid" => "rsvp1"})

      get_in(out, ["screens", "home", "children", Access.at(0), "asks"])
    end

    test "asks is a prop this lane may write" do
      assert "asks" in Draft.style_props()
      assert "asks" in Autogenesis.StructuralEdit.style_props()
    end

    test "a set stores the normalized questions" do
      assert [%{"key" => "shirt_size", "kind" => "choice"}] = set_asks(draft_page(%{}), [q()])
    end

    test "an empty list clears them" do
      assert set_asks(draft_page(%{"asks" => [q()]}), []) == nil
    end

    test "a broken write is refused rather than wiping what the host had" do
      # every entry unusable — the host keeps their questions
      assert [%{"key" => "shirt_size"}] = set_asks(draft_page(%{"asks" => [q()]}), [%{"key" => "!!"}])
      assert [%{"key" => "shirt_size"}] = set_asks(draft_page(%{"asks" => [q()]}), "not a list")
    end
  end

  # ==================================================================
  # ==================================================================
  describe "the host may publish a question's counts" do
    # The gap: needs and transport both mirror their COUNTS into page state, and
    # an ask had no equivalent — so on a sponsored walk the platform knew
    # exactly how many were walking and the page that asked the question could
    # not say it. The answer stays the organizer's BY DEFAULT; this is them
    # choosing, per question.
    test "show_tally is off unless the host sets it" do
      [only] = Asks.normalize_questions([q()])

      assert only["show_tally"] == false
    end

    test "and free text can never carry it — five sentences are not a tally" do
      [only] = Asks.normalize_questions([q(%{"kind" => "text", "show_tally" => true})])

      assert only["show_tally"] == false
    end

    # And it is REPORTED rather than dropped in silence, which is the same rule
    # the rest of this suite is built on.
    test "the validator says so rather than letting it vanish" do
      assert {:error, msgs} =
               AsksValidator.validate(page([q(%{"kind" => "text", "show_tally" => true})]))

      assert Enum.any?(msgs, &String.contains?(&1, "show_tally"))
    end

    test "every other kind can" do
      for kind <- Asks.tallyable_kinds() do
        [only] = Asks.normalize_questions([q(%{"kind" => kind, "show_tally" => true})])

        assert only["show_tally"] == true, "#{kind} refused a tally it can compute"
      end
    end

    test "a hidden question is not published — it is not being asked any more" do
      questions =
        Asks.normalize_questions([
          q(%{"show_tally" => true, "hidden" => true}),
          q(%{"key" => "lunch", "kind" => "yes_no", "show_tally" => true})
        ])

      assert Asks.published(questions) |> Enum.map(& &1["key"]) == ["lunch"]
    end

    test "the page gets the published counts and nothing else" do
      questions =
        Asks.normalize_questions([
          q(%{"key" => "taking_part", "options" => ["Walking", "Donating"], "show_tally" => true}),
          q(%{"key" => "shirt_size", "options" => ["S", "M"]})
        ])

      rows = [
        row(%{"taking_part" => "Walking", "shirt_size" => "S"}),
        row(%{"taking_part" => "Walking", "shirt_size" => "M"}),
        row(%{"taking_part" => "Donating"})
      ]

      tallies = Asks.page_tallies(rows, questions)

      assert Map.keys(tallies) == ["taking_part"]
      assert tallies["taking_part"]["counts"] == %{"Walking" => 2, "Donating" => 1}
      assert tallies["taking_part"]["answered"] == 3
    end

    test "a number question publishes its total" do
      questions = Asks.normalize_questions([q(%{"key" => "guests", "kind" => "number", "show_tally" => true})])
      rows = [row(%{"guests" => 2}), row(%{"guests" => 3})]

      assert Asks.page_tallies(rows, questions)["guests"]["total"] == 5
    end

    # The line this stays on the right side of: the host asked the question, so
    # the host may show the ANSWER COUNTS. Who said what is not reachable from
    # here and never becomes page state.
    test "no name can reach the page through a published tally" do
      questions = Asks.normalize_questions([q(%{"show_tally" => true})])
      rows = [row(%{"shirt_size" => "S"}, %{member_key: "priya"})]

      encoded = inspect(Asks.page_tallies(rows, questions))

      refute encoded =~ "priya"
      assert encoded =~ "counts"
    end

    test "the platform writes it into the key the page declared" do
      ast = %{
        "state" => %{"answers" => %{}},
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [%{"type" => "Rsvp", "asks_target" => "answers", "asks" => [q()]}]
          }
        }
      }

      assert Autogenesis.Rsvps.asks_targets(ast) == ["answers"]
      assert Autogenesis.Rsvps.asks_targets(put_in(ast, ["state"], %{})) == []
    end

    test "the builder is offered the prop" do
      {_, _, _, optional} =
        Autogenesis.ComponentReference.components()
        |> Enum.find(fn {n, _, _, _} -> n == "Rsvp" end)

      assert "asks_target" in optional
    end

    test "and is told how to use it" do
      catalog = Autogenesis.AI.__prompt_catalog__(:generate)

      assert String.contains?(catalog, "show_tally")
      assert String.contains?(catalog, "asks_target")
    end
  end

  # ==================================================================
  describe "what leaves the server" do
    test "a guest keeps the questions and their own answers, and nothing else" do
      payload = %{
        "asks" => %{
          "questions" => [q()],
          "mine" => %{"shirt_size" => "M"},
          "tally" => %{"shirt_size" => %{"counts" => %{"M" => 4}}},
          "people" => [%{"key" => "m2", "name" => "Bo", "answers" => %{"shirt_size" => "L"}}]
        }
      }

      gated = Autogenesis.GuestPrivacy.gate_rsvp(payload, %{owner_id: 1, guest_privacy: "open"}, "m1")

      assert gated["asks"]["mine"] == %{"shirt_size" => "M"}
      assert gated["asks"]["questions"] == [q()]
      assert gated["asks"]["people"] == []
      assert gated["asks"]["tally"] == %{},
             "an ask is whatever the host typed — even the aggregate is not the page's business"
    end

    # Walk, Journey 34 (Oct 3 2026): "Show the running count on the page" was
    # on and the page showed nothing – the guest's copy emptied every tally.
    # The host published this one, so its COUNTS travel; the people never do.
    test "a question whose counts the host published keeps its tally, and only that one" do
      shown = Map.merge(q(), %{"key" => "bed", "kind" => "choice", "show_tally" => true})
      tally = %{"counts" => %{"A real bed" => 2}, "answered" => 2, "of" => 3}

      payload = %{
        "asks" => %{
          "questions" => [q(), shown],
          "tally" => %{"shirt_size" => %{"counts" => %{"M" => 4}}, "bed" => tally},
          "people" => [%{"key" => "m2", "name" => "Bo", "answers" => %{"bed" => "A real bed"}}]
        }
      }

      gated = Autogenesis.GuestPrivacy.gate_rsvp(payload, %{owner_id: 1, guest_privacy: "open"}, "m1")

      assert gated["asks"]["tally"] == %{"bed" => tally}
      assert gated["asks"]["people"] == []
    end
  end

  # ==================================================================
  describe "the outcome contract" do
    defp ready(facts) do
      base = %{
        counts: %{responded: 2, going: 2, maybe: 0, headcount: 2, pending: 0},
        not_responded: 0,
        when_line: "Saturday",
        unclaimed: []
      }

      build = %{outcome_kind: "ready", start_time: nil, location: %{"address" => "1 Road"}, archetype: "gathering"}
      Autogenesis.Outcome.progress(build, Map.merge(base, facts))
    end

    test "an event that asks nothing keeps its three checks" do
      assert %{of: 3, met?: true} = ready(%{})
    end

    test "a required question nobody has answered is a fourth thing to wait on" do
      facts = %{asks: [q(%{"required" => true})], asks_owing: [%{key: "shirt_size", count: 2, of: 2, label: "Shirt size", names: [], line: nil}]}

      assert %{of: 4, met?: false, line: line} = ready(facts)
      assert line =~ "questions"
    end

    test "an OPTIONAL question outstanding does not hold the event back" do
      facts = %{asks: [q()], asks_owing: [%{key: "shirt_size", count: 2, of: 2, label: "Shirt size", names: [], line: nil}]}

      assert %{of: 3, met?: true} = ready(facts)
    end

    test "once the required one is answered the event is ready again" do
      facts = %{asks: [q(%{"required" => true})], asks_owing: []}
      assert %{of: 4, met?: true} = ready(facts)
    end
  end

  # ==================================================================
  # THE BRIEF. This block exists because the names were computed, gated,
  # carried all the way to the desk — and resolved through the wrong helper,
  # so they arrived empty. Nothing rendered them, so nothing noticed.
  # ==================================================================
  describe "the brief names who still owes an answer" do
    defp rsvp_row(key, answers) do
      %Autogenesis.Sandbox.Rsvp{
        member_key: key, status: "going", item_key: "", approval: nil,
        answers: answers, plus_ones: 0, note: nil
      }
    end

    defp facts_for(rows, names) do
      ast = page([q(%{"required" => true})])

      build = %{
        id: 0, title: "Dinner", lifecycle: "dated",
        lifecycle_param: Date.utc_today() |> Date.add(9) |> Date.to_iso8601(),
        next_date: nil, prompt: "", raw_code: Jason.encode!(ast),
        archetype: "gathering", outcome_kind: "ready", start_time: nil, location: nil
      }

      {build, Autogenesis.EventBrief.assemble(build, ast, %{}, rows, length(rows), Date.utc_today(), names: names)}
    end

    test "owing carries real names, not an empty map" do
      rows = [rsvp_row("1", %{}), rsvp_row("2", %{"shirt_size" => "M"}), rsvp_row("3", %{})]
      {_build, facts} = facts_for(rows, %{"1" => "Ana", "2" => "Bo", "3" => "Cy"})

      assert [%{key: "shirt_size", count: 2, of: 3, names: names, line: "M 1"}] = facts.asks_owing
      assert Enum.sort(names) == ["Ana", "Cy"]
    end

    test "the desk row says who, not just how many" do
      rows = [rsvp_row("1", %{}), rsvp_row("2", %{"shirt_size" => "M"}), rsvp_row("3", %{})]
      {build, facts} = facts_for(rows, %{"1" => "Ana", "2" => "Bo", "3" => "Cy"})

      desk = Autogenesis.EventBrief.desk_from(build, facts, 3, %{}, nil, Date.utc_today())
      row = Enum.find(desk["rows"], &String.starts_with?(&1["id"], "asks:"))

      assert row, "an event in its run-up with a required question outstanding must say so"
      assert row["detail"] =~ "Ana"
      assert row["detail"] =~ "Cy"
      assert row["title"] =~ "Shirt size"
    end

    # Walk, Journey 35: a Maybe is asked only their name, and the desk chased
    # one for the waiver question all the same.
    test "a maybe owes nothing – the questions are the Going step's" do
      rows = [rsvp_row("1", %{}), %{rsvp_row("2", %{}) | status: "maybe"}]
      {_build, facts} = facts_for(rows, %{"1" => "Ana", "2" => "Dana"})

      assert [%{count: 1, of: 1, names: ["Ana"]}] = facts.asks_owing
    end

    test "and says nothing once everyone has answered" do
      rows = [rsvp_row("1", %{"shirt_size" => "M"}), rsvp_row("2", %{"shirt_size" => "S"})]
      {build, facts} = facts_for(rows, %{"1" => "Ana", "2" => "Bo"})

      assert facts.asks_owing == []
      desk = Autogenesis.EventBrief.desk_from(build, facts, 2, %{}, nil, Date.utc_today())
      refute Enum.any?(desk["rows"], &String.starts_with?(&1["id"], "asks:"))
    end
  end

  # ==================================================================
  describe "the watcher" do
    defp concern(facts) do
      Autogenesis.Watchers.asks(facts, %{title: "Dinner"}, Date.utc_today())
    end

    test "nothing to say when everyone has answered" do
      assert concern(%{asks: [q()], asks_owing: [], days_to_go: 1}) == nil
    end

    test "an optional question is left alone until the last week" do
      owing = [%{key: "shirt_size", label: "Shirt size", count: 3, of: 5, names: [], line: "M 2"}]

      assert concern(%{asks: [q()], asks_owing: owing, days_to_go: 30}) == nil
      assert %{family: "asks"} = concern(%{asks: [q()], asks_owing: owing, days_to_go: 5})
    end

    test "a required question speaks up whenever it is outstanding" do
      owing = [%{key: "shirt_size", label: "Shirt size", count: 3, of: 5, names: [], line: nil}]
      facts = %{asks: [q(%{"required" => true})], asks_owing: owing, days_to_go: 40}

      assert %{severity: :info, title: title, detail: detail} = concern(facts)
      assert title =~ "one you need"
      assert detail =~ "Nobody has answered"
    end

    test "it escalates on the run-up, and carries the question into the draft" do
      owing = [%{key: "shirt_size", label: "Shirt size", count: 3, of: 5, names: [], line: "M 2"}]
      facts = %{asks: [q(%{"required" => true})], asks_owing: owing, days_to_go: 1}

      assert %{severity: :attention, proposal: p} = concern(facts)
      assert p.items == ["Shirt size"]
      assert p.audience == "going", "chasing an answer out of someone who said no teaches hosts to switch Mimi off"
      assert p.voice == :host
    end

    test "one concern, however many questions are outstanding" do
      owing = [
        %{key: "a", label: "A", count: 1, of: 5, names: [], line: nil},
        %{key: "b", label: "B", count: 4, of: 5, names: [], line: nil}
      ]

      assert %{id: "asks:b"} = concern(%{asks: [], asks_owing: owing, days_to_go: 1})
    end
  end
end
