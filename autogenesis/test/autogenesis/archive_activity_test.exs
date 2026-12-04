defmodule Autogenesis.ArchiveActivityTest do
  @moduledoc """
  SOMEBODY ADDED SOMETHING TO THE ARCHIVE — the one notification that comes
  from an event after it is over, and the only reason to open one.

  End to end against the database: a delivery row per person is what actually
  reaches somebody, so that is what is asserted rather than an internal call.

  The gates are the point. This reaches GUESTS without a tap, so each way of
  it staying quiet is pinned separately — the countdown switched off, the
  event called off, and the event not being over yet.
  """
  use ExUnit.Case

  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{ArchiveActivity, Repo, Rsvps, Sandbox}
  alias Autogenesis.Notifications.Delivery

  @ast "{\"initial_screen\": \"home\", \"screens\": {\"home\": {\"type\": \"Page\", \"children\": []}}, \"state\": {\"photos\": []}, \"schemas\": {\"photos\": {\"fields\": {\"image_url\": \"text\"}}}, \"memories\": {\"source\": \"photos\", \"media\": \"image_url\"}}"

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

  defp photos(build, n) do
    rows = for i <- 1..n, do: %{"id" => "p#{i}", "image_url" => "https://x/#{i}.jpg"}
    Sandbox.Store.put_quiet(build.id, "app_state", %{"photos" => rows})
    :ok
  end

  defp told(build), do: Repo.all(from(d in Delivery, where: d.build_id == ^build.id))

  describe "after the event" do
    test "everyone who was there hears that photos arrived, once", %{} do
      owner = account("owner")
      guest = account("guest")
      build = event(owner, "2026-01-10")
      {:ok, _} = Rsvps.set(build.id, Integer.to_string(guest.id), %{"status" => "going"})
      photos(build, 3)

      assert {:ok, 2} = ArchiveActivity.sweep(build.id)

      deliveries = told(build)
      assert Enum.map(deliveries, & &1.user_id) |> Enum.sort() == Enum.sort([owner.id, guest.id])
      assert hd(deliveries).message == "3 photos were added to Taco Night."

      # …and only about what is new next time.
      assert ArchiveActivity.sweep(build.id) == :ok
      assert length(told(build)) == 2
    end

    test "one more photo is one photo" do
      owner = account("owner")
      build = event(owner, "2026-01-10")
      photos(build, 1)
      {:ok, _} = ArchiveActivity.sweep(build.id)

      photos(build, 2)
      {:ok, _} = ArchiveActivity.sweep(build.id)

      assert [_first, second] = told(build) |> Enum.sort_by(& &1.id)
      assert second.message == "A photo was added to Taco Night."
    end

    # The album's FIRST announcement has no stamp to take a contributor window
    # from, and the missing window used to mean "nobody contributed" — so the
    # person who put up an event's first photo was told a photo had been added.
    test "whoever added the first photos is not told about them" do
      owner = account("owner")
      guest = account("guest")
      build = event(owner, "2026-01-10")
      {:ok, _} = Rsvps.set(build.id, Integer.to_string(guest.id), %{"status" => "going"})

      now = DateTime.utc_now() |> DateTime.to_iso8601()

      Sandbox.Store.put_quiet(build.id, "app_state", %{
        "photos" => [
          %{"id" => "p1", "image_url" => "https://x/1.jpg", "created_by" => guest.id, "created_at" => now}
        ]
      })

      assert {:ok, 1} = ArchiveActivity.sweep(build.id)
      assert Enum.map(told(build), & &1.user_id) == [owner.id]
    end
  end

  describe "the gates" do
    test "the countdown being off silences it" do
      owner = account("owner")
      build = event(owner, "2026-01-10")
      photos(build, 3)
      Sandbox.Store.put_quiet(build.id, "arc", %{"on" => false})

      assert ArchiveActivity.sweep(build.id) == :ok
      assert told(build) == []
    end

    test "an event that has not happened yet says nothing, and does not bank it up" do
      owner = account("owner")
      build = event(owner, "2099-01-10")
      photos(build, 3)

      assert ArchiveActivity.sweep(build.id) == :ok
      assert told(build) == []

      # The count is stamped anyway, so the day it IS over it does not
      # announce the whole history at once.
      assert %{"count" => 3} = Sandbox.Store.get_raw(build.id, "archive_media_seen", nil)
    end

    test "an event with no memories pointer has nothing to say" do
      owner = account("owner")

      {:ok, plain} =
        Sandbox.create_build(%{
          prompt: "quiet one",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id,
          title: "Quiet One"
        })

      {:ok, _} = Sandbox.set_lifecycle(plain.id, "dated", "2026-01-10")

      assert ArchiveActivity.sweep(plain.id) == :ok
      assert told(Sandbox.get_build!(plain.id)) == []
    end
  end
  describe "the stamp's `at` means when the ALBUM changed" do
    # It always meant that to `delta/1`, which hands it to `audience/2` as the
    # window to look for contributors in — but every sweep used to re-stamp
    # it, and most sweeps change nothing (a page with an order list signals
    # this on every collection insert). So an untouched album's timestamp
    # crept forward for ever and the window it described kept closing.
    #
    # SHELL-PLAN §4 made that latent bug live: the memories door badges on
    # this timestamp, so a stamp that moves when nothing arrived is a door
    # saying something is new every time anybody writes anything on the page.
    test "an unchanged album keeps its time; a changed one moves it" do
      owner = account("owner")
      build = event(owner, "2026-01-10")
      photos(build, 2)

      assert {:ok, _} = ArchiveActivity.sweep(build.id)
      first = ArchiveActivity.changed_at(build.id)
      assert is_binary(first)

      # A sweep that finds nothing new — the commonest sweep there is.
      assert ArchiveActivity.sweep(build.id) == :ok
      assert ArchiveActivity.changed_at(build.id) == first,
             "an album nobody added to must keep describing the same window"

      # CROSS A SECOND, deliberately. `stamp/2` truncates to the second
      # (archive_activity.ex) and that is the right resolution for what the
      # value is FOR — the memories badge compares it against
      # users.memories_seen_at, and neither side is finer. But it makes
      # "assert the stamp MOVED" a coin flip: both stamps land inside one
      # wall-clock second on a quick run, the new ISO string is byte-identical
      # to the old one, and the refute below fails while the code is correct.
      # The pass this test wants to see is a real rewrite, so the test has to
      # outlast the resolution of the thing it is reading.
      Process.sleep(1_050)

      photos(build, 5)
      assert {:ok, _} = ArchiveActivity.sweep(build.id)

      refute ArchiveActivity.changed_at(build.id) == first,
             "three photographs arrived and the stamp did not move"
    end

    test "changed_ats/1 reads a whole list in one go, and skips builds with no album" do
      owner = account("owner")
      with_photos = event(owner, "2026-01-10")
      without = event(owner, "2026-01-11")

      photos(with_photos, 1)
      assert {:ok, _} = ArchiveActivity.sweep(with_photos.id)

      stamps = ArchiveActivity.changed_ats([with_photos.id, without.id])

      assert is_binary(Map.get(stamps, with_photos.id))
      refute Map.has_key?(stamps, without.id),
             "a build with nothing in it has no stamp, and the rail sends no badge"

      assert ArchiveActivity.changed_ats([]) == %{}
    end
  end

end
