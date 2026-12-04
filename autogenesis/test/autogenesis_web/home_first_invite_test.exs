defmodule AutogenesisWeb.HomeFirstInviteTest do
  use ExUnit.Case
  alias Autogenesis.{Accounts, Invites, Participants, Repo, Sandbox}
  alias Autogenesis.Sandbox.Invite
  alias AutogenesisWeb.ChannelSerializers

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)

    {:ok, owner} =
      Accounts.register_user(%{email: "host-#{System.unique_integer([:positive])}@example.com"})

    {:ok, other} =
      Accounts.register_user(%{email: "friend-#{System.unique_integer([:positive])}@example.com"})

    %{owner: owner, other: other}
  end

  defp event(owner, attrs) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "Bowling night",
        owner_id: owner.id,
        title: "Bowling Night",
        raw_code:
          ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})
      })

    build |> Ecto.Changeset.change(attrs) |> Repo.update!()
  end

  test "only the owner's invite-only or unlisted card offers the first invitation", %{
    owner: owner,
    other: other
  } do
    private = event(owner, visibility: "private")
    link = event(owner, visibility: "link")
    domain = event(owner, visibility: "domain", door_domain: "example.com")
    seen = event(owner, first_outside_open_at: DateTime.utc_now(:second))
    shared = event(owner, share_with: "people", open_to_ids: [other.id])
    cancelled = event(owner, cancelled_at: DateTime.utc_now(:second))
    invited = event(owner, visibility: "link")
    Repo.insert!(%Invite{build_id: invited.id, sender_id: owner.id, receiver_id: other.id})
    named = event(owner, visibility: "link")
    {:ok, _} = Participants.invite_by_email(named.id, "priya@example.com", "Priya", owner.id)
    joined = event(owner, visibility: "link")
    :ok = Sandbox.add_member(joined, other.id, "link")

    builds = [private, link, domain, seen, shared, cancelled, invited, named, joined]

    assert Invites.awaiting_first_invite(Enum.map(builds, & &1.id)) ==
             MapSet.new([private.id, link.id])

    summaries = ChannelSerializers.build_summaries(builds, fn _ -> "owner" end, viewer: owner.id)

    assert Enum.map(summaries, & &1["offer_first_invite"]) == [
             true,
             true,
             false,
             false,
             false,
             false,
             false,
             false,
             false
           ]

    assert ChannelSerializers.build_summary(private, "owner")["offer_first_invite"]
    refute ChannelSerializers.build_summary(private, "guest")["offer_first_invite"]
  end
end
