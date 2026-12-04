defmodule Autogenesis.PlaceVoteTest do
  @moduledoc """
  "LET THE GROUP DECIDE" — for the PLACE.

  The create page has always been able to say the group picks the DATE (the
  tbd time shape, which leads to a DatePoll). It could not say the group picks
  the PLACE, even though the platform has owned that bridge since the poll
  pointer gained `"settles": "place"`: a host could only get one if the model
  happened to think of it.

  Two things are pinned here.

  THE FOUR HOPS. A create-page declaration crosses client -> channel -> job
  args -> prompt, and every hop is somewhere it can silently stop. That is not
  hypothetical on this codebase: the guest's TRANSPORT answer was collected by
  the step and consumed by the server for weeks with the two middle hops
  missing, and nothing anywhere reported an error.

  THE LOCK. Unlike DatePoll and AvailabilityGrid — which the platform draws,
  and can therefore hang their own settle-it under — this vote sits over a
  list the PAGE drew, so the host's control has to be in the tree. A page can
  declare that its vote settles the venue and then give nobody a way to do it,
  which is a vote that never ends.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.PollValidator

  defp settling(children) do
    %{
      "state" => %{"picks" => [], "votes" => []},
      "poll" => [
        %{
          "source" => "picks",
          "votes" => "votes",
          "vote_key" => "pick_id",
          "settles" => "place"
        }
      ],
      "screens" => %{"home" => %{"type" => "Page", "children" => children}}
    }
  end

  @lock %{"type" => "Button", "action_id" => "__poll_lock__", "action_payload" => %{"option" => "$item.id", "poll" => "picks"}}

  defp lock_error?(ast) do
    case PollValidator.validate(ast) do
      {:error, errs} -> Enum.any?(errs, &String.contains?(&1, "__poll_lock__"))
      _ -> false
    end
  end

  describe "a vote that settles the place must give the host a way to settle it" do
    test "no control anywhere is rejected" do
      assert lock_error?(settling([]))
    end

    test "the control satisfies it" do
      assert lock_error?(
               settling([@lock])
             ) == false
    end

    test "and it counts wherever it sits, because a row template is where it belongs" do
      nested = [
        %{
          "type" => "Section",
          "children" => [
            %{
              "type" => "List",
              "template" => @lock
            }
          ]
        }
      ]

      refute lock_error?(settling(nested))
    end

    test "a poll that settles NOTHING is untouched — most polls are page business" do
      plain = %{
        "state" => %{"picks" => [], "votes" => []},
        "poll" => [%{"source" => "picks", "votes" => "votes", "vote_key" => "pick_id"}],
        "screens" => %{"home" => %{"type" => "Page", "children" => []}}
      }

      refute lock_error?(plain)
    end

    test "the exemplar authors it, which is what the rule is asking every page to do" do
      reunion = Autogenesis.Templates.get_by_slug("reunion")
      assert reunion, "the reunion exemplar is missing"
      refute lock_error?(reunion["ast"])
      assert PollValidator.validate(reunion["ast"]) == :ok
    end
  end

  describe "the declaration reaches the builder" do
    # Read the files rather than the prose about them: this is the shape that
    # broke silently once already, and from outside a dropped hop and a
    # working one look identical.
    test "the channel whitelists it" do
      src = Autogenesis.SourceText.read!("lib/autogenesis_web/channels/user_channel.ex")
      assert src =~ "declared_place_vote"
      assert src =~ "params[\"place_vote\"]"
    end

    test "it rides the job, so a retry lands on the same page" do
      src = Autogenesis.SourceText.read!("lib/autogenesis/builds.ex")
      assert src =~ "\"declared_place_vote\" => declared_place_vote"
      assert src =~ "Map.get(args, \"declared_place_vote\")"
    end

    test "and the builder is actually told" do
      src = Autogenesis.SourceText.read!("lib/autogenesis/ai.ex")
      assert src =~ "defp place_note(true)"
      assert src =~ "THE PLACE IS BEING VOTED ON"
      # GROUP-PICKS: the platform builds the vote now, so what the model is
      # told is NOT to — a model-built list without the pointer would sit
      # beside the platform's block as a second vote.
      assert src =~ "DO NOT BUILD THE VOTE"
      assert src =~ "Process.put(:gen_place_vote, true)"
    end
  end
end
