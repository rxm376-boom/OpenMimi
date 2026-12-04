defmodule AutogenesisWeb.EventBanTest do
  @moduledoc """
  NOT ALLOWED BACK IN (owner, Sep 16 2026). A host's ban from one event must
  shut every door — the link, the public page, an invite, a join request, a
  claim code, and a page still open — and a plain Remove must still be a
  tidy-up the person can come back from. Letting them back in restores the
  door; a past event keeps the fact that they were there.

  Real sockets against the real channel, in :auto mode like the other channel
  suites (a join fans out across processes).
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Attendances, EventBans, Invites, Participants, Repo, Rsvps, Sandbox}
  alias AutogenesisWeb.BuildChannel

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})
  @calm "You're no longer on this event."

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("host")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "taco night", raw_code: @ast, owner_id: owner.id, title: "Taco Night"})

    %{owner: owner, build: build}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "ban-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp join_account(user, build, params \\ %{}) do
    AutogenesisWeb.UserSocket
    |> socket("user_socket:#{user.id}", %{user_id: user.id})
    |> subscribe_and_join(BuildChannel, "build:#{build.id}", params)
  end

  defp join_guest(build, token \\ "", params \\ %{}) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => token})
    subscribe_and_join(socket, "build:#{build.id}", Map.put_new(params, "share_token", build.share_token))
  end

  defp member(build, u) do
    :ok = Sandbox.add_member(build, u.id, "invite")
    {:ok, _} = Rsvps.set(build.id, to_string(u.id), %{"status" => "going"})
    u
  end

  defp host_socket(owner, build) do
    {:ok, _reply, socket} = join_account(owner, build)
    socket
  end

  defp remove(host, key, ban?) do
    ref = push(host, "remove_member", %{"user_id" => to_string(key), "ban" => ban?})
    ref
  end

  defp assert_closed(socket) do
    ref = Process.monitor(socket.channel_pid)
    assert_receive {:DOWN, ^ref, :process, _, _}, 2_000
  end

  describe "a ban shuts every door" do
    test "the open page is closed with the calm line, and the link refuses them", %{owner: owner, build: build} do
      guest = member(build, user("guest"))
      {:ok, _, guest_socket} = join_account(guest, build, %{"share_token" => build.share_token})
      host = host_socket(owner, build)

      ref = remove(host, guest.id, true)
      assert_reply ref, :ok, %{"banned" => true}

      assert_push "removed", %{"message" => @calm}
      assert_closed(guest_socket)

      refute Sandbox.collaborator?(build.id, guest.id)
      assert Rsvps.get(build.id, to_string(guest.id)) == nil

      assert {:error, %{reason: "removed", message: @calm}} =
               join_account(guest, build, %{"share_token" => build.share_token})
    end

    test "the public page refuses a banned account", %{owner: owner, build: build} do
      guest = member(build, user("guest"))
      {:ok, _} = Sandbox.set_visibility(build.id, "public", owner.id)
      host = host_socket(owner, build)

      assert_reply remove(host, guest.id, true), :ok, _
      assert {:error, %{reason: "removed"}} = join_account(guest, build)
    end

    test "a banned guest's device and the address they gave are both refused", %{owner: owner, build: build} do
      email = "guest-#{stamp()}@example.com"
      {:ok, reply, guest_socket} = join_guest(build)
      guest_key = guest_socket.assigns.guest_id

      ref = push(guest_socket, "set_participant", %{"name" => "Pat", "email" => email})
      assert_reply ref, :ok, _

      host = host_socket(owner, build)
      assert_reply remove(host, guest_key, true), :ok, _
      assert_push "removed", %{"message" => @calm}
      assert_closed(guest_socket)

      # The same device comes back by the link.
      assert {:error, %{reason: "removed"}} = join_guest(build, reply["guest_token"])

      # A fresh device gets the page (a token is a device)… and naming itself
      # with the banned address is refused and closed.
      {:ok, _, fresh} = join_guest(build)
      ref = push(fresh, "set_participant", %{"name" => "Pat", "email" => String.upcase(email)})
      assert_reply ref, :error, %{"code" => "removed", "message" => @calm}
      assert_closed(fresh)
    end

    test "an invite is refused and an old one cannot be accepted", %{owner: owner, build: build} do
      guest = user("guest")
      {:ok, _invite} = Invites.send(build.id, owner.id, guest.email)
      invite = Repo.get_by!(Autogenesis.Sandbox.Invite, build_id: build.id, receiver_id: guest.id)

      # Banned directly, so the pending row survives: this is the race.
      {:ok, _} = EventBans.ban(build.id, guest.id, banned_by: owner.id)

      assert {:error, @calm} = Invites.respond(invite.id, guest.id, "accepted")
      refute Sandbox.collaborator?(build.id, guest.id)

      Repo.delete!(invite)
      assert {:error, "That person can't be invited to this event."} = Invites.send(build.id, owner.id, guest.email)
    end

    test "a ban deletes the pending invite, so accepting finds nothing", %{owner: owner, build: build} do
      guest = user("guest")
      {:ok, _} = Invites.send(build.id, owner.id, guest.email)
      host = host_socket(owner, build)

      assert_reply remove(host, guest.id, true), :ok, _
      assert Repo.get_by(Autogenesis.Sandbox.Invite, build_id: build.id, receiver_id: guest.id) == nil
    end

    test "a join request is settled silently and approving it opens nothing", %{owner: owner, build: build} do
      guest = user("guest")

      delivery =
        Repo.insert!(%Autogenesis.Notifications.Delivery{
          user_id: owner.id,
          build_id: build.id,
          topic: "join_request",
          message: "asked to join",
          data: %{"kind" => "join_request", "requester_id" => guest.id},
          inserted_at: DateTime.utc_now()
        })

      host = host_socket(owner, build)
      assert_reply remove(host, guest.id, true), :ok, _

      assert Repo.get!(Autogenesis.Notifications.Delivery, delivery.id).data["handled"] == "declined"

      assert {:error, :removed} = AutogenesisWeb.UserChannel.Helpers.approve_join_request(build, guest.id)
      refute Sandbox.collaborator?(build.id, guest.id)
    end

    test "a claim code for a banned address opens nothing", %{owner: owner, build: build} do
      email = "invitee-#{stamp()}@example.com"
      {:ok, pending} = Participants.invite_by_email(build.id, email)

      # Banned by address alone (the row a guest ban writes), leaving the
      # invitation's claim code in place.
      {:ok, _} = EventBans.ban(build.id, "guest:gone-#{stamp()}", email: email, banned_by: owner.id)

      assert {:error, %{reason: "removed"}} = join_guest(build, "", %{"invite" => pending.claim_code})
      assert {:error, :removed} = Participants.claim(build.id, pending.claim_code, "guest:new-#{stamp()}")
      assert {:error, :removed} = Participants.claim_for_user(build.id, pending.claim_code, user("x").id)
      assert {:error, :removed} = Participants.invite_by_email(build.id, email)
    end

    test "a page still open after a ban refuses RSVP and chat", %{owner: owner, build: build} do
      guest = user("guest")
      {:ok, _, guest_socket} = join_account(guest, build, %{"share_token" => build.share_token})

      # Written directly: no {:access_ended, _} broadcast, so the socket stays up.
      {:ok, _} = EventBans.ban(build.id, guest.id, banned_by: owner.id)

      ref = push(guest_socket, "rsvp_set", %{"status" => "going"})
      assert_reply ref, :error, %{"code" => "removed", "message" => @calm}
      assert_closed(guest_socket)

      assert Rsvps.get(build.id, to_string(guest.id)) == nil
      refute Sandbox.collaborator?(build.id, guest.id)
      assert {:error, :removed} = Sandbox.record_participation(build, guest.id)

      # Chat, on a second open page: let them back in, reopen, ban again quietly.
      {:ok, _} = EventBans.unban(build.id, hd(EventBans.list(build.id))["id"])
      {:ok, _, chat_socket} = join_account(guest, build, %{"share_token" => build.share_token})
      {:ok, _} = EventBans.ban(build.id, guest.id, banned_by: owner.id)

      ref = push(chat_socket, "send_message", %{"body" => "hello"})
      assert_reply ref, :error, %{"code" => "removed"}
      assert_closed(chat_socket)
    end
  end

  describe "remove, unban and the rules" do
    test "a plain remove closes the page but the link still lets them back", %{owner: owner, build: build} do
      guest = member(build, user("guest"))
      {:ok, _, guest_socket} = join_account(guest, build, %{"share_token" => build.share_token})
      host = host_socket(owner, build)

      assert_reply remove(host, guest.id, false), :ok, %{"banned" => false}
      assert_push "removed", %{"message" => @calm}
      assert_closed(guest_socket)

      refute EventBans.banned?(build.id, guest.id)
      assert {:ok, _, _} = join_account(guest, build, %{"share_token" => build.share_token})
    end

    test "hosts see who is not allowed back, and letting them back in restores the door", %{owner: owner, build: build} do
      guest = member(build, user("guest"))
      host = host_socket(owner, build)
      assert_reply remove(host, guest.id, true), :ok, _

      ref = push(host, "list_members", %{})
      assert_reply ref, :ok, %{"banned" => [%{"id" => ban_id, "kind" => "account", "user_id" => uid}]}
      assert uid == to_string(guest.id)

      # A guest viewer is never shown the list.
      {:ok, _, viewer} = join_guest(build)
      ref = push(viewer, "list_members", %{})
      assert_reply ref, :ok, %{"banned" => []}

      ref = push(host, "unban_member", %{"ban_id" => ban_id})
      assert_reply ref, :ok, _

      refute EventBans.banned?(build.id, guest.id)
      assert {:ok, _, _} = join_account(guest, build, %{"share_token" => build.share_token})
    end

    test "a past event keeps the fact that they were there", %{owner: owner, build: build} do
      past = Date.utc_today() |> Date.add(-30) |> Date.to_iso8601()
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", past)
      build = Sandbox.get_build!(build.id)
      guest = member(build, user("guest"))
      host = host_socket(owner, build)

      assert_reply remove(host, guest.id, true), :ok, _

      refute Sandbox.collaborator?(build.id, guest.id)
      assert Attendances.attended?(build.id, guest.id), "a ban does not delete their memory of the night"
      assert Rsvps.get(build.id, to_string(guest.id)) == nil
    end

    test "a co-host cannot ban the owner or another co-host; the owner can", %{owner: owner, build: build} do
      a = member(build, user("cohost-a"))
      b = member(build, user("cohost-b"))
      {:ok, _} = Sandbox.set_cohost(build.id, a.id, true)
      {:ok, _} = Sandbox.set_cohost(build.id, b.id, true)

      {:ok, _, a_socket} = join_account(a, build)

      assert_reply remove(a_socket, owner.id, true), :error, %{"code" => "invalid"}
      assert_reply remove(a_socket, b.id, true), :error, %{"code" => "forbidden"}
      refute EventBans.banned?(build.id, b.id)
      assert_reply remove(a_socket, a.id, true), :error, %{"code" => "invalid"}

      host = host_socket(owner, build)
      assert_reply remove(host, b.id, true), :ok, _
      assert EventBans.banned?(build.id, b.id)
    end
  end

  describe "a block hides messages in event chat" do
    test "blocked senders are left out of the list, both directions", %{owner: owner, build: build} do
      blocker = member(build, user("blocker"))
      blocked = member(build, user("blocked"))
      {:ok, _} = Autogenesis.Social.block_user(blocker, blocked.id)

      {:ok, from_blocked} = Autogenesis.BuildMessages.create(build.id, blocked.id, "from blocked")
      {:ok, from_blocker} = Autogenesis.BuildMessages.create(build.id, blocker.id, "from blocker")
      {:ok, from_owner} = Autogenesis.BuildMessages.create(build.id, owner.id, "from host")

      ids = fn socket ->
        ref = push(socket, "list_messages", %{"limit" => 50})
        assert_reply ref, :ok, %{messages: messages}
        Enum.map(messages, & &1.id)
      end

      {:ok, _, blocker_socket} = join_account(blocker, build)
      seen = ids.(blocker_socket)
      refute from_blocked.id in seen
      assert from_blocker.id in seen and from_owner.id in seen

      {:ok, _, blocked_socket} = join_account(blocked, build)
      seen = ids.(blocked_socket)
      refute from_blocker.id in seen, "both directions"
      assert from_blocked.id in seen

      {:ok, _, owner_socket} = join_account(owner, build)
      seen = ids.(owner_socket)
      assert from_blocked.id in seen and from_blocker.id in seen

      # The live push reads the same predicate per socket.
      payload = %{user_id: blocked.id}
      refute AutogenesisWeb.BuildChannel.Members.show_message?(blocker_socket, payload)
      assert AutogenesisWeb.BuildChannel.Members.show_message?(owner_socket, payload)
      assert AutogenesisWeb.BuildChannel.Members.show_message?(blocker_socket, %{user_id: nil})
    end
  end
end
