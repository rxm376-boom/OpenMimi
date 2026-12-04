defmodule Autogenesis.ArrivalNoteTest do
  @moduledoc """
  The wifi password, the gate code, which entrance, where to park.

  WHAT THIS CLOSES. A page had nowhere to put one, so three shipped exemplars
  typed the secret into a `$state` key under copy promising it appeared "once
  you've said you're coming" — and `$state` is synced to every device that can
  open the event, answered or not. camping-weekend named the gate code,
  trail-race the gate and the parking, birthday-party the street address
  itself.

  THE RULE PINNED HERE, in all three places the street is redacted: the note
  answers the SAME question the street answers. Same guest_privacy rung, same
  `reveal_at` instant, and never one without the other. A second privacy
  control for the note would be a second thing for a host to get wrong, and
  the failure mode of getting it wrong is that a door code goes to somebody
  who is not coming.

  Pure: `at_level?/3` short-circuits on an open event and again on a nil
  viewer, so nothing here touches the Repo.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{EventContext, EventIcs, GuestPrivacy, Sandbox}

  @note "Gate code 4417. Park on the hard standing, not the grass."

  defp build(attrs \\ %{}) do
    Map.merge(
      %Sandbox.Build{
        id: 1,
        owner_id: 9,
        title: "The camping weekend",
        lifecycle: "dated",
        lifecycle_param: "2026-09-20",
        archetype: "trip",
        setting: "outdoor",
        guest_privacy: "open",
        arrival_note: @note,
        share_token: "tok",
        revision: 1,
        location: %{
          "name" => "Cwm Farm",
          "address" => "Cwm Farm, Llanfair",
          "lat" => 52.66,
          "lon" => -3.14
        }
      },
      attrs
    )
  end

  defp iso(offset_seconds) do
    DateTime.utc_now() |> DateTime.add(offset_seconds, :second) |> DateTime.to_iso8601()
  end

  defp detail(b) do
    %{
      "details" => %{
        "location" => b.location,
        "arrival_note" => b.arrival_note,
        "start_time" => "16:00"
      },
      "ics_url" => "https://example.test/i.ics"
    }
  end

  # AN .ICS CARRIES THREE CLOCK-DRIVEN LINES — DTSTAMP, DTSTART and DTEND — and
  # a bare four-digit refute matches whatever digits they happen to spell.
  #
  # This is not hypothetical: `DTSTAMP:20260910T054417Z` contains "4417", and it
  # failed both refutes below on a run where nothing had leaked at all. The
  # window is small and permanent — any four-digit code can appear inside a
  # sixteen-character timestamp — so it is a coin flip the suite loses every so
  # often, exactly like `archive_activity_test`'s one-second stamp.
  #
  # Drop the lines that carry no content before refuting a number. The refutes
  # then also check the note's own WORDS, which no timestamp can spell, so the
  # guard got stronger rather than narrower.
  defp without_times(ics) do
    ics
    |> String.split("\r\n")
    |> Enum.reject(&String.starts_with?(&1, ["DTSTAMP", "DTSTART", "DTEND"]))
    |> Enum.join("\r\n")
  end

  defp render(b, full?),
    do: EventIcs.render(b, full_location: full?, url: "https://example.test")

  # ══ $context.event ═════════════════════════════════════════════════════════

  describe "the note in $context.event" do
    test "an open event hands it to anyone who can open the page" do
      assert EventContext.for_build(build(), "7")["arrival_note"] == @note
    end

    test "a gated event withholds it from a viewer who has not answered" do
      for level <- ~w(rsvp approval) do
        c = EventContext.for_build(build(%{guest_privacy: level}), nil)

        assert c["arrival_note"] == "", "#{level} leaked the door"
        # …exactly as it withholds the street, which is the whole rule.
        assert c["address"] == ""
        # …while the venue NAME survives both, so the page still reads.
        assert c["venue"] == "Cwm Farm"
        assert c["locked"] == level
      end
    end

    test "a pending reveal withholds it even on an open event" do
      c = EventContext.for_build(build(%{reveal_at: iso(3600)}), nil)

      assert c["arrival_note"] == ""
      assert c["address"] == ""
    end

    test "once the reveal has passed, the note and the street arrive together" do
      c = EventContext.for_build(build(%{reveal_at: iso(-3600)}), nil)

      assert c["arrival_note"] == @note
      assert c["address"] == "Cwm Farm, Llanfair"
    end

    test "an event with no note reads an empty string, never a nil hole" do
      assert EventContext.for_build(build(%{arrival_note: nil}), "7")["arrival_note"] == ""
    end

    test "it is declared GATED, which is what publishes it correctly in the doctrine" do
      # ContextKeys renders the $context.event table straight off these two
      # lists, so a key in the wrong one is a key the builder is told is
      # ungated when it is not.
      assert "arrival_note" in EventContext.gated_keys()
      refute "arrival_note" in EventContext.declared_keys()
      assert "arrival_note" in EventContext.keys()
    end
  end

  # ══ the detail payload ═════════════════════════════════════════════════════

  describe "the note in the build detail" do
    test "an admitted viewer's payload carries it" do
      d = GuestPrivacy.gate_detail(detail(build()), build(), "7")

      assert d["details"]["arrival_note"] == @note
    end

    test "an unadmitted viewer's payload blanks it, and says why" do
      b = build(%{guest_privacy: "rsvp"})
      d = GuestPrivacy.gate_detail(detail(b), b, nil)["details"]

      assert is_nil(d["arrival_note"])
      # Blanked rather than dropped: the sheet tells "nothing typed" from
      # "not yours to see" off `locked`, and only one of those is a hole.
      assert d["locked"] == "rsvp"
      assert d["location"] == %{"name" => "Cwm Farm"}
    end

    test "a pending reveal blanks it too, and reports the reveal rather than the level" do
      b = build(%{reveal_at: iso(3600)})
      d = GuestPrivacy.gate_detail(detail(b), b, nil)["details"]

      assert is_nil(d["arrival_note"])
      assert d["locked"] == "reveal"
    end
  end

  # ══ the calendar file ══════════════════════════════════════════════════════

  describe "the note in the .ics" do
    # The door code belongs in the calendar entry more than anywhere: it is
    # read at the door, offline, by somebody who is already standing there.
    # It ships exactly when the street ships and never on its own.
    test "an open event puts both in every copy" do
      text = render(build(), false)

      # The whole phrase, not the bare digits: an assert on four digits can pass
      # off the timestamp while the note itself is absent, which is this same
      # collision seen from the other side.
      assert text =~ "Gate code 4417"
      assert text =~ "Llanfair"
    end

    test "a gated event's unsigned copy carries neither" do
      text = render(build(%{guest_privacy: "rsvp"}), false)

      refute without_times(text) =~ "4417"
      refute text =~ "Gate code"
      refute text =~ "Llanfair"
    end

    test "a gated event's signed copy, fetched by an admitted viewer, carries both" do
      text = render(build(%{guest_privacy: "rsvp"}), true)

      assert text =~ "Gate code 4417"
      assert text =~ "Llanfair"
    end

    test "a pending reveal withholds both from an unsigned copy" do
      text = render(build(%{reveal_at: iso(3600)}), false)

      refute without_times(text) =~ "4417"
      refute text =~ "Gate code"
      refute text =~ "Llanfair"
    end

    test "an event with no note renders exactly as it did before this shipped" do
      # The regression control: nothing about a note-less event changes.
      assert render(build(%{arrival_note: nil}), true) =~ "Llanfair"
    end
  end
end
