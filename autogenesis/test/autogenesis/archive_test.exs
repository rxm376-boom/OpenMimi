defmodule Autogenesis.ArchiveTest do
  @moduledoc """
  ARCHIVE-PLAN: what an event becomes once it has happened.

  All pure — no DB. Two things are pinned:

    * the WALL tile: composed and painted server-side, at the tile's own size,
      with nothing left unpainted, and the three faces in the order the
      platform can honestly offer them (the host's photo, the artwork, the
      emoji);
    * WHY the RSVP is closed, which is now five facts where the page used to
      name a deadline whatever the reason.

  The DB half — `Archive.contributors/2`'s collection query — is covered by
  `ArchiveActivity`'s own path and deliberately not stubbed here.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Archive, Rsvps, Templates}
  alias Autogenesis.Sandbox.Build

  @today ~D[2026-09-07]

  defp event(attrs \\ %{}) do
    Map.merge(
      %{
        raw_code: Jason.encode!(%{"vibe" => "bubblegum-pop"}),
        motif: Templates.motif_for("birthday-party"),
        motif_variant: "subject",
        cover_image: nil
      },
      attrs
    )
  end

  defp build(attrs), do: struct(Build, Map.merge(%{rsvp_closed: false}, attrs))

  describe "the wall tile" do
    test "an event with artwork composes one, painted in its own colours" do
      art = Archive.art(event())
      {w, h} = Archive.card_size()

      assert String.starts_with?(art["card"], "<svg")
      assert String.ends_with?(art["card"], "</svg>")
      assert art["card"] =~ ~s|width="#{w}" height="#{h}"|

      # PAINTED HERE, not on the client: a live page paints its motif from its
      # own DesignTokens, but the client has one theme and a wall of forty
      # occasions painted there would be forty costumes of the same colour.
      for role <- ~w(accent accent2 surface surface-alt ink) do
        refute art["card"] =~ ~s|fill="#{role}"|
        refute art["card"] =~ ~s|stroke="#{role}"|
      end

      # CLAUDE.md: nothing the CLIENT renders may use an SVG `<pattern>` —
      # flutter_svg does not implement it and the rect referencing one takes
      # the WHOLE document down, which is how the motif once painted nothing
      # anywhere in the app while every server render looked perfect. The
      # ground is repeated `<g transform>` groups; this is the wall's copy of
      # that guard, because the wall is client-rendered SVG.
      refute art["card"] =~ "<pattern"
      refute art["card"] =~ "href"

      assert String.starts_with?(art["accent"], "#")
      assert String.starts_with?(art["ink"], "#")
      assert String.starts_with?(art["surface"], "#")
    end

    test "the host's own picture wins over generated artwork" do
      art = Archive.art(event(%{motif_variant: "photo", cover_image: "https://ex/cover.jpg"}))

      assert art["photo"] == "https://ex/cover.jpg"
      refute Map.has_key?(art, "card")
    end

    test "a photo variant with no picture falls back to the artwork" do
      assert Archive.art(event(%{motif_variant: "photo"}))["card"] =~ "<svg"
    end

    test "a host who put the artwork away gets the emoji tile, in their colours" do
      art = Archive.art(event(%{motif_variant: "none"}))

      refute Map.has_key?(art, "card")
      assert art["accent"] == Archive.art(event())["accent"]
    end

    test "an event with no artwork at all is still a tile" do
      # NOBODY IS EXCLUDED from the wall: a tile is a way in, not a reward,
      # and an index that hides rows is broken.
      art = Archive.art(event(%{motif: nil}))

      refute Map.has_key?(art, "card")
      assert String.starts_with?(art["surface"], "#")
    end

    test "wall_art keys by id, skips nothing it can draw, and is bounded" do
      builds = for id <- 1..5, do: event(%{id: id})
      art = Archive.wall_art(builds)

      assert Map.keys(art) |> Enum.sort() == ~w(1 2 3 4 5)
      assert art["3"]["card"] =~ "<svg"
      assert Archive.wall_art(for(id <- 1..200, do: event(%{id: id}))) |> map_size() == Archive.limit()
      assert Archive.wall_art("nope") == %{}
    end
  end

  describe "why the RSVP is closed" do
    test "an event still to come takes answers" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-20"})

      assert Rsvps.close_reason(b, @today) == nil
      assert Rsvps.open?(b, @today)
    end

    test "ARCHIVE-PLAN §4.2: one that has simply happened does not" do
      # It closed on the host's switch, a deadline, a cancellation and a
      # finished series - and went on taking "I'm going" for a party last
      # Saturday that never had a deadline set.
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-05"})

      assert Rsvps.close_reason(b, @today) == "over"
      refute Rsvps.open?(b, @today)
    end

    test "and a trip does not close on its first day" do
      b = build(%{lifecycle: "dated", lifecycle_param: "2026-09-06", archetype: "trip"})

      assert Rsvps.open?(b, @today)
      refute Rsvps.open?(b, ~D[2026-09-12])
    end

    test "the most useful of several true things is what it says" do
      past = %{lifecycle: "dated", lifecycle_param: "2026-09-05"}

      assert Rsvps.close_reason(build(Map.put(past, :rsvp_closed, true)), @today) == "over"
      assert Rsvps.close_reason(build(Map.put(past, :rsvp_deadline, "2026-08-01")), @today) == "over"

      assert Rsvps.close_reason(
               build(Map.put(past, :cancelled_at, ~U[2026-09-01 10:00:00Z])),
               @today
             ) == "cancelled"
    end

    test "before the day, the host's switch and the deadline still read as themselves" do
      soon = %{lifecycle: "dated", lifecycle_param: "2026-09-20"}

      assert Rsvps.close_reason(build(Map.put(soon, :rsvp_closed, true)), @today) == "host"
      assert Rsvps.close_reason(build(Map.put(soon, :rsvp_deadline, "2026-09-01")), @today) == "deadline"
    end
  end

  # The week-later ask's words were pinned here until Sep 16 2026, when the
  # owner removed the ask: nothing the platform schedules reaches anybody later
  # than the day after the event.
end
