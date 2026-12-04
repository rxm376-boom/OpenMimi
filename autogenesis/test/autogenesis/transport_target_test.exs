defmodule Autogenesis.TransportTargetTest do
  @moduledoc """
  THE THIRD COUNTS MIRROR, and the gap it closes.

  `transport` is a platform question — the Going step asks how you are getting
  there, the host's desk reads it ("3 need a ride · 4 spare seats") and a
  watcher speaks up when nobody has offered. The PAGE could never read any of
  it: `headcount_target` mirrors a number and `needs_target` mirrors a map of
  counts, and transport had no equivalent, so the answers were collected and the
  page that asked for them could not say a word about them. On a trip, "who is
  driving" is the headline question.

  It was also the sharpest instance of this repo's own rule that a contract
  lives in a TABLE that renders into the prompt: transport's whole teaching sat
  in a `component_reference` COMMENT, which never renders, so in 416KB of
  assembled prompt the word appeared three times — a section-role label, half a
  sentence, and the Rsvp's index line. No values, no example, nothing about
  spare seats.

  These pin the halves that are pure. The mirror write itself is DB-backed and
  covered where `mirror_headcount/2` is.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ComponentReference
  alias Autogenesis.Rsvps
  alias Autogenesis.Sandbox.Rsvp
  alias Autogenesis.StateBindingValidator
  alias Autogenesis.Transport

  defp rsvp_ast(props) do
    %{
      # Only what this fixture is about: an unread "headcount" beside it is an
      # orphan key and the validator is right to say so.
      "state" => %{"rides" => %{}},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            Map.merge(%{"type" => "Rsvp", "title" => "Coming?"}, props),
            %{
              "type" => "Text",
              "content" => "$state.rides.short still need a lift",
              "visible_when" => "$state.rides.short"
            }
          ]
        }
      }
    }
  end

  # A real %Rsvp{}: `admitted?/1` matches the struct and returns false for
  # anything else, so a plain map would be filtered out of every count and each
  # of these tests would pass by accident on zero rows.
  defp row(status, mode, seats \\ 0) do
    %Rsvp{status: status, transport: mode, spare_seats: seats, approval: nil}
  end

  describe "the declaration" do
    test "a seeded key named in transport_target is collected" do
      assert Rsvps.transport_targets(rsvp_ast(%{"transport_target" => "rides"})) == ["rides"]
    end

    test "an unseeded key is not — the platform only writes what the page declared" do
      ast = rsvp_ast(%{"transport_target" => "nowhere"})

      assert Rsvps.transport_targets(ast) == []
    end

    test "a path is not a target: the mirror writes one top-level key" do
      assert Rsvps.transport_targets(rsvp_ast(%{"transport_target" => "rides.short"})) == []
    end

    test "the $state. prefix is tolerated, since half the corpus writes it" do
      assert Rsvps.transport_targets(rsvp_ast(%{"transport_target" => "$state.rides"})) == ["rides"]
    end

    test "the builder is offered the prop" do
      {_, _, _, optional} =
        ComponentReference.components() |> Enum.find(fn {n, _, _, _} -> n == "Rsvp" end)

      assert "transport_target" in optional
    end
  end

  describe "the counts" do
    test "are named for what a host would say, and cover the whole question" do
      counts =
        Rsvps.transport_counts([
          row("going", "driving", 3),
          row("going", "driving", 2),
          row("going", "need_ride"),
          row("maybe", "need_ride"),
          row("going", "own_way"),
          row("not_going", "need_ride")
        ])

      assert counts == %{
               "driving" => 2,
               "need_ride" => 2,
               "spare_seats" => 5,
               "short" => 0,
               "answered" => 5
             }
    end

    test "a no is not a lift problem, and neither is silence" do
      counts = Rsvps.transport_counts([row("not_going", "need_ride"), row("going", nil)])

      assert counts["need_ride"] == 0
      assert counts["answered"] == 0
    end

    test "short is what the page warns on" do
      counts =
        Rsvps.transport_counts([
          row("going", "driving", 1),
          row("going", "need_ride"),
          row("going", "need_ride"),
          row("going", "need_ride")
        ])

      assert counts["short"] == 2
    end

    # The mirror is counts and never names: Transport.people/2 is the host's
    # read and stays the host's, exactly as a name beside a need does.
    test "no name can reach the page through this key" do
      counts = Rsvps.transport_counts([row("going", "driving", 1)])

      assert Enum.sort(Map.keys(counts)) == ~w(answered driving need_ride short spare_seats)
      assert Enum.all?(Map.values(counts), &is_integer/1)
    end

    test "every mode the platform asks about is counted" do
      for mode <- Transport.modes() do
        counts = Rsvps.transport_counts([row("going", mode)])

        assert counts["answered"] == 1, "#{mode} answered nothing"
      end
    end
  end

  describe "the teaching" do
    # The prop existing is not the same as the builder knowing it exists, which
    # is the whole reason this was invisible: the index line has always carried
    # `transport`, and the model was never told what a value looks like. Same
    # ratchet shape slot_lock_test uses.
    test "the transport block reaches the assembled catalog" do
      catalog = Autogenesis.AI.__prompt_catalog__(:generate)

      assert String.contains?(catalog, "transport_target")
      assert String.contains?(catalog, "spare seats")
    end
  end

  describe "the carve-out" do
    # Same argument as date_target, slot_target and headcount_target: the page
    # seeds the key and the PLATFORM writes it, so a gate on it is not dead.
    test "a transport_target key is platform-written, not a dead gate" do
      assert StateBindingValidator.validate(rsvp_ast(%{"transport_target" => "rides"})) == :ok
    end
  end
end
