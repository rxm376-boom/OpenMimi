defmodule Autogenesis.RoomTest do
  @moduledoc """
  ALERTS-PLAN §2 — the event's own voice in the group chat.

  The pure half is every sentence the room can utter, reachable from `line/2`
  without a database. The DB-backed half is deliberately small and picks the
  two things that can only fail against Postgres: the marker lookup (a jsonb
  fragment) and the daily cap (a `like` on the kind column), both of which
  would pass any in-memory stand-in and fail in production.
  """
  use ExUnit.Case

  alias Autogenesis.{BuildMessages, Repo, Room, Running}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # Module level, not inside a describe — ExUnit refuses a def inside one.
  #
  # NEGATIVE and UNIQUE ACROSS RUNS. These tests run in `:auto`, so the rows
  # they write outlive the run; a fixed id would find the previous run's
  # markers already in the room and the dedup assertions would pass for the
  # wrong reason the first time and fail for the right one afterwards.
  defp fresh_id,
    do: -(rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive]))

  defp build(overrides \\ %{}) do
    Map.merge(
      %{
        id: fresh_id(),
        cancelled_at: nil,
        lifecycle: "dated",
        lifecycle_param: "2026-10-01",
        setting: "outdoor",
        owner_id: -1
      },
      overrides
    )
  end

  defp said(build_id),
    do: BuildMessages.list(build_id).messages |> Enum.map(& &1.body) |> Enum.reverse()

  describe "the words" do
    test "a date lock-in reads as a date, not as an ISO string" do
      assert Room.line("poll", %{date: "2026-09-12"}) ==
               {"poll:date:2026-09-12", "The date is set – Sat, Sep 12."}
    end

    test "the RSVP speaks on round numbers and stays quiet between them" do
      assert {"rsvp:going:10", "10 people are coming."} =
               Room.line("rsvp", %{going: 10, spots_left: nil})

      assert Room.line("rsvp", %{going: 11, spots_left: nil}) == nil
      assert Room.line("rsvp", %{going: 12, spots_left: nil}) == nil
    end

    test "the last spot wins over the count, because it is the more urgent fact" do
      assert {"rsvp:full", _} = Room.line("rsvp", %{going: 10, spots_left: 0})
      assert {"rsvp:spots:1", "One spot left."} = Room.line("rsvp", %{going: 10, spots_left: 1})
      # Not a spot mark, so the going crossing is what is left to say.
      assert {"rsvp:going:10", _} = Room.line("rsvp", %{going: 10, spots_left: 4})
    end

    test "the list speaks once per step down, and once when it is finished" do
      assert {"claims:full:4", _} = Room.line("claims", %{open: 0, total: 4})

      # The marker is the NUMBER, so a list that has not moved says nothing on
      # the second look — which is what stops this becoming a daily recital.
      assert {"claims:left:2", "2 still open on the list."} = Room.line("claims", %{open: 2})
      assert {"claims:left:1", "One still open on the list."} = Room.line("claims", %{open: 1})

      # Walk, Journey 35: a race's marshal posts were "10 things left on the
      # list". One named list is said by its name; a question title is not.
      assert {_, "10 still open on Marshal posts."} = Room.line("claims", %{open: 10, list: "Marshal posts"})
      assert {_, "3 still open on the list."} = Room.line("claims", %{open: 3, list: "What are you bringing?"})

      # A page with no list at all is not an empty list.
      assert Room.line("claims", %{open: 0, total: 0}) == nil
    end

    test "the forecast only speaks when there is something in it" do
      assert {"conditions:rain:2026-09-12", _} =
               Room.line("conditions", %{rain_chance: 70, day: "2026-09-12"})

      assert Room.line("conditions", %{rain_chance: 40, day: "2026-09-12"}) == nil
      assert Room.line("conditions", %{}) == nil
    end

    test "the notice's words arrive with the fact, and both halves are required" do
      assert Room.line("announce", %{summary: "We've moved to Sunday.", marker: "a:1"}) ==
               {"a:1", "We've moved to Sunday."}

      assert Room.line("announce", %{summary: "We've moved to Sunday."}) == nil
    end
  end

  describe "the no-names guard" do
    test "no room sentence can carry a person's name" do
      names = ["Ana", "Bo", "Priya", "Jason"]

      # Every key any kind reads, plus every shape a name could arrive in. If a
      # clause ever interpolates a caller-supplied string, this is where it
      # shows up.
      polluted = %{
        going: 10,
        spots_left: nil,
        open: 2,
        total: 4,
        round: 3,
        added: 2,
        rain_chance: 70,
        high: 95,
        unit: "°F",
        date: "2026-09-12",
        holder: "Ana",
        who: "Bo",
        people: names,
        name: "Priya",
        label: "Jason"
      }

      leaked =
        Room.kinds()
        |> Enum.reject(&(&1 == "announce"))
        |> Enum.flat_map(fn kind ->
          case Room.line(kind, polluted) do
            {_, text} -> if Enum.any?(names, &String.contains?(text, &1)), do: [{kind, text}], else: []
            _ -> []
          end
        end)

      assert leaked == [], "these room sentences carried a name: #{inspect(leaked)}"
    end

    test "and the guard bites – the notice is the one kind that passes words through" do
      # The negative control. `announce` carries the host's own approved
      # sentence, so a name in it is correct; if this ever stops being true the
      # test above has stopped proving anything.
      {_, text} = Room.line("announce", %{summary: "Ana is bringing the cake.", marker: "m"})
      assert String.contains?(text, "Ana")
    end
  end

  describe "the switches" do
    test "every kind is on until a host says otherwise" do
      b = build()
      assert Enum.all?(Room.kinds(), &Room.on?(b, &1))
    end

    test "the change notice cannot be switched off" do
      assert Room.set_on(build().id, "announce", false) == {:error, :not_pausable}
    end

    test "an unknown row is refused rather than stored" do
      assert Room.set_on(build().id, "nope", false) == {:error, :unknown_row}
    end

    test "every kind in the table has a row in Runs by itself" do
      # The registry-coverage guard, in the shape RunningTest already uses for
      # the watcher families: a kind that can speak to every guest and cannot
      # be seen or paused is the exact hole RUNNING-PLAN closed once.
      # Across the shapes that can speak: rounds need a series, the lock-in a
      # date still being decided.
      rows =
        (Running.list(build(%{lifecycle: "recurring"})) ++ Running.list(build(%{lifecycle: "tbd"})))
        |> Enum.map(& &1.id)

      missing = Enum.map(Room.kinds(), &("room:" <> &1)) -- rows
      assert missing == [], "these room kinds have no row in Running: #{inspect(missing)}"
    end

    test "the row's audience is honest – every one of them reaches the guests" do
      for row <- Room.rows(build()) do
        assert row.audience == :guests
        assert row.acts? == false
      end
    end

    test "a kind with nothing to say on this event is not a row to read past" do
      dated = Room.rows(build()) |> Enum.map(& &1.id)
      refute "room:epochs" in dated

      recurring = Room.rows(build(%{lifecycle: "recurring"})) |> Enum.map(& &1.id)
      assert "room:epochs" in recurring

      indoors = Room.rows(build(%{setting: "indoor"})) |> Enum.map(& &1.id)
      refute "room:conditions" in indoors

      # WALK-LOG journey 4: "The date, once it's settled" on a dated event.
      refute "room:poll" in dated
      assert "room:poll" in (Room.rows(build(%{lifecycle: "tbd"})) |> Enum.map(& &1.id))
      refute Enum.any?(Room.guest_lines(build()), &(&1["id"] == "room:poll"))
    end
  end

  describe "the room as its own ledger" do
    test "the same fact is never announced twice" do
      b = build()
      Room.say(b, "poll", %{date: "2026-09-12"})
      Room.say(b, "poll", %{date: "2026-09-12"})

      assert said(b.id) == ["The date is set – Sat, Sep 12."]
    end

    test "a message it posts carries the kind and the marker" do
      b = build()
      Room.say(b, "poll", %{date: "2026-10-01"})

      [message] = BuildMessages.list(b.id).messages
      assert message.kind == "room:poll"
      assert message.meta["marker"] == "poll:date:2026-10-01"
      assert message.actor_name == "Mimi"
    end

    test "a called-off event says nothing but that it is off" do
      b = build(%{cancelled_at: DateTime.utc_now()})
      Room.say(b, "poll", %{date: "2026-09-12"})
      assert said(b.id) == []

      Room.say(b, "announce", %{summary: "It's off, sorry.", marker: "announce:cancelled"})
      assert said(b.id) == ["It's off, sorry."]
    end

    test "the daily cap holds, and the change notice is exempt from it" do
      b = build()

      # Six of anything is the day's budget. Posted through the same door the
      # room uses, so the cap is counting the rows it will actually see.
      for i <- 1..6 do
        BuildMessages.post_as_mimi(b.id, "filler #{i}",
          kind: BuildMessages.room_kind("poll"),
          meta: %{"marker" => "filler:#{i}"}
        )
      end

      Room.say(b, "poll", %{date: "2026-09-12"})
      assert length(BuildMessages.list(b.id).messages) == 6

      Room.say(b, "announce", %{summary: "We've moved.", marker: "announce:x"})
      assert length(BuildMessages.list(b.id).messages) == 7
    end

    test "below the floor the room stays out of it" do
      # A build nobody has joined has an audience of nought, which is under
      # every floor but the notice's own.
      b = build()
      Room.say(b, "archive", %{added: 3, total: 3})
      assert said(b.id) == []
    end
  end

  describe "one payload for Mimi" do
    test "the channel's own serializer hands a Mimi message to BuildMessages" do
      # THE BUG THIS PINS: the broadcast built its own map and the serializer
      # fell through to the participant clause, so the same message arrived
      # live as Mimi and came back on the next load as a guest called Mimi.
      # There is no way to call a private serializer, so this holds the file
      # to the delegation instead — the same shape as the push-path guard.
      source = Autogenesis.SourceText.read!("lib/autogenesis_web/channels/build_channel.ex")

      assert source =~ ~r/if token == BuildMessages\.mimi_token\(\) do\s*\n\s*BuildMessages\.payload\(message\)/,
             "serialize_message no longer delegates Mimi's own posts to BuildMessages.payload/1"
    end

    test "the payload says it is Mimi, and carries the kind" do
      b = build()
      {:ok, message} = BuildMessages.post_as_mimi(b.id, "hello", kind: "room:poll", meta: %{"marker" => "m"})

      payload = BuildMessages.payload(message)
      assert payload.sender.mimi == true
      assert payload.kind == "room:poll"
      assert payload.user_id == nil
    end
  end
end
