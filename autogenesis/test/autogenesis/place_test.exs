defmodule Autogenesis.PlaceTest do
  @moduledoc """
  WHERE, IN ONE LINE — the home rail's third fact (SHELL-PLAN §1/§2).

  Two things are being pinned and only one of them is the wording.

  The first is the LEAK. The rail has no viewer gate of its own, so this
  module may only ever emit what survives every gate: the venue NAME. The
  street, the coordinates, the arrival note and above all the join link must
  never appear in a line, and the tests below assert that against builds that
  carry all four — a passing test on a build with no street proves nothing.

  The second is that lifting `gathers?/1` out of `EventBrief.details_row/1`
  did not change its answer. The desk chases a host for a missing place and
  the rail decides whether to say "Place not set", and those two must agree
  for every archetype and lifecycle the platform has, not just the common
  ones — so all 48 combinations are checked against the expression the rule
  was lifted from.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archetype, Place}

  @bell %{
    "name" => "The Bell",
    "address" => "1 Damen Ave",
    "lat" => 41.9,
    "lon" => -87.6
  }

  defp build(attrs), do: Enum.into(attrs, %{id: 1})

  describe "gathers?/1 answers exactly what it used to" do
    test "for every archetype and lifecycle the platform has" do
      for archetype <- [nil | Autogenesis.Sandbox.Build.valid_archetypes()],
          lifecycle <- [nil, "dated", "recurring", "tbd"] do
        b = build(%{archetype: archetype, lifecycle: lifecycle})

        # The expression as it stood in EventBrief.details_row/1.
        shape = Archetype.for_build(b)
        was = is_nil(shape) or shape in ~w(gathering series trip day_of)

        assert Archetype.gathers?(b) == was,
               "gathers? changed for archetype=#{inspect(archetype)} lifecycle=#{inspect(lifecycle)}"
      end
    end

    test "an unclassified event gathers, which is what keeps pre-pivot pages behaving" do
      assert Archetype.gathers?(build(%{}))
    end
  end

  describe "the four shapes of the line" do
    test "a venue" do
      assert Place.line(build(%{archetype: "gathering", location: @bell})) == "The Bell"
    end

    test "a call, and nobody travels" do
      assert Place.line(build(%{archetype: "gathering", channel: "virtual"})) == "Online"
    end

    test "a call ignores a venue it happens to carry" do
      assert Place.line(build(%{archetype: "gathering", channel: "virtual", location: @bell})) ==
               "Online"
    end

    test "both, and there are two cohorts to plan for" do
      assert Place.line(build(%{archetype: "gathering", channel: "hybrid", location: @bell})) ==
               "The Bell · and online"
    end

    test "both, with no room named yet" do
      assert Place.line(build(%{archetype: "gathering", channel: "hybrid"})) == "Online"
    end

    test "it gathers, it travels, and nobody has said" do
      assert Place.line(build(%{archetype: "gathering"})) == Place.unset()
      assert Place.unset() == "Place not set"
    end
  end

  describe "a shape with nobody to put anywhere says nothing about a place" do
    # `drive` was the other shape here and went on Sep 20 2026 (UX-AUDIT-9).
    # A decision is the one that is left: there is no day yet, so there is
    # nobody to put anywhere.
    test "a decision" do
      for shape <- ~w(decision) do
        assert Place.line(build(%{archetype: shape, location: @bell})) == nil,
               "#{shape} should have no place line"
      end
    end

    test "and by lifecycle alone, for a page that predates the archetype column" do
      assert Place.line(build(%{lifecycle: "tbd"})) == nil
      assert Place.line(build(%{lifecycle: "dated", location: @bell})) == "The Bell"
    end
  end

  describe "nothing gated ever reaches the line" do
    test "not the street, the coordinates, the arrival note or the link" do
      builds = [
        build(%{archetype: "gathering", location: @bell, arrival_note: "door code 4432"}),
        build(%{
          archetype: "gathering",
          channel: "hybrid",
          location: @bell,
          join_url: "https://meet.example/abc",
          arrival_note: "door code 4432"
        }),
        build(%{
          archetype: "series",
          channel: "virtual",
          location: @bell,
          join_url: "https://meet.example/abc"
        })
      ]

      for b <- builds do
        line = Place.line(b) || ""

        refute String.contains?(line, "Damen"), "street leaked: #{line}"
        refute String.contains?(line, "41.9"), "latitude leaked: #{line}"
        refute String.contains?(line, "87.6"), "longitude leaked: #{line}"
        refute String.contains?(line, "example"), "join link leaked: #{line}"
        refute String.contains?(line, "4432"), "arrival note leaked: #{line}"
      end
    end
  end

  describe "venue/1" do
    test "trims, and reads either key shape" do
      assert Place.venue(build(%{location: %{"name" => "  The Bell  "}})) == "The Bell"
      assert Place.venue(build(%{location: %{name: "The Bell"}})) == "The Bell"
    end

    test "a blank or missing name is no name" do
      assert Place.venue(build(%{location: %{"name" => "   "}})) == nil
      assert Place.venue(build(%{location: %{"address" => "1 Damen Ave"}})) == nil
      assert Place.venue(build(%{location: %{}})) == nil
      assert Place.venue(build(%{})) == nil
    end

    test "clean_location's own address fallback rides through as the host's words" do
      # Build.clean_location/1 fills `name` from `address` when a host typed
      # only a street. That is their own words on their own event, which is a
      # different thing from the platform disclosing a gated field.
      b = build(%{archetype: "gathering", location: %{"name" => "1 Damen Ave", "address" => "1 Damen Ave"}})
      assert Place.line(b) == "1 Damen Ave"
    end
  end

  describe "it never raises" do
    test "on nil, a binary, or a channel value nobody has heard of" do
      assert Place.line(nil) == nil
      assert Place.line("nope") == nil
      assert Place.venue(nil) == nil

      # An unknown channel is UNSAID, not a fifth state.
      assert Place.line(build(%{archetype: "gathering", channel: "carrier_pigeon", location: @bell})) ==
               "The Bell"
    end
  end
end
