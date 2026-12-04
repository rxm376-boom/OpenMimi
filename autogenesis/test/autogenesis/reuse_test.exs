defmodule Autogenesis.ReuseTest do
  @moduledoc """
  SKELETON §7: run it again, and start it over.

  The line these tests hold is what carries and what does not. A second run
  wants the page and the tuned facts about the OCCASION; it must not inherit
  anything that is a record of the last run — and the date least of all,
  because a stale date is the one field that makes a reused page look broken.
  """
  use ExUnit.Case

  alias Autogenesis.{Repo, Reuse, Sandbox}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},) <>
         ~s("state":{"dishes":[]},"schemas":{"dishes":{"fields":{"dish":"text","name":"text"}}},) <>
         ~s("actions":{"bring":{"type":"collection_insert","collection":"dishes","value_source":{"dish":"x"}}}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "reuse-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "friendsgiving potluck",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Friendsgiving",
        icon: "🦃"
      })

    Sandbox.set_lifecycle(build.id, "dated", "2026-11-26")

    Sandbox.set_event_details(build.id, %{
      "location" => %{"name" => "Sam's place", "address" => "12 Rye Lane"},
      "capacity" => 20,
      "setting" => "indoor",
      "archetype" => "gathering",
      "outcome_kind" => "headcount",
      "outcome_target" => "18",
      "rsvp_deadline" => "2026-11-20"
    })

    %{build: Sandbox.get_build!(build.id), owner: owner}
  end

  describe "fork/3 — run it again" do
    test "carries the page, the title and the tuned occasion facts", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id)

      refute new.id == build.id
      assert new.raw_code == build.raw_code
      assert new.title == "Friendsgiving"
      assert new.icon == "🦃"
      assert new.owner_id == owner.id
      assert new.location["name"] == "Sam's place"
      assert new.capacity == 20
      assert new.setting == "indoor"
      assert new.archetype == "gathering"
      assert new.outcome_kind == "headcount"
      assert new.outcome_target == "18"
    end

    test "keeps the time SHAPE and drops last run's date", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id)
      assert new.lifecycle == "dated"
      assert new.lifecycle_param == nil
    end

    test "a series keeps its cadence, because the cadence IS the shape", %{build: build, owner: owner} do
      Sandbox.set_lifecycle(build.id, "recurring", "weekly:thu")
      {:ok, new} = build.id |> Sandbox.get_build!() |> Reuse.fork(owner.id)
      assert new.lifecycle == "recurring"
      assert new.lifecycle_param == "weekly:thu"
    end

    test "drops last run's clock", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id)
      assert new.rsvp_deadline == nil
      refute new.rsvp_closed
    end

    test "starts with no rows and no answers", %{build: build, owner: owner} do
      assert :ok = Autogenesis.Collections.insert(build.id, "dishes", %{"id" => "d1", "dish" => "Lasagne", "name" => "Ana"})
      {:ok, new} = Reuse.fork(build, owner.id)

      assert Autogenesis.Collections.list(new.id, "dishes") == []
      assert Autogenesis.Collections.list(build.id, "dishes") != [], "the original must survive untouched"
    end

    test "the owner is a member of their own new event", %{build: build, owner: owner} do
      {:ok, new} = Reuse.fork(build, owner.id)
      assert Autogenesis.Sandbox.get_build!(new.id).owner_id == owner.id
    end
  end

  describe "reset/2 — start this one over" do
    test "clears the rows but keeps the page and the details", %{build: build, owner: owner} do
      assert :ok = Autogenesis.Collections.insert(build.id, "dishes", %{"id" => "d1", "dish" => "Lasagne", "name" => "Ana"})
      Sandbox.Store.put(build.id, "app_state", %{"dishes" => [%{"dish" => "Lasagne"}]})

      {:ok, cleared} = Reuse.reset(build, owner.id)

      assert cleared.id == build.id
      assert cleared.raw_code == build.raw_code
      assert cleared.location["name"] == "Sam's place"
      assert Autogenesis.Collections.list(build.id, "dishes") == []
      assert Sandbox.Store.get_raw(build.id, "app_state", nil) in [nil, %{}]
    end

    test "is safe to run twice", %{build: build, owner: owner} do
      assert {:ok, _} = Reuse.reset(build, owner.id)
      assert {:ok, _} = Reuse.reset(build, owner.id)
    end
  end
end
