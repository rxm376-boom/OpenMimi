defmodule Autogenesis.IdentityTest do
  @moduledoc """
  IDENTITY-PLAN — one person, one identity.

  Two halves of one mechanism, and the tests split the same way.

  THE WALKER is pure and is where the security of the rewrite lives: it moves
  a guest id by VALUE EQUALITY, so the page's own field names never enter it,
  and it must never move anything else. The negative controls are the point of
  this file — a string that merely contains the token, an integer, another
  guest, and two identities keyed in one map.

  THE ABSORB is end to end against the database, because the claim it makes is
  that EVERY surface moves together: the RSVP, the collection row, the page's
  own state blob, the chat, the roster and the rail. A half-moved identity is
  worse than none, since the person would see rows they wrote belonging to
  nobody.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Accounts, Identity, Participants, Repo, Rsvps, Sandbox}
  alias Autogenesis.BuildMessages.Message
  alias Autogenesis.Sandbox.{CollectionRecord, Participant, Store}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  # os_time as well as unique_integer: the sandbox runs in :auto mode, so rows
  # outlive the run while unique_integer restarts with the VM.
  defp unique(prefix), do: "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"

  defp user(prefix \\ "id") do
    {:ok, user} = Accounts.register_user(%{email: unique(prefix)})
    user
  end

  defp event(owner) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "taco night",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Taco Night"
      })

    build
  end

  defp guest_id, do: "guest:" <> Ecto.UUID.generate()

  # ── THE WALKER ────────────────────────────────────────────────────────────

  describe "the rewrite moves an identity by value, and nothing else" do
    test "the token becomes the account's id wherever it appears" do
      g = guest_id()

      state = %{
        "bring" => [
          %{"id" => "r1", "item" => "Ice", "claimed_by" => g, "claimed_by_name" => "Sam"},
          %{"id" => "r2", "item" => "Cups", "claimed_by" => "", "claimed_by_name" => ""}
        ],
        # the page picks its own name for the identity field, and the platform
        # deliberately does not infer which one it is
        "jobs" => [%{"run_by" => g}, %{"taken_by" => g}],
        "presenter_id" => g
      }

      out = Identity.swap(state, g, 42)

      assert get_in(out, ["bring", Access.at(0), "claimed_by"]) == 42
      assert get_in(out, ["bring", Access.at(0), "claimed_by_name"]) == "Sam"
      assert get_in(out, ["bring", Access.at(1), "claimed_by"]) == ""
      assert get_in(out, ["jobs", Access.at(0), "run_by"]) == 42
      assert get_in(out, ["jobs", Access.at(1), "taken_by"]) == 42
      assert out["presenter_id"] == 42
    end

    test "the rule is EQUALITY, so nothing merely containing the id moves" do
      g = guest_id()
      other = guest_id()

      assert Identity.swap(g <> "-2", g, 42) == g <> "-2"
      assert Identity.swap("claimed by " <> g, g, 42) == "claimed by " <> g
      # …and somebody else's identity is somebody else's.
      assert Identity.swap(other, g, 42) == other
      assert Identity.swap(%{"rows" => [%{"by" => other}]}, g, 42) == %{"rows" => [%{"by" => other}]}
    end

    test "it never rewrites in the other direction" do
      g = guest_id()

      # An account id is a small integer and a common value. Walking JSON for
      # it would rewrite quantities, counts and scores.
      assert Identity.swap(42, g, 42) == 42
      assert Identity.swap("42", g, 42) == "42"
      assert Identity.swap(%{"count" => 42, "score" => "42"}, g, 42) == %{"count" => 42, "score" => "42"}
    end

    test "a map KEYED by member moves its key, as a string" do
      g = guest_id()
      out = Identity.swap(%{"roles" => %{g => "participant"}}, g, 42)

      # A JSON key cannot be an integer, and every reader of these maps looks
      # the caller up by the string form.
      assert out["roles"] == %{"42" => "participant"}
    end

    test "both identities keyed in one map resolves the same way whatever the order" do
      g = guest_id()

      a = Identity.swap(%{"stickers" => %{g => ["star"], "42" => ["heart"]}}, g, 42)
      b = Identity.swap(%{"stickers" => %{"42" => ["heart"], g => ["star"]}}, g, 42)

      # The account's own value stands. Rewriting on top of it would drop one
      # of the two, and WHICH one would depend on map iteration order.
      assert a["stickers"] == %{"42" => ["heart"]}
      assert b["stickers"] == a["stickers"]
    end

    test "it is idempotent, and leaves what it does not understand alone" do
      g = guest_id()
      state = %{"rows" => [%{"who" => g, "at" => ~D[2026-09-09], "n" => 1.5, "ok" => true}]}

      once = Identity.swap(state, g, 42)
      assert Identity.swap(once, g, 42) == once
      assert get_in(once, ["rows", Access.at(0), "at"]) == ~D[2026-09-09]
      assert get_in(once, ["rows", Access.at(0), "n"]) == 1.5
    end
  end

  # ── THE PROOF ─────────────────────────────────────────────────────────────

  describe "what counts as proof" do
    test "a valid signed token is possession, and possession is proof" do
      owner = user()
      build = event(owner)
      joiner = user()

      uuid = Ecto.UUID.generate()
      {:ok, _} = Participants.upsert(build.id, "guest:" <> uuid, %{"name" => "Sam"})

      assert {:ok, tally} = Identity.absorb_signed(joiner.id, Autogenesis.Auth.sign_guest(uuid))
      assert tally.builds == 1
    end

    test "nothing else is proof, and a refusal moves nothing" do
      owner = user()
      build = event(owner)
      joiner = user()
      g = guest_id()

      {:ok, _} = Participants.upsert(build.id, g, %{"name" => "Sam"})

      # A forged token, a raw id presented as an identity, the guest id itself.
      assert Identity.absorb_signed(joiner.id, "not-a-token") == {:error, :not_verified}
      assert Identity.absorb_signed(joiner.id, g) == {:error, :not_verified}
      assert Identity.absorb_signed(joiner.id, nil) == {:error, :not_verified}

      # Still a guest, still theirs.
      assert %Participant{absorbed_at: nil} = Participants.get(build.id, g)
    end

    test "an account id is not a guest id" do
      assert Identity.absorb(1, "42") == {:error, :not_a_guest}
      assert Identity.absorb(1, nil) == {:error, :not_a_guest}
    end
  end

  # ── THE ABSORB, END TO END ────────────────────────────────────────────────

  describe "absorbing a guest into an account" do
    setup do
      owner = user("owner")
      build = event(owner)
      joiner = user("joiner")
      g = guest_id()

      {:ok, _} = Participants.upsert(build.id, g, %{"name" => "Sam", "email" => unique("sam")})
      {:ok, _} = Rsvps.set(build.id, g, %{"status" => "going", "plus_ones" => 1})

      Repo.insert!(%CollectionRecord{
        build_id: build.id,
        collection: "photos",
        record_id: "p1",
        data: %{"id" => "p1", "url" => "https://x/1.jpg", "created_by" => g}
      })

      Repo.insert!(%Store{
        build_id: build.id,
        key: "app_state",
        value: %{"bring" => [%{"id" => "r1", "item" => "Ice", "claimed_by" => g}]}
      })

      Repo.insert!(%Message{build_id: build.id, actor_token: g, actor_name: "Sam", body: "on my way"})

      %{build: build, joiner: joiner, g: g}
    end

    test "every surface moves together", %{build: build, joiner: joiner, g: g} do
      assert {:ok, tally} = Identity.absorb(joiner.id, g)
      assert tally.builds == 1

      key = Integer.to_string(joiner.id)

      # the RSVP
      assert %{status: "going", plus_ones: 1} = Rsvps.get(build.id, key)
      refute Rsvps.get(build.id, g)

      # the page's own rows, and the integer mirror that a guest could never fill
      rec = Repo.get_by!(CollectionRecord, build_id: build.id, record_id: "p1")
      assert rec.data["created_by"] == joiner.id
      assert rec.created_by == joiner.id

      # the state blob, whatever the page called its identity field
      store = Repo.get_by!(Store, build_id: build.id, key: "app_state")
      assert get_in(store.value, ["bring", Access.at(0), "claimed_by"]) == joiner.id

      # the chat: the account's own name draws it now
      msg = Repo.get_by!(Message, build_id: build.id, user_id: joiner.id)
      assert msg.actor_token == nil
      assert msg.actor_name == nil

      # the event is on their rail
      assert Sandbox.collaborator?(build.id, joiner.id)
    end

    test "the token is retired, and the row it came from is kept", %{build: build, g: g} do
      {:ok, _} = Identity.absorb(user("second").id, g)

      # Identity reads stop resolving it: a device still holding the old token
      # is an ordinary guest again, not a way back into merged history.
      refute Participants.get(build.id, g)
      refute Participants.exists?(build.id, g)
      assert Participants.list(build.id) == []

      # …but nothing was deleted.
      row = Repo.get_by!(Participant, build_id: build.id, token: g)
      assert row.name == "Sam"
      assert row.absorbed_at
    end

    test "it is idempotent", %{joiner: joiner, g: g} do
      assert {:ok, first} = Identity.absorb(joiner.id, g)
      assert {:ok, second} = Identity.absorb(joiner.id, g)

      assert first.builds == 1
      assert second.rows == 0
    end

    test "when both identities answered, the later answer wins", %{build: build, joiner: joiner, g: g} do
      key = Integer.to_string(joiner.id)
      {:ok, account_row} = Rsvps.set(build.id, key, %{"status" => "no"})

      # The guest said "going" first, the account said "no" afterwards.
      account_row
      |> Ecto.Changeset.change(%{updated_at: DateTime.utc_now() |> DateTime.add(60) |> DateTime.truncate(:second)})
      |> Repo.update!()

      {:ok, _} = Identity.absorb(joiner.id, g)

      assert %{status: "no"} = Rsvps.get(build.id, key)
      rows = Repo.all(from(r in Autogenesis.Sandbox.Rsvp, where: r.build_id == ^build.id))
      assert length(rows) == 1
    end
  end

  # ── THE ADDRESS SET ───────────────────────────────────────────────────────

  describe "the addresses a person has proven control of" do
    test "an invite finds them at any of them" do
      u = user("primary")
      other = unique("second")

      refute Accounts.user_by_any_email(other)
      assert {:ok, _} = Accounts.add_verified_email(u, other, "invite_claim")

      found = Accounts.user_by_any_email(other)
      assert found.id == u.id
      assert Accounts.user_by_any_email(String.upcase(other)).id == u.id
      assert Accounts.user_by_any_email(u.email).id == u.id
    end

    test "the primary address needs no row, and adding twice is not an error" do
      u = user("primary")
      assert Accounts.add_verified_email(u, u.email) == {:ok, :primary}

      other = unique("second")
      assert {:ok, _} = Accounts.add_verified_email(u, other)
      assert {:ok, :already} = Accounts.add_verified_email(u, other)
      assert Enum.sort(Accounts.verified_emails(u)) == Enum.sort([u.email, other])
    end

    test "an address another account holds is refused" do
      a = user("a")
      b = user("b")
      shared = unique("shared")

      assert {:ok, _} = Accounts.add_verified_email(a, shared)
      # Invite resolution reads this set, so a second owner would silently
      # redirect somebody else's invitations.
      assert {:error, :taken} = Accounts.add_verified_email(b, shared)
      assert Accounts.user_by_any_email(shared).id == a.id
    end
  end

  # ── CLAIMING AN INVITE WHILE SIGNED IN ────────────────────────────────────

  # UX-AUDIT-3 H1 (Sep 19 2026): a code is a KEY, never proof of an inbox – it
  # rides a button in an email, and emails get forwarded. It redeems only an
  # invitation sent to an address the account already holds, and never adds an
  # address to anyone. Each pair differs ONLY in whose address it was sent to.
  describe "redeeming a claim code as a signed-in user" do
    test "a pending invitee is bound, joined and retired – when it was sent to them" do
      owner = user("owner")
      build = event(owner)
      joiner = user("joiner")

      {:ok, pending} = Participants.invite_by_email(build.id, joiner.email, "Ana")

      assert {:ok, _} = Participants.claim_for_user(build.id, pending.claim_code, joiner.id)

      assert Participants.list_pending_invited(build.id) == []
      assert Repo.get_by!(Participant, id: pending.id).user_id == joiner.id
    end

    test "a forwarded invitation is not taken, and its address stays nobody's" do
      owner = user("owner")
      build = event(owner)
      forwarded_to = user("ben")
      address = unique("ana")

      {:ok, pending} = Participants.invite_by_email(build.id, address, "Ana")

      assert Participants.claim_for_user(build.id, pending.claim_code, forwarded_to.id) == {:error, :not_yours}

      # Ana's invitation is still Ana's, and nothing later sent to her address
      # reaches Ben.
      assert Accounts.user_by_any_email(address) == nil
      assert Repo.get_by!(Participant, id: pending.id).user_id == nil
      assert [_] = Participants.list_pending_invited(build.id)
    end

    test "a guest who was already acting brings their history – to the account that holds the address" do
      owner = user("owner")
      build = event(owner)
      joiner = user("joiner")
      g = guest_id()

      {:ok, p} = Participants.upsert(build.id, g, %{"name" => "Sam", "email" => joiner.email})
      {:ok, _} = Rsvps.set(build.id, g, %{"status" => "going"})

      assert {:ok, _} = Participants.claim_for_user(build.id, p.claim_code, joiner.id)

      assert %{status: "going"} = Rsvps.get(build.id, Integer.to_string(joiner.id))
    end

    # Walk, Journey 34 (Oct 3 2026): Priya had been on the trip for a week as
    # "Priya Shah" – voted, RSVP'd, driving with three seats – and signed in
    # to take the co-host tools. The account the sign-in made had no name, so
    # every guest's page switched her to "Mimi user" ("Jules Moreau, Mimi user
    # and Marcus Bell are in"). The name she gave the event comes with her.
    test "an account with no name takes the name the guest gave the event" do
      owner = user("owner")
      build = event(owner)
      joiner = user("joiner")
      g = guest_id()

      {:ok, p} = Participants.upsert(build.id, g, %{"name" => "Priya Shah", "email" => joiner.email})

      assert {:ok, _} = Participants.claim_for_user(build.id, p.claim_code, joiner.id)

      assert Accounts.User.signature_name(Accounts.get_user(joiner.id)) == "Priya Shah"
    end

    test "an account that already has a name keeps its own" do
      owner = user("owner")
      build = event(owner)
      {:ok, joiner} = Accounts.update_profile(user("joiner"), %{"signature_name" => "P. Shah"})
      g = guest_id()

      {:ok, p} = Participants.upsert(build.id, g, %{"name" => "Priya Shah", "email" => joiner.email})
      assert {:ok, _} = Participants.claim_for_user(build.id, p.claim_code, joiner.id)

      assert Accounts.User.signature_name(Accounts.get_user(joiner.id)) == "P. Shah"
    end

    # The review (Oct 3 2026): an invitation's name is the HOST's word for the
    # person – "Maria – bar manager" – and an account name follows them to
    # every event. Only a name the guest gave themselves (the link) is taken;
    # the host is still told who signed in, in the host's own word.
    test "a name the host typed on the invitation stays the host's" do
      owner = user("owner")
      build = event(owner)
      manager = user("maria")

      {:ok, pending} = Participants.invite_by_email(build.id, manager.email, "Maria – bar manager")
      :ok = Participants.mark_cohost_intent(build.id, manager.email)
      assert {:ok, _} = Participants.claim_for_user(build.id, pending.claim_code, manager.id)

      assert Accounts.get_user(manager.id).signature_name in [nil, ""]
      assert Sandbox.cohost?(build.id, manager.id)
    end

    test "a stranger's code does not fold a guest's history into another account" do
      owner = user("owner")
      build = event(owner)
      stranger = user("stranger")
      g = guest_id()

      {:ok, p} = Participants.upsert(build.id, g, %{"name" => "Sam", "email" => unique("sam")})
      {:ok, _} = Rsvps.set(build.id, g, %{"status" => "going"})

      assert Participants.claim_for_user(build.id, p.claim_code, stranger.id) == {:error, :not_yours}

      assert %{status: "going"} = Rsvps.get(build.id, g)
      assert Rsvps.get(build.id, Integer.to_string(stranger.id)) == nil
    end

    # UX-AUDIT-3 M3: "Invite as co-host" to somebody with no account used to
    # drop the co-host part silently. The intent waits on the address.
    test "a co-host invitation to an address lands when that account arrives" do
      owner = user("owner")
      build = event(owner)
      manager = user("maria")

      {:ok, pending} = Participants.invite_by_email(build.id, manager.email, "Maria")
      :ok = Participants.mark_cohost_intent(build.id, manager.email)

      assert {:ok, _} = Participants.claim_for_user(build.id, pending.claim_code, manager.id)

      assert Sandbox.cohost?(build.id, manager.id)
      refute Participants.cohost_intent?(build.id, manager.email)
    end

    # Walk, Journey 35: asked by address alone, the host was told "Mimi user
    # signed in and is a co-host now".
    test "the host is told who signed in – by the address they typed, when there is no name" do
      owner = user("owner")
      build = event(owner)
      manager = user("marcus")

      {:ok, pending} = Participants.invite_by_email(build.id, manager.email, "")
      :ok = Participants.mark_cohost_intent(build.id, manager.email)
      assert {:ok, _} = Participants.claim_for_user(build.id, pending.claim_code, manager.id)

      messages =
        Repo.all(from(d in Autogenesis.Notifications.Delivery, where: d.user_id == ^owner.id and d.build_id == ^build.id, select: d.message))

      assert Enum.any?(messages, &(&1 =~ "#{manager.email} signed in and is a co-host now")), inspect(messages)
      refute Enum.any?(messages, &(&1 =~ "Mimi user"))
    end

    # Walk, Journey 35: invited by address only, opening the link told the
    # host "Guest joined Dinners for the Okafors".
    test "an invitee named only by address joins under that address, to the hosts" do
      owner = user("owner")
      build = event(owner)
      {:ok, pending} = Participants.invite_by_email(build.id, "leo-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@walk-park.test", "")
      assert pending.name == Participants.invitee_fallback_name()

      Autogenesis.HostNews.joined(build.id, pending.token)

      messages =
        Repo.all(from(d in Autogenesis.Notifications.Delivery, where: d.user_id == ^owner.id and d.build_id == ^build.id, select: d.message))

      assert Enum.any?(messages, &(&1 =~ "#{pending.email} joined")), inspect(messages)
    end

    test "an ordinary invitation makes nobody a co-host" do
      owner = user("owner")
      build = event(owner)
      guest = user("guest")

      {:ok, pending} = Participants.invite_by_email(build.id, guest.email, "Sam")
      assert {:ok, _} = Participants.claim_for_user(build.id, pending.claim_code, guest.id)

      refute Sandbox.cohost?(build.id, guest.id)
    end

    test "a code that matches nothing changes nothing" do
      owner = user("owner")
      build = event(owner)
      joiner = user("joiner")

      assert Participants.claim_for_user(build.id, "NOPE", joiner.id) == {:error, :not_found}
    end
  end

  # ── SIGNING IN BRINGS THE GUEST RECORDS UNDER YOUR ADDRESS (UX-AUDIT-3 M8) ─

  describe "absorb_by_email/1" do
    defp confirmed(u) do
      {:ok, u} = u |> Ecto.Changeset.change(confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update()
      u
    end

    test "a guest's answers from another browser join the account with that confirmed address" do
      owner = user("owner")
      build = event(owner)
      parent = user("parent")
      g = guest_id()

      {:ok, _} = Participants.upsert(build.id, g, %{"name" => "Pat", "email" => parent.email})
      {:ok, _} = Rsvps.set(build.id, g, %{"status" => "going"})

      assert Identity.absorb_by_email(confirmed(parent)) == 1
      assert %{status: "going"} = Rsvps.get(build.id, Integer.to_string(parent.id))
    end

    test "an unconfirmed address folds nothing – that is somebody typing your email" do
      owner = user("owner")
      build = event(owner)
      claimant = user("claimant")
      g = guest_id()

      {:ok, _} = Participants.upsert(build.id, g, %{"name" => "Pat", "email" => claimant.email})
      {:ok, _} = Rsvps.set(build.id, g, %{"status" => "going"})

      assert Identity.absorb_by_email(%{claimant | confirmed_at: nil}) == 0
      assert %{status: "going"} = Rsvps.get(build.id, g)
    end

    test "an invitation nobody opened is bound too" do
      owner = user("owner")
      build = event(owner)
      invitee = user("invitee")

      {:ok, pending} = Participants.invite_by_email(build.id, invitee.email, "Ana")

      assert Identity.absorb_by_email(confirmed(invitee)) == 1
      assert Repo.get_by!(Participant, id: pending.id).user_id == invitee.id
    end
  end
end
