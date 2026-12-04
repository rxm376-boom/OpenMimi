defmodule AutogenesisWeb.PlaceVoteTest do
  @moduledoc """
  THE PLACE VOTE IS A PLATFORM PRIMITIVE (owner, Sep 25 2026), with a watcher
  over it – and the host's moderation rules get their Ask Mimi door. What
  these pin: every write goes through the platform (the closed collection
  allowlist, the name-and-email gate, one vote each), "haven't voted" is read
  off rows the platform wrote, the host's lock-in writes the venue and shuts
  the vote, the watcher speaks, the GroupPicks vote is a PlaceVote, and a
  rules card says what it will change before the tap.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Collections, EventBrief, GroupPicks, HostCard, PlaceVote, Repo, Rsvps, Sandbox, Watchers}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    %{owner: user("owner")}
  end

  defp user(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "pv-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})
    u
  end

  @vote %{"type" => "PlaceVote", "collection" => "place_votes"}

  defp event(owner, children \\ [@vote]) do
    raw = Jason.encode!(%{"initial_screen" => "home", "state" => %{"place_votes" => []}, "actions" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => children}}})
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: raw, owner_id: owner.id, title: "Reunion"})
    {:ok, build} = Sandbox.set_visibility(build.id, "link", owner.id)
    :ok = GroupPicks.declare_place_vote(build.id, true)
    Sandbox.get_build!(build.id)
  end

  defp join_guest(build) do
    {:ok, socket} = connect(AutogenesisWeb.UserSocket, %{"guest" => ""})
    {:ok, _, socket} = subscribe_and_join(socket, "build:#{build.id}", %{"share_token" => build.share_token})
    socket
  end

  defp named_guest(build, name) do
    guest = join_guest(build)
    assert_reply push(guest, "set_participant", %{"name" => name, "email" => "#{String.downcase(name)}@example.com"}), :ok, _, 2_000
    guest
  end

  defp host_socket(user, build) do
    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(AutogenesisWeb.BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp options(build), do: build.id |> Collections.list("place_votes") |> PlaceVote.split() |> elem(0)
  defp votes(build), do: build.id |> Collections.list("place_votes") |> PlaceVote.split() |> elem(1)

  defp suggest(socket, place),
    do: push(socket, "place_vote_suggest", %{"collection" => "place_votes", "place" => place})

  defp vote(socket, option, on \\ true),
    do: push(socket, "place_vote_vote", %{"collection" => "place_votes", "option" => option, "on" => on})

  describe "the writes" do
    test "putting a place up and voting ask a guest on the link for a name and an email", %{owner: owner} do
      build = event(owner)
      guest = join_guest(build)

      assert_reply suggest(guest, %{"name" => "Blue Bottle", "formatted" => "1 Main St"}), :error, %{code: "name_required"}, 2_000
      assert_reply push(guest, "set_participant", %{"name" => "Ana"}), :ok, _, 2_000
      assert_reply suggest(guest, "Blue Bottle"), :error, %{code: "email_required"}, 2_000
      assert_reply push(guest, "set_participant", %{"name" => "Ana", "email" => "ana@example.com"}), :ok, _, 2_000
      assert_reply suggest(guest, %{"name" => "Blue Bottle", "formatted" => "1 Main St", "lat" => 1.5, "lon" => 2.5}), :ok, _, 2_000

      assert [%{"place" => "Blue Bottle", "address" => "1 Main St", "lat" => 1.5, "name" => "Ana"} = o] = options(build)
      assert_reply vote(guest, o["id"]), :ok, _, 2_000
      assert [%{"option" => id}] = votes(build)
      assert id == o["id"]
    end

    test "the same place twice is refused, and a collection the page does not declare is never written", %{owner: owner} do
      build = event(owner)
      guest = named_guest(build, "Ana")

      assert_reply suggest(guest, "Blue Bottle"), :ok, _, 2_000
      assert_reply suggest(guest, "blue  bottle"), :error, %{message: "Someone already put that one up – vote for it."}, 2_000
      assert_reply push(guest, "place_vote_suggest", %{"collection" => "secrets", "place" => "X"}), :error, %{code: "invalid"}, 2_000
    end

    test "one vote each: a second pick moves it, and taking it back asks nothing", %{owner: owner} do
      build = event(owner)
      guest = named_guest(build, "Ana")
      assert_reply suggest(guest, "Blue Bottle"), :ok, _, 2_000
      assert_reply suggest(guest, "The Anchor"), :ok, _, 2_000
      [a, b] = options(build)

      assert_reply vote(guest, a["id"]), :ok, _, 2_000
      assert_reply vote(guest, b["id"]), :ok, _, 2_000
      assert [%{"option" => picked}] = votes(build)
      assert picked == b["id"]

      assert_reply vote(guest, b["id"], false), :ok, _, 2_000
      assert votes(build) == []
    end

    test "whoever put a place up may take it off until someone else votes for it; a host always may", %{owner: owner} do
      build = event(owner)
      ana = named_guest(build, "Ana")
      ben = named_guest(build, "Ben")
      assert_reply suggest(ana, "Blue Bottle"), :ok, _, 2_000
      [o] = options(build)

      assert_reply push(ben, "place_vote_remove", %{"collection" => "place_votes", "option" => o["id"]}), :error, %{code: "forbidden"}, 2_000
      assert_reply vote(ben, o["id"]), :ok, _, 2_000
      assert_reply push(ana, "place_vote_remove", %{"collection" => "place_votes", "option" => o["id"]}), :error, _, 2_000

      assert_reply push(host_socket(owner, build), "place_vote_remove", %{"collection" => "place_votes", "option" => o["id"]}), :ok, _, 2_000
      assert options(build) == []
      assert votes(build) == []
    end
  end

  describe "who voted, and the lock-in" do
    test "haven't voted is read off the platform's own rows", %{owner: owner} do
      build = event(owner)
      ana = named_guest(build, "Ana")
      assert_reply suggest(ana, "Blue Bottle"), :ok, _, 2_000
      [o] = options(build)
      assert_reply vote(ana, o["id"]), :ok, _, 2_000

      [ana_key] = votes(build) |> Enum.map(&PlaceVote.member_of/1)
      # A guest on the link is `guest:<id>` – the whole of it, never "guest"
      # (which every link guest shared until Sep 25 2026, so none of them
      # counted as having voted).
      assert [{^ana_key, "Ana"}] = Autogenesis.Participants.list_joined(build.id) |> Enum.map(&{&1.token, &1.name})
      assert MapSet.member?(PlaceVote.voters(build), ana_key)
      assert Enum.any?(Autogenesis.Scheduling.open_votes_voters(build), &MapSet.member?(&1, ana_key))
      refute ana_key in Rsvps.not_voted_keys(build.id)
      assert Rsvps.not_voted_place_keys(build.id) == []
    end

    test "only a host locks in; the place becomes the event's venue and the vote shuts", %{owner: owner} do
      build = event(owner)
      ana = named_guest(build, "Ana")
      assert_reply suggest(ana, %{"name" => "Blue Bottle", "formatted" => "1 Main St"}), :ok, _, 2_000
      [o] = options(build)

      assert_reply push(ana, "place_vote_lock", %{"collection" => "place_votes", "option" => o["id"]}), :error, %{code: "forbidden"}, 2_000
      assert_reply push(host_socket(owner, build), "place_vote_lock", %{"collection" => "place_votes", "option" => o["id"]}), :ok, %{"venue" => "Blue Bottle"}, 5_000

      settled = Sandbox.get_build!(build.id)
      assert settled.location["name"] == "Blue Bottle"
      refute PlaceVote.open?(settled)
      assert_reply suggest(ana, "The Anchor"), :error, %{code: "settled"}, 2_000
    end

    test "a page that carries a PlaceVote is open without the host ticking the group-picks box", %{owner: owner} do
      raw = Jason.encode!(%{"initial_screen" => "home", "state" => %{"place_votes" => []}, "screens" => %{"home" => %{"type" => "Page", "children" => [@vote]}}})
      {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: raw, owner_id: owner.id, title: "Reunion"})
      assert PlaceVote.open?(Sandbox.get_build!(build.id))
    end
  end

  describe "the watcher" do
    defp facts(standings, days), do: %{place_vote: standings, days_to_go: days, title: "Reunion"}

    test "a place in front lands on the vote; louder as the day comes" do
      st = PlaceVote.standings_of(
        [
          %{"id" => "a", "kind" => "option", "place" => "Blue Bottle"},
          %{"id" => "b", "kind" => "option", "place" => "The Anchor"},
          %{"kind" => "vote", "option" => "a", "voter_key" => "1:vote"},
          %{"kind" => "vote", "option" => "a", "voter_key" => "2:vote"},
          %{"kind" => "vote", "option" => "b", "voter_key" => "3:vote"}
        ],
        "place_votes",
        %{screen: "home"}
      )

      assert [%{title: "Blue Bottle leads the place vote – 2 to 1", severity: :info, proposal: %{kind: :open_place_vote}}] =
               Watchers.place_vote(facts(st, 20), %{}, Date.utc_today())

      assert [%{severity: :attention}] = Watchers.place_vote(facts(st, 6), %{}, Date.utc_today())
      assert [%{severity: :urgent}] = Watchers.place_vote(facts(st, 2), %{}, Date.utc_today())
    end

    # Designed after the date vote (owner, Sep 25 2026): the vote's row lands
    # on the vote; who hasn't voted is a row of its own with the Nudge
    # (`place_vote_asks_test.exs`), whether or not anybody else has voted.
    test "with nobody voting the row lands on the vote, and the people who haven't voted get their own row" do
      st = PlaceVote.standings_of([%{"id" => "a", "kind" => "option", "place" => "Blue Bottle"}], "place_votes")
      assert [%{title: "Nobody has voted on the place yet", proposal: %{kind: :open_place_vote}}] = Watchers.place_vote(facts(st, 10), %{}, Date.utc_today())

      assert [_, %{proposal: %{kind: :nudge, audience: "not_voted_place", count: 4}}] =
               Watchers.place_vote(facts(Map.put(st, :not_voted, 4), 10), %{}, Date.utc_today())

      empty = PlaceVote.standings_of([], "place_votes")
      assert [%{title: "Nobody has put a place up yet"}] = Watchers.place_vote(facts(empty, 10), %{}, Date.utc_today())
      assert Watchers.place_vote(%{place_vote: nil}, %{}, Date.utc_today()) == []
    end

    test "on the desk the row lands on the vote, by its own anchor", %{owner: owner} do
      build = event(owner)
      ana = named_guest(build, "Ana")
      assert_reply suggest(ana, "Blue Bottle"), :ok, _, 2_000
      [o] = options(build)
      assert_reply vote(ana, o["id"]), :ok, _, 2_000
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(5) |> Date.to_iso8601())

      facts = EventBrief.build(build.id, today: Date.utc_today())
      assert %{leader: %{place: "Blue Bottle"}} = facts.place_vote
      assert EventBrief.prompt_block(facts) =~ "Place vote: open – Blue Bottle 1 (1 voted)"

      desk = EventBrief.desk(build.id, today: Date.utc_today())
      row = Enum.find(desk["rows"], &(&1["id"] == "place_vote"))
      assert row["action"] == %{"kind" => "open_poll", "screen" => "home", "anchor" => "place"}
    end
  end

  describe "the group picks the place" do
    test "the vote the platform puts on the page is a PlaceVote, and it is never added twice" do
      raw = Jason.encode!(%{"initial_screen" => "home", "state" => %{}, "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "Hi"}]}}})
      {ast, added} = GroupPicks.ensure(Jason.decode!(raw), ["place"])
      assert Map.has_key?(added, "place")
      assert PlaceVote.present?(ast)
      assert GroupPicks.present?(ast, "place")
      assert ast["state"][hd(PlaceVote.collections(ast))] == []
      assert {^ast, added2} = GroupPicks.ensure(ast, ["place"])
      assert added2 == %{}
    end
  end

  describe "the rules card (Ask Mimi's door onto the moderation rules)" do
    test "adds a rule, says checking will switch on when it is off, and says nothing when nothing changes", %{owner: owner} do
      build = event(owner, [])

      assert {:ok, %{"kind" => "rules", "text" => "No red shirts in any photo", "turn_on" => true, "confirm" => %{"lines" => lines}}} =
               HostCard.card("rules", "add=No red shirts in any photo", build)

      assert Enum.any?(lines, &(&1["key"] == "screen" and &1["to"] =~ "On"))

      {:ok, _} = Autogenesis.Screening.set_rules(build, "No brands on clothing", owner.id)
      assert {:ok, %{"text" => "No brands on clothing\nNobody writes Voldemort's name; not even as a joke"}} =
               HostCard.card("rules", "add=Nobody writes Voldemort's name; not even as a joke", build)

      assert {:ok, %{"text" => ""}} = HostCard.card("rules", "set=", build)
    end

    test "the marker in Mimi's words becomes the card, for any host", %{owner: owner} do
      build = event(owner, [])
      ctx = %{build: build, owner?: false, today: Date.utc_today(), user_id: nil}

      {clean, [card]} = AutogenesisWeb.BuildChannel.Editing.extract_assistant_actions("Done. [[rules: add=No red shirts]]", ["rules"], ctx)
      assert clean == "Done."
      assert card["kind"] == "rules"
    end
  end

  describe "the lock-in card (Ask Mimi's door onto the place, UX-AUDIT-12 M3)" do
    test "names the place asked for, or the one in front, and says what is not on the vote", %{owner: owner} do
      build = event(owner)
      assert {:error, "Nobody has put a place up on the vote yet."} = HostCard.card("lock_place", "", build)

      ana = named_guest(build, "Ana")
      assert_reply suggest(ana, %{"name" => "Blue Bottle", "formatted" => "1 Main St"}), :ok, _, 2_000
      assert_reply suggest(ana, "The Anchor"), :ok, _, 2_000
      assert {:error, "Nobody has voted on the place yet" <> _} = HostCard.card("lock_place", "", build)

      anchor = Enum.find(options(build), &(&1["place"] == "The Anchor"))
      assert_reply vote(ana, anchor["id"]), :ok, _, 2_000

      assert {:ok, %{"kind" => "lock_place", "collection" => "place_votes", "option" => id, "place" => "The Anchor"}} =
               HostCard.card("lock_place", "", build)

      assert id == anchor["id"]
      assert {:ok, %{"place" => "Blue Bottle"}} = HostCard.card("lock_place", "blue bottle", build)
      assert {:error, msg} = HostCard.card("lock_place", "The Crown", build)
      assert msg =~ "isn't on the place vote" and msg =~ "Blue Bottle"
    end

    test "is offered only while the place is open, to any host, and the tap is the vote's own lock", %{owner: owner} do
      build = event(owner)
      ana = named_guest(build, "Ana")
      assert_reply suggest(ana, "Blue Bottle"), :ok, _, 2_000
      ctx = %{build: build, owner?: false, today: Date.utc_today(), user_id: nil}

      assert %{"kind" => "lock_place", "option" => option} =
               AutogenesisWeb.BuildChannel.Editing.card_for("lock_place", "Blue Bottle", ["lock_place"], ctx)

      assert_reply push(host_socket(owner, build), "place_vote_lock", %{"collection" => "place_votes", "option" => option}), :ok, _, 5_000
      assert {:error, "This event has no place vote open."} = HostCard.card("lock_place", "", Sandbox.get_build!(build.id))
    end
  end
end
