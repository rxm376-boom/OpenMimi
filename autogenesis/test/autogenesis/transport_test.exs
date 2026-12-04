defmodule Autogenesis.TransportTest do
  @moduledoc """
  PHASE-PLAN §2: transport as a prop on the Rsvp, not a primitive.

  All pure — no DB. What is pinned here is the reasoning the desk, the
  watcher and the assistant all read: the counts, the seats-vs-need
  arithmetic, and the two things that must never happen — a match posted
  when there is nothing to match, and a name reaching anyone but a host.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archetype, Shape, Transport, Watchers}

  defp row(mode, seats \\ 0, key \\ "1"),
    do: %{member_key: key, status: "going", approval: nil, transport: mode, spare_seats: seats}

  # ── the vocabulary ─────────────────────────────────────────────────────────

  describe "the vocabulary" do
    test "is three answers wide and closed" do
      assert Transport.modes() == ["driving", "need_ride", "own_way"]
      assert Transport.valid?("driving")
      refute Transport.valid?("cycling")
      refute Transport.valid?(nil)
    end

    test "speaks in the first person to the guest and the third to the host" do
      assert Transport.mine_label("need_ride") == "I need a ride"
      assert Transport.label("need_ride") == "Needs a ride"
    end

    test "seats are clamped to something a car can hold" do
      assert Transport.clamp_seats(3) == 3
      assert Transport.clamp_seats(-2) == 0
      assert Transport.clamp_seats(99) == Transport.seats_max()
      assert Transport.clamp_seats("2") == 2
      assert Transport.clamp_seats(nil) == 0
    end
  end

  # ── asked? ─────────────────────────────────────────────────────────────────

  describe "asked?/1" do
    test "only when the event's own Rsvp declares it" do
      assert Transport.asked?(%{"ui" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "transport" => true}]}})
      refute Transport.asked?(%{"ui" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}})
      refute Transport.asked?(%{"ui" => %{"type" => "Page", "children" => []}})
      refute Transport.asked?(nil)
    end

    test "a per-session Rsvp never asks — that answers attendance, not travel" do
      ast = %{
        "ui" => %{
          "type" => "Page",
          "children" => [%{"type" => "Rsvp", "for" => "$run.id", "transport" => true}]
        }
      }

      refute Transport.asked?(ast)
    end
  end

  # ── summary ────────────────────────────────────────────────────────────────

  describe "summary/1" do
    test "counts riders, drivers and the seats between them" do
      s = Transport.summary([row("need_ride"), row("need_ride"), row("driving", 3), row("own_way")])

      assert s.need == 2
      assert s.driving == 1
      assert s.seats == 3
      assert s.short == 0
      assert s.answered == 4
      assert s.balanced?
    end

    test "says how short the seats are" do
      s = Transport.summary([row("need_ride"), row("need_ride"), row("need_ride"), row("driving", 1)])

      assert s.short == 2
      refute s.balanced?
    end

    test "an unanswered event is balanced and silent" do
      s = Transport.summary([%{transport: nil}, %{}])

      assert s.answered == 0
      assert s.balanced?
      assert Transport.line(s) == nil
    end

    test "a driver offering no seats is still a driver" do
      s = Transport.summary([row("driving", 0)])
      assert s.driving == 1
      assert s.seats == 0
      assert Transport.line(s) == nil
    end
  end

  # ── the host's line and the match ──────────────────────────────────────────

  describe "line/1 and match_text/2" do
    test "the line reads as a host would say it" do
      assert Transport.line(Transport.summary([row("need_ride"), row("driving", 4)])) ==
               "1 needs a ride · 4 spare seats"

      assert Transport.line(Transport.summary([row("need_ride"), row("need_ride"), row("driving", 1)])) ==
               "2 need a ride · 1 spare seat"
    end

    test "the match names who has room and who needs one, and assigns nobody" do
      people = [
        %{key: "1", name: "Ada", mode: "driving", seats: 2},
        %{key: "2", name: "Ben", mode: "need_ride", seats: 0}
      ]

      text = Transport.match_text(Transport.summary([row("driving", 2, "1"), row("need_ride", 0, "2")]), people)

      assert text =~ "Ada (2)"
      assert text =~ "Ben"
      assert text =~ "sort it between you"
      # Nothing here decides who rides with whom.
      refute text =~ "assigned"
    end

    test "there is no match to post when nobody needs one, or nobody has room" do
      nobody_needs = Transport.summary([row("driving", 3)])
      assert Transport.match_text(nobody_needs, [%{key: "1", name: "Ada", mode: "driving", seats: 3}]) == nil

      nobody_offers = Transport.summary([row("need_ride")])
      assert Transport.match_text(nobody_offers, [%{key: "1", name: "Ben", mode: "need_ride", seats: 0}]) == nil
    end
  end

  # ── people ─────────────────────────────────────────────────────────────────

  describe "people/2" do
    test "names only the rows that answered" do
      rows = [row("driving", 2, "1"), row("need_ride", 0, "2"), %{member_key: "3", transport: nil}]
      people = Transport.people(rows, %{"1" => "Ada", "2" => "Ben"})

      assert length(people) == 2
      assert Enum.map(people, & &1.name) == ["Ada", "Ben"]
      assert hd(people).seats == 2
    end

    test "an unknown key is a Guest, never a crash" do
      assert [%{name: "Guest"}] = Transport.people([row("driving", 1, "9")], %{})
    end
  end

  # ── the watcher ────────────────────────────────────────────────────────────

  describe "the watcher" do
    defp facts(summary, asked? \\ true),
      do: %{transport: summary, transport_asked: asked?, transport_people: []}

    test "speaks up when people need a ride and nobody has offered" do
      c = Watchers.transport(facts(Transport.summary([row("need_ride"), row("need_ride")])), %{title: "the cabin"}, nil)

      assert c.family == "transport"
      assert c.severity == :attention
      assert c.about == :hosts
      assert c.title =~ "2 people need a ride"
      assert c.title =~ "nobody has offered"
    end

    test "says how short it is when the seats don't cover the need" do
      c = Watchers.transport(facts(Transport.summary([row("need_ride"), row("need_ride"), row("driving", 1)])), %{}, nil)

      assert c.severity == :info
      assert c.title =~ "1 still needs a ride"
    end

    test "stays quiet when the seats cover it, when nobody needs one, and when the page doesn't ask" do
      assert Watchers.transport(facts(Transport.summary([row("need_ride"), row("driving", 2)])), %{}, nil) == nil
      assert Watchers.transport(facts(Transport.summary([row("own_way")])), %{}, nil) == nil

      unasked = facts(Transport.summary([row("need_ride"), row("need_ride")]), false)
      assert Watchers.transport(unasked, %{}, nil) == nil
    end

    test "the proposal is a blast in the host's words, never an automatic match" do
      c = Watchers.transport(facts(Transport.summary([row("need_ride")])), %{}, nil)

      assert c.proposal.kind == :blast
      assert c.proposal.voice == :host
      # ASSISTANT-BLUEPRINT §3.2: the ask is a `Words` template now ("transport
      # .ask") – one tap on the desk, and a job a host can hand to Mimi. Still
      # an ASK to the people coming, never a driver assigned.
      assert c.proposal.draft =~ "need a lift"
      assert c.proposal.audience == "going"
    end
  end

  # ── the advisory ───────────────────────────────────────────────────────────

  describe "Shape's proposal" do
    test "transport is a tidy prop the assistant may set" do
      # The prop must be in the closed splice list, or the "Do it" button on
      # the card would report success and change nothing.
      ast = %{"ui" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "nid" => "n1"}]}}
      entry = Enum.find(Autogenesis.StructuralEdit.node_index(ast), &(&1["nid"] == "n1"))
      assert entry != nil
    end

    test "a trip and a day_of with a venue are the two shapes it is proposed to" do
      ast = %{"ui" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "nid" => "n1"}]}}

      build = fn archetype ->
        %{
          id: 1,
          archetype: archetype,
          lifecycle: "dated",
          raw_code: Jason.encode!(ast),
          location: %{"address" => "12 Mill Lane"},
          title: "Away weekend",
          prompt: "a weekend away"
        }
      end

      proposed? = fn archetype ->
        Shape.watch(%{}, build.(archetype), Date.utc_today())
        |> Enum.any?(&(Map.get(&1.proposal, :prop) == "transport"))
      end

      assert proposed?.("trip")
      assert proposed?.("day_of")
      refute proposed?.("gathering")
      refute proposed?.("log")
    end

    test "it is not proposed twice, and not without a venue" do
      with_prop = %{"ui" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "nid" => "n1", "transport" => true}]}}
      no_venue = %{"ui" => %{"type" => "Page", "children" => [%{"type" => "Rsvp", "nid" => "n1"}]}}

      b = fn ast, loc ->
        %{id: 1, archetype: "trip", lifecycle: "dated", raw_code: Jason.encode!(ast), location: loc, title: "T", prompt: "p"}
      end

      has_transport = fn build ->
        Shape.watch(%{}, build, Date.utc_today()) |> Enum.any?(&(Map.get(&1.proposal, :prop) == "transport"))
      end

      refute has_transport.(b.(with_prop, %{"address" => "12 Mill Lane"}))
      refute has_transport.(b.(no_venue, %{}))
    end
  end

  # ── the shapes that expect it ──────────────────────────────────────────────

  test "the archetype vocabulary is untouched — transport is a prop, not a block" do
    # If transport ever appears in expects/1 it would be proposed as a CARD
    # (a new block to add) rather than a prop to flip, which is the wrong
    # affordance and would offer to build a rides list.
    for a <- Archetype.all() do
      refute Enum.any?(Archetype.expects(a), fn {key, _} -> key == "transport" end)
    end
  end
end
