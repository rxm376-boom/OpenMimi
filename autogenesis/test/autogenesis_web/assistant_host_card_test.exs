defmodule AutogenesisWeb.AssistantHostCardTest do
  @moduledoc """
  TWO DOORS, ONE WRITE (owner ruling, Sep 17 2026). Every host control with a
  static door that is not a fact is also an Ask Mimi card: the marker is
  checked against the build when the answer is parsed (a value that would not
  save, a person not on the list, a change that is already true – said, never
  a card), the owner's controls are never offered to a co-host, and the tap
  goes through the static door's own channel event, which refuses a co-host
  again on its own and records the door.

  The companion of `AssistantChangeMarkerTest`, which covers the facts.
  """
  use ExUnit.Case

  import Ecto.Query
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{Repo, Sandbox}
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.Editing

  @with_rsvp ~s({"initial_screen":"home","state":{"headcount":0},"actions":{},) <>
               ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","headcount_target":"headcount","needs":false}]}}})
  @no_rsvp ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  @host_kinds ~w(change details call_off back_on)
  @owner_kinds @host_kinds ++ ~w(cohost artwork custom_address again)

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user("owner", "Olive Owner")
    cohost = user("cohost", "Cora Host")

    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: @with_rsvp, owner_id: owner.id, title: "Dinner"})
    :ok = Sandbox.add_member(build, cohost.id, "invite")
    {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

    %{owner: owner, cohost: cohost, build: Sandbox.get_build!(build.id), today: Date.utc_today()}
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp user(tag, name) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "hostcard-#{tag}-#{stamp()}@example.com"})
    u |> Ecto.Changeset.change(signature_name: name) |> Repo.update!()
  end

  defp member(build, tag, name) do
    u = user(tag, name)
    :ok = Sandbox.add_member(build, u.id, "invite")
    u
  end

  defp extract(text, build, who, today) do
    owner? = who == :owner
    allowed = if owner?, do: @owner_kinds, else: @host_kinds
    Editing.extract_assistant_actions(text, allowed, %{build: build, owner?: owner?, today: today, user_id: nil})
  end

  defp funnel(build, event) do
    Repo.all(from f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props)
  end

  defp build_socket(user, build) do
    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  defp lines(card), do: Enum.map(card["confirm"]["lines"], &{&1["key"], &1["from"], &1["to"]})

  describe "settings ([[details:]])" do
    test "who sees the address becomes one card with before → after, and the offer is recorded", %{build: build, today: today} do
      {clean, actions} = extract("Done.\n[[details: guest_privacy=rsvp]]", build, :cohost, today)

      assert clean == "Done."
      assert [%{"kind" => "details", "fields" => %{"guest_privacy" => "rsvp"}} = card] = actions
      assert lines(card) == [{"guest_privacy", "Anyone who opens it", "After they RSVP"}]
      assert card["confirm"]["title"] == "Change who sees what?"
      refute inspect(card) =~ "—"

      assert Enum.any?(funnel(build, "host_card_offered"), &(&1["kind"] == "details" and &1["door"] == "ask_mimi" and &1["keys"] == "guest_privacy"))
    end

    test "approval says who waits; leaving it says everyone waiting is let in", %{build: build, today: today} do
      {_, [card]} = extract("[[details: guest_privacy=approval]]", build, :owner, today)
      assert card["confirm"]["body"] =~ "waits for your yes"

      {:ok, gated} = Sandbox.set_event_details(build.id, %{"guest_privacy" => "approval"})
      {_, [card]} = extract("[[details: guest_privacy=open]]", gated, :owner, today)
      assert card["confirm"]["body"] =~ "Everyone waiting is let in"
    end

    test "each of the other settings reads, and several ride one card", %{build: build, today: today} do
      text = "[[details: guest_list=hosts; invite_policy=hosts; chat_closed=true; photo_approval=true; plus_ones_max=2; check_in=true]]"
      {_, [card]} = extract(text, build, :cohost, today)

      assert card["fields"] == %{
               "guest_list" => "hosts",
               "invite_policy" => "hosts",
               "chat_closed" => true,
               "photo_approval" => true,
               "plus_ones_max" => 2,
               "check_in" => true
             }

      assert {"invite_policy", "Guests can invite others", "Only hosts invite"} in lines(card)
      assert {"chat_closed", "On", "Off – guests read only"} in lines(card)
      assert card["confirm"]["body"] =~ "only you and your co-hosts invite"
    end

    test "a reveal is written in the host's clock and stored as the instant", %{build: build, today: today} do
      day = today |> Date.add(3) |> Date.to_iso8601()
      {_, [card]} = extract("[[details: reveal_at=#{day}T18:00]]", build, :owner, today)

      assert card["fields"]["reveal_at"] =~ ~r/^#{day}T18:00:00Z$/
      assert [{"reveal_at", "No reveal", to}] = lines(card)
      assert to =~ "at 6 PM"
    end

    test "a value that would not save is said, never a card", %{build: build, today: today} do
      past = today |> Date.add(-2) |> Date.to_iso8601()

      for {marker, words} <- [
            {"[[details: invite_policy=everyone]]", "isn't one of the choices"},
            {"[[details: chat_closed=maybe]]", "on or off"},
            {"[[details: rsvp_deadline=#{past}]]", "already passed"},
            {"[[details: plus_ones_max=40]]", "up to 10"},
            {"[[details: reveal_at=#{past}T09:00]]", "already passed"},
            {"[[details: join_url=not a link]]", "isn't a link"}
          ] do
        {clean, actions} = extract("Sure.\n" <> marker, build, :owner, today)
        assert actions == [], marker
        assert clean =~ words, marker
        refute clean =~ "[["
      end

      assert Enum.any?(funnel(build, "host_card_refused"), &(&1["code"] == "invalid" and &1["step"] == "offer"))
    end

    test "the address gates need an RSVP to answer", %{owner: owner, today: today} do
      {:ok, bare} = Sandbox.create_build(%{prompt: "x", raw_code: @no_rsvp, owner_id: owner.id, title: "Bare"})
      {clean, actions} = extract("[[details: guest_privacy=rsvp]]", Sandbox.get_build!(bare.id), :owner, today)

      assert actions == []
      assert clean =~ "no RSVP"
    end

    test "what already holds is not offered", %{build: build, today: today} do
      {clean, actions} = extract("[[details: guest_list=same; invite_policy=members]]", build, :owner, today)
      assert actions == []
      assert clean =~ "already how it is"
    end
  end

  describe "calling it off" do
    test "any host is offered it with a reason, and the card says everyone is told", %{build: build, today: today} do
      {_, [card]} = extract("[[call_off: Rain]]", build, :cohost, today)

      assert %{"kind" => "call_off", "reason" => "Rain"} = card
      assert card["confirm"]["body"] =~ "Everyone on it is told"
      assert card["confirm"]["body"] =~ "Rain"
      assert card["confirm"]["ok"] == "Call it off"
      refute inspect(card) =~ "—"
    end

    test "off offers back on, not off again", %{build: build, today: today} do
      {:ok, off} = Sandbox.set_cancelled(build.id, true, nil)

      {clean, []} = extract("[[call_off: Rain]]", off, :owner, today)
      assert clean =~ "already called off"

      {_, [card]} = extract("[[back_on]]", off, :owner, today)
      assert card["kind"] == "back_on"
      assert card["confirm"]["body"] =~ "Everyone gets told"
    end
  end

  describe "the owner's cards" do
    test "a co-host is named from the roster by name", %{build: build, today: today} do
      priya = member(build, "priya", "Priya Shah")

      {_, [card]} = extract("[[cohost: name=Priya]]", build, :owner, today)
      assert %{"kind" => "cohost", "user_id" => uid, "on" => true, "name" => "Priya Shah"} = card
      assert uid == to_string(priya.id)
      assert lines(card) == [{"cohost", "Guest", "Co-host"}]
      assert [%{"label" => "Priya Shah"}] = card["confirm"]["lines"]

      # The bare form is the same marker.
      assert {_, [%{"user_id" => ^uid}]} = extract("[[cohost: Priya Shah]]", build, :owner, today)
    end

    test "nobody, two people or no change is said, never guessed", %{build: build, cohost: cohost, today: today} do
      member(build, "p1", "Priya Shah")
      member(build, "p2", "Priya Rao")

      {clean, []} = extract("[[cohost: name=Priya]]", build, :owner, today)
      assert clean =~ "which one"
      assert clean =~ "Priya Shah" and clean =~ "Priya Rao"

      {clean, []} = extract("[[cohost: name=Zed]]", build, :owner, today)
      assert clean =~ "can't find Zed"

      {clean, []} = extract("[[cohost: name=Cora]]", build, :owner, today)
      assert clean =~ "already a co-host"

      {_, [card]} = extract("[[cohost: name=Cora; on=false]]", build, :owner, today)
      assert card["on"] == false and card["user_id"] == to_string(cohost.id)
    end

    test "artwork, the custom address and running it again are offered to the owner", %{build: build, today: today} do
      {_, [art]} = extract("[[artwork: new=autumn leaves]]", build, :owner, today)
      assert %{"kind" => "artwork", "prompt" => "autumn leaves"} = art
      assert art["confirm"]["body"] =~ "autumn leaves"

      {clean, []} = extract("[[artwork: look=loud]]", build, :owner, today)
      assert clean =~ "quiet, bold or none"

      slug = "dinner-#{System.unique_integer([:positive])}"
      {_, [address]} = extract("[[custom_address: #{slug}]]", build, :owner, today)
      assert %{"kind" => "custom_address", "slug" => ^slug} = address
      assert [{"slug", "The usual link", to}] = lines(address)
      assert to =~ slug

      {clean, []} = extract("[[custom_address: a]]", build, :owner, today)
      assert clean =~ "won't work"

      assert {_, [%{"kind" => "again"}]} = extract("[[again]]", build, :owner, today)
    end

    test "the event's own cards are never offered to a co-host; the page's are (UX-AUDIT-12)", %{build: build, today: today} do
      member(build, "priya", "Priya Shah")

      for marker <- ["[[cohost: name=Priya]]", "[[custom_address: dinner-x]]", "[[again]]"] do
        # Even when the kind is (wrongly) allowed, the owner check drops it.
        assert {"Okay.", []} =
                 Editing.extract_assistant_actions("Okay.\n" <> marker, @owner_kinds ++ ["edit"], %{
                   build: build,
                   owner?: false,
                   today: today,
                   user_id: nil
                 }),
               marker
      end

      assert {_, [%{"kind" => "edit"}]} =
               Editing.extract_assistant_actions("[[edit: add a menu]]", @owner_kinds, %{build: build, owner?: true, today: today})

      # Owner, Sep 26 2026: co-hosts are trusted with the page – its changes
      # and its artwork are theirs too.
      co = %{build: build, owner?: false, today: today, user_id: nil}
      assert {_, [%{"kind" => "edit"}]} = Editing.extract_assistant_actions("[[edit: add a menu]]", @owner_kinds ++ ["edit"], co)
      assert {_, [%{"kind" => "artwork"}]} = Editing.extract_assistant_actions("[[artwork: new=x]]", @owner_kinds, co)
    end
  end

  describe "the tap goes through the static door" do
    test "a settings card applies through set_event_details, and a guest is refused there", %{owner: owner, build: build} do
      guest = member(build, "guest", "Gil Guest")

      ref = push(build_socket(guest, build), "set_event_details", %{"details" => %{"invite_policy" => "hosts"}, "door" => "ask_mimi"})
      assert_reply ref, :error, %{code: "forbidden"}
      assert Sandbox.get_build!(build.id).invite_policy != "hosts"
      assert Enum.any?(funnel(build, "host_card_refused"), &(&1["step"] == "apply" and &1["code"] == "forbidden" and &1["kind"] == "details"))

      ref = push(build_socket(owner, build), "set_event_details", %{"details" => %{"invite_policy" => "hosts"}, "door" => "ask_mimi"})
      assert_reply ref, :ok, _
      assert Sandbox.get_build!(build.id).invite_policy == "hosts"
      assert Enum.any?(funnel(build, "host_card_applied"), &(&1["kind"] == "details" and &1["keys"] == "invite_policy"))
    end

    test "naming a co-host is refused to a co-host at the server", %{owner: owner, cohost: cohost, build: build} do
      priya = member(build, "priya", "Priya Shah")

      ref = push(build_socket(cohost, build), "set_cohost", %{"user_id" => to_string(priya.id), "on" => true, "door" => "ask_mimi"})
      assert_reply ref, :error, %{code: "forbidden"}
      refute Sandbox.cohost?(build.id, priya.id)
      assert Enum.any?(funnel(build, "host_card_refused"), &(&1["kind"] == "cohost" and &1["code"] == "forbidden"))

      ref = push(build_socket(owner, build), "set_cohost", %{"user_id" => to_string(priya.id), "on" => true, "door" => "ask_mimi"})
      assert_reply ref, :ok, _
      assert Sandbox.cohost?(build.id, priya.id)
      assert Enum.any?(funnel(build, "host_card_applied"), &(&1["kind"] == "cohost"))
    end

    test "the custom address refuses a co-host at its own door; the artwork is theirs too (UX-AUDIT-12)", %{cohost: cohost, build: build} do
      socket = build_socket(cohost, build)

      assert_reply push(socket, "set_slug", %{"slug" => "dinner-#{System.unique_integer([:positive])}", "door" => "ask_mimi"}), :error, _
      assert "custom_address" in (funnel(build, "host_card_refused") |> Enum.map(& &1["kind"]))

      assert_reply push(socket, "set_motif_variant", %{"variant" => "none", "door" => "ask_mimi"}), :ok, _
    end

    test "calling it off from a card tells everyone the same way, and records the door", %{cohost: cohost, build: build} do
      socket = build_socket(cohost, build)

      assert_reply push(socket, "cancel_event", %{"reason" => "Rain", "door" => "ask_mimi"}), :ok, _, 5_000
      assert Sandbox.get_build!(build.id).cancelled_reason == "Rain"
      # The news goes out behind the tap (UX-AUDIT-11 L1).
      assert Enum.any?(1..50, fn _ ->
               Autogenesis.Announce.cancel_told(build.id) == true or (Process.sleep(40) && false)
             end)
      assert Enum.any?(funnel(build, "event_cancelled"), &(&1["door"] == "ask_mimi"))
      assert Enum.any?(funnel(build, "host_card_applied"), &(&1["kind"] == "call_off"))

      assert_reply push(socket, "restore_event", %{"door" => "ask_mimi"}), :ok, _, 5_000
      # The news goes out behind the tap; let it finish before the test ends.
      Process.sleep(60)
      :global.trans({{Autogenesis.Announce, :notice}, build.id}, fn -> :ok end, [node()], :infinity)
      assert Enum.any?(funnel(build, "host_card_applied"), &(&1["kind"] == "back_on"))
    end
  end

  test "the settings sheet the manager reads, and the owner's lines only for the owner", %{build: build} do
    sheet = Autogenesis.HostCard.settings_sheet(build, true)
    assert sheet =~ "guest_privacy=open"
    assert sheet =~ "Co-hosts: Cora Host"
    refute Autogenesis.HostCard.settings_sheet(build, false) =~ "Co-hosts"
    refute sheet =~ "—"

    for event <- ~w(host_card_offered host_card_applied host_card_refused),
        do: assert(event in Autogenesis.Funnel.events())
  end
end
