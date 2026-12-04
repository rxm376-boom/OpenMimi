defmodule Autogenesis.UxAudit2Test do
  @moduledoc """
  UX-AUDIT-2 (Sep 18 2026) — the follow-through: who a message goes to, what
  it says, when it arrives, and what a tap or a "no" does. Each block pins one
  finding with a MIRRORED PAIR where it can: the case the fix changes beside
  the case it must leave alone, so a fix that simply switched something off
  cannot pass.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]
  import Swoosh.TestAssertions

  alias Autogenesis.{
    Attendance,
    EventBrief,
    GuestPrivacy,
    HostMessages,
    Invites,
    Participants,
    Repo,
    Rsvps,
    Sandbox,
    ShareCopy,
    Unopened,
    Watchers,
    Words
  }

  alias Autogenesis.Accounts.UserNotifier
  alias Autogenesis.Workers.LifecycleSweeper

  @ast Jason.encode!(%{"initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => []}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp account(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "ux2-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp event(attrs \\ %{}) do
    owner = account("owner")

    {:ok, build} =
      Sandbox.create_build(%{prompt: "ux2", raw_code: @ast, owner_id: owner.id, title: "Taco night", icon: "🌮"})

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(1) |> Date.to_iso8601())

    build =
      build.id
      |> Sandbox.get_build!()
      |> Ecto.Changeset.change(Map.merge(%{start_time: "19:00", location: %{"name" => "Rosa's", "address" => "1 Main St"}}, attrs))
      |> Repo.update!()

    {build, owner}
  end

  defp noon, do: DateTime.new!(Date.utc_today(), ~T[12:00:00], "Etc/UTC")

  # ── the RSVP note stays the host's (second read) ───────────────────────────

  describe "the RSVP note" do
    test "reaches a host, and nobody else's device – the viewer keeps their own" do
      {build, owner} = event()
      guest = account("guest")
      other = account("other")
      Sandbox.add_member(build, guest.id, "invite")
      Sandbox.add_member(build, other.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(guest.id), %{"status" => "going", "note" => "allergic to shellfish"})

      payload = fn viewer ->
        Rsvps.payload(build, AutogenesisWeb.BuildChannel.Access.roster_members(build), viewer)
        |> GuestPrivacy.gate_rsvp(build, viewer)
      end

      host_view = payload.(to_string(owner.id))
      other_view = payload.(to_string(other.id))
      own_view = payload.(to_string(guest.id))

      assert Enum.any?(host_view["going"], &(&1["note"] == "allergic to shellfish"))
      assert other_view["going"] != [], "the other guest still sees who's going (open list)"
      refute Enum.any?(other_view["going"], &Map.has_key?(&1, "note"))
      assert own_view["mine"]["note"] == "allergic to shellfish"
    end
  end

  # ── H2: an account email says what it is ────────────────────────────────────

  describe "an account's email about an event" do
    test "opens the event and says why it came – never the sign-in disclaimer" do
      {build, _owner} = event()

      {:ok, email} = UserNotifier.deliver_notification("g@example.com", "Taco night", "It's tomorrow.", nil, build: build, why: :guest)

      assert email.html_body =~ "Open Taco night"
      refute email.html_body =~ "expires shortly"
      assert email.text_body =~ "on the list for Taco night"
      refute email.text_body =~ "you set up this alert"
    end

    test "an alert the person wrote still says so (the pair)" do
      {build, _owner} = event()
      {:ok, email} = UserNotifier.deliver_notification("g@example.com", "Taco night", "Rain.", nil, build: build, why: :alert)
      assert email.text_body =~ "you set up this alert"
      refute email.html_body =~ "expires shortly"
    end

    test "an account invitation carries when and where" do
      {build, _} = event()
      line = Words.text(build, "invite.account", %{"host" => "Sam", "title" => "Taco night", "date_and_time" => ShareCopy.when_phrase(build), "place" => "at Rosa's"})
      assert line =~ "Sam invited you to Taco night – "
      assert line =~ "7 PM"
      assert line =~ "at Rosa's"
    end

    test "Words drops a dash left dangling by empty slots" do
      assert Words.fill("{host} invited you to {title} – {date_and_time} {place}", %{"host" => "Sam", "title" => "X"}) ==
               "Sam invited you to X"
    end
  end

  describe "answering an invitation in one tap" do
    test "Can't records the invitation declined AND puts them on the list, so a no can be counted" do
      {build, owner} = event()
      guest = account("inv")
      {:ok, _} = Invites.send(build.id, owner.id, guest.email)
      invite = Repo.one!(from(i in Autogenesis.Sandbox.Invite, where: i.build_id == ^build.id and i.receiver_id == ^guest.id))

      assert {:ok, updated} = Invites.answer(invite.id, guest.id, "no")
      assert updated.status == "declined"
      assert Sandbox.member?(build.id, guest.id)
    end

    test "Going accepts and joins (the pair)" do
      {build, owner} = event()
      guest = account("inv2")
      {:ok, _} = Invites.send(build.id, owner.id, guest.email)
      invite = Repo.one!(from(i in Autogenesis.Sandbox.Invite, where: i.build_id == ^build.id and i.receiver_id == ^guest.id))

      assert {:ok, updated} = Invites.answer(invite.id, guest.id, "going")
      assert updated.status == "accepted"
      assert Sandbox.member?(build.id, guest.id)
    end
  end

  # ── H3: the unopened ────────────────────────────────────────────────────────

  describe "invitations nobody opened" do
    test "a host who invited 130 is not told nobody has been invited, and the chase reaches them" do
      {build, owner} = event(%{start_time: nil})
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
      {:ok, p} = Participants.invite_by_email(build.id, "cust-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com", "Cust")

      assert Unopened.count(build.id) == 1

      facts = EventBrief.build(build.id)
      assert facts.unopened == 1
      refute EventBrief.phase(Sandbox.get_build!(build.id), facts, 1, Date.utc_today()) == "just_created"

      keys = Rsvps.chase_keys(build.id)
      assert p.token in keys
      refute to_string(owner.id) in keys, "the host is never chased on their own event"
    end

    test "with nobody invited at all it is still 'just created' (the pair)" do
      {build, _owner} = event()
      {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
      facts = EventBrief.build(build.id)
      assert EventBrief.phase(Sandbox.get_build!(build.id), facts, 1, Date.utc_today()) == "just_created"
    end

    test "the host who has not answered their own event is not 'hasn't answered'" do
      {build, _owner} = event()
      guest = account("g3")
      Sandbox.add_member(build, guest.id, "invite")
      assert EventBrief.build(build.id).not_responded == 1
    end

    test "resend is held to once every two days" do
      {build, owner} = event()
      {:ok, _} = Participants.invite_by_email(build.id, "r-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com", "R")
      assert {:ok, 1} = Unopened.resend(Sandbox.get_build!(build.id), owner.id)
      assert {:error, msg} = Unopened.resend(Sandbox.get_build!(build.id), owner.id)
      assert msg =~ "recently"
    end
  end

  # ── H4: a no ────────────────────────────────────────────────────────────────

  describe "a no" do
    test "is left out of the countdown; a yes still gets it (the pair)" do
      {build, _owner} = event()
      no = account("no")
      yes = account("yes")
      Sandbox.add_member(build, no.id, "invite")
      Sandbox.add_member(build, yes.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(no.id), %{"status" => "no"})
      {:ok, _} = Rsvps.set(build.id, to_string(yes.id), %{"status" => "going"})

      LifecycleSweeper.sweep_dated([Sandbox.get_build!(build.id)], noon())

      got = fn uid ->
        Repo.all(from(d in Autogenesis.Notifications.Delivery, where: d.build_id == ^build.id and d.user_id == ^uid, select: d.message))
      end

      assert Enum.any?(got.(yes.id), &(&1 =~ "tomorrow"))
      refute Enum.any?(got.(no.id), &(&1 =~ "tomorrow"))
    end

    test "the one reader names the event's own no, and not a no to one session" do
      {build, _owner} = event()
      no = account("no2")
      session_no = account("sno")
      Sandbox.add_member(build, no.id, "invite")
      Sandbox.add_member(build, session_no.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(no.id), %{"status" => "no"})
      {:ok, _} = Rsvps.set(build.id, to_string(session_no.id), %{"status" => "no", "item" => "week-2"})

      declined = Attendance.declined_keys(build)
      assert MapSet.member?(declined, to_string(no.id))
      refute MapSet.member?(declined, to_string(session_no.id))
    end

    test "is not somebody who was there, on a public memory" do
      {build, _owner} = event()
      no = account("no3")
      yes = account("yes3")
      Sandbox.add_member(build, no.id, "invite")
      Sandbox.add_member(build, yes.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(no.id), %{"status" => "no"})

      people = Autogenesis.PublicMemories.people_ids(build.id)
      refute MapSet.member?(people, no.id)
      assert MapSet.member?(people, yes.id)
    end
  end

  # ── M1: the hour ────────────────────────────────────────────────────────────

  describe "the owner's hour" do
    test "each send has a morning slot" do
      assert LifecycleSweeper.slot_minute("d1", %{}) == 600
      assert LifecycleSweeper.slot_minute("wrap", %{}) == 720
      assert LifecycleSweeper.slot_minute("d0", %{start_time: "19:00"}) == 540
      # A 10 AM brunch hears at 7; a 7 AM start never before 6.
      assert LifecycleSweeper.slot_minute("d0", %{start_time: "10:00"}) == 420
      assert LifecycleSweeper.slot_minute("d0", %{start_time: "07:00"}) == 360
    end

    test "midnight is outside every slot, midday inside" do
      midnight = ~N[2026-09-20 00:10:00]
      midday = ~N[2026-09-20 12:05:00]
      refute LifecycleSweeper.in_slot?("d0", %{}, midnight)
      assert LifecycleSweeper.in_slot?("d0", %{}, midday)
      assert LifecycleSweeper.in_slot?("wrap", %{}, midday)
    end

    test "quiet hours hold a push until they end" do
      now = ~U[2026-09-20 23:30:00Z]
      user = %{notification_prefs: %{"quiet_hours" => %{"enabled" => true, "start" => "22:00", "end" => "07:00", "utc_offset_minutes" => 0}}}
      assert Autogenesis.Notifications.quiet_hours_end(user, now) == ~U[2026-09-21 07:00:00Z]
    end
  end

  # ── M2: the zone ────────────────────────────────────────────────────────────

  describe "an online event's time" do
    test "names its zone; an in-person one keeps the bare time (the pair)" do
      {online, _} = event(%{channel: "virtual", time_zone: "America/Chicago"})
      {in_person, _} = event(%{channel: "in_person", time_zone: "America/Chicago"})

      assert ShareCopy.zoned_time(online, ~D[2026-10-15]) == "7 PM CDT"
      assert ShareCopy.zoned_time(in_person, ~D[2026-10-15]) == "7 PM"
    end

    test "the start is an instant" do
      {online, _} = event(%{channel: "virtual", time_zone: "America/Chicago"})
      assert Autogenesis.Zone.start_instant(online, ~D[2026-10-15]) == ~U[2026-10-16 00:00:00Z]
    end
  end

  # ── M3: the chat follows the list gate ──────────────────────────────────────

  describe "the chat under 'Only hosts'" do
    test "a guest's name is hidden from another guest, the host's and your own are not" do
      {build, owner} = event(%{guest_list: "hosts"})
      viewer = "guest:viewer"
      msg = fn key -> %{id: 1, body: "hi", user_id: nil, sender_key: key, sender: %{username: "Sam", signature_name: "Sam"}} end

      assert GuestPrivacy.gate_message(msg.("guest:other"), build, viewer).sender.signature_name == "A guest"
      assert GuestPrivacy.gate_message(msg.(to_string(owner.id)), build, viewer).sender.signature_name == "Sam"
      assert GuestPrivacy.gate_message(msg.(viewer), build, viewer).sender.signature_name == "Sam"
      assert GuestPrivacy.gate_message(msg.("guest:other"), build, to_string(owner.id)).sender.signature_name == "Sam"
    end
  end

  # ── M4: the maybes ──────────────────────────────────────────────────────────

  describe "the maybes" do
    test "a few days out with a real share of maybes, one row; too few, none (the pair)" do
      facts = %{days_to_go: 3, rsvp_open: true, counts: %{going: 12, maybe: 9}}
      assert %{title: "9 maybes – ask them to decide?", proposal: %{audience: "maybe"}} = Watchers.maybes(facts, %{}, nil)
      assert Watchers.maybes(%{facts | counts: %{going: 30, maybe: 2}}, %{}, nil) == nil
      assert Watchers.maybes(%{facts | days_to_go: 10}, %{}, nil) == nil
    end
  end

  # ── M5: a private line to the host ──────────────────────────────────────────

  describe "a guest's private line to the host" do
    # (It waits in Messages → Guests since MESSAGES-PLAN, not on the desk;
    # `open/1` is what still holds it until a host answers.)
    test "a question waits until a host answers it" do
      {build, owner} = event()
      key = "guest:ask-#{System.unique_integer([:positive])}"
      {:ok, _} = Participants.upsert(build.id, key, %{"name" => "Priya"})

      assert {:ok, _} = HostMessages.ask(build, key, nil, "Is the paella shellfish-free?")
      assert [%{from: "Priya", source: :private}] = HostMessages.open(build.id)

      assert {:ok, _} = HostMessages.reply(build, owner.id, key, "It is – enjoy!")
      assert HostMessages.open(build.id) == []
      assert [%{"from" => "guest"}, %{"from" => "host"}] = HostMessages.thread(build.id, key)
    end

    # MESSAGES-PLAN (Sep 25 2026): only a guest starts a private line, so a
    # host can never open one – on the list or not (guest_line_test.exs).
    test "a host cannot open a conversation with somebody who never wrote (the pair)" do
      {build, owner} = event()
      assert {:error, _} = HostMessages.reply(build, owner.id, "guest:silent", "hello")
    end
  end

  # ── M6: a number, no email ──────────────────────────────────────────────────

  describe "a contact with only a number" do
    test "gets their own link, in a text the host sends" do
      {build, owner} = event()
      assert Participants.normalize_phone("(555) 010-2030") == "5550102030"
      assert Participants.normalize_phone("12") == nil

      {:ok, [t]} = Invites.invite_by_text(build, owner.id, [%{name: "Lee", phone: "+1 555 010 2030"}])
      assert t["phone"] == "+15550102030"
      assert t["text"] =~ "invited you to Taco night"
      assert t["text"] =~ "invite="
      assert Unopened.count(build.id) == 1
    end
  end

  # ── L3: let in off the waitlist ─────────────────────────────────────────────

  describe "let in off the waitlist" do
    test "the line carries when and where" do
      {build, _} = event()
      line = Words.text(build, "waitlist.admitted", Autogenesis.GuestConfirm.fact_vars(build))
      assert line =~ "you're in for Taco night"
      assert line =~ "7 PM"
      assert line =~ "at Rosa's"
    end

    test "a link guest gets the confirmation email with the calendar file" do
      {build, _} = event()
      token = "guest:wl-#{System.unique_integer([:positive])}"
      {:ok, _} = Participants.upsert(build.id, token, %{"name" => "Wen", "email" => "wen-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"})

      assert {:ok, :sent} = Autogenesis.GuestConfirm.deliver(build, token, "admitted")

      assert_email_sent(fn email ->
        assert email.text_body =~ "you're in for Taco night"
        assert match?([_ | _], email.attachments)
      end)
    end
  end
end
