defmodule Autogenesis.EventMutesTest do
  @moduledoc """
  ALERTS-PLAN §3.1 — turning ONE event down.

  End to end against the database, on ArchiveActivityTest's reasoning: a
  delivery row is what actually reaches somebody, so that is what is asserted
  rather than an internal call. Three things are pinned and the third is the
  one that matters — a mute must never be able to hide a cancellation.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{ActionExecutor, EventMutes, Repo, Sandbox}
  alias Autogenesis.Notifications.Delivery

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {}}"

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
    :ok
  end

  defp account(prefix) do
    {:ok, user} =
      Autogenesis.Accounts.register_user(%{
        email: "#{prefix}-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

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

    Sandbox.get_build!(build.id)
  end

  defp blast(build, message, opts \\ []) do
    action =
      %{"type" => "notify_all", "message" => message}
      |> then(fn a -> if opts[:critical], do: Map.put(a, "critical", true), else: a end)
      |> then(fn a -> if opts[:except], do: Map.put(a, "except_keys", opts[:except]), else: a end)
      |> then(fn a -> if opts[:only], do: Map.put(a, "only_keys", opts[:only]), else: a end)

    ActionExecutor.execute(action, %{}, %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "test"
    })
  end

  defp reached(build), do: Repo.all(from(d in Delivery, where: d.build_id == ^build.id, select: d.user_id))

  describe "a muted event" do
    test "stops the ordinary chatter, and never stops a change of plan" do
      owner = account("owner")
      guest = account("guest")
      other = account("other")
      build = event(owner)
      Sandbox.add_member(build, guest.id, "invite")
      Sandbox.add_member(build, other.id, "invite")

      {:ok, true} = EventMutes.set(build.id, Integer.to_string(guest.id), true)

      blast(build, "bring a dish")
      # The POSITIVE CONTROL sits beside the assertion on purpose: without it a
      # blast that reached nobody at all would pass this test.
      assert other.id in reached(build)
      refute guest.id in reached(build)

      # THE ONE THING A MUTE MUST NOT BE ABLE TO DO. `Announce` marks a change
      # of plan, a cancellation and a restoration `critical` and nothing else
      # does — an unsubscribe was never consent to be left standing outside a
      # cancelled event, and a mute is the same fact wearing a different name.
      blast(build, "it has moved to Sunday", critical: true)
      assert guest.id in reached(build)
    end

    test "un-muting brings the chatter back" do
      owner = account("owner")
      guest = account("guest")
      build = event(owner)
      Sandbox.add_member(build, guest.id, "invite")

      {:ok, true} = EventMutes.set(build.id, Integer.to_string(guest.id), true)
      {:ok, false} = EventMutes.set(build.id, Integer.to_string(guest.id), false)

      blast(build, "bring a dish")
      assert guest.id in reached(build)
    end

    test "muting twice is muted, not an error" do
      owner = account("owner")
      build = event(owner)

      assert {:ok, true} = EventMutes.set(build.id, "999", true)
      assert {:ok, true} = EventMutes.set(build.id, "999", true)
      assert EventMutes.muted?(build.id, "999")
      assert MapSet.member?(EventMutes.keys(build.id), "999")
    end
  end

  describe "the named audience (ALERTS-PLAN §3.2)" do
    test "only_keys narrows the send, and except_keys routes around it" do
      owner = account("owner")
      guest = account("guest")
      other = account("other")
      build = event(owner)
      Sandbox.add_member(build, guest.id, "invite")
      Sandbox.add_member(build, other.id, "invite")

      blast(build, "just you", only: [Integer.to_string(guest.id)])
      assert reached(build) == [guest.id]

      # This is the pair the personalised day-before line rests on: everybody
      # hears it once, and the people it is about hear a different version.
      blast(build, "everyone but you", except: [Integer.to_string(guest.id)])
      assert other.id in reached(build)
      assert Enum.count(reached(build), &(&1 == guest.id)) == 1
    end
  end
end
