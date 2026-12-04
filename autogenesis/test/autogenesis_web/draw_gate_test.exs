defmodule AutogenesisWeb.DrawGateTest do
  @moduledoc """
  A SECRET DRAW TAKES AN ACCOUNT (owner, Sep 30 2026). `secret_assign` sends
  each match to an account and skipped a link guest's row without a word, so
  joining the draw asks a link guest to sign in – the guestbook's gate. Every
  other write on the page is theirs as before.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{email: "draw-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    raw =
      Jason.encode!(%{
        "initial_screen" => "home",
        "screens" => %{"home" => %{"type" => "Page", "children" => []}},
        "state" => %{"participants" => [], "wishes" => [], "drawn" => false},
        "actions" => %{
          "join_draw" => %{
            "type" => "sequence",
            "open_to" => "everyone",
            "steps" => [
              %{"type" => "collection_insert", "collection" => "participants", "value_source" => %{"name" => "$context.caller_name"}}
            ]
          },
          "add_wish" => %{
            "type" => "collection_insert",
            "open_to" => "everyone",
            "collection" => "wishes",
            "value_source" => %{"text" => "$action_payload.text"}
          },
          "draw" => %{"type" => "secret_assign", "collection" => "participants", "host_only" => true}
        }
      })

    {:ok, build} = Sandbox.create_build(%{prompt: "secret santa", raw_code: raw, owner_id: owner.id, title: "Secret Santa"})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)
    %{build: build}
  end

  defp join_guest(build) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
    socket
  end

  defp join_account(build) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{email: "drawer-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{"share_token" => build.share_token})

    socket
  end

  test "a link guest is asked to sign in to join the draw, even inside a sequence", %{build: build} do
    ref = push(join_guest(build), "dispatch_action", %{"action_id" => "join_draw", "payload" => %{}})
    assert_reply ref, :error, %{code: "sign_in_required"}
  end

  test "a link guest's other writes are untouched", %{build: build} do
    ref = push(join_guest(build), "dispatch_action", %{"action_id" => "add_wish", "payload" => %{"text" => "socks"}})
    assert_reply ref, :ok, _, 2_000
  end

  test "an account joins the draw", %{build: build} do
    ref = push(join_account(build), "dispatch_action", %{"action_id" => "join_draw", "payload" => %{}})
    assert_reply ref, :ok, _, 2_000
  end
end
