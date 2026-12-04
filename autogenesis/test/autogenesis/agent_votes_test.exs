defmodule Autogenesis.AgentVotesTest do
  use ExUnit.Case

  alias Autogenesis.{
    Accounts,
    Addresses,
    AgentEvents,
    Collections,
    Participants,
    PlaceVote,
    Repo,
    Sandbox
  }

  alias AutogenesisWeb.BuildChannel.Writes

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    %{owner: actor(), guest: actor()}
  end

  defp actor do
    {:ok, u} = Accounts.register_user(%{email: "ballot-#{Ecto.UUID.generate()}@example.com"})

    %{
      user_id: u.id,
      grant_id: u.id,
      client_id: "test",
      scopes: ~w(events:read events:participate events:write)
    }
  end

  defp event(owner, ast) do
    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "vote",
        title: "Our outing",
        owner_id: owner.user_id,
        raw_code: Jason.encode!(ast)
      })

    {:ok, b} = Sandbox.set_visibility(b.id, "link", owner.user_id)
    {b, %{"event_url" => Addresses.url_for(b)}}
  end

  defp choices(ref, actor) do
    {:ok, result} = AgentEvents.call("list_interactions", Map.put(ref, "limit", 50), actor)
    result["interactions"]
  end

  defp pick(ref, actor, kind, contains \\ "") do
    choices(ref, actor)
    |> Enum.find_value(fn item ->
      if item["kind"] == kind and String.contains?(item["label"], contains),
        do: item["interaction_id"]
    end)
  end

  defp perform(ref, actor, handle, input \\ %{}, key \\ Ecto.UUID.generate()) do
    args =
      Map.merge(ref, %{"interaction_id" => handle, "input" => input, "idempotency_key" => key})

    AgentEvents.call("perform_interaction", args, actor)
  end

  test "the shipped Game Night Poll builds its live choices before a device joins and runs its authored vote",
       %{owner: owner, guest: guest} do
    ast = File.read!("priv/templates/game-night.json") |> Jason.decode!() |> Map.fetch!("ast")
    {b, ref} = event(owner, ast)
    werewolf = pick(ref, guest, "poll_vote", "Werewolf")
    assert is_binary(werewolf)
    assert {:error, "interaction_changed", _} = perform(ref, owner, werewolf)
    assert {:error, "invalid_input", _} = perform(ref, guest, werewolf, %{"id" => "not-a-choice"})
    assert {:ok, saved} = perform(ref, guest, werewolf, %{}, "pick-werewolf")
    assert {:ok, ^saved} = perform(ref, guest, werewolf, %{}, "pick-werewolf")

    assert [%{"pick_id" => "pk_werewolf", "created_by" => who}] =
             Writes.read_app_state(b.id, "internal")["pick_votes"]

    assert who == guest.user_id

    codenames = pick(ref, guest, "poll_vote", "Codenames")
    assert {:ok, _} = perform(ref, guest, codenames)

    assert [%{"pick_id" => "pk_codenames"}] =
             Writes.read_app_state(b.id, "internal")["pick_votes"]

    assert {:ok, _} = perform(ref, guest, pick(ref, guest, "poll_vote", "Codenames"))
    assert Writes.read_app_state(b.id, "internal")["pick_votes"] == []
  end

  test "discovery respects the published widget's visibility, action role and safe labels", %{
    owner: owner,
    guest: guest
  } do
    poll = %{
      "type" => "Poll",
      "data_source" => [%{"label" => "Dinner"}, %{"label" => "someone@example.com"}],
      "action_id" => "set_pick"
    }

    ast = %{
      "ui" => %{
        "type" => "Page",
        "children" => [
          poll,
          Map.merge(poll, %{
            "action_id" => "host_pick",
            "data_source" => [%{"label" => "Host selection"}]
          }),
          %{
            "type" => "Card",
            "hidden" => true,
            "children" => [
              Map.put(poll, "data_source", [%{"label" => "Hidden vote"}]),
              %{"type" => "PlaceVote"}
            ]
          }
        ]
      },
      "state" => %{"votes" => []},
      "actions" => %{
        "set_pick" => %{
          "type" => "vote",
          "target" => "votes",
          "choice" => "$action_payload.option",
          "open_to" => "everyone"
        },
        "host_pick" => %{
          "type" => "vote",
          "target" => "votes",
          "choice" => "$action_payload.id",
          "host_only" => true
        }
      }
    }

    {b, ref} = event(owner, ast)
    assert is_binary(pick(ref, owner, "poll_vote", "Host selection"))

    refute pick(
             ref,
             %{owner | scopes: ~w(events:read events:participate)},
             "poll_vote",
             "Host selection"
           )

    assert [%{"label" => "Choose Dinner" <> _, "interaction_id" => handle}] = choices(ref, guest)
    assert {:ok, _} = perform(ref, guest, handle)
    assert [%{"choice" => "Dinner"}] = Writes.read_app_state(b.id, "internal")["votes"]
  end

  test "all three insert designs cast one ballot from the actual published row control", %{
    owner: owner,
    guest: guest
  } do
    for %{"id" => design} <- Autogenesis.InsertTemplates.designs("poll") do
      base = %{"state" => %{}, "screens" => %{"main" => %{"type" => "Page", "children" => []}}}

      {:ok, page} =
        Autogenesis.Builds.Draft.apply_node_op(
          base,
          "insert",
          ["screens", "main", "children", 0],
          design,
          %{}
        )

      spec = Autogenesis.Poll.spec(page)
      ast = put_in(page, ["state", spec.source], [%{"id" => "walk", "label" => "Art walk"}])
      {b, ref} = event(owner, ast)
      handle = pick(ref, guest, "poll_vote", "Art walk")
      assert is_binary(handle), design
      assert {:ok, _} = perform(ref, guest, handle)

      assert [%{"option_id" => "walk", "created_by" => who}] =
               Writes.read_app_state(b.id, "internal")[spec.votes]

      assert who == guest.user_id
    end
  end

  test "a list's hidden buttons, filtered rows and unselected Match branch cannot cast votes", %{
    owner: owner,
    guest: guest
  } do
    chip = %{
      "type" => "Chip",
      "label" => "$item.label",
      "action_id" => "cast",
      "action_payload" => %{"id" => "$item.id"}
    }

    list = %{"type" => "List", "data_source" => "$state.picks", "template" => chip}

    card = %{
      "type" => "Card",
      "children" => [
        %{"type" => "Text", "content" => "$item.label"},
        %{
          "type" => "Match",
          "value" => "$item.my_pick",
          "cases" => %{"true" => chip, "false" => %{"type" => "Text", "content" => "Closed"}}
        }
      ]
    }

    ast = %{
      "ui" => %{
        "type" => "Page",
        "children" => [
          put_in(list, ["template", "hidden"], true),
          Map.put(list, "where", %{"field" => "active", "value" => true}),
          Map.put(list, "template", card)
        ]
      },
      "state" => %{
        "picks" => [%{"id" => "tacos", "label" => "Tacos", "my_pick" => false}],
        "votes" => []
      },
      "actions" => %{
        "cast" => %{
          "type" => "vote",
          "target" => "votes",
          "choice" => "$action_payload.id",
          "open_to" => "everyone"
        }
      }
    }

    {_build, ref} = event(owner, ast)
    refute pick(ref, guest, "poll_vote")
  end

  test "legacy counter-style polls keep the original tally without offering a withdrawal", %{
    owner: owner,
    guest: guest
  } do
    ast = %{
      "state" => %{"choices" => [%{"id" => 2, "text" => "Art walk", "votes" => 0}]},
      "ui" => %{"type" => "Poll", "data_source" => "$state.choices", "action_id" => "raise_count"},
      "actions" => %{
        "raise_count" => %{
          "type" => "array_increment_field",
          "target" => "choices",
          "field" => "votes",
          "match_key" => "id",
          "match_value" => "$action_payload.id",
          "open_to" => "everyone"
        }
      }
    }

    {build, ref} = event(owner, ast)

    assert [%{"kind" => "poll_vote", "label" => "Vote for Art walk", "interaction_id" => id}] =
             choices(ref, guest)

    assert {:ok, _} = perform(ref, guest, id)
    assert [%{"votes" => 1}] = Writes.read_app_state(build.id, "internal")["choices"]
  end

  test "a named guest can vote with an email and the host agent settles the published group venue",
       %{owner: owner, guest: account} do
    ast = %{
      "ui" => %{
        "type" => "Page",
        "children" => [
          %{
            "type" => "Section",
            "hidden_when" => "$context.event.venue",
            "children" => [%{"type" => "PlaceVote", "collection" => "cafes"}]
          }
        ]
      },
      "state" => %{"cafes" => []}
    }

    {b, ref} = event(owner, ast)
    identity = "guest:" <> Ecto.UUID.generate()
    {:ok, participant} = Participants.upsert(b.id, identity, %{name: "Ana"})

    guest = %{
      user_id: nil,
      grant_id: 1_000_000_000 + account.user_id,
      event_id: b.id,
      guest_id: identity,
      participant_id: participant.id,
      scopes: ~w(events:read events:participate)
    }

    suggest = pick(ref, guest, "place_suggest")
    assert is_binary(suggest)
    assert {:error, "email_required", _} = perform(ref, guest, suggest, %{"name" => "North Cafe"})
    {:ok, _} = Participants.upsert(b.id, identity, %{name: "Ana", email: "ana@example.com"})

    assert {:ok, _} =
             perform(ref, guest, suggest, %{
               "name" => "North Cafe",
               "address" => "1 North St",
               "lat" => 1.2,
               "lon" => 3.4
             })

    assert {[option], []} = b.id |> Collections.list("cafes") |> PlaceVote.split()
    assert option["address"] == "1 North St" and PlaceVote.member_of(option) == identity
    assert is_binary(pick(ref, guest, "place_remove", "North Cafe"))
    refute pick(ref, guest, "place_lock")
    vote = pick(ref, guest, "place_vote", "Vote for North Cafe")
    assert {:ok, once} = perform(ref, guest, vote, %{}, "vote-north")
    assert {:ok, ^once} = perform(ref, guest, vote, %{}, "vote-north")
    assert {_, [ballot]} = b.id |> Collections.list("cafes") |> PlaceVote.split()
    assert ballot["option"] == option["id"] and PlaceVote.member_of(ballot) == identity
    assert {:ok, _} = perform(ref, guest, pick(ref, guest, "place_vote", "Withdraw vote"))
    assert {_, []} = b.id |> Collections.list("cafes") |> PlaceVote.split()
    assert {:ok, _} = perform(ref, account, pick(ref, account, "place_vote", "North Cafe"))
    refute pick(ref, guest, "place_remove")
    refute pick(ref, %{owner | scopes: ~w(events:read events:participate)}, "place_lock")
    lock = pick(ref, owner, "place_lock", "North Cafe")
    assert is_binary(lock)
    assert {:error, "interaction_changed", _} = perform(ref, guest, lock, %{"confirm" => true})
    assert {:error, "invalid_input", _} = perform(ref, owner, lock)
    assert {:ok, _} = perform(ref, owner, lock, %{"confirm" => true})
    assert Sandbox.get_build!(b.id).location["name"] == "North Cafe"
    refute pick(ref, guest, "place_suggest")
  end
end
