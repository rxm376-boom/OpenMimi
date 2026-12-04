defmodule AutogenesisWeb.InviteLinkTest do
  @moduledoc """
  UX-AUDIT-3 H1 — A LINK IS A KEY TO AN UNOPENED INVITATION, NOT PROOF OF WHO
  YOU ARE.

  The button in every guest email carries the invitation's code, and a guest
  forwards the email or pastes the link in a group chat. Opening it used to
  hand the opener the invitee's identity – name, answer, everything after.
  Now the link binds only an invitation nobody has opened; a held one is ASKED
  about, and only a fresh code mailed to the invitee's own address moves it.

  Each pair differs in one input: who holds the invitation, or whether the
  code is the fresh one.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Participants, Repo, Rsvps, Sandbox}
  alias Autogenesis.Sandbox.Participant
  alias AutogenesisWeb.BuildChannel.Access

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique(prefix), do: "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"

  defp event do
    {:ok, owner} = Accounts.register_user(%{email: unique("owner")})
    {:ok, build} = Sandbox.create_build(%{prompt: "taco night", raw_code: @ast, owner_id: owner.id, title: "Taco Night"})
    build
  end

  defp device, do: "guest:" <> Ecto.UUID.generate()

  defp invited(build) do
    {:ok, p} = Participants.invite_by_email(build.id, unique("ana"), "Ana")
    p
  end

  defp token_of(p), do: Repo.get_by!(Participant, id: p.id).token

  describe "the first open" do
    test "binds an invitation nobody has opened, and says whose it is" do
      build = event()
      p = invited(build)
      ana = device()

      assert {:bound, _} = Access.maybe_claim_invite(build.id, ana, p.claim_code)
      assert token_of(p) == ana

      reply = Access.invite_reply({:bound, p})
      assert reply["state"] == "bound"
      assert reply["name"] == "Ana"
      # Whoever holds the link never learns the address from it.
      assert reply["email_hint"] =~ "•••@example.com"
      refute reply["email_hint"] =~ "ana-"
    end

    test "the same device opening its own invitation again is nothing to ask about" do
      build = event()
      p = invited(build)
      ana = device()

      {:bound, _} = Access.maybe_claim_invite(build.id, ana, p.claim_code)
      assert Access.maybe_claim_invite(build.id, ana, p.claim_code) == :ok
    end

    # Walk, Journey 34 (Oct 3 2026): Priya voted and RSVP'd on the trip from
    # the link, and the host then asked her to co-host. The co-host email's
    # button carried her own invitation, so her device opened it as herself
    # and was told nothing – the "You're asked to co-host · Sign in" the app
    # shows a first open never came, and a guest without an account had no
    # way to take the host tools. Her own device is exactly who the ask is for.
    test "the same device opening its own invitation is told when it now asks them to co-host" do
      build = event()
      p = invited(build)
      ana = device()

      {:bound, _} = Access.maybe_claim_invite(build.id, ana, p.claim_code)
      Participants.mark_cohost_intent(build.id, p.email)

      assert {:bound, _} = outcome = Access.maybe_claim_invite(build.id, ana, p.claim_code)
      assert Access.invite_reply(outcome)["cohost"] == true
      assert token_of(p) == ana
    end
  end

  describe "a forwarded link" do
    test "opens the event as whoever holds it, and the invitation stays put" do
      build = event()
      p = invited(build)
      ana = device()
      ben = device()

      {:bound, _} = Access.maybe_claim_invite(build.id, ana, p.claim_code)
      {:ok, _} = Rsvps.set(build.id, ana, %{"status" => "going"})

      assert {:held, _} = Access.maybe_claim_invite(build.id, ben, p.claim_code)

      assert token_of(p) == ana
      assert %{status: "going"} = Rsvps.get(build.id, ana)
      assert Rsvps.get(build.id, ben) == nil
    end
  end

  describe "\"I'm Ana\"" do
    test "a fresh code replaces the old one, and its link binds exactly once" do
      build = event()
      p = invited(build)
      ben = device()
      ana_new_device = device()

      {:bound, _} = Access.maybe_claim_invite(build.id, ben, p.claim_code)

      assert {:ok, fresh} = Participants.start_reclaim(build.id, p.claim_code)
      refute fresh.claim_code == p.claim_code

      # Every forwarded copy of the old button stops working at once.
      assert Access.maybe_claim_invite(build.id, device(), p.claim_code) == :ok
      assert token_of(p) == ben

      # The fresh email's button moves it to Ana…
      assert {:bound, _} = Access.maybe_claim_invite(build.id, ana_new_device, fresh.claim_code)
      assert token_of(p) == ana_new_device

      # …once. The same button opened again somewhere else is asked about.
      assert {:held, _} = Access.maybe_claim_invite(build.id, device(), fresh.claim_code)
      assert token_of(p) == ana_new_device
    end

    test "an invitation with no address has nobody to send a code to" do
      build = event()
      {:ok, p} = Participants.invite_by_phone(build.id, "+1 555 010 2030", "Ana")

      assert Participants.start_reclaim(build.id, p.claim_code) == {:error, :no_email}
    end
  end

  describe "\"Not Ana?\"" do
    test "hands the invitation back, with any answer given under her name" do
      build = event()
      p = invited(build)
      ben = device()

      {:bound, _} = Access.maybe_claim_invite(build.id, ben, p.claim_code)
      {:ok, _} = Rsvps.set(build.id, ben, %{"status" => "going"})

      assert {:ok, pending} = Participants.release_invite(build.id, ben)
      assert "pending:" <> _ = pending
      assert token_of(p) == pending
      assert Rsvps.get(build.id, ben) == nil

      # Ana's own email still works: the code is unchanged and nobody holds it.
      ana = device()
      assert {:bound, _} = Access.maybe_claim_invite(build.id, ana, p.claim_code)
    end

    test "a guest who named themselves has no invitation to hand back" do
      build = event()
      g = device()
      {:ok, _} = Participants.upsert(build.id, g, %{"name" => "Sam", "email" => unique("sam")})
      Repo.get_by!(Participant, build_id: build.id, token: g) |> Ecto.Changeset.change(source: "link") |> Repo.update!()

      assert Participants.release_invite(build.id, g) == {:error, :not_found}
    end
  end
end
