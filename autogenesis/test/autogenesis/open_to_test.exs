defmodule Autogenesis.OpenToTest do
  @moduledoc """
  OCCASION-PLAN §3 — the fourth axis, and "open to these people".

  The product named who can OPEN an event, who is SHOWN it and who was TOLD.
  It never named WHO MAY BRING SOMEONE: three handlers each wrote out "owner
  or any collaborator" by hand, so a host could not tighten it. `members` is
  exactly what those three lines did, which is why it is the default and why
  most of this test is about nothing changing.
  """
  use ExUnit.Case

  alias Autogenesis.{Invites, Repo, Sandbox, Social}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    uniq = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "own-#{uniq}@example.com"})
    {:ok, other} = Autogenesis.Accounts.register_user(%{email: "oth-#{uniq}@example.com"})

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "poker night",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
        owner_id: owner.id,
        title: "Poker Night",
        icon: "🃏"
      })

    %{build: build, owner: owner, other: other}
  end

  describe "who may invite" do
    test "by default the owner may, and somebody not on the list may not", %{build: b, owner: o, other: x} do
      assert Map.get(b, :invite_policy) == "members"
      assert Invites.may_invite?(b, o.id)
      refute Invites.may_invite?(b, x.id)
    end

    test "a member may invite, and `hosts` takes that away", %{build: b, owner: o, other: x} do
      {:ok, _} =
        %Sandbox.Collaborator{}
        |> Sandbox.Collaborator.changeset(%{build_id: b.id, user_id: x.id})
        |> Repo.insert()
      assert Invites.may_invite?(b, x.id)

      {:ok, b} = Sandbox.set_event_details(b.id, %{"invite_policy" => "hosts"})
      refute Invites.may_invite?(b, x.id)
      # The owner is never gated by their own setting.
      assert Invites.may_invite?(b, o.id)
    end

    test "a token guest can never be the sender of an invite", %{build: b} do
      # Not a policy — `Invite.sender_id` is an integer FK. Worth pinning
      # before anyone promises a guest they can bring someone.
      refute Invites.may_invite?(b, "guest-token-abc")
      refute Invites.may_invite?(b, nil)
    end
  end

  describe "open to specific people" do
    test "an event shows on a named person's rail without any friendship", %{build: b, other: x} do
      today = Date.utc_today()
      {:ok, b} = Sandbox.set_lifecycle(b.id, "dated", today |> Date.add(6) |> Date.to_iso8601())

      # Not shown to them yet: no friendship, no naming.
      assert Social.friend_ids(x.id) == []
      refute b.id in event_ids(Sandbox.list_friends_events(x.id, today))

      {:ok, _} =
        Sandbox.set_event_details(b.id, %{
          "share_with" => "people",
          "open_to_ids" => [x.id]
        })

      shown = Sandbox.list_friends_events(x.id, today)
      assert b.id in event_ids(shown)
      assert Enum.find(shown, &(&1.build.id == b.id)).via == "open_to"
    end

    test "being shown it is not being invited to it", %{build: b, other: x} do
      today = Date.utc_today()
      {:ok, b} = Sandbox.set_lifecycle(b.id, "dated", today |> Date.add(6) |> Date.to_iso8601())

      {:ok, _} =
        Sandbox.set_event_details(b.id, %{"share_with" => "people", "open_to_ids" => [x.id]})

      # No invite row, no membership. That distinction is the whole reason
      # this is `share_with` and not an invite.
      assert Invites.list_for_build(b.id) == []
      refute Sandbox.collaborator?(b.id, x.id)
    end

    test "the ids are cleaned, not trusted", %{build: b, other: x} do
      {:ok, b} =
        Sandbox.set_event_details(b.id, %{
          "share_with" => "people",
          "open_to_ids" => [x.id, to_string(x.id), 0, -3, "nope"]
        })

      assert Map.get(b, :open_to_ids) == [x.id]
    end
  end

  defp event_ids(entries), do: Enum.map(entries, & &1.build.id)
end
