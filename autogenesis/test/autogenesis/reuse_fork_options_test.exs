defmodule Autogenesis.ReuseForkOptionsTest do
  @moduledoc """
  RUN-IT-AGAIN: who comes along, where the copy came from, and a different
  time shape.

  The line these hold: carried people are INVITED (a pending invite they can
  accept or ignore), never made members; the host and anyone who left are
  never carried; the source link is set; a lifecycle override goes through
  the normal validation and a bad one makes nothing at all.
  """
  use ExUnit.Case

  import Ecto.Query

  alias Autogenesis.{Repo, Reuse, Rsvps, Sandbox}
  alias Autogenesis.Sandbox.{Build, Invite}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    owner = user!("owner")
    came_going = user!("going")
    came_maybe = user!("maybe")
    said_no = user!("no")
    left = user!("left")

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "supper club",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Supper club",
        icon: "🍝"
      })

    # Long past, so "came" is a thing this event can answer.
    Sandbox.set_lifecycle(build.id, "dated", "2020-01-01")
    build = Sandbox.get_build!(build.id)

    for u <- [came_going, came_maybe, said_no], do: Sandbox.add_member(build, u.id, "invite")

    {:ok, _} = Rsvps.set(build.id, to_string(owner.id), %{"status" => "going"})
    {:ok, _} = Rsvps.set(build.id, to_string(came_going.id), %{"status" => "going"})
    {:ok, _} = Rsvps.set(build.id, to_string(came_maybe.id), %{"status" => "maybe"})
    {:ok, _} = Rsvps.set(build.id, to_string(said_no.id), %{"status" => "no"})
    # Answered going and is no longer on the event.
    {:ok, _} = Rsvps.set(build.id, to_string(left.id), %{"status" => "going"})

    %{
      build: Sandbox.get_build!(build.id),
      owner: owner,
      going: came_going,
      maybe: came_maybe,
      no: said_no,
      left: left
    }
  end

  defp user!(tag) do
    {:ok, u} =
      Autogenesis.Accounts.register_user(%{
        email: "fork-#{tag}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp invite_for(build_id, user_id), do: Repo.get_by(Invite, build_id: build_id, receiver_id: user_id)

  describe "people_options/1" do
    test "counts each answer without the host or anyone who left", %{build: build} do
      opts = Reuse.people_options(build)

      assert opts["came"]["count"] == 2, "going + maybe, minus the host and the leaver"
      assert opts["came"]["available"] == true
      assert opts["yes"]["count"] == 1, "only the going answer still on the event"
      assert opts["none"]["count"] == 0
      assert is_binary(opts["came"]["rule"]) and opts["came"]["rule"] != ""
    end

    test "nobody has come to an event that has not happened", %{build: build} do
      Sandbox.set_lifecycle(build.id, "dated", "2099-01-01")
      opts = build.id |> Sandbox.get_build!() |> Reuse.people_options()

      assert opts["came"]["count"] == 0
      assert opts["came"]["available"] == false
      assert opts["yes"]["count"] == 1
    end
  end

  describe "fork_with/3 — who comes along" do
    test "\"came\" INVITES them, and makes nobody a member", %{build: build, owner: owner} = ctx do
      # NOBODY IS ASKED TO A COPY WITH NO DAY (walk, Journeys 14–15): the
      # invitations wait for its date, and go the moment it has one.
      assert {:ok, new, %{invited: 0, waiting: 2}} = Reuse.fork_with(build, owner.id, %{"people" => "came"})
      refute invite_for(new.id, ctx.going.id)
      assert Reuse.held_invites(new.id) == 2

      {:ok, _} = Sandbox.set_lifecycle(new.id, "dated", Date.utc_today() |> Date.add(30) |> Date.to_iso8601())
      assert Reuse.held_invites(new.id) == 0

      for u <- [ctx.going, ctx.maybe] do
        assert %Invite{status: "pending", sender_id: sid} = invite_for(new.id, u.id)
        assert sid == owner.id
        refute Sandbox.collaborator?(new.id, u.id), "an invitation, not a membership"
      end

      refute invite_for(new.id, ctx.no.id)
      refute invite_for(new.id, ctx.left.id), "somebody who left is not carried"
      assert Rsvps.list(new.id) == [], "no answer carries either"
    end

    test "\"yes\" invites only the going answers", %{build: build, owner: owner} = ctx do
      # A copy given its new day as it is made invites at once.
      day = Date.utc_today() |> Date.add(30) |> Date.to_iso8601()
      assert {:ok, new, %{invited: 1}} = Reuse.fork_with(build, owner.id, %{people: "yes", lifecycle: "dated", lifecycle_param: day})
      assert invite_for(new.id, ctx.going.id)
      refute invite_for(new.id, ctx.maybe.id)
    end

    test "\"none\" — and the default — invite nobody", %{build: build, owner: owner} do
      assert {:ok, a, %{invited: 0}} = Reuse.fork_with(build, owner.id, %{"people" => "none"})
      assert {:ok, b} = Reuse.fork(build, owner.id)

      for id <- [a.id, b.id] do
        assert Repo.aggregate(from(i in Invite, where: i.build_id == ^id), :count) == 0
      end
    end

    test "an unknown answer makes nothing", %{build: build, owner: owner} do
      before = Repo.aggregate(Build, :count)
      assert {:error, msg} = Reuse.fork_with(build, owner.id, %{"people" => "everyone"})
      assert is_binary(msg)
      assert Repo.aggregate(Build, :count) == before
    end
  end

  describe "the desk's door" do
    test "the confirm asks who comes along", _ctx do
      assert Autogenesis.Manager.confirm("reuse_fork")["choose_people"] == true
    end

    test "reuse_fork takes the same options as fork_event", %{build: build} = ctx do
      assert {:ok, summary} = Autogenesis.Manager.run(build, "reuse_fork", %{"people" => "yes"})
      assert summary =~ "1 person is invited when you set the date"

      [copy] = Repo.all(from(b in Build, where: b.forked_from_id == ^build.id))
      {:ok, _} = Sandbox.set_lifecycle(copy.id, "dated", Date.utc_today() |> Date.add(30) |> Date.to_iso8601())
      assert invite_for(copy.id, ctx.going.id)
      refute Sandbox.collaborator?(copy.id, ctx.going.id)
    end
  end

  # THE WORDS THE HOST WROTE COME ALONG (walk, Journey 15): the restaurant's
  # copy came back with the template's words, because a host's words live in
  # the event's state and the copy started from the seed.
  describe "the host's words" do
    @words ~s({"initial_screen":"home","state":{"pitch":"Seed words","plan":[{"id":"r1","title":"Doors","at":"2020-01-01T19:00:00"}],"votes":[]},"agenda":{"source":"plan"},"actions":{},"screens":{"home":{"type":"Page","children":[{"type":"EditInline","value":"$state.pitch","action_id":"edit_pitch"},{"type":"Agenda","data_source":"$state.plan"}]}}})

    test "the copy keeps what the host wrote and none of what guests did", %{owner: owner} do
      {:ok, src} = Sandbox.create_build(%{prompt: "p", raw_code: @words, owner_id: owner.id, title: "Mezcal night"})
      Sandbox.Store.put(src.id, "app_state", %{
        "pitch" => "Our hearth is lit.",
        "plan" => [%{"id" => "r1", "title" => "Doors open, first pour", "at" => "2020-01-01T19:00:00"}],
        "_c3" => "From the fire",
        "votes" => ["Sam"]
      })

      {:ok, copy} = Reuse.fork(src, owner.id)
      state = Sandbox.Store.get_raw(copy.id, "app_state", %{})
      assert state["pitch"] == "Our hearth is lit."
      assert [%{"title" => "Doors open, first pour"}] = state["plan"]
      assert state["_c3"] == "From the fire"
      refute state["votes"] == ["Sam"], "what guests did starts fresh"
    end
  end

  describe "the source link" do
    test "the copy remembers what it was a copy of", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id)
      assert new.forked_from_id == build.id
      assert Sandbox.get_build!(build.id).forked_from_id == nil
    end

    test "deleting the source leaves the copy, unlinked", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id)
      Repo.delete_all(from(b in Build, where: b.id == ^build.id))
      assert Sandbox.get_build!(new.id).forked_from_id == nil
    end

    test "the build summary serves it", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id)
      assert AutogenesisWeb.ChannelSerializers.build_summary(new, "owner")["forked_from_id"] == build.id
    end
  end

  describe "a different time shape" do
    test "again, but we don't know when yet", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id, %{"lifecycle" => "tbd", "lifecycle_param" => "dated"})
      assert new.lifecycle == "tbd"
      assert new.lifecycle_param == "dated"
    end

    test "a one-off after its day, on a new date", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id, %{"lifecycle" => "dated", "lifecycle_param" => "2099-03-01"})
      assert new.lifecycle == "dated"
      assert new.lifecycle_param == "2099-03-01"
    end

    # `ongoing` was the fourth row here and AFTER-PLAN retired the shape. What
    # stands in its place is the assertion that matters more: a fork asked for
    # a retired shape is refused rather than quietly written, which is the
    # same answer the next retirement should get.
    test "a retired shape is refused, not written", %{build: build, owner: owner} do
      assert {:error, _} = Reuse.fork(build, owner.id, %{lifecycle: "ongoing"})
    end

    test "a shape the platform refuses makes nothing", %{build: build, owner: owner} do
      before = Repo.aggregate(Build, :count)

      assert {:error, _} = Reuse.fork(build, owner.id, %{"lifecycle" => "sometimes"})
      assert {:error, _} = Reuse.fork(build, owner.id, %{"lifecycle" => "recurring", "lifecycle_param" => "whenever"})

      assert Repo.aggregate(Build, :count) == before
    end

    test "no override keeps today's rule — the shape, not the date", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id, %{})
      assert new.lifecycle == "dated"
      assert new.lifecycle_param == nil
    end
  end
end
