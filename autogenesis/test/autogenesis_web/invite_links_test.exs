defmodule AutogenesisWeb.InviteLinksTest do
  @moduledoc """
  PRODUCT-FLOW "Invite links that don't quite work". Three links a person was
  handed that used to fail them:

    * an emailed invite code, opened while SIGNED IN, on a private event;
    * the emailed rejoin link, which moved a guest's name to the new device
      but left their RSVP on the old one;
    * "Add to calendar" on a private event, which was a 404 everywhere.

  Real sockets and the real share door, in :auto mode like the other channel
  suites.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  import Phoenix.ConnTest, only: [build_conn: 0, get: 2]
  import Plug.Conn, only: [get_resp_header: 2]
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{GuestPrivacy, Participants, Repo, Rsvps, Sandbox}
  alias AutogenesisWeb.BuildChannel

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("host")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "supper",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Supper Club"
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.to_iso8601(Date.add(Date.utc_today(), 14)))

    {:ok, _} = Sandbox.set_visibility(build.id, "private", owner.id)
    %{owner: owner, build: Sandbox.get_build!(build.id)}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "links-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp join_account(user, build, params) do
    AutogenesisWeb.UserSocket
    |> socket("user_socket:#{user.id}", %{user_id: user.id})
    |> subscribe_and_join(BuildChannel, "build:#{build.id}", params)
  end

  defp join_guest(build, params) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    subscribe_and_join(socket, "build:#{build.id}", params)
  end

  # UX-AUDIT-3 H1: they get in AS THEMSELVES – the invitation was sent to an
  # address they do not hold, so it stays pending for the person it went to.
  test "a signed-in person with an emailed invite code gets into a private event, as a member", %{build: build} do
    invitee = user("invitee")
    {:ok, pending} = Participants.invite_by_email(build.id, "somewhere-else-#{stamp()}@example.com")

    # Without the code the door is shut, as it should be.
    assert {:error, _} = join_account(invitee, build, %{})

    assert {:ok, _reply, _socket} = join_account(invitee, build, %{"invite" => pending.claim_code})
    assert Sandbox.admitted_member?(Sandbox.get_build!(build.id), invitee.id)
    assert [_] = Participants.list_pending_invited(build.id)
  end

  test "a code that matches nothing still opens nothing", %{build: build} do
    assert {:error, _} = join_account(user("stranger"), build, %{"invite" => "NOTACODE"})
  end

  # UX-AUDIT-3 H1: the link alone no longer moves an invitation somebody is
  # already holding – a forwarded email carries the same link. The second
  # device is ASKED ("held"), and the invitee's fresh code (sent to their own
  # inbox) is what carries the answer across.
  test "the emailed rejoin link carries the guest's RSVP to the new device", %{build: build} do
    {:ok, pending} = Participants.invite_by_email(build.id, "guest-#{stamp()}@example.com")

    {:ok, _, first} = join_guest(build, %{"invite" => pending.claim_code})
    first_key = first.assigns.guest_id
    {:ok, _} = Rsvps.set(build.id, first_key, %{"status" => "going", "plus_ones" => 0})

    # The same link on a new device is asked about, and moves nothing.
    {:ok, reply, held} = join_guest(build, %{"invite" => pending.claim_code})
    assert reply["invite"]["state"] == "held"
    assert Rsvps.get(build.id, held.assigns.guest_id) == nil

    # "I'm Ana": the fresh code from their inbox carries the answer across.
    {:ok, fresh} = Participants.start_reclaim(build.id, pending.claim_code)
    {:ok, _, second} = join_guest(build, %{"invite" => fresh.claim_code})
    second_key = second.assigns.guest_id

    assert Rsvps.get(build.id, second_key).status == "going"
    assert Rsvps.get(build.id, first_key) == nil
  end

  describe "a private event's calendar" do
    test "an admitted viewer's own link opens it; the bare link and a stranger get nothing", %{owner: owner, build: build} do
      # Nothing anyone-may-use exists on a private event…
      assert AutogenesisWeb.ChannelSerializers.ics_url(build) == nil
      # …and a stranger is handed no link at all.
      assert GuestPrivacy.ics_url_for(build, "999999999") == nil

      url = GuestPrivacy.ics_url_for(build, to_string(owner.id))
      assert is_binary(url) and url =~ "?v="

      path = URI.parse(url)
      signed = get(build_conn(), path.path <> "?" <> path.query)
      assert signed.status == 200
      assert get_resp_header(signed, "cache-control") == ["private, max-age=900"]

      assert get(build_conn(), path.path).status == 404
    end

    test "a link forwarded after its holder was removed stops opening", %{build: build} do
      guest = user("guest")
      :ok = Sandbox.add_member(build, guest.id, "invite")
      url = GuestPrivacy.ics_url_for(build, to_string(guest.id))
      assert is_binary(url)

      Sandbox.remove_collaborator(build.id, guest.id)

      path = URI.parse(url)
      assert get(build_conn(), path.path <> "?" <> path.query).status == 404
    end
  end
end
