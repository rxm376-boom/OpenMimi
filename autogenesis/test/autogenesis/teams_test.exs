defmodule Autogenesis.TeamsTest do
  @moduledoc """
  TEAMS (TEAMS-PLAN §2, Sep 29 2026), against the database.

  Pinned here:

    * a team is a host account nobody signs in to, with an address minted
      from its name, invisible to people search;
    * invitations – to an account, and to an address with no account yet –
      and saying yes seats the organizer on every team event;
    * an event onto a team: only its owner, only onto a team they organize
      for; the organizers become co-hosts; the address moves under the team's
      handle and the old one keeps opening it; guests see the team's name;
    * a person's page, followers and past guests stop counting team events,
      and the team's start counting them;
    * leaving: seats go, events the leaver owned pass to the team's owner and
      the leaver stays on as a guest; a hand-seated co-host keeps their seat;
    * handing over, deleting (events back to their owners, address retired
      and still opening them), and an owner's account being deleted.

  `:auto` sandbox like the other DB suites.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Addresses, Repo, Sandbox, Teams}
  alias Autogenesis.Accounts.User
  alias Autogenesis.Sandbox.Collaborator
  alias Autogenesis.Teams.Member

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: "#{System.os_time(:microsecond)}#{System.unique_integer([:positive])}"

  defp account(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "team-#{tag}-#{uniq()}@example.com"})
    {:ok, u} = Autogenesis.Accounts.update_profile(u, %{"signature_name" => String.capitalize(tag)})
    u |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()
  end

  defp event(owner, title \\ "Robot night") do
    {:ok, b} = Sandbox.create_build(%{prompt: "a club night", raw_code: @ast, owner_id: owner.id, title: title})
    {:ok, _} = Sandbox.set_visibility(b.id, "link", owner.id)
    Sandbox.get_build!(b.id)
  end

  defp team(owner, name \\ nil) do
    {:ok, t} = Teams.create(owner, name || "Lincoln Robotics #{uniq()}")
    t
  end

  defp join(team, person) do
    {:ok, _} = Teams.invite(team.id, owner_of(team), person.email)
    :ok = Teams.respond(team.id, Repo.get!(User, person.id), true)
  end

  defp owner_of(team), do: Teams.owner_id(team.id)

  defp seat?(build, user), do: Sandbox.cohost?(build.id, user.id)

  describe "a team" do
    test "is a host account nobody signs in to, with an address from its name, and nobody's friend" do
      sam = account("sam")
      t = team(sam, "Lincoln Robotics")

      assert t.kind == "team"
      assert String.ends_with?(t.email, ".invalid")
      assert is_binary(t.username) and String.starts_with?(t.username, "lincoln")
      assert Teams.owner?(t.id, sam.id)
      assert [%{"role" => "owner", "state" => "active", "name" => "Lincoln Robotics"}] = Teams.summaries(sam)

      other = account("ana")
      refute Enum.any?(Autogenesis.Social.search_users(other.id, t.username), &(&1.id == t.id))
    end

    test "only its owner renames it, changes its address, invites and removes" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      join(t, ana)

      assert {:error, _} = Teams.rename(t.id, ana.id, "Nope")
      assert {:ok, %{signature_name: "Robots"}} = Teams.rename(t.id, sam.id, "Robots")
      assert {:error, _} = Teams.invite(t.id, ana.id, "x@example.com")

      handle = "robots#{:rand.uniform(99_999_999)}"
      assert {:ok, %{username: ^handle}} = Teams.set_handle(t.id, sam.id, handle)
    end
  end

  describe "invitations" do
    test "an account says yes and is seated on every team event" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      b = event(sam)
      {:ok, _} = Teams.set_event_team(b, sam.id, t.id)

      {:ok, _} = Teams.invite(t.id, sam.id, ana.email)
      refute Teams.organizer?(t.id, ana.id)
      assert [%{"state" => "invited"}] = Teams.summaries(Repo.get!(User, ana.id))

      :ok = Teams.respond(t.id, Repo.get!(User, ana.id), true)
      assert Teams.organizer?(t.id, ana.id)
      assert seat?(b, ana)
    end

    test "an address with no account waits for the account made with it" do
      sam = account("sam")
      t = team(sam)
      address = "later-#{uniq()}@example.com"
      {:ok, _} = Teams.invite(t.id, sam.id, address)

      {:ok, later} = Autogenesis.Accounts.register_user(%{email: address})
      later = later |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()

      assert [%{"state" => "invited"}] = Teams.summaries(later)
      :ok = Teams.respond(t.id, later, true)
      assert Teams.organizer?(t.id, later.id)
    end

    test "no is no, and leaves nothing behind" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      {:ok, _} = Teams.invite(t.id, sam.id, ana.email)
      :ok = Teams.respond(t.id, Repo.get!(User, ana.id), false)
      assert Teams.summaries(Repo.get!(User, ana.id)) == []
    end
  end

  describe "an event on a team" do
    test "only its owner moves it, only onto a team they organize for" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      b = event(ana)

      assert {:error, _} = Teams.set_event_team(b, ana.id, t.id)
      assert {:error, _} = Teams.set_event_team(b, sam.id, t.id)
    end

    test "organizers become co-hosts, guests see the team, and the address moves while the old one opens it" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam, "Lincoln Robotics")
      join(t, ana)
      b = event(sam, "Robot night #{uniq()}")
      old_url = Addresses.url_for(b)
      [_, old_handle, old_path] = Regex.run(~r{/([^/]+)/([^/]+)$}, old_url)

      {:ok, moved} = Teams.set_event_team(b, sam.id, t.id)
      assert moved.team_id == t.id
      assert moved.owner_id == sam.id
      assert seat?(moved, ana)

      team_handle = Repo.get!(User, t.id).username |> String.downcase()
      assert Addresses.url_for(moved) =~ "/#{team_handle}/"
      assert Addresses.resolve(old_handle, old_path).id == b.id

      assert Autogenesis.Attribution.host_name(moved) == "Lincoln Robotics"

      # Back to its owner: the team's seat goes, the owner's address returns.
      {:ok, back} = Teams.set_event_team(moved, sam.id, nil)
      refute seat?(back, ana)
      assert Addresses.url_for(back) =~ "/#{old_handle}/"
    end

    test "a co-host seated by hand keeps the seat when the event leaves the team" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      b = event(sam)
      :ok = Sandbox.add_member(b, ana.id, "invite")
      {:ok, _} = Sandbox.set_cohost(b.id, ana.id, true)
      join(t, ana)

      {:ok, moved} = Teams.set_event_team(b, sam.id, t.id)
      {:ok, back} = Teams.set_event_team(moved, sam.id, nil)
      assert seat?(back, ana)
    end

    test "created as the team: the address and the host are the team's from the start" do
      sam = account("sam")
      t = team(sam)
      b = event(sam)
      Autogenesis.Builds.apply_creation_declarations(b.id, sam.id, declared_team: t.id)
      assert Sandbox.get_build!(b.id).team_id == t.id

      # Somebody not on the team cannot create as it.
      ana = account("ana")
      b2 = event(ana)
      Autogenesis.Builds.apply_creation_declarations(b2.id, ana.id, declared_team: t.id)
      assert is_nil(Sandbox.get_build!(b2.id).team_id)
    end
  end

  describe "whose events are whose" do
    test "the public page, what else is running, and past guests" do
      sam = account("sam")
      t = team(sam)
      mine = event(sam, "Sam's own")
      theirs = event(sam, "The team's")
      {:ok, theirs} = Teams.set_event_team(theirs, sam.id, t.id)

      # Each host's page, switched on: the team's is its own switch.
      {:ok, _, _} = Autogenesis.PublicPages.update(sam.id, %{"enabled" => true})
      assert {:error, _} = Sandbox.set_event_details(theirs.id, %{"share_with" => "everyone"})
      {:ok, _, _} = Autogenesis.PublicPages.update(t.id, %{"enabled" => true})

      for b <- [mine, theirs] do
        {:ok, _} = Sandbox.set_lifecycle(b.id, "dated", Date.utc_today() |> Date.add(7) |> Date.to_iso8601())
        {:ok, _} = Sandbox.set_event_details(b.id, %{"share_with" => "everyone"})
      end

      assert Enum.map(Sandbox.list_public_events(sam.id), & &1.id) == [mine.id]
      assert Enum.map(Sandbox.list_public_events(t.id), & &1.id) == [theirs.id]

      assert Teams.hosted_by(Sandbox.Build, t.id) |> Repo.all() |> Enum.map(& &1.id) == [theirs.id]
      refute theirs.id in (Teams.hosted_by(Sandbox.Build, sam.id) |> Repo.all() |> Enum.map(& &1.id))
    end
  end

  describe "leaving" do
    test "seats go, events the leaver owned pass to the team's owner, and the leaver stays as a guest" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      join(t, ana)
      anas = event(ana, "Ana's night")
      {:ok, anas} = Teams.set_event_team(anas, ana.id, t.id)
      sams = event(sam, "Sam's night")
      {:ok, sams} = Teams.set_event_team(sams, sam.id, t.id)
      assert seat?(sams, ana)

      :ok = Teams.leave(t.id, ana.id)
      refute Teams.organizer?(t.id, ana.id)
      refute seat?(sams, ana)

      handed = Sandbox.get_build!(anas.id)
      assert handed.owner_id == sam.id
      assert handed.team_id == t.id
      assert %Collaborator{cohost: false} = Repo.get_by(Collaborator, build_id: anas.id, user_id: ana.id)
    end

    test "the owner cannot leave without handing it on; handing on keeps them as an organizer" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      join(t, ana)

      assert {:error, _} = Teams.leave(t.id, sam.id)
      :ok = Teams.hand_over(t.id, sam.id, ana.id)
      assert Teams.owner?(t.id, ana.id)
      assert Teams.role(t.id, sam.id) == "organizer"
      assert :ok = Teams.leave(t.id, sam.id)
    end

    test "the owner takes somebody off" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      join(t, ana)
      m = Repo.get_by!(Member, team_id: t.id, user_id: ana.id)
      assert :ok = Teams.remove(t.id, sam.id, m.id)
      refute Teams.organizer?(t.id, ana.id)
    end
  end

  describe "deleting" do
    test "events go back to their owners and the address still opens them" do
      sam = account("sam")
      t = team(sam)
      b = event(sam, "Robot night #{uniq()}")
      {:ok, moved} = Teams.set_event_team(b, sam.id, t.id)
      [_, handle, path] = Regex.run(~r{/([^/]+)/([^/]+)$}, Addresses.url_for(moved))

      :ok = Teams.delete(t.id, sam.id)
      assert is_nil(Teams.get(t.id))
      assert is_nil(Sandbox.get_build!(b.id).team_id)
      assert Addresses.resolve(handle, path).id == b.id
      assert Teams.summaries(sam) == []
    end

    test "an owner's account going: the team passes to the next organizer, or is retired" do
      sam = account("sam")
      ana = account("ana")
      t = team(sam)
      join(t, ana)
      Teams.account_removed(sam.id)
      assert Teams.owner?(t.id, ana.id)

      solo = account("solo")
      t2 = team(solo)
      Teams.account_removed(solo.id)
      assert is_nil(Teams.get(t2.id))
    end
  end

  describe "Ask Mimi's card" do
    test "names one of the owner's teams, or takes it back; checked like the static door" do
      sam = account("sam")
      t = team(sam, "Lincoln Robotics")
      b = event(sam)

      assert {:ok, %{"kind" => "team", "team_id" => team_id}} = Autogenesis.HostCard.card("team", "lincoln", b)
      assert team_id == t.id
      assert :same = Autogenesis.HostCard.card("team", "me", b)
      assert {:error, words} = Autogenesis.HostCard.card("team", "Chess club", b)
      assert words =~ "isn't one of your teams"

      {:ok, moved} = Teams.set_event_team(b, sam.id, t.id)
      assert :same = Autogenesis.HostCard.card("team", "Lincoln Robotics", moved)
      assert {:ok, %{"team_id" => nil}} = Autogenesis.HostCard.card("team", "me", moved)
      assert Autogenesis.RuntimeLLM.team_marker_doc(moved) =~ "Lincoln Robotics"
    end
  end

  describe "acting as the team" do
    test "organizers act for its look, places and page; the owner alone for its running" do
      sam = account("sam")
      ana = account("ana")
      stranger = account("zed")
      t = team(sam)
      join(t, ana)

      assert {:ok, id} = Teams.acting_as(ana.id, t.id, :organizer)
      assert id == t.id
      assert {:error, _} = Teams.acting_as(ana.id, t.id, :owner)
      assert {:error, _} = Teams.acting_as(stranger.id, to_string(t.id), :organizer)
      assert {:ok, id} = Teams.acting_as(sam.id, nil, :organizer)
      assert id == sam.id
    end
  end
end
