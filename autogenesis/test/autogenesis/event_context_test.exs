defmodule Autogenesis.EventContextTest do
  @moduledoc """
  `$context.event`, server-side, with the guest-privacy gate travelling with
  it.

  The bug this closes: `$context.event` was built only on the client, so a
  page could bind `$context.event.address` in the UI and read nil from an
  action — `fetch_data` runs server-side. camping-weekend's forecast was
  fetched for nowhere and nothing errored.

  The risk it introduces, and what is pinned hardest here: an action must not
  become a way around the gate. A viewer the gate does not admit keeps the
  venue NAME and loses the street and the coordinates, exactly as
  `GuestPrivacy.gate_detail/3` narrows the payload.

  Pure — `allowed?/2` short-circuits on an `open` event, and the gated cases
  are driven through a build whose privacy level is set directly.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{EventContext, Sandbox}

  defp build(attrs \\ %{}) do
    Map.merge(
      %Sandbox.Build{
        id: 1,
        title: "The camping weekend",
        lifecycle: "dated",
        lifecycle_param: "2026-09-20",
        archetype: "trip",
        setting: "outdoor",
        start_time: "16:00",
        guest_privacy: "open",
        location: %{"name" => "Cwm Farm", "address" => "Cwm Farm, Llanfair", "lat" => 52.66, "lon" => -3.14}
      },
      attrs
    )
  end

  # ══ the facts an action needs ══════════════════════════════════════════════

  describe "the projection" do
    test "carries the event's own facts" do
      c = EventContext.for_build(build(), "7")

      assert c["title"] == "The camping weekend"
      assert c["lifecycle"] == "dated"
      assert c["archetype"] == "trip"
      assert c["setting"] == "outdoor"
      assert c["start_time"] == "16:00"
      # ROUNDS-PLAN §1: the one next-occurrence projection, not cadence maths
      # done a second time.
      assert c["date"] == "2026-09-20"
    end

    test "carries the coordinates a fetch needs, as numbers" do
      c = EventContext.for_build(build(), "7")

      assert c["lat"] == 52.66
      assert c["lon"] == -3.14
      assert c["address"] == "Cwm Farm, Llanfair"
      assert c["venue"] == "Cwm Farm"
      assert c["locked"] == ""
    end

    test "an event with no place declared yields empties, never nil holes" do
      c = EventContext.for_build(build(%{location: nil}), "7")

      assert c["venue"] == ""
      assert c["address"] == ""
      assert c["lat"] == nil
    end

    # MULTIDAY-PLAN §3: the end a trip page used to keep in its own state.
    test "a one-day event has no end and one day" do
      c = EventContext.for_build(build(), "7")

      assert c["end_date"] == ""
      assert c["days"] == 1
    end

    test "an event that runs several days carries its last day and its length" do
      c = EventContext.for_build(build(%{lifecycle_end: "2026-09-22"}), "7")

      assert c["date"] == "2026-09-20"
      assert c["end_date"] == "2026-09-22"
      assert c["days"] == 3
    end

    test "an end on or before the first day is one day, never a backwards span" do
      for last <- ["2026-09-20", "2026-09-18"] do
        c = EventContext.for_build(build(%{lifecycle_end: last}), "7")
        assert c["end_date"] == "", "#{last} read as a span"
        assert c["days"] == 1
      end
    end

    test "a series' end is not a last day – the column means something else there" do
      c = EventContext.for_build(build(%{lifecycle: "recurring", lifecycle_param: "weekly:sun", lifecycle_end: "2026-12-20"}), "7")

      assert c["end_date"] == ""
      assert c["days"] == 1
    end

    test "never raises — a broken build gives an empty map, not a failed join" do
      assert EventContext.for_build(nil) == %{}
      assert EventContext.for_build(%{}, "7")["title"] == ""
    end
  end

  # ══ the gate travels with it ═══════════════════════════════════════════════

  describe "the guest-privacy gate" do
    test "an open event admits anyone, including an anonymous viewer" do
      c = EventContext.for_build(build(), nil)

      assert c["address"] == "Cwm Farm, Llanfair"
      assert c["lat"] == 52.66
    end

    test "a gated event withholds the street AND the coordinates from a viewer who hasn't answered" do
      for level <- ~w(rsvp approval) do
        c = EventContext.for_build(build(%{guest_privacy: level}), nil)

        assert c["address"] == "", "#{level} leaked the street"
        assert c["lat"] == nil, "#{level} leaked the coordinates"
        assert c["lon"] == nil, "#{level} leaked the coordinates"
        # Coordinates go with the street deliberately: a lat/lon IS the
        # address, to two decimal places and a map tile.
        assert c["locked"] == level
      end
    end

    test "the venue NAME survives the gate — the same narrowing gate_detail applies" do
      c = EventContext.for_build(build(%{guest_privacy: "rsvp"}), nil)

      assert c["venue"] == "Cwm Farm"
      # …so a page can still say "Cwm Farm, address after you RSVP".
      assert c["locked"] == "rsvp"
    end

    test "everything that is not the place is unaffected by the gate" do
      open = EventContext.for_build(build(), nil)
      shut = EventContext.for_build(build(%{guest_privacy: "rsvp"}), nil)

      for key <- ~w(title lifecycle date end_date days archetype setting start_time venue) do
        assert open[key] == shut[key], "the gate changed #{key}, which is not a place"
      end
    end
  end

  # ══ the thing that was actually broken ═════════════════════════════════════

  describe "an action can now read it" do
    test "$context.event.lat resolves through the executor, which is where fetch_data runs" do
      # THE REGRESSION. camping-weekend's forecast fetch is
      #   params: {"lat": "$context.event.lat", "lon": "$context.event.lon"}
      # and fetch_data resolves its params server-side. Before this, the
      # server's $context had no `event` key at all, so both resolved to nil
      # and the weather came back for somewhere else entirely — no error, just
      # the wrong answer. This is the exact resolution path, minus the network.
      context = %{
        "caller_id" => "7",
        "build_id" => 1,
        "event" => EventContext.for_build(build(), "7")
      }

      action = %{
        "type" => "sequence",
        "steps" => [
          %{"type" => "update_state", "target" => "got_lat", "value_source" => "$context.event.lat"},
          %{"type" => "update_state", "target" => "got_venue", "value_source" => "$context.event.venue"}
        ]
      }

      {state, _effects} = Autogenesis.ActionExecutor.execute(action, %{}, context)

      assert state["got_lat"] == 52.66
      assert state["got_venue"] == "Cwm Farm"
    end

    test "and a gated viewer's action reads the withheld place as empty, not the street" do
      context = %{
        "caller_id" => nil,
        "build_id" => 1,
        "event" => EventContext.for_build(build(%{guest_privacy: "rsvp"}), nil)
      }

      action = %{
        "type" => "sequence",
        "steps" => [
          %{"type" => "update_state", "target" => "got_lat", "value_source" => "$context.event.lat"},
          %{"type" => "update_state", "target" => "got_address", "value_source" => "$context.event.address"}
        ]
      }

      {state, _effects} = Autogenesis.ActionExecutor.execute(action, %{}, context)

      assert state["got_lat"] == nil
      assert state["got_address"] == ""
    end
  end

  # ══ what it deliberately does not do ═══════════════════════════════════════

  # ══ the two sides must not drift ═══════════════════════════════════════════

  # CREATE-PLAN §12 moved the client's builder OUT of BuildChannelService and
  # into renderer/event_context.dart (`eventContextFrom`), leaving the service
  # a one-line delegate. This path was not moved with it, so the scan found no
  # keys and the guard reported every server key as missing -- red for a
  # refactor, not for drift, which is the state in which a guard stops being
  # read at all. It points at the real builder now.
  @client Path.expand(
            "../../../autogenesis_frontend/lib/renderer/event_context.dart",
            __DIR__
          )

  if File.exists?(@client) do
    @client_src Autogenesis.SourceText.read!(@client)

    test "every key the server projects is one the client also projects" do
      # There are now TWO implementations of $context.event — this module and
      # BuildChannelService.eventContext — and a page author reads one
      # doctrine. A key on one side only is the drift that makes
      # "$context.event.x" work in the UI and read nil in an action, which is
      # the exact bug this module was written to close. (It caught `setting`
      # the first time it ran.)
      client =
        Regex.scan(~r/^\s*'([a-z_]+)':/m, @client_src)
        |> MapSet.new(fn [_, k] -> k end)

      server = EventContext.for_build(build(), "7") |> Map.keys()

      # NO EXCEPTIONS ANY MORE. `currency` was server-only "on purpose" — the
      # client read the cost as one formatted string — until a bare
      # "| currency" pipe started formatting in the event's own currency, which
      # is a fact the client needs. An exception in a drift guard is a place
      # for drift to live.
      missing = Enum.reject(server, &MapSet.member?(client, &1))

      assert missing == [],
             "server projects #{inspect(missing)}, which BuildChannelService.eventContext does not"
    end
  end

  test "it costs no query on an open event" do
    # The round and the round label are absent on purpose: they need
    # Epochs.list_snapshots, and this map is built on every join and every
    # dispatch. If either appears here, something started paying for it.
    c = EventContext.for_build(build(), "7")

    refute Map.has_key?(c, "round")
    refute Map.has_key?(c, "round_label")
  end
end
