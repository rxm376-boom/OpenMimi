defmodule Autogenesis.PublicMemoriesTest do
  @moduledoc """
  MEMORIES ON PROFILES (PUBLIC-MEMORIES-PLAN, Sep 18 2026), against the
  database.

  Pinned here:

    * the TWO switches – the host's (with its default) and each person's –
      and that a profile is worked out from both on every read;
    * a guest can hide a public memory and can never show a private one;
    * what a stranger sees: no names, only photos their owners shared;
    * who may open a public memory by id;
    * the friend alerts – one per event however many friends, never to
      somebody who was there, never twice – and the photos alert per person;
    * the door once the event is over, for the link alone;
    * a custom address going back to everybody when the event is a memory,
      held for its old links.

  `:auto` sandbox like the other DB suites. Oban has no queues in tests, so
  the alerts are decided by calling the decisions directly.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Collections, FriendMemories, Memories, PublicMemories, Repo, Sandbox, Social}
  alias Autogenesis.Notifications.Delivery

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # ── fixtures ───────────────────────────────────────────────────────────────

  defp account(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "pubmem-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp days_ago(n), do: Date.utc_today() |> Date.add(-n) |> Date.to_iso8601()

  # A gathering that happened `ago` days back, anyone-with-the-link, shown to
  # `share_with`. The platform's photo drop is its media home.
  defp event(owner, opts \\ []) do
    {:ok, build} =
      Sandbox.create_build(%{prompt: "a dinner", raw_code: @ast, owner_id: owner.id, title: Keyword.get(opts, :title, "Lake weekend")})

    {:ok, _} = Sandbox.set_visibility(build.id, "link", owner.id)
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", days_ago(Keyword.get(opts, :ago, 2)))

    {:ok, _} =
      Sandbox.set_event_details(build.id, %{
        "archetype" => "gathering",
        "share_with" => Keyword.get(opts, :share_with, "friends")
      })

    Sandbox.get_build!(build.id)
  end

  defp member(build, user), do: :ok = Sandbox.add_member(build, user.id, "invite")

  defp photo(build, user, id),
    do:
      :ok =
        Collections.insert(build.id, Memories.platform_source(), %{
          "id" => id,
          "image_url" => "https://x/#{id}.jpg",
          "created_by" => to_string(user.id)
        })

  defp befriend(a, b) do
    {:ok, f} = Social.send_friend_request_to(a, b)
    {:ok, _} = Social.respond_to_request(b, f.id, "accept")
  end

  defp reload(build), do: Sandbox.get_build!(build.id)

  defp profile_ids(subject, viewer), do: subject.id |> PublicMemories.profile(viewer.id) |> Enum.map(& &1["id"])

  defp alerts(user, kind) do
    from(d in Delivery, where: d.user_id == ^user.id)
    |> Repo.all()
    |> Enum.filter(&(&1.data["kind"] == kind))
  end

  # ── the host's switch ──────────────────────────────────────────────────────

  describe "the host's switch" do
    test "unset, it follows who the event is shown to" do
      owner = account("host")
      assert PublicMemories.public?(event(owner, share_with: "friends"))
      assert PublicMemories.public?(event(owner, share_with: "mutuals"))
      refute PublicMemories.public?(event(owner, share_with: "none"))
    end

    test "set, it wins either way, and a hidden event is never public" do
      owner = account("host")
      shown = event(owner, share_with: "friends")
      {:ok, off} = Sandbox.set_event_details(shown.id, %{"memory_public" => false})
      refute PublicMemories.public?(off)

      unshown = event(owner, share_with: "none")
      {:ok, on} = Sandbox.set_event_details(unshown.id, %{"memory_public" => true})
      assert PublicMemories.public?(on)

      refute PublicMemories.public?(%{on | visibility: "hidden"})
    end

    test "an empty value from a form clears it back to the default" do
      owner = account("host")
      build = event(owner, share_with: "friends")
      {:ok, off} = Sandbox.set_event_details(build.id, %{"memory_public" => false})
      {:ok, cleared} = Sandbox.set_event_details(off.id, %{"memory_public" => ""})
      assert is_nil(cleared.memory_public)
      assert PublicMemories.public?(cleared)
    end

    test "Mimi's automatic details verb can never flip it" do
      source = File.read!("lib/autogenesis/manager.ex")
      assert source =~ ~s(["rsvp_closed", "retro", "outcome_floor", "memory_public"])
    end
  end

  # ── profiles ───────────────────────────────────────────────────────────────

  describe "what a profile carries" do
    test "a public memory is on the host's profile and, having been public all along, the guest's" do
      {owner, guest, viewer} = {account("host"), account("guest"), account("viewer")}
      build = event(owner)
      member(build, guest)

      assert build.id in profile_ids(owner, viewer)
      assert build.id in profile_ids(guest, viewer)
    end

    test "made public afterwards, it waits hidden on the guest's profile until they add it" do
      {owner, guest, viewer} = {account("host"), account("guest"), account("viewer")}
      build = event(owner, share_with: "none")
      member(build, guest)
      {:ok, _} = Sandbox.set_event_details(build.id, %{"memory_public" => true})

      assert build.id in profile_ids(owner, viewer)
      refute build.id in profile_ids(guest, viewer)

      assert {:ok, true} = PublicMemories.set_shown(guest.id, build.id, true)
      assert build.id in profile_ids(guest, viewer)
    end

    test "a guest can hide a public memory and can never show a private one" do
      {owner, guest, viewer} = {account("host"), account("guest"), account("viewer")}
      public = event(owner)
      private = event(owner, share_with: "none", title: "Private dinner")
      member(public, guest)
      member(private, guest)

      assert {:ok, false} = PublicMemories.set_shown(guest.id, public.id, false)
      refute public.id in profile_ids(guest, viewer)

      assert {:error, "The host keeps this one private."} = PublicMemories.set_shown(guest.id, private.id, true)
      refute private.id in profile_ids(guest, viewer)
    end

    test "the host turning it private takes it off every profile at once" do
      {owner, guest, viewer} = {account("host"), account("guest"), account("viewer")}
      build = event(owner)
      member(build, guest)
      assert build.id in profile_ids(guest, viewer)

      {:ok, _} = Sandbox.set_event_details(build.id, %{"memory_public" => false})
      refute build.id in profile_ids(guest, viewer)
      refute build.id in profile_ids(owner, viewer)
    end

    test "an event still to come is not a memory yet" do
      {owner, viewer} = {account("host"), account("viewer")}
      build = event(owner)
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(10) |> Date.to_iso8601())
      refute build.id in profile_ids(owner, viewer)
    end

    test "somebody else's event is not theirs to show" do
      {owner, stranger} = {account("host"), account("stranger")}
      build = event(owner)
      assert {:error, "That isn't one of your events."} = PublicMemories.set_shown(stranger.id, build.id, true)
    end

    test "a viewer who was there does not get it twice; your own card has everything" do
      {owner, guest} = {account("host"), account("guest")}
      build = event(owner)
      member(build, guest)

      refute build.id in profile_ids(owner, guest), "it is in their events together already"
      assert build.id in profile_ids(owner, owner)
      assert [%{"mine" => true}] = PublicMemories.profile(owner.id, owner.id)
    end

    test "the person card carries the list" do
      {owner, viewer} = {account("host"), account("viewer")}
      befriend(owner, viewer)
      build = event(owner)

      card = Autogenesis.PersonCard.compose(viewer.id, to_string(owner.id))
      assert Enum.map(card["memories"], & &1["id"]) == [build.id]
    end
  end

  # ── what a stranger sees ───────────────────────────────────────────────────

  describe "the public view" do
    # Sep 27 2026 (owner): a guest who did not want their photos seen would
    # not have added them – every guest's photos are in the public memory.
    test "counts but no names, no door, and every photo the album shows" do
      {owner, guest} = {account("host"), account("guest")}
      build = event(owner)
      member(build, guest)
      photo(build, owner, "h1")
      photo(build, guest, "g1")

      view = PublicMemories.public_view(reload(build))
      assert view["public"] == true
      assert view["can_open"] == false
      assert view["can_pin"] == false
      assert view["came"]["names"] == nil
      assert Enum.sort(Enum.map(view["media"], & &1["id"])) == ["g1", "h1"]
    end

    test "the guest photos switch is gone from the list and the module" do
      {owner, guest} = {account("host"), account("guest")}
      build = event(owner)
      member(build, guest)

      refute function_exported?(PublicMemories, :set_photos_public, 3)
      assert [row] = Enum.filter(PublicMemories.manage(guest.id), &(&1["id"] == build.id))
      refute Map.has_key?(row, "photos_public")
    end

    test "nothing to see when the memory is private" do
      owner = account("host")
      build = event(owner, share_with: "none")
      assert PublicMemories.public_view(build) == nil
    end

    test "the id alone opens nothing; a friend of somebody showing it, or somebody who was there, may" do
      {owner, guest, friend, stranger} = {account("host"), account("guest"), account("friend"), account("stranger")}
      build = event(owner)
      member(build, guest)
      befriend(owner, friend)

      assert PublicMemories.may_view?(build, friend.id)
      assert PublicMemories.may_view?(build, guest.id)
      refute PublicMemories.may_view?(build, stranger.id)
    end
  end

  # ── the friend alerts ──────────────────────────────────────────────────────

  describe "a new memory from friends" do
    test "three friends with one night on their profiles is ONE alert naming them, and never a second" do
      {owner, g1, g2, friend} = {account("host"), account("g1"), account("g2"), account("friend")}
      build = event(owner)
      member(build, g1)
      member(build, g2)
      Enum.each([owner, g1, g2], &befriend(&1, friend))

      assert {:ok, n} = FriendMemories.announce_memory(build.id)
      assert n >= 1

      assert [delivery] = alerts(friend, "friend_memory")
      assert delivery.message =~ "New memory from "
      assert delivery.message =~ "and 1 more"
      assert delivery.data["category"] == "friends_memories"
      assert delivery.data["open"] == "memory"

      FriendMemories.announce_memory(build.id)
      assert length(alerts(friend, "friend_memory")) == 1, "the notice row stops a second telling"
    end

    test "nobody who was there is told about it" do
      {owner, guest} = {account("host"), account("guest")}
      build = event(owner)
      member(build, guest)
      befriend(owner, guest)

      FriendMemories.announce_memory(build.id)
      assert alerts(guest, "friend_memory") == []
    end

    test "a private memory tells nobody" do
      {owner, friend} = {account("host"), account("friend")}
      befriend(owner, friend)
      build = event(owner, share_with: "none")

      assert FriendMemories.announce_memory(build.id) == :ok
      assert alerts(friend, "friend_memory") == []
    end

    test "the line names one, two, or two and the rest" do
      names = %{1 => "Sam", 2 => "Ana", 3 => "Bo", 4 => "Cy"}
      assert FriendMemories.memory_line([1], names) == "New memory from Sam"
      assert FriendMemories.memory_line([1, 2], names) == "New memory from Ana and Sam"
      assert FriendMemories.memory_line([1, 2, 3, 4], names) == "New memory from Ana, Bo and 2 more"
    end
  end

  describe "a friend's photos" do
    test "per person, each picture announced once" do
      {owner, friend} = {account("host"), account("friend")}
      befriend(owner, friend)
      build = event(owner)
      photo(build, owner, "h1")
      photo(build, owner, "h2")

      assert {:ok, 1} = FriendMemories.announce_photos(build.id, owner.id)
      assert [delivery] = alerts(friend, "friend_photos")
      assert delivery.message =~ "shared 2 photos"

      assert FriendMemories.announce_photos(build.id, owner.id) == :ok
      photo(build, owner, "h3")
      assert {:ok, 1} = FriendMemories.announce_photos(build.id, owner.id)
      assert [_, latest] = Enum.sort_by(alerts(friend, "friend_photos"), & &1.id)
      assert latest.message =~ "shared a photo"
    end

    test "the photo sweep every insert already debounces into tells each uploader's friends" do
      {owner, friend} = {account("host"), account("friend")}
      befriend(owner, friend)
      build = event(owner)
      photo(build, owner, "h1")

      assert FriendMemories.announce_build_photos(build.id) == :ok
      assert [delivery] = alerts(friend, "friend_photos")
      assert delivery.message =~ "shared a photo"

      source = File.read!("lib/autogenesis/workers/archive_activity.ex")
      assert source =~ "FriendMemories.announce_build_photos(id)"
    end

    test "a guest's photos are news to their friends while the memory is on their profile" do
      {owner, guest, friend} = {account("host"), account("guest"), account("friend")}
      build = event(owner)
      member(build, guest)
      befriend(guest, friend)
      photo(build, guest, "g1")

      assert {:ok, 1} = FriendMemories.announce_photos(build.id, guest.id)
      assert [_] = alerts(friend, "friend_photos")
    end

    test "a guest who took the memory off their profile tells nobody about their photos" do
      {owner, guest, friend} = {account("host"), account("guest"), account("friend")}
      build = event(owner)
      member(build, guest)
      befriend(guest, friend)
      {:ok, false} = PublicMemories.set_shown(guest.id, build.id, false)
      photo(build, guest, "g1")

      assert FriendMemories.announce_photos(build.id, guest.id) == :ok
      assert alerts(friend, "friend_photos") == []
    end

    test "the memory alert swallows what was already there, so it is not news a minute later" do
      {owner, friend} = {account("host"), account("friend")}
      befriend(owner, friend)
      build = event(owner)
      photo(build, owner, "h1")

      FriendMemories.announce_memory(build.id)
      assert FriendMemories.announce_photos(build.id, owner.id) == :ok
      assert alerts(friend, "friend_photos") == []
    end
  end

  # ── the door ───────────────────────────────────────────────────────────────

  describe "the link once the event is over" do
    test "opens the page until the event has happened, then follows the memory for somebody who was not there" do
      {owner, stranger} = {account("host"), account("stranger")}
      coming = event(owner, ago: -3)
      over = event(owner, ago: 2, title: "Last night")

      assert {:ok, _, :authed} = AutogenesisWeb.BuildChannel.Support.fetch_authorized(coming.id, stranger.id, coming.share_token)
      assert {:error, :memory_only} = AutogenesisWeb.BuildChannel.Support.fetch_authorized(over.id, stranger.id, over.share_token)
    end

    test "somebody who was there is never shut out" do
      {owner, guest} = {account("host"), account("guest")}
      build = event(owner, ago: 10)
      member(build, guest)
      assert {:ok, _, _} = AutogenesisWeb.BuildChannel.Support.fetch_authorized(build.id, guest.id, build.share_token)
    end

    test "a guest device that took part gets in; any other does not" do
      owner = account("host")
      build = event(owner, ago: 10)
      {:ok, _} = Autogenesis.Participants.upsert(build.id, "guest-was-there", %{"name" => "Pat"})

      assert {:ok, _, :guest} =
               AutogenesisWeb.BuildChannel.Access.authorize_join(build.id, nil, "guest-was-there", nil, build.share_token)

      assert {:error, :memory_only} =
               AutogenesisWeb.BuildChannel.Access.authorize_join(build.id, nil, "guest-never-came", nil, build.share_token)
    end

    test "an event added after it happened keeps its link open – that link is how its people add photos" do
      {owner, stranger} = {account("host"), account("stranger")}
      build = event(owner, ago: 30)
      {:ok, retro} = Sandbox.set_event_details(build.id, %{"retro" => true})
      refute PublicMemories.door_closed?(retro)
      assert {:ok, _, :authed} = AutogenesisWeb.BuildChannel.Support.fetch_authorized(retro.id, stranger.id, retro.share_token)
    end
  end

  # ── the custom address ─────────────────────────────────────────────────────

  describe "a custom address once the event is a memory" do
    test "is held for two weeks" do
      assert PublicMemories.address_hold_days() == 14
    end

    test "goes back to everybody, reaches its event while held, and is nobody else's meanwhile" do
      owner = account("host")
      # A username of its own: a minted one ("host", then "host" plus a few
      # random digits) collides in a test database that keeps its rows.
      {:ok, owner} = Autogenesis.Accounts.set_username(owner, "pm#{System.os_time(:microsecond)}")
      build = event(owner, ago: 5)
      slug = "lake-#{System.unique_integer([:positive])}"
      # Written straight to the row: the claim itself refuses a past event.
      {:ok, _} = build |> Autogenesis.Sandbox.Build.slug_changeset(%{slug: slug}) |> Repo.update()

      PublicMemories.sweep_ended()

      assert is_nil(reload(build).slug)
      assert %{id: id} = PublicMemories.held_build(slug)
      assert id == build.id

      # The old link is a redirect to the host's path, which always worked.
      # The FIRST read is the request itself: the release minted the path.
      body = build_conn() |> get("/api/v1/public/resolve/#{slug}") |> json_response(200)
      assert body["build_id"] == build.id
      assert body["moved"] == true
      assert body["url"] =~ "/lake-weekend"
      assert body["url"] == Autogenesis.Addresses.url_for(reload(build))

      other = event(owner, ago: -10, title: "Next one")
      refute PublicMemories.claimable?(slug, other.id)
      assert {:error, msg} = Sandbox.set_slug(other.id, slug, owner.id)
      assert msg =~ "just used by another event"
    end

    test "a memory cannot claim one" do
      owner = account("host")
      build = event(owner, ago: 5)
      assert {:error, msg} = Sandbox.set_slug(build.id, "past-#{System.unique_integer([:positive])}", owner.id)
      assert msg =~ "has happened"
    end

    test "called off and put back on, it gets its name back" do
      owner = account("host")
      build = event(owner, ago: -10)
      slug = "back-#{System.unique_integer([:positive])}"
      {:ok, _} = Sandbox.set_slug(build.id, slug, owner.id)
      {:ok, _} = Sandbox.set_cancelled(build.id, true, "rain")

      PublicMemories.sweep_ended()
      assert is_nil(reload(build).slug)

      {:ok, _} = Sandbox.set_cancelled(build.id, false)
      assert reload(build).slug == slug
    end
  end

  # ── Ask Mimi's door ────────────────────────────────────────────────────────

  describe "the settings card" do
    test "offers the switch against its effective value" do
      owner = account("host")
      build = event(owner)

      assert :same = Autogenesis.HostCard.settings(build, %{"memory_public" => "true"})
      assert {:ok, %{"memory_public" => false}} = Autogenesis.HostCard.settings(build, %{"memory_public" => "false"})

      {:ok, card} = Autogenesis.HostCard.settings_card(build, %{"memory_public" => "false"})
      assert card["confirm"]["title"] == "Keep the memory private?"
    end
  end
end
