defmodule Autogenesis.CohortTest do
  @moduledoc """
  VIRTUAL-PLAN §M4 — THE TWO COHORTS, and the hole it closes.

  The channel axis let an event carry a room AND a link. On its own that is a
  LABEL: the host marks it hybrid and is never told how many are coming to the
  house, which is the catering count, the chairs and the room booking — the
  planning question itself. VIRTUAL-PLAN §8.10 withdrew shipping the "Both"
  chip without this for exactly that reason.

  Two things here are worth pinning harder than the rest.

  THE INVARIANT. `in_person + online + unsaid` must equal the headcount the
  platform already publishes, because the doctrine tells the model the split is
  safe to put anywhere a headcount goes. That only holds if a cohort count is a
  SEAT (`1 + plus_ones`) and not an ANSWER, and the two differ the moment
  anybody brings a plus-one. So the invariant is checked against the real
  `Rsvps.counts/1` rather than against a number retyped here.

  THE ASYMMETRY WITH TRANSPORT. `Transport.asked?/1` takes an AST because a
  page declares `"transport": true`. `Cohort.asked?/1` takes a BUILD, because
  nothing declares this — a hybrid event asks by being hybrid. That is the
  design, not an oversight, and a future refactor that "fixes" it by moving the
  question into the AST hands a page the power to switch off the host's
  catering count.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Cohort
  alias Autogenesis.ComponentReference
  alias Autogenesis.Rsvps
  alias Autogenesis.Sandbox.Rsvp
  alias Autogenesis.StateBindingValidator

  defp rsvp_ast(props) do
    %{
      "state" => %{"split" => %{}},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            Map.merge(%{"type" => "Rsvp", "title" => "Coming?"}, props),
            %{
              "type" => "Text",
              "content" => "$state.split.in_person in the room",
              "visible_when" => "$state.split.answered"
            }
          ]
        }
      }
    }
  end

  # A real %Rsvp{} for the same reason the transport test uses one: the
  # surrounding platform matches the struct, and a plain map would let a test
  # pass by accident on rows nothing counted.
  defp row(status, mode, plus \\ 0, approval \\ nil) do
    %Rsvp{status: status, mode: mode, plus_ones: plus, approval: approval, member_key: "m"}
  end

  describe "asked? reads the channel, not the page" do
    test "only a hybrid event asks" do
      assert Cohort.asked?(%{channel: "hybrid"})
      refute Cohort.asked?(%{channel: "virtual"})
      refute Cohort.asked?(%{channel: "in_person"})
    end

    test "an event that has not declared a channel does not ask" do
      refute Cohort.asked?(%{channel: nil})
      refute Cohort.asked?(%{})
    end

    test "the vocabulary is closed" do
      assert Cohort.modes() == ["in_person", "online"]
      assert Cohort.valid?("in_person")
      refute Cohort.valid?("remote")
      refute Cohort.valid?(nil)
    end
  end

  describe "the invariant: a cohort count is a seat" do
    # Against the REAL counts/1, case by case at runtime. A number retyped
    # into this file would pin whatever the author believed the headcount was,
    # and a generated-test loop would put metaprogramming between the reader
    # and the one assertion that matters.
    test "the split always sums to the platform's own headcount" do
      cases = [
        {"a mix, with plus-ones",
         [
           {"going", "in_person", 2, nil},
           {"going", "online", 0, "approved"},
           {"going", nil, 1, nil},
           {"maybe", "in_person", 3, nil},
           {"no", "online", 0, nil},
           {"going", "in_person", 5, "pending"},
           {"going", "online", 4, "declined"}
         ]},
        {"nobody has said yet", [{"going", nil, 0, nil}, {"going", nil, 2, nil}]},
        {"everyone on the link", [{"going", "online", 1, nil}, {"going", "online", 0, "approved"}]},
        {"only maybes and nos", [{"maybe", nil, 9, nil}, {"no", nil, 9, nil}]},
        {"one person, no plus-ones", [{"going", "in_person", 0, nil}]}
      ]

      for {name, spec} <- cases do
        rows = Enum.map(spec, fn {s, m, p, a} -> row(s, m, p, a) end)
        summary = Cohort.summary(rows)
        headcount = Rsvps.counts(rows).headcount

        assert summary.in_person + summary.online + summary.unsaid == headcount,
               "#{name}: #{summary.in_person}+#{summary.online}+#{summary.unsaid} != #{headcount}"

        assert summary.headcount == headcount, name
      end
    end

    test "an empty event splits to nothing rather than crashing" do
      assert Cohort.summary([]).headcount == 0
      assert Cohort.summary(nil).headcount == 0
    end
  end

  describe "the population" do
    setup do
      %{
        rows: [
          row("going", "in_person", 2),
          row("going", "online", 0, "approved"),
          row("going", nil, 1),
          row("going", "in_person", 5, "pending"),
          row("going", "in_person", 5, "declined"),
          row("maybe", "in_person", 5)
        ]
      }
    end

    test "seats, not answers", %{rows: rows} do
      s = Cohort.summary(rows)
      assert s.in_person == 3
      assert s.online == 1
      assert s.unsaid == 2
    end

    test "answered counts the rows that said, which is not the seat count", %{rows: rows} do
      assert Cohort.summary(rows).answered == 2
    end

    # A maybe has not committed to a room, and a pending answer holds no seat —
    # the same rule counts/1 applies to the headcount these must agree with.
    test "a maybe, a pending and a declined hold no seat", %{rows: rows} do
      assert Cohort.summary(rows).headcount == 6
    end

    test "split? is both sides present, not merely answered" do
      assert Cohort.summary([row("going", "in_person"), row("going", "online")]).split?
      refute Cohort.summary([row("going", "online"), row("going", "online")]).split?
    end
  end

  describe "the host's line" do
    test "nil when nobody has said, so the desk shows no row rather than an empty one" do
      assert Cohort.line(Cohort.summary([row("going", nil, 3)])) == nil
      assert Cohort.line(Cohort.summary([])) == nil
    end

    test "both sides" do
      line = Cohort.line(Cohort.summary([row("going", "in_person", 17), row("going", "online", 39)]))
      assert line == "18 in the room · 40 on the link"
    end

    test "one side only says one thing" do
      assert Cohort.line(Cohort.summary([row("going", "online", 2)])) == "3 on the link"
    end
  end

  describe "the mirror" do
    test "a seeded key named in mode_target is collected" do
      assert Rsvps.mode_targets(rsvp_ast(%{"mode_target" => "split"})) == ["split"]
    end

    test "an unseeded key is not — the platform only writes what the page declared" do
      assert Rsvps.mode_targets(rsvp_ast(%{"mode_target" => "nowhere"})) == []
    end

    test "a path is not a target: the mirror writes one top-level key" do
      assert Rsvps.mode_targets(rsvp_ast(%{"mode_target" => "split.in_person"})) == []
    end

    test "the $state. prefix is tolerated, as it is for every sibling target" do
      assert Rsvps.mode_targets(rsvp_ast(%{"mode_target" => "$state.split"})) == ["split"]
    end

    # Same rule as transport_target and its three siblings: a per-session Rsvp
    # is attendance at ONE occurrence and may not carry an event-level target.
    test "a per-session Rsvp carries no mode_target" do
      ast = rsvp_ast(%{"mode_target" => "split", "for" => "week_1"})

      assert Rsvps.mode_targets(ast) == []
    end

    # Counts and never names: Cohort.people/2 is the host's read and stays the
    # host's, exactly as a name beside a need does.
    test "no name can reach the page through this key" do
      counts = Rsvps.mode_counts([row("going", "in_person", 1), row("going", "online")])

      assert Enum.sort(Map.keys(counts)) == ~w(answered headcount in_person online unsaid)
      assert Enum.all?(Map.values(counts), &is_integer/1)
    end

    test "the builder is offered the prop" do
      {_, _, _, optional} =
        ComponentReference.components() |> Enum.find(fn {n, _, _, _} -> n == "Rsvp" end)

      assert "mode_target" in optional
    end

    # Same argument as headcount_target and transport_target: the page seeds
    # the key and the PLATFORM writes it, so a gate on it is not dead.
    test "a mode_target key is platform-written, not a dead gate" do
      assert StateBindingValidator.validate(rsvp_ast(%{"mode_target" => "split"})) == :ok
    end
  end

  describe "the host's read stays the host's" do
    test "people is only going rows that answered" do
      people =
        Cohort.people(
          [row("going", "in_person"), row("going", nil), row("maybe", "online"), row("going", "online", 0, "pending")],
          %{"m" => "Sam"}
        )

      assert length(people) == 1
      assert hd(people).name == "Sam"
      assert hd(people).mode == "in_person"
    end

    test "an unknown key still gets a name rather than a blank" do
      assert [%{name: "Guest"}] = Cohort.people([row("going", "online")], %{})
    end
  end

  describe "the teaching" do
    # The June 2026 lesson: a prop the model is not told about is a prop that
    # does not exist. mode_target is the one Rsvp target a page cannot switch
    # on, so there is no other way for the model to discover it.
    test "the split reaches the assembled catalog, seats and all" do
      catalog = Autogenesis.AI.__prompt_catalog__(:generate)

      assert String.contains?(catalog, "mode_target")
      assert String.contains?(catalog, "SEATS, NOT ANSWERS")
    end
  end
end
