defmodule Autogenesis.PersonMutesTest do
  @moduledoc """
  MUTE A PERSON (Sep 18 2026), against the database.

  Pinned: one switch; silent, not gone (a bell row is written already read –
  no badge, no push); a batch is silent only when everybody in it is muted;
  an event's sends are its host's to a guest; and the one exception – a
  change of plan reaches somebody COMMITTED to that event (going, maybe, or
  co-hosting), and only them.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{FriendMemories, Notifications, PersonMutes, Repo, Rsvps, Sandbox, Social}
  alias Autogenesis.Notifications.Delivery

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp account(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "mute-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp event(owner, days_from_now \\ 5) do
    {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @ast, owner_id: owner.id, title: "Sam's party"})
    {:ok, _} = Sandbox.set_visibility(build.id, "link", owner.id)
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(days_from_now) |> Date.to_iso8601())
    Sandbox.get_build!(build.id)
  end

  defp rows(user) do
    from(d in Delivery, where: d.user_id == ^user.id, order_by: [asc: d.id]) |> Repo.all()
  end

  defp deliver_from(to, build, from, opts \\ []) do
    Notifications.deliver(
      %{id: nil, user_id: to.id, build_id: build.id, channels: ["push"], display_text: "x"},
      Map.merge(
        %{rule_id: nil, origin: :others, user_id: to.id, build_id: build.id, topic: "t", message: "hello", data: %{"kind" => "k"}, from_user_ids: from},
        Map.new(opts)
      )
    )
  end

  describe "the switch" do
    test "mute, list, unmute – never yourself" do
      {me, sam} = {account("me"), account("sam")}
      assert :ok = PersonMutes.mute(me.id, sam.id)
      assert :ok = PersonMutes.mute(me.id, sam.id), "idempotent"
      assert PersonMutes.muted?(me.id, sam.id)
      refute PersonMutes.muted?(sam.id, me.id), "one way – Sam is not told and nothing changes for him"
      assert [%{"user_id" => id}] = PersonMutes.list(me.id)
      assert id == sam.id

      assert {:error, _} = PersonMutes.mute(me.id, me.id)

      assert :ok = PersonMutes.unmute(me.id, sam.id)
      refute PersonMutes.muted?(me.id, sam.id)
    end

    test "the person card says so" do
      {me, sam} = {account("me"), account("sam")}
      {:ok, f} = Social.send_friend_request_to(me, sam)
      {:ok, _} = Social.respond_to_request(sam, f.id, "accept")

      refute Autogenesis.PersonCard.compose(me.id, to_string(sam.id))["muted"]
      PersonMutes.mute(me.id, sam.id)
      assert Autogenesis.PersonCard.compose(me.id, to_string(sam.id))["muted"]
    end
  end

  describe "silent, not gone" do
    test "from a muted person a bell row is written already read; from anybody else it is not" do
      {me, sam, ana} = {account("me"), account("sam"), account("ana")}
      build = event(sam)
      PersonMutes.mute(me.id, sam.id)

      deliver_from(me, build, [sam.id])
      deliver_from(me, build, [ana.id])

      assert [from_sam, from_ana] = rows(me)
      refute is_nil(from_sam.read_at), "no badge"
      assert is_nil(from_ana.read_at)
    end

    test "a batch is silent only when everybody in it is muted" do
      {me, sam, ana} = {account("me"), account("sam"), account("ana")}
      build = event(sam)
      PersonMutes.mute(me.id, sam.id)

      deliver_from(me, build, [sam.id, ana.id])
      assert [row] = rows(me)
      assert is_nil(row.read_at)
    end

    test "an event's words reach a guest as its host's" do
      {me, sam} = {account("me"), account("sam")}
      build = event(sam)
      PersonMutes.mute(me.id, sam.id)

      Autogenesis.HostNotify.user(me.id, build, "You're in", %{"kind" => "rsvp_approved"})
      assert [row] = rows(me)
      refute is_nil(row.read_at)
      refute Map.has_key?(row.data, "_from"), "the sender tag never reaches the stored row"
    end

    test "a host is not silenced on their own event by muting its owner; somebody they muted is" do
      {owner, cohost, sam} = {account("owner"), account("cohost"), account("sam")}
      build = event(owner)
      :ok = Sandbox.add_member(build, cohost.id, "invite")
      _ = Sandbox.set_cohost(build.id, cohost.id, true)
      PersonMutes.mute(cohost.id, owner.id)
      PersonMutes.mute(cohost.id, sam.id)

      Autogenesis.HostNotify.user(cohost.id, reload(build), "A spot opened up", %{"kind" => "spot_opened"})
      Autogenesis.HostNotify.user(cohost.id, reload(build), "Sam wants in", %{"kind" => "rsvp_request", "_from" => sam.id})

      assert [spot, sam_row] = rows(cohost)
      assert is_nil(spot.read_at), "the desk is work"
      refute is_nil(sam_row.read_at)
    end
  end

  describe "a change of plan" do
    test "reaches somebody who is going, or co-hosting, and nobody else who muted the host" do
      {sam, going, maybe_not, cohost} = {account("sam"), account("going"), account("maybe_not"), account("cohost")}
      build = event(sam)
      for u <- [going, maybe_not, cohost], do: :ok = Sandbox.add_member(build, u.id, "invite")
      _ = Sandbox.set_cohost(build.id, cohost.id, true)
      {:ok, _} = Rsvps.set(build.id, to_string(going.id), %{"status" => "going"})
      {:ok, _} = Rsvps.set(build.id, to_string(maybe_not.id), %{"status" => "no"})
      for u <- [going, maybe_not, cohost], do: PersonMutes.mute(u.id, sam.id)

      for u <- [going, maybe_not, cohost], do: deliver_from(u, build, [sam.id], critical: true)

      assert [%{read_at: nil}] = rows(going)
      assert [%{read_at: nil}] = rows(cohost)
      assert [%{read_at: %DateTime{}}] = rows(maybe_not), "said no – a mute wins"
    end

    test "the ordinary broadcast stays silent even for somebody going" do
      {sam, going} = {account("sam"), account("going")}
      build = event(sam)
      :ok = Sandbox.add_member(build, going.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(going.id), %{"status" => "going"})
      PersonMutes.mute(going.id, sam.id)

      deliver_from(going, build, [sam.id])
      assert [%{read_at: %DateTime{}}] = rows(going)
    end
  end

  describe "the senders name who it is from" do
    test "every person-originated send is tagged" do
      read = &File.read!/1
      assert read.("lib/autogenesis/messaging.ex") =~ "from_user_id: from_id"
      assert read.("lib/autogenesis/invites.ex") =~ "from_user_id: invite.sender_id"
      assert read.("lib/autogenesis/social.ex") =~ "from_user_id: actor_id"
      assert read.("lib/autogenesis_web/channels/user_channel.ex") =~ "from_user_ids: [user_id]"
      assert read.("lib/autogenesis/action_executor.ex") =~ "from: from, critical: critical?"
      assert read.("lib/autogenesis/chat_delivery.ex") =~ "muter_keys(message.user_id)"
      assert read.("lib/autogenesis/chat_delivery.ex") =~ "muted_sender?(&1, r.key)"
    end

    test "a friend's memory leaves out a friend this person muted" do
      {sam, friend, other, owner} = {account("sam"), account("friend"), account("other"), account("owner")}

      for x <- [friend, other] do
        {:ok, f} = Social.send_friend_request_to(sam, x)
        {:ok, _} = Social.respond_to_request(x, f.id, "accept")
      end

      PersonMutes.mute(friend.id, sam.id)

      {:ok, build} = Sandbox.create_build(%{prompt: "p", raw_code: @ast, owner_id: owner.id, title: "Lake"})
      {:ok, _} = Sandbox.set_visibility(build.id, "link", owner.id)
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(-2) |> Date.to_iso8601())
      {:ok, _} = Sandbox.set_event_details(build.id, %{"share_with" => "friends"})
      :ok = Sandbox.add_member(Sandbox.get_build!(build.id), sam.id, "invite")

      FriendMemories.announce_memory(build.id)
      assert Enum.filter(rows(friend), &(&1.data["kind"] == "friend_memory")) == []
      assert [_] = Enum.filter(rows(other), &(&1.data["kind"] == "friend_memory")), "the control: Sam's memory is news to a friend who did not mute him"
    end
  end

  defp reload(build), do: Sandbox.get_build!(build.id)
end
