defmodule AutogenesisWeb.HousePaletteTest do
  @moduledoc """
  HOUSE-PALETTE-PLAN part 2 – dark mode is the ACCOUNT's (owner, Sep 28
  2026): one switch in Profile settings, saved on the profile, the same on
  every device the person signs in on, and light for an account that never
  set it.

  Driven through the real user channel, read back from the row. The second
  socket stands in for another of the account's devices, which must follow
  at once – and must NOT be told anything when some other setting changes.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.Accounts.User
  alias Autogenesis.Repo

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp account do
    stamp = "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "house-#{stamp}@example.com"})
    u
  end

  defp join(user) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{user.id}", %{})

    socket
  end

  test "an account that never set it is light, and says so in its profile" do
    user = account()
    assert Repo.get!(User, user.id).dark_mode == false
    assert AutogenesisWeb.UserChannel.Helpers.serialize_profile(Repo.get!(User, user.id))["dark_mode"] == false
  end

  test "switching it on saves it on the account and the account's other devices follow" do
    user = account()
    here = join(user)
    _other_device = join(user)

    ref = push(here, "update_profile", %{"dark_mode" => true})
    assert_reply ref, :ok, %{"profile" => %{"dark_mode" => true}}, 2000
    assert Repo.get!(User, user.id).dark_mode == true
    assert_push "house_look", %{"dark_mode" => true}, 2000

    # And back off.
    ref = push(here, "update_profile", %{"dark_mode" => false})
    assert_reply ref, :ok, %{"profile" => %{"dark_mode" => false}}, 2000
    assert Repo.get!(User, user.id).dark_mode == false
    assert_push "house_look", %{"dark_mode" => false}, 2000
  end

  test "another setting changing tells no device about the look" do
    user = account()
    here = join(user)

    ref = push(here, "update_profile", %{"content_language" => "fr"})
    assert_reply ref, :ok, %{"profile" => %{"dark_mode" => false, "content_language" => "fr"}}, 2000
    refute_push "house_look", _, 300
  end

  test "the same value again is not news" do
    user = account()
    here = join(user)

    ref = push(here, "update_profile", %{"dark_mode" => false})
    assert_reply ref, :ok, %{"profile" => %{"dark_mode" => false}}, 2000
    refute_push "house_look", _, 300
  end
end
