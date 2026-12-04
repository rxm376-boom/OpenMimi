defmodule Autogenesis.CardOccasionsTest do
  @moduledoc """
  WHICH OCCASIONS A CARD SUITS — the rail's relevance table (owner, Sep 16
  2026).

  It is a SIDE TABLE keyed by card id, chosen over a key on each of 25 card
  literals because it is the list the owner will adjust and an adjustable list
  should be readable in one screen. The price of that choice is drift: a typo'd
  id or a renamed archetype goes silent, ranks nothing, and looks exactly like
  a card that was never annotated.

  This is the test that makes the price zero.

  Pure: no DB, no model.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archetype, CapabilityCards}

  describe "the table cannot drift" do
    test "every id it names is a real card" do
      ids = MapSet.new(CapabilityCards.all(), & &1.id)

      for id <- CapabilityCards.annotated_ids() do
        assert MapSet.member?(ids, id),
               "#{inspect(id)} is annotated with occasions but is not a card — a rename or a typo, " <>
                 "and it silently ranks nothing"
      end
    end

    test "every occasion it names is a real archetype" do
      valid = MapSet.new(Archetype.all())

      for id <- CapabilityCards.annotated_ids(), occasion <- CapabilityCards.occasions(id) do
        assert MapSet.member?(valid, occasion),
               "#{id} is annotated for #{inspect(occasion)}, which is not an archetype " <>
                 "(#{Enum.join(Archetype.all(), ", ")})"
      end
    end

    test "an unannotated card reports no occasions rather than raising" do
      assert CapabilityCards.occasions("no_such_card") == []
    end
  end

  describe "ranking" do
    defp ids_for(occasion) do
      [has_collections: true, occasion: occasion]
      |> CapabilityCards.for_build()
      |> Enum.map(& &1["id"])
    end

    defp rank(occasion, id), do: Enum.find_index(ids_for(occasion), &(&1 == id))

    test "a card made for this occasion outranks a universal one" do
      # `next_up` is annotated for series only; `questions_box` is universal.
      assert rank("series", "next_up") < rank("series", "questions_box")
    end

    test "a card made for OTHER occasions sinks below the universal ones" do
      # `next_up` is annotated for series; on a decision it is one of the
      # other occasions' cards and sinks under the universal `questions_box`.
      # (This read "drive" until that shape was removed — UX-AUDIT-9, Sep 20
      # 2026 — and the point is about any shape a card is NOT annotated for.)
      assert rank("decision", "next_up") > rank("decision", "questions_box")
    end

    test "sunk is not withheld — every card is still reachable" do
      for occasion <- Archetype.all() do
        assert length(ids_for(occasion)) == length(ids_for(nil)),
               "#{occasion} lost cards; the table ranks, it must never filter"
      end
    end

    test "no occasion asked for means nothing is sunk" do
      # The order with no occasion is category order alone, so a card
      # annotated for a shape nobody named must not be pushed to the back.
      assert rank(nil, "next_up") < rank(nil, "weather"),
               "with no occasion, 'For the event' should still precede 'Live data'"
    end

    test "each shape's top of rail is annotated FOR that shape" do
      # The point of the table: what a host sees first is chosen for their
      # occasion, not by catalog order.
      for occasion <- Archetype.all() do
        top = occasion |> ids_for() |> hd()

        assert occasion in CapabilityCards.occasions(top),
               "#{occasion} leads with #{top}, which is not annotated for it"
      end
    end

    test "it is deterministic" do
      assert ids_for("gathering") == ids_for("gathering")
    end
  end

  describe "the shapes are actually covered" do
    test "every archetype has at least a few cards chosen for it" do
      for occasion <- Archetype.all() do
        chosen =
          CapabilityCards.annotated_ids()
          |> Enum.filter(&(occasion in CapabilityCards.occasions(&1)))

        assert length(chosen) >= 3,
               "#{occasion} has only #{length(chosen)} card(s) picked out for it " <>
                 "(#{Enum.join(chosen, ", ")}) — its hosts see a generic rail"
      end
    end
  end
end
