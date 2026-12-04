defmodule Autogenesis.SavedPlacesTest do
  @moduledoc """
  SAVED PLACES (owner, Sep 26 2026): a host's places, the sentence that names
  one, the ONE suggestion when it could mean two, "Start events with this
  address", recent streets, and the Where editor's side of `set_build_facts`.
  """
  use ExUnit.Case

  alias Autogenesis.{Sandbox, SavedPlaces, SetupFacts}

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
    :ok
  end

  @ast Jason.encode!(%{
         "initial_screen" => "home",
         "state" => %{},
         "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}]}}
       })

  defp unique, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp host do
    {:ok, user} = Autogenesis.Accounts.register_user(%{email: "places-#{unique()}@example.com"})
    user
  end

  defp event(user, attrs \\ %{}) do
    {:ok, build} =
      Sandbox.create_build(Map.merge(%{prompt: "p", raw_code: @ast, owner_id: user.id, title: "Trivia"}, attrs))

    build
  end

  defp place(user, name, extra \\ %{}) do
    {:ok, p} = SavedPlaces.save(user.id, Map.merge(%{"name" => name, "address" => "12 Main St", "lat" => 40.1, "lon" => -73.9}, extra))
    p
  end

  describe "a host's places" do
    test "save, edit and delete are the owner's own; a name is required" do
      me = host()
      other = host()
      p = place(me, "  The Rail  ", %{"arrival_note" => "Back door after 9"})

      assert p.name == "The Rail"
      assert p.arrival_note == "Back door after 9"
      assert {:error, :invalid} = SavedPlaces.save(me.id, %{"name" => "   "})

      assert {:error, :not_found} = SavedPlaces.update(other.id, p.id, %{"name" => "Mine now"})
      assert {:error, :not_found} = SavedPlaces.delete(other.id, p.id)

      assert :ok = SavedPlaces.delete(me.id, p.id)
      assert SavedPlaces.list(me.id) == []
    end

    test "a street left as it was keeps its pin; a new one without a pin loses it; no street, no pin" do
      me = host()
      p = place(me, "The Rail")

      {:ok, same} = SavedPlaces.update(me.id, p.id, %{"name" => "The Rail", "address" => "12 Main St"})
      assert {same.lat, same.lon} == {40.1, -73.9}

      # No lookups in the test suite (`:geocode_event_details` is off): a
      # street typed by hand gets no pin rather than keeping the old street's.
      {:ok, moved} = SavedPlaces.update(me.id, p.id, %{"name" => "The Rail", "address" => "99 Elm St"})
      assert {moved.lat, moved.lon} == {nil, nil}

      {:ok, picked} = SavedPlaces.update(me.id, p.id, %{"name" => "The Rail", "address" => "99 Elm St", "lat" => 41.0, "lon" => -72.0})
      assert {picked.lat, picked.lon} == {41.0, -72.0}

      {:ok, none} = SavedPlaces.update(me.id, p.id, %{"name" => "The Rail", "address" => ""})
      assert {none.address, none.lat, none.lon} == {nil, nil, nil}
    end

    test "only one place starts events; turning another on moves it; nil turns it off" do
      me = host()
      a = place(me, "The Rail")
      b = place(me, "The Studio")

      {:ok, _} = SavedPlaces.set_starts_events(me.id, a.id)
      {:ok, list} = SavedPlaces.set_starts_events(me.id, b.id)
      assert [%{name: "The Studio", starts_events: true}, %{starts_events: false}] = list
      assert SavedPlaces.starts_events_place(me.id).id == b.id

      {:ok, _} = SavedPlaces.set_starts_events(me.id, nil)
      assert SavedPlaces.starts_events_place(me.id) == nil
      assert {:error, :not_found} = SavedPlaces.set_starts_events(host().id, a.id)
    end

    test "recent streets are the host's own events', newest first, once each, minus the saved ones" do
      me = host()
      place(me, "The Rail")
      e1 = event(me)
      e2 = event(me)
      e3 = event(me)
      Sandbox.set_event_details(e1.id, %{"location" => %{"name" => "Park", "address" => "1 Park Ave"}})
      Sandbox.set_event_details(e2.id, %{"location" => %{"name" => "The Rail", "address" => "12 main st"}})
      Sandbox.set_event_details(e3.id, %{"location" => %{"name" => "Park again", "address" => "1 Park Ave"}})

      recent = SavedPlaces.recent(me.id)
      assert Enum.map(recent, & &1["address"]) == ["1 Park Ave"]
      assert SavedPlaces.recent(host().id) == []
    end
  end

  describe "the sentence names a place" do
    test "whole words, case and punctuation aside; a longer name said in full is one place" do
      me = host()
      rail = place(me, "The Rail")
      downtown = place(me, "The Rail Downtown")
      _studio = place(me, "Studio B")

      assert {:one, ^rail} = SavedPlaces.match(me.id, "Trivia night at THE RAIL, 8pm", nil)
      assert {:one, ^downtown} = SavedPlaces.match(me.id, "trivia at the rail downtown", nil)
      assert :none = SavedPlaces.match(me.id, "trivia at the railway arms", nil)
      # Exactly the place intake read counts too.
      assert {:one, ^rail} = SavedPlaces.match(me.id, "trivia, usual spot", "The Rail")
    end

    test "a sentence that could mean two saved places is a doubt: the likelier one" do
      me = host()
      _studio = place(me, "Studio")
      yoga = place(me, "Yoga Loft")

      assert {:several, ^yoga} = SavedPlaces.match(me.id, "yoga loft class then studio drinks", nil)
    end

    test "one match lands with its street, pin and getting-in note" do
      me = host()
      rail = place(me, "The Rail", %{"arrival_note" => "Back door after 9"})
      e = event(me)

      SavedPlaces.settle_new_event(e.id, "trivia at the rail on friday", "The Rail")
      b = Sandbox.get_build!(e.id)
      assert b.location == %{"name" => "The Rail", "address" => "12 Main St", "lat" => 40.1, "lon" => -73.9}
      assert b.arrival_note == "Back door after 9"
      assert SavedPlaces.get_owned(me.id, rail.id).last_used_at
    end

    test "two possible places write NEITHER and leave one suggestion on the Where chip" do
      me = host()
      place(me, "Studio")
      yoga = place(me, "Yoga Loft")
      {:ok, _} = SavedPlaces.set_starts_events(me.id, yoga.id)
      e = event(me)

      assert :suggested = SavedPlaces.settle_new_event(e.id, "yoga loft class then studio drinks", nil)
      b = Sandbox.get_build!(e.id)
      assert b.location == nil, "a doubt is not written – not even the start-events place"

      where = SetupFacts.facts(b) |> Enum.find(&(&1["key"] == "place"))
      assert where["kind"] == "where"
      assert where["suggest"] == %{"id" => yoga.id, "name" => "Yoga Loft", "address" => "12 Main St"}

      # Setting any place ends the suggestion.
      SavedPlaces.apply_to_event(e.id, yoga, "suggested", me.id)
      refute Sandbox.get_build!(e.id) |> SetupFacts.facts() |> Enum.find(&(&1["key"] == "place")) |> Map.has_key?("suggest")
    end

    test "no place named: the start-events place; a place named but not saved: never overruled" do
      me = host()
      home = place(me, "The Studio")
      {:ok, _} = SavedPlaces.set_starts_events(me.id, home.id)

      plain = event(me)
      SavedPlaces.settle_new_event(plain.id, "yoga every tuesday", nil)
      assert Sandbox.get_build!(plain.id).location["name"] == "The Studio"

      elsewhere = event(me)
      assert :none = SavedPlaces.settle_new_event(elsewhere.id, "yoga in prospect park", "Prospect Park")
      assert Sandbox.get_build!(elsewhere.id).location == nil
    end

    test "a place already there, an online event, a place vote and a past event are never touched" do
      me = host()
      home = place(me, "The Studio")
      {:ok, _} = SavedPlaces.set_starts_events(me.id, home.id)

      named = event(me)
      Sandbox.set_event_details(named.id, %{"location" => %{"name" => "Sam's"}})

      online = event(me)
      Sandbox.set_event_details(online.id, %{"channel" => "virtual"})

      voted = event(me)
      Autogenesis.GroupPicks.declare_place_vote(voted.id, true)

      for e <- [named, online, voted] do
        assert :none = SavedPlaces.settle_new_event(e.id, "the studio", nil)
      end

      assert Sandbox.get_build!(named.id).location == %{"name" => "Sam's"}
      assert Sandbox.get_build!(online.id).location == nil
      assert Sandbox.get_build!(voted.id).location == nil
    end
  end

  describe "the Where editor's side of set_build_facts" do
    import Phoenix.ChannelTest
    @endpoint AutogenesisWeb.Endpoint

    defp join(user) do
      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{user.id}", %{user_id: user.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{user.id}", %{})

      socket
    end

    test "a saved place is resolved on the server – only the host's own" do
      me = host()
      rail = place(me, "The Rail", %{"arrival_note" => "Back door"})
      theirs = place(host(), "Their Bar")
      e = event(me)
      s = join(me)

      ref = push(s, "set_build_facts", %{"build_id" => e.id, "place_id" => theirs.id, "place_vote" => false})
      assert_reply ref, :ok, _, 2000
      assert Sandbox.get_build!(e.id).location == nil

      ref = push(s, "set_build_facts", %{"build_id" => e.id, "place_id" => rail.id, "place_how" => "saved", "place_vote" => false})
      assert_reply ref, :ok, %{facts: _}, 2000
      b = Sandbox.get_build!(e.id)
      assert b.location["address"] == "12 Main St" and b.arrival_note == "Back door"
    end

    test "Save to my places rides the write; a new street typed by hand drops the old pin" do
      me = host()
      e = event(me)
      Sandbox.set_event_details(e.id, %{"location" => %{"name" => "Old", "address" => "1 Old Rd", "lat" => 10.0, "lon" => 10.0}})
      s = join(me)

      ref =
        push(s, "set_build_facts", %{
          "build_id" => e.id,
          "details" => %{"location" => %{"name" => "New Hall", "address" => "2 New Rd"}},
          "place_how" => "typed",
          "save_place" => %{"name" => "New Hall", "address" => "2 New Rd"}
        })

      assert_reply ref, :ok, _, 2000
      loc = Sandbox.get_build!(e.id).location
      assert loc["address"] == "2 New Rd"
      refute Map.has_key?(loc, "lat"), "the old street's pin went with it"
      assert [%{name: "New Hall"}] = SavedPlaces.list(me.id)
    end

    test "going online takes the physical place off" do
      me = host()
      e = event(me)
      Sandbox.set_event_details(e.id, %{"location" => %{"name" => "Hall", "address" => "1 Rd"}, "arrival_note" => "Gate 4"})
      s = join(me)

      ref =
        push(s, "set_build_facts", %{
          "build_id" => e.id,
          "details" => %{"channel" => "virtual", "join_url" => "https://example.com/call"},
          "clear" => ["location"]
        })

      assert_reply ref, :ok, _, 2000
      b = Sandbox.get_build!(e.id)
      assert b.location == nil and b.arrival_note == nil and b.channel == "virtual"
    end

    test "the places list, the start-events switch and the search answer on the user channel" do
      me = host()
      s = join(me)

      ref = push(s, "save_place", %{"place" => %{"name" => "The Rail", "address" => "12 Main St", "lat" => 1.0, "lon" => 2.0}})
      assert_reply ref, :ok, %{"place" => %{"id" => id}, "places" => [_], "recent" => []}, 2000

      ref = push(s, "set_place_starts_events", %{"id" => id})
      assert_reply ref, :ok, %{"places" => [%{"starts_events" => true}]}, 2000

      ref = push(s, "delete_place", %{"id" => id})
      assert_reply ref, :ok, %{"places" => []}, 2000

      # Too short to look up (no request is made): an empty answer, never an
      # error.
      ref = push(s, "place_search", %{"query" => "ma"})
      assert_reply ref, :ok, %{"results" => [], "ok" => true}, 2000
    end
  end
end
