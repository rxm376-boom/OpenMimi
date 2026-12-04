defmodule AutogenesisWeb.UxAudit6Test do
  @moduledoc """
  UX-AUDIT-6 – the rules this round added, and the holes found reviewing it.
  Driven through the real write paths and read back from the rows.

    * H1: one event's people reach the next – following a host, and the two
      things that must not happen (somebody else lifting your "stop", or an
      unconfirmed address hearing anything).
    * H2: a copy is never more public than its original.
    * M1: a plus-one with an email becomes a guest of their own, and their
      link is not a way into an invite-only event.
    * M2: a report may only name a list the page itself declares.
    * M3: the Paid tick outlives the answer, removal included.
    * M4: after RSVPs close a guest may go lower, and nothing higher lets
      itself in by being repeated.

  Each test holds one input still and flips another, so a fix that simply
  switched something off cannot pass.
  """
  use ExUnit.Case

  alias Autogenesis.{Companions, HostAudience, PaidBack, Participants, Repo, Reuse, Rsvps, Sandbox}
  alias AutogenesisWeb.BuildChannel

  # An event with nothing but an RSVP, and one with a guestbook beside it.
  @plain ~s({"initial_screen":"home","state":{},"actions":{},) <>
           ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","needs":false}]}}})

  @book ~s({"initial_screen":"home","state":{},"actions":{},) <>
          ~s("screens":{"home":{"type":"Page","children":[{"type":"Guestbook","collection":"signatures"}]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp stamp, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account(tag) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "ux6-#{tag}-#{stamp()}@example.com"})
    u
  end

  defp event(raw \\ @plain, attrs \\ %{}) do
    owner = account("owner")
    {:ok, build} = Sandbox.create_build(%{prompt: "dinner", raw_code: raw, owner_id: owner.id, title: "Dinner"})
    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", Date.utc_today() |> Date.add(20) |> Date.to_iso8601())
    build = build.id |> Sandbox.get_build!() |> Ecto.Changeset.change(attrs) |> Repo.update!()
    {build, owner}
  end

  defp member(build, tag) do
    u = account(tag)
    :ok = Sandbox.add_member(build, u.id, "invite")
    u
  end

  defp key(u), do: to_string(u.id)
  defp ctx(uid), do: %{identity: uid, user_id: uid, surface: "internal"}
  defp sock(build, assigns), do: %Phoenix.Socket{assigns: Map.merge(%{build_id: build.id}, assigns), transport_pid: self()}
  defp reply({:reply, {status, body}, _socket}), do: {status, body}

  # Yesterday's deadline: RSVPs are closed, and the event is still ahead.
  defp closed(build) do
    build
    |> Ecto.Changeset.change(
      rsvp_deadline: DateTime.utc_now() |> DateTime.add(-86_400) |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    )
    |> Repo.update!()
  end

  # ── H1 · following a host ─────────────────────────────────────────────────

  describe "H1 – hearing about a host's next events" do
    test "a confirmed follow reaches the host's follower list; an unconfirmed one does not" do
      host = account("host")
      ana = "ana-#{stamp()}@example.com"

      :ok = HostAudience.request_follow(host.id, ana)
      refute HostAudience.following?(host.id, ana)
      assert HostAudience.pending?(host.id, ana)
      assert HostAudience.followers(host.id) == []

      assert {:ok, _} = HostAudience.confirm(confirm_token(host.id, ana))
      assert HostAudience.following?(host.id, ana)
      assert [%{email: ^ana}] = HostAudience.followers(host.id)
    end

    test "a stranger typing your address cannot lift your Stop – only confirming does" do
      host = account("host")
      ana = "ana-#{stamp()}@example.com"
      {:ok, _} = HostAudience.stop(host.id, ana)

      # The public page's form, typed by anybody.
      :ok = HostAudience.request_follow(host.id, ana)

      assert HostAudience.stopped?(host.id, ana)
      refute HostAudience.following?(host.id, ana)

      # From their own inbox, they may start hearing again.
      assert {:ok, _} = HostAudience.confirm(confirm_token(host.id, ana))
      refute HostAudience.stopped?(host.id, ana)
      assert HostAudience.following?(host.id, ana)
    end

    test "one confirmation a day per address, whatever the form is asked" do
      host = account("host")
      ana = "ana-#{stamp()}@example.com"

      :ok = HostAudience.request_follow(host.id, ana)
      # The second ask is silent – the row is there, but no second email.
      :ok = HostAudience.request_follow(host.id, ana)

      refute Autogenesis.SpamGuard.allow?({:follow_confirm, host.id, ana}, [{1, 86_400}])
    end
  end

  defp confirm_token(host_id, email) do
    Phoenix.Token.sign(AutogenesisWeb.Endpoint, "host audience confirm v1", [host_id, HostAudience.normalize(email)])
  end

  # ── H2 · a copy is never more public ──────────────────────────────────────

  describe "H2 – Run it again and the rungs" do
    test "an invite-only event's copy is invite-only, and a hidden one's stays hidden" do
      for rung <- ["private", "hidden"] do
        {build, owner} = event(@plain, %{visibility: rung})
        assert {:ok, copy} = Reuse.fork(build, owner.id, %{"people" => "none"})
        assert Sandbox.get_build!(copy.id).visibility == rung
      end
    end
  end

  # ── M1 · the people on the edges ──────────────────────────────────────────

  describe "M1 – a plus-one with an email" do
    test "rides the bringer's answer, and goes when the answer does" do
      {build, _owner} = event()
      ana = member(build, "ana")
      luis = "luis-#{stamp()}@example.com"

      assert {:ok, _} =
               BuildChannel.write_rsvp(
                 ctx(ana.id),
                 build,
                 key(ana),
                 %{"status" => "going", "plus_ones" => 1, "companions" => [%{"name" => "Luis", "email" => luis}]},
                 key(ana),
                 false
               )

      assert %Sandbox.Participant{} = p = Participants.by_email(build.id, luis)
      assert {p.source, p.brought_by} == {"plus_one", key(ana)}

      assert {:ok, _} =
               BuildChannel.write_rsvp(ctx(ana.id), build, key(ana), %{"status" => "no"}, key(ana), false)

      assert Participants.by_email(build.id, luis) == nil
    end

    test "their link opens the event only while the link does – never an invite-only one" do
      {build, _owner} = event(@plain, %{visibility: "private"})
      p = %Sandbox.Participant{source: "plus_one"}

      refute Participants.code_admits?(build, p)
      assert Participants.code_admits?(Sandbox.get_build!(build.id) |> Map.put(:visibility, "link"), p)
    end

    test "on an invite-only event a guest brings nobody – who gets in is the host's" do
      {build, _owner} = event(@plain, %{visibility: "private"})
      ana = member(build, "ana")
      luis = "luis-#{stamp()}@example.com"

      Companions.sync(build, key(ana), [%{"name" => "Luis", "email" => luis}], "going")

      assert Participants.by_email(build.id, luis) == nil
    end

    test "an answer still waiting on the host brings nobody" do
      {build, _owner} = event(@plain, %{guest_privacy: "approval"})
      sam = member(build, "sam")
      pat = "pat-#{stamp()}@example.com"

      assert {:ok, %{approval: "pending"}} =
               BuildChannel.write_rsvp(
                 ctx(sam.id),
                 build,
                 key(sam),
                 %{"status" => "going", "plus_ones" => 1, "companions" => [%{"name" => "Pat", "email" => pat}]},
                 key(sam),
                 false
               )

      assert Participants.by_email(build.id, pat) == nil
    end

    test "somebody who asked to stop hearing from this host is not brought in by a guest" do
      {build, owner} = event()
      ana = member(build, "ana")
      gone = "gone-#{stamp()}@example.com"
      {:ok, _} = HostAudience.stop(owner.id, gone)

      Companions.sync(build, key(ana), [%{"name" => "Gone", "email" => gone}], "going")

      assert Participants.by_email(build.id, gone) == nil
    end
  end

  # ── the Going step, after the audit review ────────────────────────────────

  describe "the Going step remembers that it was done" do
    @asks ~s({"initial_screen":"home","state":{},"actions":{},) <>
            ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","needs":false,) <>
            ~s("asks":[{"key":"shirt","label":"Shirt size","type":"choice","options":["S","M","L"]}]}]}}})

    @two_asks ~s({"initial_screen":"home","state":{},"actions":{},) <>
                ~s("screens":{"home":{"type":"Page","children":[{"type":"Rsvp","title":"In?","needs":false,) <>
                ~s("asks":[{"key":"shirt","label":"Shirt size","type":"choice","options":["S","M","L"]},) <>
                ~s({"key":"lift","label":"Need a lift?","type":"yes_no"}]}]}}})

    defp ast_of(build), do: Jason.decode!(build.raw_code)

    test "a skipped OPTIONAL question does not send them back through it for ever" do
      {build, _owner} = event(@asks)
      ana = member(build, "ana")

      # The step, answering nothing it did not insist on.
      assert {:ok, _} =
               BuildChannel.write_rsvp(
                 ctx(ana.id),
                 build,
                 key(ana),
                 %{"status" => "going", "answers" => %{}},
                 key(ana),
                 false
               )

      row = Rsvps.get(build.id, key(ana))
      assert %DateTime{} = row.step_done_at
      assert row.step_keys == ["shirt"]

      # The home rail's one-tap Going: straight through, not into the event.
      refute Rsvps.going_step?(build, ast_of(build), row)
    end

    test "a question the host adds later re-opens it" do
      {build, _owner} = event(@asks)
      sam = member(build, "sam")

      assert {:ok, _} =
               BuildChannel.write_rsvp(ctx(sam.id), build, key(sam), %{"status" => "going", "answers" => %{}}, key(sam), false)

      row = Rsvps.get(build.id, key(sam))
      refute Rsvps.going_step?(build, ast_of(build), row)

      # The host adds a second question; it was never in front of this guest.
      grown = build.id |> Sandbox.get_build!() |> Ecto.Changeset.change(raw_code: @two_asks) |> Repo.update!()
      assert Rsvps.going_step?(grown, ast_of(grown), row)
    end

    test "a first yes still goes through the step, and the rail's one tap never stamps it" do
      {build, _owner} = event(@asks)
      pat = member(build, "pat")

      # Nobody has answered: the step is owed.
      assert Rsvps.going_step?(build, ast_of(build), Rsvps.get(build.id, key(pat)))

      # A status-only write (the rail, an invitation) is not the step.
      assert {:ok, _} = BuildChannel.write_rsvp(ctx(pat.id), build, key(pat), %{"status" => "maybe"}, key(pat), false)
      row = Rsvps.get(build.id, key(pat))
      assert is_nil(row.step_done_at)
      assert Rsvps.going_step?(build, ast_of(build), row)
    end
  end

  # ── M2 · reporting ────────────────────────────────────────────────────────

  describe "M2 – what a report may name" do
    test "only a list the page declares" do
      {book, _} = event(@book)

      assert AutogenesisWeb.BuildChannel.Writes.report_collection_allowed?(book, "guestbook", "signatures")
      refute AutogenesisWeb.BuildChannel.Writes.report_collection_allowed?(book, "guestbook", "rsvps")
      refute AutogenesisWeb.BuildChannel.Writes.report_collection_allowed?(book, "review", "signatures")

      # A page with no guestbook declares no list at all.
      {plain, _} = event()
      refute AutogenesisWeb.BuildChannel.Writes.report_collection_allowed?(plain, "guestbook", nil)
    end
  end

  # ── M3 · who is owed money ────────────────────────────────────────────────

  describe "M3 – the Paid tick outlives the answer" do
    test "a host taking off somebody who paid is left the debt" do
      {build, owner} = event(@plain, %{cost_per_person: Decimal.new("40")})
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going"})
      {:ok, _} = Rsvps.set_paid(build.id, key(ana), true)

      assert {:ok, _} =
               reply(BuildChannel.handle_in("remove_member", %{"user_id" => key(ana)}, sock(build, %{user_id: owner.id})))

      assert Rsvps.get(build.id, key(ana)) == nil
      assert [%{"key" => owed_key, "why" => "removed"}] = PaidBack.owed(build)
      assert owed_key == key(ana)
    end
  end

  # ── M4 · after RSVPs close ────────────────────────────────────────────────

  describe "M4 – lower always, higher asks the host" do
    test "fewer people goes straight through after the deadline" do
      {build, _owner} = event()
      build = closed(build)
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going", "plus_ones" => 2})

      assert {:ok, %{late: false}} =
               BuildChannel.write_rsvp(ctx(ana.id), build, key(ana), %{"status" => "going", "plus_ones" => 1}, key(ana), false)

      row = Rsvps.get(build.id, key(ana))
      assert {row.status, row.plus_ones, row.approval} == {"going", 1, nil}
    end

    test "a late Going waits for the host, and asking again does not let it in" do
      {build, _owner} = event()
      build = closed(build)
      sam = member(build, "sam")

      assert {:ok, %{approval: "pending", late: true}} =
               BuildChannel.write_rsvp(ctx(sam.id), build, key(sam), %{"status" => "going"}, key(sam), false)

      # The same answer again is not "going lower" – it is the same request.
      assert {:ok, %{approval: "pending", late: true}} =
               BuildChannel.write_rsvp(ctx(sam.id), build, key(sam), %{"status" => "going"}, key(sam), false)

      assert Rsvps.get(build.id, key(sam)).approval == "pending"
    end

    test "a bigger party keeps the seats it had, and the approval it had" do
      {build, _owner} = event()
      build = closed(build)
      ana = member(build, "ana")
      {:ok, _} = Rsvps.set(build.id, key(ana), %{"status" => "going", "plus_ones" => 1})

      assert {:ok, %{late: true}} =
               BuildChannel.write_rsvp(ctx(ana.id), build, key(ana), %{"status" => "going", "plus_ones" => 3}, key(ana), false)

      row = Rsvps.get(build.id, key(ana))
      assert {row.plus_ones, row.plus_ones_asked, row.approval} == {1, 3, nil}
    end

    test "somebody the host turned down stays turned down, whatever they send" do
      {build, _owner} = event(@plain, %{guest_privacy: "approval"})
      build = closed(build)
      pat = member(build, "pat")
      {:ok, _} = Rsvps.set(build.id, key(pat), %{"status" => "going", "approval" => "declined"})

      assert {:ok, _} =
               BuildChannel.write_rsvp(ctx(pat.id), build, key(pat), %{"status" => "going", "plus_ones" => 2}, key(pat), false)

      # Still turned down: the row may hold what they typed, but it is not a
      # seat, and nothing about it is waiting on the host again.
      assert Rsvps.get(build.id, key(pat)).approval == "declined"
    end
  end
end
