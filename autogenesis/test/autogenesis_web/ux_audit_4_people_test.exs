defmodule AutogenesisWeb.UxAudit4PeopleTest do
  @moduledoc """
  UX-AUDIT-4 M2 and M4 — two ways the host's list was wrong without anybody
  knowing.

    * M2: a mistyped invitation address bounced into nothing. Now the bounce
      lands on the GUEST record, leaves the unopened count, Resend and the
      chase, shows on People and the desk, and a corrected address re-sends
      and clears it – and a guest whose own address bounced is told on their
      event.
    * M4: a phoned-in "yes" could not go on the list. Now a host adds it by
      name – it counts toward capacity and the headcount, is on the download
      and the door list, and receives nothing – and Ask Mimi takes the same
      thing as a one-tap card through the same write.

  Every block holds one input still and flips another (a MIRRORED PAIR), so a
  fix that simply switched something off cannot pass.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]
  import Phoenix.ChannelTest
  @endpoint AutogenesisWeb.Endpoint

  alias Autogenesis.{AddByName, BounceFix, CheckIns, EventBrief, GuestList, Participants, Reach, Repo, Rsvps, Sandbox, Unopened, Words}
  alias Autogenesis.Sandbox.Participant
  alias AutogenesisWeb.BuildChannel
  alias AutogenesisWeb.BuildChannel.{Access, Editing, People}

  @ast ~s({"initial_screen":"home","state":{"headcount":0},"actions":{},) <>
         ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","headcount_target":"headcount","needs":false}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"
  defp address(tag), do: "ux4-#{tag}-#{stamp()}@example.com"

  defp account(tag, name \\ nil) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: address(tag)})
    if name, do: u |> Ecto.Changeset.change(signature_name: name) |> Repo.update!(), else: u
  end

  defp event(attrs \\ %{}) do
    # Confirmed: EmailConsent (Sep 29 2026) lets Mimi email a host-typed
    # address only at the host's own proven domain – example.com here.
    owner =
      account("owner", "Olive Owner")
      |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second))
      |> Repo.update!()
    {:ok, build} = Sandbox.create_build(%{prompt: "wine dinner", raw_code: @ast, owner_id: owner.id, title: "Wine dinner"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
    build = build.id |> Sandbox.get_build!() |> Ecto.Changeset.change(attrs) |> Repo.update!()
    {build, owner}
  end

  # The People functions read only the socket's assigns, so a bare socket
  # stands in for a joined one – as ChatModeration's tests do.
  defp sock(build, assigns), do: %Phoenix.Socket{assigns: Map.merge(%{build_id: build.id}, assigns), transport_pid: self()}

  defp reply({:reply, {status, body}, _socket}), do: {status, body}

  defp funnel(build, event) do
    Repo.all(from(f in "funnel_events", where: f.build_id == ^build.id and f.event == ^event, select: f.props))
  end

  defp reload(%Participant{id: id}), do: Repo.get!(Participant, id)

  defp desk_row(build, id), do: build.id |> EventBrief.desk() |> Map.get("rows") |> Enum.find(&(&1["id"] == id))

  defp mailed_to?(address) do
    receive do
      {:email, %Swoosh.Email{to: to}} ->
        if Enum.any?(to, fn {_, a} -> a == address end), do: true, else: mailed_to?(address)
    after
      0 -> false
    end
  end

  defp extract(text, build, owner?) do
    Editing.extract_assistant_actions(text, ["add_guest", "guest_list"], %{build: build, owner?: owner?, today: Date.utc_today(), user_id: nil})
  end

  defp build_socket(user, build) do
    {:ok, _reply, socket} =
      AutogenesisWeb.UserSocket
      |> socket("user_socket:#{user.id}", %{user_id: user.id})
      |> subscribe_and_join(BuildChannel, "build:#{build.id}", %{})

    socket
  end

  # ══ M2 ════════════════════════════════════════════════════════════════════

  describe "M2 – a bounce lands on the guest record" do
    test "every guest record holding the address is marked, and only those" do
      {build, _} = event()
      {other_build, _} = event()
      typo = address("ana-gmial")
      good = address("bo")

      {:ok, ana} = Participants.invite_by_email(build.id, typo, "Ana")
      {:ok, ana_elsewhere} = Participants.invite_by_email(other_build.id, typo, "Ana")
      {:ok, bo} = Participants.invite_by_email(build.id, good, "Bo")

      assert Reach.note_bounce([typo]) == :ok

      assert %DateTime{} = reload(ana).email_failed_at
      assert %DateTime{} = reload(ana_elsewhere).email_failed_at
      assert reload(ana).email_failed_reason == "the address bounced"
      assert reload(bo).email_failed_at == nil

      assert [%{"stage" => "invited"}] = funnel(build, "guest_email_bounced")

      # Reported twice by the provider, counted once.
      Reach.note_bounce(typo)
      assert length(funnel(build, "guest_email_bounced")) == 1
    end

    test "the account path is unchanged – an account's address is still marked on the account" do
      u = account("acct")
      Reach.note_bounce(u.email)
      assert %DateTime{} = Repo.get!(Autogenesis.Accounts.User, u.id).email_failed_at
    end

    test "a bounced address is no longer 'reachable' for the RSVP gate; a fine one still is (the pair)" do
      {build, _} = event()
      {:ok, ana} = Participants.invite_by_email(build.id, address("r1"), "Ana")
      {:ok, bo} = Participants.invite_by_email(build.id, address("r2"), "Bo")
      Reach.note_bounce(ana.email)

      refute Participant.reachable?(reload(ana))
      assert Participant.reachable?(reload(bo))
    end
  end

  describe "M2 – out of the unopened count, Resend and the chase" do
    test "the bounced invitee leaves all three; the good one stays in all three (the pair)" do
      {build, owner} = event()
      {:ok, ana} = Participants.invite_by_email(build.id, address("typo"), "Ana")
      {:ok, bo} = Participants.invite_by_email(build.id, address("good"), "Bo")

      assert Unopened.count(build.id) == 2
      Reach.note_bounce(ana.email)

      assert Unopened.count(build.id) == 1
      assert Enum.map(Unopened.email_invitees(build.id), & &1.id) == [bo.id]

      keys = Rsvps.chase_keys(build.id)
      assert bo.token in keys
      refute ana.token in keys

      # Nothing is mailed to the dead address, however critical the news.
      refute Enum.any?(Participants.with_contact(build.id, critical: true), &(&1.id == ana.id))
      assert Enum.any?(Participants.with_contact(build.id, critical: true), &(&1.id == bo.id))

      assert {:ok, 1} = Unopened.resend(Sandbox.get_build!(build.id), owner.id)
    end

    test "Resend with only bounced addresses left says so, not 'everybody has opened it'" do
      {build, owner} = event()
      {:ok, ana} = Participants.invite_by_email(build.id, address("only"), "Ana")
      Reach.note_bounce(ana.email)

      assert {:error, msg} = Unopened.resend(Sandbox.get_build!(build.id), owner.id)
      assert msg =~ "bounced"
      assert msg =~ "People"
      refute msg =~ "—"
    end
  end

  describe "M2 – where the host looks" do
    test "the desk says '1 invitation bounced' and taps into People; nothing before the bounce (the pair)" do
      {build, _} = event()
      {:ok, ana} = Participants.invite_by_email(build.id, address("desk"), "Ana")

      assert desk_row(build, "bounced") == nil

      Reach.note_bounce(ana.email)
      row = desk_row(build, "bounced")

      assert row["title"] == "1 invitation bounced"
      assert row["urgent"] == true
      assert row["action"]["kind"] == "people"
      assert row["label"] == "Fix"
      refute inspect(row) =~ "—"
    end

    test "a guest's own RSVP address among them makes it 'emails', not 'invitations'" do
      {build, _} = event()
      {:ok, ana} = Participants.invite_by_email(build.id, address("inv"), "Ana")
      guest = "guest:" <> Ecto.UUID.generate()
      {:ok, g} = Participants.upsert(build.id, guest, %{"name" => "Gil", "email" => address("gil")})

      Reach.note_bounce([ana.email, g.email])
      assert desk_row(build, "bounced")["title"] == "2 emails bounced"
    end

    test "People lists every bounced address for a host, and nothing for a guest" do
      {build, owner} = event()
      guest = account("g", "Gil Guest")
      :ok = Sandbox.add_member(build, guest.id, "invite")
      {:ok, ana} = Participants.invite_by_email(build.id, address("people"), "Ana")
      Reach.note_bounce(ana.email)

      ref = push(build_socket(owner, build), "list_members", %{})
      assert_reply ref, :ok, %{"bounced" => [%{"id" => id, "name" => "Ana", "stage" => "invited", "email" => email}]}
      assert id == ana.id and email == ana.email

      ref = push(build_socket(guest, build), "list_members", %{})
      assert_reply ref, :ok, %{"bounced" => []}
    end
  end

  describe "M2 – a corrected address" do
    test "re-sends the invitation to it and clears the bounce" do
      {build, owner} = event()
      {:ok, ana} = Participants.invite_by_email(build.id, address("gmial"), "Ana")
      Reach.note_bounce(ana.email)
      fixed = address("gmail")

      assert {:ok, %{"sent" => "invite", "email" => ^fixed}} =
               reply(People.fix_email(sock(build, %{user_id: owner.id}), %{"id" => ana.id, "email" => fixed}))

      assert reload(ana).email == fixed
      assert reload(ana).email_failed_at == nil
      assert mailed_to?(fixed)

      # Back among the unopened, off the desk's bounced row.
      assert Unopened.count(build.id) == 1
      assert desk_row(build, "bounced") == nil
      assert [%{"by" => "host", "stage" => "invited", "sent" => "invite"}] = funnel(build, "bounce_fixed")
    end

    test "the same address again is refused with why; a guest may not fix a host's list (the pairs)" do
      {build, owner} = event()
      guest = account("g2")
      :ok = Sandbox.add_member(build, guest.id, "invite")
      {:ok, ana} = Participants.invite_by_email(build.id, address("same"), "Ana")
      Reach.note_bounce(ana.email)

      assert {:error, %{code: "same", message: msg}} =
               reply(People.fix_email(sock(build, %{user_id: owner.id}), %{"id" => ana.id, "email" => ana.email}))

      assert msg =~ "bounced"
      assert %DateTime{} = reload(ana).email_failed_at

      assert {:error, %{code: "forbidden"}} =
               reply(People.fix_email(sock(build, %{user_id: guest.id}), %{"id" => ana.id, "email" => address("x")}))
    end

    test "a co-host may fix it (co-hosts run the event)" do
      {build, _owner} = event()
      cohost = account("co")
      :ok = Sandbox.add_member(build, cohost.id, "invite")
      {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)
      {:ok, ana} = Participants.invite_by_email(build.id, address("co"), "Ana")
      Reach.note_bounce(ana.email)

      assert {:ok, _} = reply(People.fix_email(sock(build, %{user_id: cohost.id}), %{"id" => ana.id, "email" => address("co-fixed")}))
    end
  end

  describe "M2 – the guest whose own address bounced" do
    test "their event says so in the host's words, their fix clears it, and then it says nothing" do
      {build, _} = event()
      guest = "guest:" <> Ecto.UUID.generate()
      typo = address("mine-gmial")
      {:ok, _} = Participants.upsert(build.id, guest, %{"name" => "Ana", "email" => typo})
      {:ok, _} = Rsvps.set(build.id, guest, %{"status" => "going"})

      assert People.bounce_notice(build, guest) == nil

      Reach.note_bounce(typo)
      assert %{"email" => ^typo, "line" => line} = People.bounce_notice(build, guest)
      assert line == "We couldn't reach #{typo} – fix it?"
      assert [%{"stage" => "joined"}] = funnel(build, "bounce_notice_shown")

      fixed = address("mine-gmail")
      assert {:ok, %{"email" => ^fixed}} = reply(People.fix_my_email(sock(build, %{guest_id: guest}), %{"email" => fixed}))
      assert People.bounce_notice(build, guest) == nil
      assert [%{"by" => "guest", "sent" => "confirmation"}] = funnel(build, "bounce_fixed")
    end

    test "the line is the host's to change (Words), and a guest with nothing bounced has nothing to fix" do
      {build, _} = event()
      assert Words.text(build, "contact.bounced", %{"email" => "a@b.co"}) == "We couldn't reach a@b.co – fix it?"

      guest = "guest:" <> Ecto.UUID.generate()
      {:ok, _} = Participants.upsert(build.id, guest, %{"name" => "Bo", "email" => address("fine")})

      assert {:error, %{code: "not_bounced"}} =
               reply(People.fix_my_email(sock(build, %{guest_id: guest}), %{"email" => address("other")}))
    end
  end

  # ══ M4 ════════════════════════════════════════════════════════════════════

  describe "M4 – add someone by name" do
    test "counts toward capacity and the headcount, is on the download and the door list, and receives nothing" do
      {build, owner} = event(%{capacity: 10})

      assert {:ok, %{"key" => key, "party" => 4, "answer" => "going", "sent" => "none"}} =
               reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "The Jones party", "party" => 4}))

      assert String.starts_with?(key, "named:")
      assert %{going: 1, headcount: 4} = Rsvps.counts(build.id)
      assert EventBrief.build(build.id).spots_left == 6
      assert key in Rsvps.roster_keys(build.id)

      {_file, csv} = GuestList.csv(build)
      assert csv =~ "The Jones party"
      assert csv =~ "Going"

      door = CheckIns.host_payload(Sandbox.get_build!(build.id))["guests"]
      assert Enum.any?(door, &(&1["key"] == key and &1["name"] == "The Jones party" and &1["plus_ones"] == 3))

      # Receives nothing: no address to mail, no device, never chased.
      refute Enum.any?(Participants.with_contact(build.id, critical: true), &(&1.token == key))
      refute_received {:email, _}
      assert [%{"door" => "people", "party" => 4, "contact" => "none", "answer" => "going"}] = funnel(build, "guest_added_by_name")
    end

    test "a party the event has no room for is refused and nothing is half-added; room for it goes on (the pair)" do
      {build, owner} = event(%{capacity: 3})
      before = length(Participants.list(build.id))

      assert {:error, %{code: "full", message: msg}} =
               reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Jones", "party" => "4"}))

      assert msg =~ "Only 3 spots left for a party of 4"
      assert length(Participants.list(build.id)) == before

      assert {:ok, _} = reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Jones", "party" => "3"}))
      assert Rsvps.counts(build.id).headcount == 3
    end

    test "a maybe holds no seat, and the host's plus-ones limit is said rather than quietly shrinking the party" do
      {build, owner} = event(%{capacity: 2, plus_ones_max: 0})

      assert {:error, %{code: "party", message: msg}} =
               reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Pair", "party" => 2}))

      assert msg =~ "plus-ones"

      assert {:ok, %{"answer" => "maybe"}} =
               reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Solo", "answer" => "maybe"}))

      assert %{maybe: 1, headcount: 0} = Rsvps.counts(build.id)
    end

    test "a co-host may add; a guest may not (the pair)" do
      {build, _owner} = event()
      cohost = account("co")
      guest = account("gg")
      :ok = Sandbox.add_member(build, cohost.id, "invite")
      :ok = Sandbox.add_member(build, guest.id, "invite")
      {:ok, _} = Sandbox.set_cohost(build.id, cohost.id, true)

      assert {:ok, _} = reply(People.add_by_name(sock(build, %{user_id: cohost.id}), %{"name" => "Rita"}))
      assert {:error, %{code: "forbidden"}} = reply(People.add_by_name(sock(build, %{user_id: guest.id}), %{"name" => "Sid"}))
    end

    test "People marks the row as the host's, with no way to reach them yet" do
      {build, owner} = event()
      {:ok, %{"key" => key}} = reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Jones"}))

      ref = push(build_socket(owner, build), "list_members", %{})
      assert_reply ref, :ok, %{"members" => members}
      row = Enum.find(members, &(&1["user_id"] == key))
      assert row["added"] == true
      assert row["has_contact"] == false
      assert row["rsvp"] == "going"
    end
  end

  describe "M4 – a contact later makes them an ordinary invitee" do
    test "the invitation goes out then, and their link claims the row and the host's answer with it" do
      {build, owner} = event()
      {:ok, %{"id" => id, "key" => key}} = reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Jones", "party" => 4}))
      refute_received {:email, _}

      e = address("jones")

      assert {:ok, %{"sent" => "invite", "email" => ^e}} =
               reply(People.add_contact(sock(build, %{user_id: owner.id}), %{"id" => id, "contact" => e}))

      assert mailed_to?(e)
      assert [%{"kind" => "email", "sent" => "invite"}] = funnel(build, "guest_contact_added")

      p = Repo.get!(Participant, id)
      device = "guest:" <> Ecto.UUID.generate()
      assert {:bound, _} = Access.maybe_claim_invite(build.id, device, p.claim_code)
      assert Repo.get!(Participant, id).token == device
      assert Rsvps.get(build.id, key) == nil
      assert %{status: "going", plus_ones: 3} = Rsvps.get(build.id, device)
    end

    test "a number gives the host the text to send; a guest's own record is not the host's to change (the pair)" do
      {build, owner} = event()
      {:ok, %{"id" => id}} = reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Jones"}))

      assert {:ok, %{"sent" => "text", "text" => %{"text" => text}}} =
               reply(People.add_contact(sock(build, %{user_id: owner.id}), %{"id" => id, "contact" => "(555) 010-2030"}))

      assert text =~ "Answer here:"

      guest = "guest:" <> Ecto.UUID.generate()
      {:ok, g} = Participants.upsert(build.id, guest, %{"name" => "Gil"})

      assert {:error, %{code: "not_found"}} =
               reply(People.add_contact(sock(build, %{user_id: owner.id}), %{"id" => g.id, "contact" => address("g")}))
    end

    # ONE PERSON, ONE RECORD (owner, Sep 19 2026: "obviously"). An address
    # that is already an account's IS that account – at once, not when they
    # happen to open a link – so the list never counts them twice.
    test "an account's address folds the row and the host's answer into the account at once" do
      {build, owner} = event()
      u = account("fold")
      {:ok, %{"id" => id, "key" => key}} = reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Jones", "party" => 2}))
      {:ok, _} = reply(People.add_contact(sock(build, %{user_id: owner.id}), %{"id" => id, "contact" => u.email}))

      assert Repo.get!(Participant, id).absorbed_at != nil
      assert Rsvps.get(build.id, key) == nil
      assert %{status: "going", plus_ones: 1} = Rsvps.get(build.id, to_string(u.id))
      assert Sandbox.member?(build.id, u.id)
      # Counted once: two heads, not four.
      assert Rsvps.counts(build.id).headcount == 2
      assert [%{"merged" => true}] = funnel(build, "guest_contact_added")
    end

    test "added by name WITH an account's address: one person from the start (the pair: an unknown address stays a guest record)" do
      {build, owner} = event()
      u = account("known")

      {:ok, %{"id" => id}} =
        reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Ana", "party" => 1, "contact" => u.email}))

      assert Repo.get!(Participant, id).absorbed_at != nil
      assert %{status: "going"} = Rsvps.get(build.id, to_string(u.id))
      assert Rsvps.counts(build.id).headcount == 1

      {:ok, %{"id" => id2, "key" => key2}} =
        reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Bo", "contact" => address("nobody")}))

      assert Repo.get!(Participant, id2).absorbed_at == nil
      assert %{status: "going"} = Rsvps.get(build.id, key2)
    end
  end

  describe "M4 – Ask Mimi's card" do
    test "a sentence becomes one card with the form's own words, offered to a co-host too" do
      {build, _} = event()

      {clean, [card]} = extract("Done.\n[[add_guest: name=The Jones party; party=4]]", build, false)

      assert clean == "Done."
      assert %{"kind" => "add_guest", "name" => "The Jones party", "party" => 4, "answer" => "going"} = card
      assert card["confirm"]["title"] == "Add The Jones party to the list?"
      assert card["confirm"]["body"] =~ "4 people, going"
      assert card["confirm"]["body"] =~ "nothing from Mimi"
      refute inspect(card) =~ "—"
      assert Enum.any?(funnel(build, "host_card_offered"), &(&1["kind"] == "add_guest"))
    end

    test "what the form would refuse is said, never drawn (the pair)" do
      {build, _} = event(%{capacity: 2})
      {clean, []} = extract("Sure.\n[[add_guest: name=Jones; party=4]]", build, true)
      assert clean =~ "Only 2 spots left for a party of 4"
      refute clean =~ "[["
    end

    test "the tap is People's own write, and records the door" do
      {build, owner} = event()

      assert {:ok, _} =
               reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Jones", "party" => 4, "door" => "ask_mimi"}))

      assert Rsvps.counts(build.id).headcount == 4
      assert Enum.any?(funnel(build, "host_card_applied"), &(&1["kind"] == "add_guest"))
      assert [%{"door" => "ask_mimi"}] = funnel(build, "guest_added_by_name")
    end

    test "[[guest_list]] is read now too – it used to reach the host as raw text" do
      {build, owner} = event()
      {:ok, _} = reply(People.add_by_name(sock(build, %{user_id: owner.id}), %{"name" => "Jones"}))
      {clean, [card]} = extract("Here you go.\n[[guest_list]]", build, true)
      assert clean == "Here you go."
      assert card["kind"] == "guest_list"
    end
  end

  test "the words are house style and the events are registered" do
    for e <- ~w(guest_email_bounced bounce_fixed bounce_notice_shown guest_added_by_name guest_contact_added),
        do: assert(e in Autogenesis.Funnel.events(), e)

    confirm = AddByName.confirm(%{name: "Jones", party: 1, answer: "maybe", contact: {:phone, "+15550102030"}})
    assert confirm["body"] =~ "device"
    refute confirm["body"] =~ "phone"
    for w <- [BounceFix.words(:same), BounceFix.words(:taken), confirm["body"]], do: refute(w =~ "—")
  end
end
