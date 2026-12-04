defmodule Autogenesis.ContactVisibilityTest do
  @moduledoc """
  WHO MAY SEE MY EMAIL (owner, Sep 20 2026).

  A signed-in person can land on an open event where the host does not know
  them and they do not know the room. They never gave their address to that
  event — Mimi already had it — so who sees it is theirs to decide.

  Every test is a MIRRORED PAIR: the setting that must withhold, beside the
  setting that must still disclose. A change that simply stopped returning
  anybody's address would pass half of this file and take a working feature
  with it.

  THE LINK GUEST IS THE OTHER HALF OF EVERY PAIR, and the one this file exists
  to protect from a well-meant fix: they have to give an email or phone to
  engage with an event at all, so handing it over IS giving it to the host.
  The setting must never reach them.

  SCOPE: this governs DISCLOSURE on an event. Being FINDABLE by an address
  somebody already knows is a different question with its own control
  (`hide_email_from_others`, read by `Social.email_match/2`). Folding the two
  together made the default – "friends" – block the friend requests that the
  "friends" tier depends on, which is its own small lesson.
  """
  use ExUnit.Case

  alias Autogenesis.Accounts.MemberProfile
  alias Autogenesis.{Participants, Repo, Sandbox, Social}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{},"actions":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp uniq, do: "#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}"

  defp account(visibility \\ nil) do
    {:ok, u} = Autogenesis.Accounts.register_user(%{email: "cv-#{uniq()}@example.com"})

    case visibility do
      nil ->
        u

      v ->
        u |> Ecto.Changeset.change(contact_visibility: v) |> Repo.update!()
    end
  end

  defp event(owner) do
    {:ok, b} =
      Sandbox.create_build(%{
        prompt: "cv",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Open night",
        icon: "🎪"
      })

    Sandbox.get_build!(b.id)
  end

  defp both_on(build, other) do
    # "invite", not "link": `Sandbox.full_member?/2` excludes a link-sourced
    # collaborator, so `standing_verdict/3` would refuse with "link_only"
    # before the setting was ever consulted and every test below would pass
    # for the wrong reason. `add_member/3` answers :ok, not a tuple.
    Sandbox.add_member(build, other.id, "invite")
    build
  end

  defp befriend(a, b) do
    {:ok, f} = Social.send_friend_request(a, b.email)
    {:ok, _} = Social.respond_to_request(b, f.id, "accept")
    :ok
  end

  defp viewer(user, build), do: %{"caller_id" => user.id, "build_id" => build.id}

  # ── the default ────────────────────────────────────────────────────────────

  describe "the default" do
    test "a new account starts on friends, not on everyone" do
      assert account().contact_visibility == "friends"
    end
  end

  # ── the event surface that was handing it out ──────────────────────────────

  describe "reading a member's contact on an event" do
    test "a stranger on the same event is refused" do
      host = account()
      guest = account()
      build = host |> event() |> both_on(guest)

      assert {:refused, "contact_private"} =
               MemberProfile.resolve_contact(viewer(host, build), guest.id)
    end

    # THE PAIR. Refusing everybody would pass the test above and break the
    # feature: a friend is exactly who the default means to let through.
    test "a friend on the same event is not" do
      host = account()
      guest = account()
      build = host |> event() |> both_on(guest)
      :ok = befriend(host, guest)

      assert {:ok, %{"email" => email}} =
               MemberProfile.resolve_contact(viewer(host, build), guest.id)

      assert email == guest.email
    end

    test "everyone means everyone on the event" do
      host = account()
      guest = account("everyone")
      build = host |> event() |> both_on(guest)

      assert {:ok, %{"email" => email}} =
               MemberProfile.resolve_contact(viewer(host, build), guest.id)

      assert email == guest.email
    end

    # AND NOBODY MEANS NOBODY, friend or not — otherwise the strictest setting
    # would be weaker than the middle one for the people closest to you.
    test "nobody withholds it even from a friend" do
      host = account()
      guest = account("nobody")
      build = host |> event() |> both_on(guest)
      :ok = befriend(host, guest)

      assert {:refused, "contact_private"} =
               MemberProfile.resolve_contact(viewer(host, build), guest.id)
    end

    test "and the deep-link builder gets nothing when it is refused" do
      host = account()
      guest = account("nobody")
      build = host |> event() |> both_on(guest)

      assert %{} == MemberProfile.contact_target(viewer(host, build), guest.id)
    end
  end

  # ── the half that must NOT change ──────────────────────────────────────────

  describe "a link guest is not governed by the setting" do
    test "their address is the host's, as it always was" do
      host = account()
      build = event(host)
      token = "guest:cv-#{uniq()}"

      {:ok, p} =
        Participants.upsert(build.id, token, %{
          "name" => "Sam",
          "email" => "sam-#{uniq()}@example.com"
        })

      # They typed it into this event's own form to take part in it. The host
      # has it, and no account-holder setting reaches across to hide it.
      case MemberProfile.resolve_contact(viewer(host, build), p.token) do
        {:ok, channels} ->
          assert channels["email"] == p.email

        {:refused, reason} ->
          refute reason == "contact_private",
                 "the account setting must never govern a link guest"
      end
    end
  end

  # ── the setting is about DISCLOSURE, never about reach ─────────────────────

  describe "privacy is not silence" do
    test "the address is still on the account for Mimi to write to" do
      quiet = account("nobody")

      assert Repo.get(Autogenesis.Accounts.User, quiet.id).email == quiet.email
    end
  end
end
