defmodule AutogenesisWeb.NamedWordsTest do
  @moduledoc """
  WORDS OTHER PEOPLE READ CARRY A NAME (owner ruling, Sep 16 2026) – and the
  guestbook and reviews now take an ACCOUNT (owner, Sep 25 2026): they are
  after-event words that stay on the Memories page, like photos. A name alone
  no longer signs or reviews; a sticker still asks nothing. A host (owner or
  co-host) cannot review their own event: reviews are the guests' verdict.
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
      Autogenesis.Accounts.register_user(%{email: "words-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    raw =
      Jason.encode!(%{
        "initial_screen" => "home",
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{"type" => "Guestbook", "collection" => "guestbook"},
              %{"type" => "Reviews", "collection" => "reviews"}
            ]
          }
        },
        "state" => %{},
        "actions" => %{}
      })

    {:ok, build} = Sandbox.create_build(%{prompt: "party", raw_code: raw, owner_id: owner.id, title: "Party"})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)
    %{owner: owner, build: build}
  end

  defp join_guest(build) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
    socket
  end

  defp name!(socket, name) do
    ref = push(socket, "set_participant", %{"name" => name})
    assert_reply ref, :ok, _
  end

  defp join_account(build) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{email: "signer-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{"share_token" => build.share_token})

    socket
  end

  test "a link guest is asked to sign in to sign the guestbook, named or not; an account signs", %{build: build} do
    guest = join_guest(build)

    ref = push(guest, "guestbook_sign", %{"collection" => "guestbook", "text" => "Great night"})
    assert_reply ref, :error, %{code: "sign_in_required"}

    name!(guest, "Pat")
    ref = push(guest, "guestbook_sign", %{"collection" => "guestbook", "text" => "Great night"})
    assert_reply ref, :error, %{code: "sign_in_required"}

    ref = push(join_account(build), "guestbook_sign", %{"collection" => "guestbook", "text" => "Great night"})
    assert_reply ref, :ok, _, 2_000
  end

  test "a link guest is asked to sign in to review, named or not; an account reviews", %{build: build} do
    guest = join_guest(build)
    review = %{"collection" => "reviews", "stars" => 5, "text" => "Loved it"}

    ref = push(guest, "review_submit", review)
    assert_reply ref, :error, %{code: "sign_in_required"}

    name!(guest, "Sam")
    ref = push(guest, "review_submit", review)
    assert_reply ref, :error, %{code: "sign_in_required"}

    ref = push(join_account(build), "review_submit", review)
    assert_reply ref, :ok, _, 2_000
  end

  test "the owner cannot review their own event", %{owner: owner, build: build} do
    {:ok, _, host} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{owner.id}", %{user_id: owner.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    ref = push(host, "review_submit", %{"collection" => "reviews", "stars" => 5, "text" => "Mine is great"})
    assert_reply ref, :error, %{code: "host"}
  end
end
