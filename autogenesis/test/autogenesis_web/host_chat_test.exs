defmodule AutogenesisWeb.HostChatTest do
  @moduledoc """
  THE CO-HOSTS CHAT (owner, Sep 25 2026): the hosting team's own room beside
  the group chat, there once the team is at least two people, the owner
  included; read and written only by the team as it is RIGHT NOW, and never
  seen – not even as a hint – by anybody else.

  Real sockets against the real channel, in :auto mode like the other channel
  suites. Every socket here is joined from this one test process, so a push
  that leaked to a guest would arrive here as one push too many.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{BuildMessages, HostChat, Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner")
    cohost = user("cohost")
    guest = user("guest")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "supper club", raw_code: @ast, owner_id: owner.id, title: "Supper Club"})

    :ok = Sandbox.add_member(build, cohost.id, "invite")
    :ok = Sandbox.add_member(build, guest.id, "invite")

    %{owner: owner, cohost: cohost, guest: guest, build: build}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "hostchat-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp join_as(user, build) do
    {:ok, reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    {reply, socket}
  end

  defp cohost!(build, user), do: {:ok, _} = Sandbox.set_cohost(build.id, user.id, true)

  describe "a team of one" do
    test "the owner alone has no room, and the payload does not mention one", %{owner: owner, build: build} do
      {reply, socket} = join_as(owner, build)
      assert reply["host_chat"] == nil
      refute HostChat.open?(build)

      ref = push(socket, "host_chat_list", %{})
      assert_reply ref, :error, %{"code" => "forbidden"}
      ref = push(socket, "host_chat_send", %{"body" => "anyone there?"})
      assert_reply ref, :error, %{"code" => "forbidden"}
    end
  end

  describe "a team of two" do
    test "the owner and a co-host share the room; a guest cannot see or reach it",
         %{owner: owner, cohost: cohost, guest: guest, build: build} do
      cohost!(build, cohost)

      {owner_reply, owner_socket} = join_as(owner, build)
      assert %{"open" => true, "unread" => 0, "team" => 2} = owner_reply["host_chat"]

      {guest_reply, guest_socket} = join_as(guest, build)
      assert guest_reply["host_chat"] == nil

      ref = push(owner_socket, "host_chat_send", %{"body" => "Can you grab the ice?"})
      assert_reply ref, :ok, %{"message" => %{"body" => "Can you grab the ice?"}}

      # The owner's own socket hears it; the guest's does not – one push, not two.
      assert_push "host_chat_message", %{"body" => "Can you grab the ice?"}
      refute_push "host_chat_message", _

      # The guest can neither read nor write it.
      ref = push(guest_socket, "host_chat_list", %{})
      assert_reply ref, :error, %{"code" => "forbidden"}
      ref = push(guest_socket, "host_chat_send", %{"body" => "hi hosts"})
      assert_reply ref, :error, %{"code" => "forbidden"}

      # And the event's group chat never saw a word of it.
      %{messages: chat} = BuildMessages.list(build.id, limit: 100)
      assert Enum.all?(chat, &(&1.body != "Can you grab the ice?"))

      # The co-host has one unread, reads it, and has none.
      assert HostChat.unread(build, cohost.id) == 1
      assert HostChat.unread(build, owner.id) == 0
      {cohost_reply, cohost_socket} = join_as(cohost, build)
      assert %{"unread" => 1} = cohost_reply["host_chat"]

      ref = push(cohost_socket, "host_chat_list", %{})
      assert_reply ref, :ok, %{"messages" => [%{"body" => "Can you grab the ice?", "user_id" => uid}]}
      assert uid == owner.id

      ref = push(cohost_socket, "host_chat_read", %{})
      assert_reply ref, :ok, %{"summary" => %{"unread" => 0}}
    end

    test "a host edits and takes back only their own words", %{owner: owner, cohost: cohost, build: build} do
      cohost!(build, cohost)
      {:ok, %{"id" => id}, _team} = HostChat.post(build, owner.id, "Doors at 7")

      assert {:error, :not_found} = HostChat.edit(build, cohost.id, id, "Doors at 8")
      assert {:error, :not_found} = HostChat.delete(build, cohost.id, id)

      assert {:ok, %{"body" => "Doors at 7:30", "edited_at" => at}, _} = HostChat.edit(build, owner.id, id, "Doors at 7:30")
      assert is_binary(at)
      assert {:ok, ^id, _} = HostChat.delete(build, owner.id, id)
      assert HostChat.list(build, owner.id) == []
    end

    test "empty and over-long messages are refused", %{owner: owner, cohost: cohost, build: build} do
      cohost!(build, cohost)
      assert {:error, :empty} = HostChat.post(build, owner.id, "   ")
      assert {:error, :too_long} = HostChat.post(build, owner.id, String.duplicate("a", 2_001))
    end
  end

  describe "the team changes" do
    test "demoting the only co-host closes the room for both, live, and keeps its history",
         %{owner: owner, cohost: cohost, build: build} do
      cohost!(build, cohost)
      {:ok, _, _} = HostChat.post(build, owner.id, "Before the change")
      {_reply, cohost_socket} = join_as(cohost, build)

      {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, false)

      # Every open copy of the event is told what the room now is for it.
      assert_push "host_chat_state", %{"summary" => nil}

      ref = push(cohost_socket, "host_chat_send", %{"body" => "still here?"})
      assert_reply ref, :error, %{"code" => "forbidden"}
      refute HostChat.member?(build, owner.id)

      # Back to two: the history is where it was.
      cohost!(build, cohost)
      assert [%{"body" => "Before the change"}] = HostChat.list(build, owner.id)
    end
  end

  test "a socket outside the team drops a room message without pushing it" do
    # push/3 on a socket that never joined raises, so reaching it would fail
    # this test: the filter is what keeps a guest's socket from ever trying.
    socket = %Phoenix.Socket{assigns: %{user_id: 999_999, build_id: 1}}
    assert {:noreply, ^socket} = BuildChannel.handle_info({:host_chat, "host_chat_message", %{"body" => "x"}, [1, 2]}, socket)
  end
end
