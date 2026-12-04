defmodule Autogenesis.PollLockTest do
  @moduledoc """
  THE THIRD BRIDGE — a page vote settling the event's PLACE.

  DatePoll's lock-in settles the date and AvailabilityGrid's settles the
  cadence. A vote over places was deciding the same kind of fact with no way
  to hand it over: the page wrote its own `$state.chosen_place` while the map,
  the address gate, the `.ics`, the day-before push and the calendar all read
  `$context.event` — so the page said "we're going to Brighton" and the event
  still had no venue. The reunion exemplar shipped exactly that, knowingly.

  What is pinned here: the pointer's new declaration and its closed
  vocabulary, the SERVER-side resolution of an option id to a place (the tap
  names a row; it never carries the venue), and the reserved intent being part
  of the platform's vocabulary rather than a string the validator waves
  through by prefix.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{CapabilityRegistry, Poll, PollValidator}

  defp spec(extra \\ %{}) do
    Poll.entry_spec(
      Map.merge(
        %{
          "source" => "places",
          "votes" => "place_votes",
          "vote_key" => "place_id",
          "settles" => "place"
        },
        extra
      )
    )
  end

  # The page carries the host's lock-in, because a settling vote now has to:
  # unlike DatePoll and AvailabilityGrid, which the platform DRAWS and can
  # hang their own settle-it under, this one sits over a list the page drew,
  # so the control has to be in the tree or the vote can never end. The rule
  # itself is pinned in place_vote_test; here it just makes the fixture a page
  # that would really ship.
  defp ast(poll) do
    %{
      "state" => %{"places" => [], "place_votes" => []},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{
              "type" => "Button",
              "label" => "Lock it in",
              "action_id" => "__poll_lock__",
              "action_payload" => %{"option" => "$item.id", "poll" => "places"},
              "visible_when" => "$context.is_host"
            }
          ]
        }
      },
      "poll" => [Map.merge(%{"source" => "places", "votes" => "place_votes", "vote_key" => "place_id"}, poll)]
    }
  end

  describe "the declaration" do
    test "settles is a closed vocabulary of one" do
      assert spec().settles == :place
      assert spec(%{"settles" => "venue"}).settles == nil
      assert Poll.entry_spec(%{"source" => "a", "votes" => "b", "vote_key" => "c"}).settles == nil
    end

    test "place_field defaults to the display label" do
      assert spec().place_field == "label"
      assert spec(%{"label" => "title"}).place_field == "title"
      assert spec(%{"place_field" => "spot"}).place_field == "spot"
    end

    test "settles_place? is what the channel asks before it writes anything" do
      assert Poll.settles_place?(ast(%{"settles" => "place"}))
      refute Poll.settles_place?(ast(%{}))
      refute Poll.settles_place?(%{})
    end
  end

  describe "resolving an option to a place" do
    test "a whole PlaceInput map travels" do
      row = %{
        "id" => "p1",
        "label" => "The Anchor",
        "spot" => %{"name" => "The Anchor", "address" => "12 Pier Rd", "lat" => 50.8, "lon" => -0.1}
      }

      assert {:ok, %{venue: "The Anchor", address: "12 Pier Rd", lat: 50.8, lon: -0.1}} =
               Poll.place_from_row(row, spec(%{"place_field" => "spot"}))
    end

    test "a plain name takes the street off the row's own sibling fields" do
      # What PlaceInput's recipe actually writes, and what the corpus stores.
      row = %{"id" => "p1", "label" => "The Anchor", "address" => "12 Pier Rd", "lat" => 50.8}

      assert {:ok, %{venue: "The Anchor", address: "12 Pier Rd", lat: 50.8, lon: nil}} =
               Poll.place_from_row(row, spec())
    end

    test "a name alone settles the name and nothing else" do
      assert {:ok, %{venue: "Brighton", address: "", lat: nil, lon: nil}} =
               Poll.place_from_row(%{"id" => "p1", "label" => "Brighton"}, spec())
    end

    test "an empty place map falls back to the display label" do
      row = %{"id" => "p1", "label" => "The Anchor", "spot" => %{}}
      assert {:ok, %{venue: "The Anchor"}} = Poll.place_from_row(row, spec(%{"place_field" => "spot"}))
    end

    test "a nameless option cannot settle anything" do
      assert Poll.place_from_row(%{"id" => "p1", "label" => ""}, spec()) == :error
      assert Poll.place_from_row("not a row", spec()) == :error
    end
  end

  describe "the validator" do
    test "a typo in settles is refused rather than silently ignored" do
      {:error, errs} = PollValidator.validate(ast(%{"settles" => "venue"}))
      assert Enum.any?(errs, &(&1 =~ "settles"))
    end

    test "place_field without settles is a knob wired to nothing" do
      {:error, errs} = PollValidator.validate(ast(%{"place_field" => "spot"}))
      assert Enum.any?(errs, &(&1 =~ "place_field"))
    end

    test "the whole declaration passes" do
      assert PollValidator.validate(ast(%{"settles" => "place", "place_field" => "label"})) == :ok
    end

    test "a poll that settles nothing is a valid poll – without a lock aimed at it" do
      # The fixture's lock names "places"; a vote that settles nothing has no
      # lock-in, so a control that tries to lock it in is refused.
      {:error, errs} = PollValidator.validate(ast(%{}))
      assert Enum.any?(errs, &(&1 =~ ~s(names the vote "places", which does not settle the place)))

      plain = ast(%{}) |> Map.put("screens", %{"home" => %{"type" => "Page", "children" => []}})
      assert PollValidator.validate(plain) == :ok
    end

    # COMPONENT-CONTRACT-PLAN §3b: several votes, so the lock says which.
    test "a lock that does not name its vote is refused, and one naming the place vote passes" do
      unnamed = update_in(ast(%{"settles" => "place"}), ["screens", "home", "children"], fn [b] -> [Map.put(b, "action_payload", %{"option" => "$item.id"})] end)
      {:error, errs} = PollValidator.validate(unnamed)
      assert Enum.any?(errs, &(&1 =~ "does not say which vote"))
      assert Enum.any?(errs, &(&1 =~ ~s(nothing on the page fires "__poll_lock__" for it)))

      assert PollValidator.validate(ast(%{"settles" => "place"})) == :ok
    end
  end

  describe "the reserved intent" do
    test "is in the platform's vocabulary, not a prefix exemption" do
      assert CapabilityRegistry.authorable_intent?("__poll_lock__")
      refute CapabilityRegistry.authorable_intent?("__pol_lock__")
      refute CapabilityRegistry.authorable_intent?("lock_place")
    end

    test "the renderer-fired intents are NOT authorable" do
      # A page never names these; they come off a platform component.
      for id <- ~w(__rsvp_set__ __date_poll_vote__ __slot_lock__),
          do: refute(CapabilityRegistry.authorable_intent?(id))
    end
  end

  describe "the exemplar" do
    # SOURCE, never the _build copy — the same reason template_corpus_test
    # reads from here: mix copies priv/ into _build without removing what was
    # deleted, so a stale template can outlive its file.
    @source Path.expand("../../priv/templates/reunion.json", __DIR__)

    # THE PLACE VOTE IS A PRIMITIVE (owner, Sep 25 2026): the exemplar of
    # the bridge is now ONE PlaceVote – the platform writes its rows and the
    # host's lock-in – and nothing of the old pointer vote is left to copy.
    test "reunion settles its place through the platform, not into its own key" do
      raw = Autogenesis.SourceText.read!(@source)
      ast = Jason.decode!(raw)["ast"]

      assert [collection] = Autogenesis.PlaceVote.collections(ast),
             "the one exemplar of the bridge has to carry it, or the shape is taught by prose alone"

      assert ast["state"][collection] == []
      assert :ok = Autogenesis.PlaceVoteValidator.validate(ast)

      # Nothing of the pointer vote: no settling entry, no page-drawn lock-in.
      refute Enum.any?(List.wrap(ast["poll"]), &match?(%{"settles" => _}, &1))
      refute raw =~ "__poll_lock__"

      # The whole point: no second copy of a fact the platform owns.
      refute Map.has_key?(ast["state"], "chosen_place")
      assert raw =~ "$context.event.venue"
    end
  end
end
