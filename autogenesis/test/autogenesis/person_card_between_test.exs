defmodule Autogenesis.PersonCardBetweenTest do
  @moduledoc """
  WHO SOMEBODY IS TO YOU – the person card's second half (Sep 17 2026).

  The owner: "message button prob shouldnt exist unless mutual community
  members. mutual event history could also be interesting." And: "can I
  quick-request-add someone from their profile card?"

  Three things are pinned here, against the database rather than the source:

    * THE RELATIONSHIP, in every state the card draws a different action for,
      including the two it must not give away (a block THEY placed reads as
      nothing at all) and the ones where no request is possible (a link guest
      has a token, never an account).
    * THE MESSAGE BUTTON is `Messaging.send_message/3`'s own rule. Each pair
      below flips it and asserts the card and the send agree, both ways round.
    * EVENTS TOGETHER never names an event the viewer was not at, one the
      guest list hid the subject on, one somebody was on but did not come to,
      or one that has not happened yet.

  `:auto` sandbox like the other DB suites, so every email carries os_time
  plus unique_integer.
  """
  use ExUnit.Case

  import Phoenix.ChannelTest
  import Ecto.Query, only: [from: 2]
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Messaging, PersonCard, Repo, Rsvps, Sandbox, Social}

  @ast ~s({"initial_screen": "home", "screens": {"home": {"type": "Page", "children": []}}, "state": {}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # ── fixtures (module level – ExUnit rejects a defp inside a describe) ──────

  defp account(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "card-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp days_ago(n), do: Date.utc_today() |> Date.add(-n) |> Date.to_iso8601()

  # A past event recorded after the fact: its guest list is who was there.
  defp retro_event(owner, title, days_ago) do
    {:ok, build} =
      Sandbox.create_build(%{prompt: "dinner", raw_code: @ast, owner_id: owner.id, title: title})

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", days_ago(days_ago))
    {:ok, _} = Sandbox.set_event_details(build.id, %{"retro" => true})
    Sandbox.get_build!(build.id)
  end

  defp dated_event(owner, title, date) do
    {:ok, build} =
      Sandbox.create_build(%{prompt: "party", raw_code: @ast, owner_id: owner.id, title: title})

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", date)
    Sandbox.get_build!(build.id)
  end

  defp member(build, user), do: :ok = Sandbox.add_member(build, user.id, "invite")

  defp card(viewer, subject), do: PersonCard.compose(viewer.id, to_string(subject.id))

  defp titles(viewer, subject), do: Enum.map(PersonCard.mutual_events(viewer.id, subject.id), & &1["title"])

  # ── the relationship ───────────────────────────────────────────────────────

  describe "where the two of you stand" do
    test "none, then requested on one side and awaiting_you on the other, then community" do
      [a, b] = [account("a"), account("b")]

      assert PersonCard.relationship(a.id, b.id) == {"none", nil}

      {:ok, friend} = Social.send_friend_request_to(a, b)
      assert PersonCard.relationship(a.id, b.id) == {"requested", friend.id}
      assert PersonCard.relationship(b.id, a.id) == {"awaiting_you", friend.id}

      # The ids the card hands out are the ones the two handlers take.
      assert :ok = Social.cancel_request(a, friend.id)
      assert PersonCard.relationship(a.id, b.id) == {"none", nil}

      {:ok, friend} = Social.send_friend_request_to(a, b)
      {:ok, _} = Social.respond_to_request(b, friend.id, "accept")
      assert PersonCard.relationship(a.id, b.id) == {"community", nil}
      assert PersonCard.relationship(b.id, a.id) == {"community", nil}
    end

    test "your own card is self" do
      a = account("self")
      assert PersonCard.relationship(a.id, a.id) == {"self", nil}
      assert card(a, a)["relationship"] == "self"
    end

    test "a block you placed says so; a block they placed reads as nothing" do
      [a, b] = [account("blocker"), account("blocked")]
      {:ok, _} = Social.block_user(a, b.id)

      assert PersonCard.relationship(a.id, b.id) == {"blocked", nil}
      # Social refuses b's request in the words it uses for nobody-by-that-name,
      # so the card must not be where b learns about the block.
      assert PersonCard.relationship(b.id, a.id) == {"none", nil}
    end

    test "no request is possible without two accounts" do
      a = account("acct")

      assert PersonCard.relationship("guest-token-1", a.id) == {"unavailable", nil}
      assert PersonCard.relationship(a.id, "guest-token-1") == {"unavailable", nil}
      assert PersonCard.relationship(nil, a.id) == {"unavailable", nil}
    end
  end

  # ── the message button ─────────────────────────────────────────────────────

  describe "the message button is the send's own rule" do
    test "a mirrored pair: the card and the send agree, before and after, both ways round" do
      [a, b] = [account("m-a"), account("m-b")]

      # Not connected: no button either side, and the send refuses.
      refute card(a, b)["can_message"]
      refute card(b, a)["can_message"]
      assert {:error, _} = Messaging.send_message(a.id, b.id, "hi")

      # A request is not a connection.
      {:ok, friend} = Social.send_friend_request_to(a, b)
      refute card(a, b)["can_message"]
      assert {:error, _} = Messaging.send_message(a.id, b.id, "hi")

      # Accepted: the button exists either side, and the send goes through.
      {:ok, _} = Social.respond_to_request(b, friend.id, "accept")
      assert card(a, b)["can_message"]
      assert card(b, a)["can_message"]
      assert {:ok, _} = Messaging.send_message(a.id, b.id, "hi")
      assert {:ok, _} = Messaging.send_message(b.id, a.id, "hi back")

      # And it flips back.
      :ok = Social.unfriend(a, b.id)
      refute card(a, b)["can_message"]
      assert {:error, _} = Messaging.send_message(b.id, a.id, "still there?")
    end

    test "never to yourself, never to or from a token" do
      a = account("m-self")
      refute Messaging.can_message?(a.id, a.id)
      refute Messaging.can_message?("guest-token", a.id)
      refute Messaging.can_message?(a.id, "guest-token")
    end
  end

  # ── events together ────────────────────────────────────────────────────────

  describe "events you were both at" do
    test "an event you were both at shows, newest first, with the count" do
      host = account("host")
      [a, b] = [account("hist-a"), account("hist-b")]

      older = retro_event(host, "Older dinner", 40)
      newer = retro_event(host, "Newer dinner", 10)
      for e <- [older, newer], u <- [a, b], do: member(e, u)

      assert titles(a, b) == ["Newer dinner", "Older dinner"]
      assert titles(b, a) == ["Newer dinner", "Older dinner"]

      c = card(a, b)
      assert c["mutual_count"] == 2
      [tile | _] = c["mutual_events"]
      assert tile["id"] == newer.id
      assert tile["date"] == days_ago(10)
      assert Map.has_key?(tile, "cover") and Map.has_key?(tile, "icon")
    end

    test "an event the viewer was not at never appears" do
      host = account("host2")
      [a, b] = [account("np-a"), account("np-b")]

      theirs = retro_event(host, "Only b was here", 20)
      member(theirs, b)

      refute "Only b was here" in titles(a, b)
      refute "Only b was here" in titles(b, a)
      assert card(a, b)["mutual_count"] == 0
    end

    test "on the list but recorded as not there is not together" do
      host = account("host3")
      [a, b] = [account("no-a"), account("no-b")]

      e = retro_event(host, "B stayed home", 15)
      member(e, a)
      member(e, b)
      assert titles(a, b) == ["B stayed home"]

      {:ok, _} = Rsvps.set(e.id, Integer.to_string(b.id), %{"status" => "no"})
      assert titles(a, b) == []
    end

    test "an ordinary past event counts the people who said they were coming" do
      host = account("host4")
      [a, b] = [account("rsvp-a"), account("rsvp-b")]

      e = dated_event(host, "Past party", days_ago(20))
      member(e, a)
      member(e, b)
      {:ok, _} = Rsvps.set(e.id, Integer.to_string(b.id), %{"status" => "going"})

      # a was invited and never answered: not there.
      assert titles(a, b) == []

      {:ok, _} = Rsvps.set(e.id, Integer.to_string(a.id), %{"status" => "going"})
      assert titles(a, b) == ["Past party"]
    end

    test "something you are both going to is not history yet" do
      host = account("host5")
      [a, b] = [account("fut-a"), account("fut-b")]

      e = dated_event(host, "Next week", Date.utc_today() |> Date.add(7) |> Date.to_iso8601())
      member(e, a)
      member(e, b)
      for u <- [a, b], do: {:ok, _} = Rsvps.set(e.id, Integer.to_string(u.id), %{"status" => "going"})

      assert titles(a, b) == []
    end

    test "a hosts-only guest list hid them then, and hides them now – but never the host" do
      host = account("host6")
      [a, b] = [account("hid-a"), account("hid-b")]

      e = retro_event(host, "Quiet list", 12)
      member(e, a)
      member(e, b)
      assert titles(a, b) == ["Quiet list"]

      {:ok, _} = Sandbox.set_event_details(e.id, %{"guest_list" => "hosts"})
      assert titles(a, b) == []

      # The host is never hidden from their own guests.
      assert titles(a, host) == ["Quiet list"]
    end
  end

  # ── the account door ───────────────────────────────────────────────────────

  describe "through the user channel" do
    test "a friend's card carries the new half, and the open is counted" do
      [a, b] = [account("door-a"), account("door-b")]
      {:ok, friend} = Social.send_friend_request_to(a, b)
      {:ok, _} = Social.respond_to_request(b, friend.id, "accept")

      {:ok, _, socket} =
        AutogenesisWeb.UserSocket
        |> socket("user_socket:#{a.id}", %{user_id: a.id})
        |> subscribe_and_join(AutogenesisWeb.UserChannel, "user:#{a.id}", %{})

      ref = push(socket, "person_card", %{"member_key" => to_string(b.id)})
      assert_reply ref, :ok, reply, 5_000

      assert reply["relationship"] == "community"
      assert reply["can_message"] == true
      assert reply["mutual_count"] == 0

      props =
        Repo.all(
          from f in "funnel_events",
            where: f.event == "person_card_opened" and f.user_id == ^a.id,
            select: f.props
        )

      assert [%{"door" => "account", "relationship" => "community", "can_message" => true}] = props
    end
  end

  # ── a link guest ───────────────────────────────────────────────────────────

  describe "a link guest" do
    test "gets no relationship, no message, no handle and no history" do
      host = account("host7")
      b = account("seen")
      e = retro_event(host, "Link night", 9)
      member(e, b)

      c = PersonCard.compose(%{caller_id: "guest-token-xyz", build_id: e.id}, to_string(b.id))

      assert c["relationship"] == "unavailable"
      assert c["request_id"] == nil
      assert c["can_message"] == false
      assert c["handle"] == ""
      assert c["mutual_count"] == 0
      assert c["mutual_events"] == []
    end

    test "and a card ON a link guest offers no request either" do
      # Only the event door reaches a token (the account door refuses one in
      # `known?/2`), so the viewer carries the build, as it does there.
      host = account("host8")
      a = account("looker")
      e = retro_event(host, "Token night", 8)
      c = PersonCard.compose(%{caller_id: a.id, build_id: e.id}, "guest-token-abc")

      assert c["relationship"] == "unavailable"
      refute c["can_message"]
      assert c["mutual_events"] == []
    end
  end
end
