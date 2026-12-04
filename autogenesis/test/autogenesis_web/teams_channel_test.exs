defmodule AutogenesisWeb.TeamsChannelTest do
  @moduledoc """
  TEAMS (TEAMS-PLAN §2) through the channels the app speaks.

  Pinned here: making a team and reading it back; the team-scoped look,
  place and public-page messages act on the TEAM for an organizer, refuse a
  stranger, and hand the socket back as the person; the team's brand; and
  "Hosted by" on the build channel – the owner's switch, with the event's
  new address in the reply and the team on a fresh join.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox, Teams}
  alias AutogenesisWeb.BuildChannel

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  defp account(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "tc-#{tag}-#{uniq()}@example.com"})
    u |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()
  end

  defp user_socket(user) do
    {:ok, _, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{user.id}", %{})

    socket
  end

  defp build_socket(user, build) do
    {:ok, reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    {reply, socket}
  end

  test "make a team, invite, and read it back" do
    sam = account("sam")
    s = user_socket(sam)

    ref = push(s, "create_team", %{"name" => "Lincoln Robotics"})
    assert_reply ref, :ok, %{"team" => %{"id" => team_id, "name" => "Lincoln Robotics", "role" => "owner"}, "teams" => [_]}, 3000

    ana = account("ana")
    ref = push(s, "invite_organizer", %{"team_id" => team_id, "email" => ana.email})
    assert_reply ref, :ok, %{"team" => %{"people" => people}}, 3000
    assert Enum.any?(people, &(&1["user_id"] == ana.id and &1["state"] == "invited"))

    a = user_socket(ana)
    ref = push(a, "respond_team_invite", %{"team_id" => team_id, "accept" => true})
    assert_reply ref, :ok, %{"teams" => [%{"id" => ^team_id, "state" => "active", "role" => "organizer"}]}, 3000
  end

  test "the team-scoped messages act on the team for an organizer and refuse a stranger" do
    sam = account("sam")
    {:ok, t} = Teams.create(sam, "Pop-up #{uniq()}")
    s = user_socket(sam)

    ref = push(s, "save_place", %{"team_id" => t.id, "place" => %{"name" => "The warehouse"}})
    assert_reply ref, :ok, %{"places" => [%{"name" => "The warehouse"}]}, 3000
    assert [%{name: "The warehouse"}] = Autogenesis.SavedPlaces.list(t.id)
    assert Autogenesis.SavedPlaces.list(sam.id) == []

    # The socket is still Sam's afterwards.
    ref = push(s, "list_places", %{})
    assert_reply ref, :ok, %{"places" => []}, 3000

    ref = push(s, "public_page", %{"team_id" => t.id})
    assert_reply ref, :ok, _page, 3000

    zed = account("zed")
    z = user_socket(zed)
    ref = push(z, "list_places", %{"team_id" => t.id})
    assert_reply ref, :error, %{"code" => "forbidden"}, 3000
  end

  test "the team's brand, for an organizer" do
    sam = account("sam")
    {:ok, t} = Teams.create(sam, "Cafe #{uniq()}")
    s = user_socket(sam)

    ref = push(s, "set_team_brand", %{"team_id" => t.id, "brand" => %{"colors" => ["#1E3A8A"]}})
    assert_reply ref, :ok, %{"brand" => %{"colors" => ["#1E3A8A"]}}, 3000

    ref = push(s, "set_team_brand", %{"team_id" => t.id, "brand" => %{"logo" => "https://elsewhere.example/logo.png"}})
    assert_reply ref, :error, %{"message" => _}, 3000
  end

  test "Hosted by: the owner puts the event on the team; guests see the team" do
    sam = account("sam")
    {:ok, t} = Teams.create(sam, "Lincoln Robotics")
    {:ok, b} = Sandbox.create_build(%{prompt: "a club night", raw_code: @ast, owner_id: sam.id, title: "Robot night #{uniq()}"})
    {:ok, b} = Sandbox.set_visibility(b.id, "link", sam.id)

    {_reply, s} = build_socket(sam, b)
    ref = push(s, "set_event_team", %{"team_id" => t.id})
    handle = String.downcase(Repo.get!(Autogenesis.Accounts.User, t.id).username)
    assert_reply ref, :ok, %{"team" => %{"id" => team_id, "name" => "Lincoln Robotics"}, "public_url" => url}, 3000
    assert team_id == t.id
    assert url =~ "/#{handle}/"

    {reply, _} = build_socket(sam, Sandbox.get_build!(b.id))
    assert reply["owner_signature_name"] == "Lincoln Robotics"
    assert reply["team"]["id"] == t.id
  end
end
