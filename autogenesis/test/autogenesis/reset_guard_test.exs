defmodule Autogenesis.ResetGuardTest do
  @moduledoc """
  "Start it over" is destructive, and after the event it is destructive of
  things that are not only the host's — the photos, the chat, and who was
  there.

  Before the event it stays exactly what SKELETON §7 built it for: the link is
  already out and the host needs a clean page. Afterwards it refuses and
  points at "Run it again", which gives them a fresh copy with this one left
  as it was. Nothing is destroyed by refusing, which is the asymmetry that
  decides it.

  Also pinned here: clear_people actually removes the guest list. It never did
  — it filtered on a column the Participant schema did not have until the
  identity work added it, and the rescue swallowed the failure, so every reset
  reported an emptied guest list and left it standing.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{Participants, Repo, Reuse, Sandbox}
  alias Autogenesis.BuildMessages.Message

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "reset-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    %{owner: owner}
  end

  defp event(owner, date) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "taco night",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Taco Night"
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", date)
    Sandbox.get_build!(build.id)
  end

  defp guest(build, name) do
    {:ok, p} = Participants.upsert(build.id, "guest:" <> Ecto.UUID.generate(), %{"name" => name})
    p
  end

  describe "after the event" do
    test "it refuses, and says what would have gone", %{owner: owner} do
      build = event(owner, "2026-01-10")
      guest(build, "Sam")
      Repo.insert!(%Message{build_id: build.id, user_id: owner.id, body: "on my way"})

      assert {:error, {:has_history, counts}} = Reuse.reset(build, owner.id)
      assert counts.guests == 1
      assert counts.messages == 1

      # …and it really did not touch anything.
      assert Participants.list(build.id) != []
      assert Repo.aggregate(from(m in Message, where: m.build_id == ^build.id), :count) == 1
    end

    test "an event nobody touched is still the host's to clear", %{owner: owner} do
      build = event(owner, "2026-01-10")

      assert {:ok, _} = Reuse.reset(build, owner.id)
    end
  end

  describe "before the event" do
    test "the link is already out and the host needs a clean page — unchanged", %{owner: owner} do
      build = event(owner, "2099-01-10")
      guest(build, "Sam")

      assert {:ok, _} = Reuse.reset(build, owner.id)
      # THE REGRESSION THIS FIXES: the guest list is actually empty now.
      assert Participants.list(build.id) == []
    end
  end

  describe "what it would destroy" do
    test "counts guests and messages", %{owner: owner} do
      build = event(owner, "2099-01-10")
      guest(build, "Sam")
      guest(build, "Jo")
      Repo.insert!(%Message{build_id: build.id, user_id: owner.id, body: "hi"})

      h = Reuse.history(build)
      assert h.guests == 2
      assert h.messages == 1
      # No memories pointer on this page, so nothing to count and no crash.
      assert h.photos == 0
    end

    test "a fresh event has nothing on it", %{owner: owner} do
      assert Reuse.history(event(owner, "2099-01-10")) == %{photos: 0, messages: 0, guests: 0}
    end
  end
end
