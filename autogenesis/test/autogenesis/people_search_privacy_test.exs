defmodule Autogenesis.PeopleSearchPrivacyTest do
  @moduledoc """
  PEOPLE SEARCH IS NOT AN ADDRESS BOOK (Sep 2026). Each test fails on the code
  before it: search ILIKE'd `%q%` over `users.email`, ignored
  `hide_email_from_others`, had no rate limit, named a person with no
  username by their email's local part, and answered a friend request to a
  private address differently from one to nobody.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Accounts, Social}
  alias Autogenesis.Accounts.User

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  defp unique, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  defp user(email, attrs \\ %{}) do
    {:ok, u} = Accounts.register_user(%{email: email})

    if attrs == %{} do
      u
    else
      {:ok, u} = Accounts.update_profile(u, attrs)
      u
    end
  end

  defp join(user) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{user.id}", %{})

    socket
  end

  defp ids(results), do: Enum.map(results, & &1.user.id)

  test "a fragment of an address finds nobody – not the domain, not the local part" do
    u = unique()
    me = user("me#{u}@example.com")
    target = user("dana.lee#{u}@acme#{u}.com")

    refute target.id in ids(Social.search_users(me.id, "acme#{u}"))
    refute target.id in ids(Social.search_users(me.id, "@acme#{u}.com"))
    refute target.id in ids(Social.search_users(me.id, "dana.lee#{u}"))
    # A LIKE wildcard is a character, not "everyone".
    assert Social.search_users(me.id, "%%%") == []
  end

  test "a whole address finds its account – unless that person keeps it private" do
    u = unique()
    me = user("me#{u}@example.com")
    open = user("open#{u}@example.com")
    hidden = user("hidden#{u}@example.com", %{"hide_email_from_others" => true})

    assert ids(Social.search_users(me.id, "open#{u}@example.com")) == [open.id]
    assert ids(Social.search_users(me.id, "  OPEN#{u}@Example.com ")) == [open.id]
    assert Social.search_users(me.id, "hidden#{u}@example.com") == []
    refute hidden.id in ids(Social.search_users(me.id, "hidden#{u}"))
  end

  test "names and usernames still match as substrings" do
    u = unique()
    me = user("me#{u}@example.com")
    named = user("n#{u}@example.com", %{"signature_name" => "Zephyrine #{u}"})
    handled = user("h#{u}@example.com", %{"username" => "qx#{u}"})

    assert named.id in ids(Social.search_users(me.id, "ephyrine #{u}"))
    assert handled.id in ids(Social.search_users(me.id, "@qx#{u}"))
  end

  test "nobody is ever shown as their email's local part" do
    u = unique()
    bare = user("rafael.molina#{u}@example.com")

    refute User.display_handle(bare) =~ "rafael"
    refute User.signature_name(bare) =~ "rafael"

    card = AutogenesisWeb.ChannelSerializers.public_user(bare)
    refute inspect(card) =~ "rafael"
    assert card["signature_name"] == User.fallback_name()

    named = user("sam.o#{u}@example.com", %{"signature_name" => "Sam"})
    assert User.display_handle(named) == "Sam"
  end

  test "search is rate limited" do
    u = unique()
    me = user("rl#{u}@example.com")
    s = join(me)

    tripped =
      Enum.find_value(1..600, fn _ ->
        ref = push(s, "search_users", %{"query" => "a"})

        receive do
          %Phoenix.Socket.Reply{ref: ^ref, status: :error, payload: %{"code" => "rate_limited"}} -> true
          %Phoenix.Socket.Reply{ref: ^ref} -> nil
        after
          2000 -> flunk("no reply")
        end
      end)

    assert tripped
  end

  test "a friend request to a private address answers exactly like one to nobody" do
    u = unique()
    me = user("fr#{u}@example.com", %{"username" => "fr#{u}"})
    user("private#{u}@example.com", %{"hide_email_from_others" => true})
    s = join(me)

    ref = push(s, "send_friend_request", %{"identifier" => "private#{u}@example.com"})
    assert_reply ref, :error, hidden_reply, 2000

    ref = push(s, "send_friend_request", %{"identifier" => "nobody#{u}@example.com"})
    assert_reply ref, :error, unknown_reply, 2000

    assert hidden_reply == unknown_reply
    assert unknown_reply["message"] == Social.not_found_message()
  end

  test "a search row with no username can still be added, by account id" do
    u = unique()
    me = user("add#{u}@example.com", %{"username" => "add#{u}"})
    nameless = user("nameless#{u}@example.com", %{"hide_email_from_others" => true})
    s = join(me)

    ref = push(s, "send_friend_request", %{"user_id" => nameless.id})
    assert_reply ref, :ok, %{"sent" => true}, 2000
  end
end
