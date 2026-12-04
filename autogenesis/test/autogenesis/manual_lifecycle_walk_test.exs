defmodule Autogenesis.ManualLifecycleWalkTest do
  @moduledoc """
  The manual-lifecycle walk (Oct 9 2026, MANUAL-LIFECYCLE-AUDIT-2026-10-09):
  the server's half of what it found.

    * F03 – a guest let in off a page's own waitlist stayed in its Waitlist
      block, at their old place, until a reload: the row went from the
      collection and not from the page state the block reads.
    * F04 – a guest who answered as "Priya" on the link and made an account
      to sign the guestbook signed as "Mimi user", and went on the guest list
      as it: the device's merge brought everything but the name.
  """
  use ExUnit.Case

  alias Autogenesis.{Accounts, Identity, Participants, Repo, Rsvps, Sandbox}
  alias Autogenesis.Builds.StateServer

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp unique(prefix), do: "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"

  defp user(prefix) do
    {:ok, user} = Accounts.register_user(%{email: unique(prefix)})
    user
  end

  defp event(owner, ast) do
    {:ok, build} =
      Sandbox.create_build(%{prompt: "flower workshop", raw_code: Jason.encode!(ast), owner_id: owner.id, title: "Petal & Stem"})

    build
  end

  defp page(rsvp) do
    %{
      "initial_screen" => "home",
      "state" => %{"waitlist" => []},
      "screens" => %{"home" => %{"type" => "Page", "children" => [rsvp, %{"type" => "Waitlist", "collection" => "waitlist"}]}}
    }
  end

  defp stored(build_id), do: elem(StateServer.update_on(build_id, "internal", fn s -> {s, s} end), 1)

  describe "F03 – a promoted guest leaves the page's waitlist at once" do
    test "the page's own line: the mirror the block reads drops them, and every open page hears it" do
      ast = page(%{"type" => "Rsvp", "waitlist" => "waitlist"})
      b = event(user("host"), ast)
      key = "guest:" <> Ecto.UUID.generate()

      Autogenesis.Collections.insert(b.id, "waitlist", %{"id" => "w1", "name" => "Maya", "customer_token" => key})
      Autogenesis.Collections.insert(b.id, "waitlist", %{"id" => "w2", "name" => "Theo", "customer_token" => "guest:other"})
      {:ok, _} = StateServer.update_on(b.id, "internal", fn _ -> s = %{"waitlist" => Rsvps.waitlist_rows(b.id, "waitlist")}; {s, s} end)
      assert length(stored(b.id)["waitlist"]) == 2

      Phoenix.PubSub.subscribe(Autogenesis.PubSub, "build_#{b.id}")

      assert Rsvps.leave_waitlist(b.id, ast, key)

      assert [%{"name" => "Theo"}] = Rsvps.waitlist_rows(b.id, "waitlist")
      assert [%{"name" => "Theo"}] = stored(b.id)["waitlist"]
      assert_receive {:app_state_changed, "internal", %{"waitlist" => [%{"name" => "Theo"}]}}
    end

    test "the platform's own line is never page state" do
      ast = page(%{"type" => "Rsvp"})
      b = event(user("host"), ast)
      key = "guest:" <> Ecto.UUID.generate()
      coll = Rsvps.platform_waitlist()
      assert Rsvps.waitlist_collection(ast) == coll

      Autogenesis.Collections.insert(b.id, coll, %{"id" => "w1", "name" => "Maya", "customer_token" => key})

      assert Rsvps.leave_waitlist(b.id, ast, key)
      assert Rsvps.waitlist_rows(b.id, coll) == []
      refute Map.has_key?(stored(b.id), coll)
    end
  end

  describe "F04 – the device's merge brings the name the guest gave" do
    test "a nameless account takes the name they gave the event on its link" do
      b = event(user("host"), page(%{"type" => "Rsvp"}))
      g = "guest:" <> Ecto.UUID.generate()
      {:ok, _} = Participants.upsert(b.id, g, %{"name" => "Priya"})

      joiner = user("priya")
      assert {:ok, _} = Identity.absorb(joiner.id, g)

      assert Accounts.User.signature_name(Accounts.get_user(joiner.id)) == "Priya"
    end

    test "an account with a name keeps its own" do
      b = event(user("host"), page(%{"type" => "Rsvp"}))
      g = "guest:" <> Ecto.UUID.generate()
      {:ok, _} = Participants.upsert(b.id, g, %{"name" => "Priya"})

      {:ok, joiner} = Accounts.update_profile(user("priya"), %{"signature_name" => "P. Shah"})
      assert {:ok, _} = Identity.absorb(joiner.id, g)

      assert Accounts.User.signature_name(Accounts.get_user(joiner.id)) == "P. Shah"
    end

    test "a name the host typed on an invitation stays the host's" do
      b = event(user("host"), page(%{"type" => "Rsvp"}))
      maria = user("maria")
      g = "guest:" <> Ecto.UUID.generate()
      # An invitation opened on this device: the row is the host's, by name.
      {:ok, p} = Participants.upsert(b.id, g, %{"name" => "Maria – bar manager"})
      p |> Ecto.Changeset.change(source: "invite") |> Repo.update!()

      assert {:ok, _} = Identity.absorb(maria.id, g)

      assert Accounts.get_user(maria.id).signature_name in [nil, ""]
    end

    test "a socket that joined before the merge signs with the name the merge gave" do
      joiner = user("priya")
      socket = %Phoenix.Socket{assigns: %{user_id: joiner.id, caller_name: Accounts.User.fallback_name()}}
      assert AutogenesisWeb.BuildChannel.Access.current_caller_name(socket) == Accounts.User.signature_name(joiner)

      {:ok, _} = Accounts.update_profile(joiner, %{"signature_name" => "Priya"})
      assert AutogenesisWeb.BuildChannel.Access.current_caller_name(socket) == "Priya"

      guest = %Phoenix.Socket{assigns: %{guest_id: "guest:x", caller_name: "Sam"}}
      assert AutogenesisWeb.BuildChannel.Access.current_caller_name(guest) == "Sam"
    end
  end
end
