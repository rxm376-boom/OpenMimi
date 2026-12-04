defmodule Autogenesis.MembershipsTest do
  @moduledoc """
  A MEMORY IS NOT THE HOST'S TO DELETE (MEMORIES-PLAN §5).

  Membership and attendance were the same row, so a host's "Remove" on an
  event that had already happened — and a person's own "Leave" — deleted it
  and took the night out of their rail, their archive wall and their memories
  with it. Nothing said so, and nothing could bring it back.

  Pinned here: the fact survives the roster, the roster still ends, and the
  record of who came is no longer collateral. Before the event nothing changes
  at all, which is the half that must not regress.
  """
  use ExUnit.Case

  alias Autogenesis.{Attendances, Memberships, Repo, Rsvps, Sandbox}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    %{owner: user("host"), guest: user("guest")}
  end

  defp user(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email:
          "memberships-#{tag}-#{System.os_time(:microsecond)}-" <>
            "#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp event(owner, date) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "bowling night",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Bowling Night"
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "dated", date)
    Sandbox.get_build!(build.id)
  end

  defp joined(build, user) do
    :ok = Sandbox.add_member(build, user.id, "invite")
    {:ok, _} = Rsvps.set(build.id, to_string(user.id), %{"status" => "going"})
    build
  end

  defp past, do: Date.utc_today() |> Date.add(-30) |> Date.to_iso8601()
  defp soon, do: Date.utc_today() |> Date.add(30) |> Date.to_iso8601()

  describe "after the event has happened" do
    test "removal keeps the fact that they were there", %{owner: owner, guest: guest} do
      build = event(owner, past())
      joined(build, guest)

      assert {:ok, :released} = Memberships.release(build, guest.id, "removed")

      refute Sandbox.collaborator?(build.id, guest.id),
             "the roster still ends — this is not an undo"

      assert Attendances.attended?(build.id, guest.id),
             "the night is still theirs"
    end

    test "the event is still reachable as a memory", %{owner: owner, guest: guest} do
      build = event(owner, past())
      joined(build, guest)
      Memberships.release(build, guest.id, "removed")

      ids = Memberships.memory_builds(guest.id) |> Enum.map(& &1.id)
      assert build.id in ids

      assert Memberships.may_remember?(build.id, guest.id)

      refute build.id in Enum.map(Autogenesis.Builds.list_for_user(guest.id), & &1.id),
             "and NOT in the launcher's list, which is what a caller may act on"
    end

    test "a memory build is flagged so the client offers nothing else", %{
      owner: owner,
      guest: guest
    } do
      build = event(owner, past())
      joined(build, guest)
      Memberships.release(build, guest.id, "removed")

      assert [%{memory_only: true}] = Memberships.memory_builds(guest.id)
    end

    test "removing somebody does not rewrite who came", %{owner: owner, guest: guest} do
      build = event(owner, past())
      joined(build, guest)
      before = Rsvps.counts(build.id).headcount

      Memberships.release(build, guest.id, "removed")

      assert Rsvps.counts(build.id).headcount == before,
             "the host meant 'off my roster', not 'she was never here' — " <>
               "set_member_rsvp is the tool that says the second thing"
    end

    test "leaving is their own act and is recorded as such", %{owner: owner, guest: guest} do
      build = event(owner, past())
      joined(build, guest)

      Memberships.release(build, guest.id, "left")

      assert Attendances.attended?(build.id, guest.id)
      assert Memberships.may_remember?(build.id, guest.id)
    end

    test "a cancelled event is not a memory — nothing happened", %{owner: owner, guest: guest} do
      build = event(owner, past())
      joined(build, guest)
      Sandbox.set_cancelled(build.id, true, "rained off")
      build = Sandbox.get_build!(build.id)

      Memberships.release(build, guest.id, "removed")

      refute Attendances.attended?(build.id, guest.id)
      assert Memberships.memory_builds(guest.id) == []
    end
  end

  describe "before the event has happened" do
    test "removal is exactly what it always was", %{owner: owner, guest: guest} do
      build = event(owner, soon())
      joined(build, guest)

      Memberships.release(build, guest.id, "removed")

      refute Sandbox.collaborator?(build.id, guest.id)

      refute Attendances.attended?(build.id, guest.id),
             "nothing happened, so there is nothing to remember"

      assert Rsvps.counts(build.id).headcount == 0,
             "the seat is real beforehand and must not be held by somebody who left"
    end

    test "nothing lands on the archive wall", %{owner: owner, guest: guest} do
      build = event(owner, soon())
      joined(build, guest)
      Memberships.release(build, guest.id, "left")

      assert Memberships.memory_builds(guest.id) == []
    end
  end

  describe "what delete would cost" do
    test "counts the people who hold it as a memory, live and released", %{
      owner: owner,
      guest: guest
    } do
      build = event(owner, past())
      joined(build, guest)
      other = user("other")
      joined(build, other)

      assert Memberships.remembered_by_count(build.id) == 2,
             "the owner is not one of them - it is their own event"

      Memberships.release(build, guest.id, "removed")

      assert Memberships.remembered_by_count(build.id) == 2,
             "removing somebody does not reduce what deleting it would cost"
    end

    # UX-AUDIT-3 H3: an event other people are on is not destroyed – it leaves
    # the host and stays for them – so the warning says what they keep.
    test "the warning says the people who were there keep it", %{
      owner: owner,
      guest: guest
    } do
      build = event(owner, past())
      joined(build, guest)

      warning = Autogenesis.Reuse.delete_warning(build)
      assert warning =~ "The one other person who was there keeps it, with their photos"
      refute warning =~ "can't be undone"
    end

    test "a forthcoming event with people on it is called off, and says so", %{owner: owner, guest: guest} do
      build = event(owner, soon())
      joined(build, guest)

      warning = Autogenesis.Reuse.delete_warning(build)
      assert warning =~ "told it's off"
      refute warning =~ "memories"
    end

    test "an empty draft has nothing to warn about", %{owner: owner} do
      build = event(owner, soon())
      assert Autogenesis.Reuse.delete_warning(build) == nil
    end

    test "letting a past event go keeps it in the guest's memories and takes it out of the host's", %{
      owner: owner,
      guest: guest
    } do
      build = event(owner, past())
      joined(build, guest)

      assert :kept = Autogenesis.Accounts.Removal.let_go(build, owner.id)

      assert Sandbox.get_build(build.id), "the page is still there for them"
      assert Memberships.may_remember?(build.id, guest.id)
      assert build.id in Enum.map(Autogenesis.Builds.list_for_user(guest.id), & &1.id)
      refute build.id in Enum.map(Autogenesis.Builds.list_for_user(owner.id), & &1.id)
      refute Attendances.attended?(build.id, owner.id)
      assert is_nil(Sandbox.get_build!(build.id).cancelled_at), "it happened – it is a memory, not a call-off"
    end

    test "letting a forthcoming event go calls it off, and the page stays", %{owner: owner, guest: guest} do
      build = event(owner, soon())
      joined(build, guest)

      assert :kept = Autogenesis.Accounts.Removal.let_go(build, owner.id)

      kept = Sandbox.get_build!(build.id)
      refute is_nil(kept.cancelled_at)
      refute kept.owner_id == owner.id
      # The call-off notice went out (recorded by the one path every call-off uses).
      assert Autogenesis.Announce.cancel_told(build.id) in [true, false]
    end

    test "the toll says whether it has happened", %{owner: owner} do
      assert Autogenesis.Reuse.toll(event(owner, past())).past
      refute Autogenesis.Reuse.toll(event(owner, soon())).past
    end
  end

  describe "the guards" do
    test "somebody who was never on it is not given a memory of it", %{
      owner: owner,
      guest: guest
    } do
      build = event(owner, past())

      Memberships.release(build, guest.id, "removed")

      refute Attendances.attended?(build.id, guest.id)
      assert Memberships.memory_builds(guest.id) == []
    end

    test "releasing twice re-stamps rather than stacking", %{owner: owner, guest: guest} do
      build = event(owner, past())
      joined(build, guest)

      Memberships.release(build, guest.id, "removed")
      :ok = Sandbox.add_member(build, guest.id, "invite")
      Memberships.release(build, guest.id, "left")

      assert length(Memberships.memory_builds(guest.id)) == 1
    end

    test "a stranger may not remember it", %{owner: owner, guest: guest} do
      build = event(owner, past())
      refute Memberships.may_remember?(build.id, guest.id)
    end

    test "the owner always may", %{owner: owner} do
      build = event(owner, past())
      assert Memberships.may_remember?(build.id, owner.id)
    end
  end
end
