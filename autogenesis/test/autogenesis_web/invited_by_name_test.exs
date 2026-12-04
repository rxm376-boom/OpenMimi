defmodule AutogenesisWeb.InvitedByNameTest do
  @moduledoc """
  ASSISTANT-BLUEPRINT D6 (owner, Sep 21 2026): on an event that lets people in
  one by one, the people a HOST invited by name come straight in – the host
  already chose them. Everyone else still waits: whoever came by the link, and
  whoever a GUEST invited by name. Through the real channel, the way a guest
  answers.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{GuestPrivacy, Participants, Repo, Sandbox}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    user = fn tag ->
      {:ok, u} =
        Autogenesis.Accounts.register_user(%{
          email: "#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      u
    end

    owner = user.("d6-host")
    guest = user.("d6-guest")

    raw = ~s({"initial_screen":"home","state":{},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?"}]}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "supper club", raw_code: raw, owner_id: owner.id, title: "Supper Club", icon: "🍷"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(10) |> Date.to_iso8601())
    {:ok, build} = Sandbox.set_event_details(build.id, %{"guest_privacy" => "approval"})
    Sandbox.add_member(build, guest.id, "link")

    %{build: Sandbox.get_build!(build.id), owner: owner, guest: guest}
  end

  defp answer_as(build, participant) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _reply, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
    ref = push(socket, "claim_participant", %{"code" => participant.claim_code})
    assert_reply ref, :ok, _
    ref = push(socket, "rsvp_set", %{"status" => "going"})
    assert_reply ref, :ok, %{"rsvp" => %{"mine" => mine}}
    mine["approval"]
  end

  test "someone the host invited by name comes straight in", %{build: build, owner: owner} do
    {:ok, p} = Participants.invite_by_email(build.id, "priya@example.com", "Priya", owner.id)
    assert p.invited_by_id == owner.id
    assert answer_as(build, p) == "approved"
  end

  test "someone a guest invited by name still waits, and so does the link", %{build: build, guest: guest} do
    {:ok, p} = Participants.invite_by_email(build.id, "cy@example.com", "Cy", guest.id)
    assert answer_as(build, p) == "pending"

    {:ok, walk} = Participants.invite_by_email(build.id, "old@example.com", "Old")
    # No inviter recorded (an invitation from before D6): waits, as it did.
    assert answer_as(build, walk) == "pending"
  end

  test "a host's invitation outranks a guest's, whichever came first", %{build: build, owner: owner, guest: guest} do
    {:ok, _} = Participants.invite_by_email(build.id, "ana@example.com", "Ana", guest.id)
    {:ok, p} = Participants.invite_by_email(build.id, "ana@example.com", "Ana", owner.id)
    assert p.invited_by_id == owner.id

    {:ok, again} = Participants.invite_by_email(build.id, "ana@example.com", "Ana", guest.id)
    assert again.invited_by_id == owner.id

    {:ok, t} = Participants.invite_by_phone(build.id, "+1 555 010 2030", "Tex", owner.id)
    assert GuestPrivacy.invited_by_host?(build, t.token)
  end

  test "an account the host invited is in; one a guest invited is not", %{build: build, owner: owner, guest: guest} do
    {:ok, friend} =
      Autogenesis.Accounts.register_user(%{email: "d6-friend-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    {:ok, other} =
      Autogenesis.Accounts.register_user(%{email: "d6-other-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    Repo.insert!(%Autogenesis.Sandbox.Invite{build_id: build.id, sender_id: owner.id, receiver_id: friend.id, status: "accepted"})
    Repo.insert!(%Autogenesis.Sandbox.Invite{build_id: build.id, sender_id: guest.id, receiver_id: other.id, status: "accepted"})

    assert GuestPrivacy.invited_by_host?(build, to_string(friend.id))
    refute GuestPrivacy.invited_by_host?(build, to_string(other.id))
    refute GuestPrivacy.invited_by_host?(build, "guest:nobody")
  end
end
