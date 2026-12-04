defmodule AutogenesisWeb.GuestJoinTest do
  @moduledoc """
  End-to-end admission test for guest-by-possession (events pivot, Phase 1):
  a real UserSocket guest connect + BuildChannel join against a link build,
  with and without the share token. This is the server half of runbook step
  1.2, runnable without a browser.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}

  setup do
    # AUTO mode, not the sandbox: a channel join fans out across many
    # processes (StateServer, collections, participants), and funneling them
    # through one shared sandbox connection starves the pool when the whole
    # suite runs. These tests create their own uniquely-named rows and don't
    # need rollback isolation. Sync tests run after all async ones, so
    # flipping the global mode here can't affect them; restore :manual after.
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    # :auto mode persists rows across runs, and unique_integer restarts per
    # run — os_time makes the address unique across runs too.
    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email:
          "owner-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "taco night",
        raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}}),
        owner_id: owner.id,
        title: "Taco Night",
        icon: "🌮"
      })

    %{build: build}
  end

  defp guest_socket do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    socket
  end

  test "new builds are born on the link rung with a token", %{build: build} do
    assert build.visibility == "link"
    assert is_binary(build.share_token) and byte_size(build.share_token) > 10
  end

  test "a guest presenting the share token is admitted at the external tier", %{build: build} do
    assert {:ok, reply, socket} =
             subscribe_and_join(guest_socket(), "build:#{build.id}", %{
               "share_token" => build.share_token
             })

    assert socket.assigns.viewer_tier == "external"
    assert is_map(reply)
  end

  test "authed-assuming handlers survive a guest socket (the post-join KeyError crash)",
       %{build: build} do
    # Regression: the client fires list_invites right after joining; the
    # handler read socket.assigns.user_id strictly, guest sockets had no
    # :user_id, the KeyError killed the channel, and the client showed the
    # ask-to-join gate AFTER a successful join.
    {:ok, _reply, socket} =
      subscribe_and_join(guest_socket(), "build:#{build.id}", %{
        "share_token" => build.share_token
      })

    ref = push(socket, "list_invites", %{})
    assert_reply ref, :ok, %{invites: invites}
    # And a guest never sees invitee email addresses.
    refute Enum.any?(invites, fn i -> is_binary(i[:receiver_email]) and i[:receiver_email] != "" end)

    # The channel is still alive afterwards.
    ref2 = push(socket, "list_invites", %{})
    assert_reply ref2, :ok, _
  end

  test "a guest WITHOUT the token is denied", %{build: build} do
    assert {:error, _} = subscribe_and_join(guest_socket(), "build:#{build.id}", %{})
  end

  test "a guest with a WRONG token is denied", %{build: build} do
    assert {:error, _} =
             subscribe_and_join(guest_socket(), "build:#{build.id}", %{
               "share_token" => "not-the-token"
             })
  end

  test "guests play server-authoritative game moves; forged binds and turns are refused",
       %{build: build} do
    # Rewrite the build with a bound TicTacToe so game_bind_for finds it.
    ast = ~s({"initial_screen":"home","state":{"board":{}},"actions":{},
      "screens":{"home":{"type":"Page","children":[
        {"type":"TicTacToe","bind":"$state.board"}]}}) <> "}"

    {:ok, _} = Autogenesis.Sandbox.update_build(build, %{raw_code: ast})
    build = Autogenesis.Sandbox.get_build!(build.id)

    {:ok, _reply, socket} =
      subscribe_and_join(guest_socket(), "build:#{build.id}", %{
        "share_token" => build.share_token
      })

    ref =
      push(socket, "game_move", %{
        "bind" => "$state.board",
        "game" => "tictactoe",
        "move" => %{"type" => "move", "index" => 0}
      })

    assert_reply ref, :ok, %{state: state}
    assert get_in(state, ["board", "cells"]) |> Enum.at(0) == "X"

    # Same guest again out of turn (X can't take the O seat):
    ref2 =
      push(socket, "game_move", %{
        "bind" => "$state.board",
        "game" => "tictactoe",
        "move" => %{"type" => "move", "index" => 1}
      })

    assert_reply ref2, :error, %{code: "not_your_turn"}

    # A bind no game component declares is refused outright.
    ref3 =
      push(socket, "game_move", %{
        "bind" => "$state.rsvps",
        "game" => "tictactoe",
        "move" => %{"type" => "move", "index" => 1}
      })

    assert_reply ref3, :error, %{code: "forbidden"}
  end

  test "a private build denies even with the token", %{build: build} do
    {:ok, _} = Sandbox.set_visibility(build.id, "private", build.owner_id)

    assert {:error, _} =
             subscribe_and_join(guest_socket(), "build:#{build.id}", %{
               "share_token" => build.share_token
             })
  end
end
