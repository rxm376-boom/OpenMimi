defmodule Autogenesis.RunningSeriesMemoryTest do
  @moduledoc """
  A RECURRING SERIES ALWAYS HAS A MEMORY (MEMORIES-PLAN §5, owner Sep 16 2026).

  While it runs it is on the rail as the live event AND in memories from its
  first closed round — one tile, the rounds inside it. Before this a running
  series was never in the grid, because the grid's rule was "has it happened"
  and a series with a next date ahead has not.

  Pinned here: the rail payload carries the closed rounds (batched), the tile
  is dated by the latest closed round rather than the declared end, the badge
  stamp moves once per closed round and not on every upload to the live one,
  leaving keeps the fact, and a series with no closed round is still nobody's
  memory.
  """
  use ExUnit.Case

  alias Autogenesis.{Attendances, Epochs, Memberships, Repo, Rsvps, Sandbox}
  alias AutogenesisWeb.ChannelSerializers, as: S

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
          "running-series-#{tag}-#{System.os_time(:microsecond)}-" <>
            "#{System.unique_integer([:positive])}@example.com"
      })

    u
  end

  defp series(owner) do
    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "run club",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Thursday Run Club"
      })

    {:ok, _} = Sandbox.set_lifecycle(build.id, "recurring", "weekly:thu")
    Sandbox.get_build!(build.id)
  end

  # One archived round, as the rollover's `persist_snapshot` writes the index.
  defp close_round(build_id, round, date, at) do
    existing =
      case Sandbox.Store.get_raw(build_id, "epochs_index", %{}) do
        %{"entries" => es} when is_list(es) -> es
        _ -> []
      end

    entry = %{
      "key" => "epoch:internal:#{date}",
      "surface" => "internal",
      "date" => date,
      "round" => round
    }

    entry = if at, do: Map.put(entry, "at", at), else: entry
    Sandbox.Store.put_quiet(build_id, "epochs_index", %{"entries" => existing ++ [entry]})
  end

  describe "the closed rounds at a glance" do
    test "no index is no rounds" do
      assert Epochs.closed_rounds(nil) == %{"count" => 0, "date" => nil, "at" => nil}
      assert Epochs.closed_rounds(%{"entries" => []})["count"] == 0
    end

    test "counts the internal surface only, and names the LATEST close" do
      row = %{
        "entries" => [
          %{"surface" => "internal", "date" => "2026-09-03", "at" => "2026-09-03T20:00:00Z"},
          %{"surface" => "preview", "date" => "2026-09-12", "at" => "2026-09-12T20:00:00Z"},
          %{"surface" => "internal", "date" => "2026-09-10", "at" => "2026-09-10T21:00:00Z"}
        ]
      }

      assert %{"count" => 2, "date" => "2026-09-10", "at" => at} = Epochs.closed_rounds(row)
      assert {:ok, _, _} = DateTime.from_iso8601(at)
      assert String.starts_with?(at, "2026-09-10T21:00:00")
    end

    test "an unstamped entry reads as the start of its day and does not outrank a later stamp" do
      row = %{
        "entries" => [
          %{"surface" => "internal", "date" => "2026-09-10", "at" => "2026-09-10T21:00:00Z"},
          %{"surface" => "internal", "date" => "2026-09-03"}
        ]
      }

      assert Epochs.closed_rounds(row)["date"] == "2026-09-10"
    end

    test "the batch reads only recurring builds, in one map", %{owner: owner} do
      running = series(owner)
      close_round(running.id, 1, "2026-09-03", "2026-09-03T20:00:00Z")

      {:ok, dated} =
        Sandbox.create_build(%{prompt: "dinner", raw_code: @ast, owner_id: owner.id, title: "Dinner"})

      map = Epochs.closed_rounds_for([running, dated])
      assert %{"count" => 1, "date" => "2026-09-03"} = map[running.id]
      refute Map.has_key?(map, dated.id), "nothing but a series has rounds"
    end
  end

  describe "a running series is a memory from its first closed round" do
    test "not before it", %{owner: owner} do
      build = series(owner)
      refute Epochs.running_memory?(build)
      refute Memberships.memory?(build)
      refute Memberships.happened?(build), "and the page still reads it as running"
    end

    test "and from then on, while it still runs", %{owner: owner} do
      build = series(owner)
      close_round(build.id, 1, "2026-09-03", "2026-09-03T20:00:00Z")

      assert Epochs.running_memory?(build)
      assert Memberships.memory?(build)
      refute Memberships.happened?(build), "memory and 'happened' differ on exactly this shape"
    end

    test "a called-off series is not one", %{owner: owner} do
      build = series(owner)
      close_round(build.id, 1, "2026-09-03", "2026-09-03T20:00:00Z")
      Sandbox.set_cancelled(build.id, true, "season over")

      refute Epochs.running_memory?(Sandbox.get_build!(build.id))
    end
  end

  describe "the rail payload" do
    test "carries the closed rounds, batched and single", %{owner: owner} do
      build = series(owner)
      close_round(build.id, 1, "2026-09-03", "2026-09-03T20:00:00Z")
      close_round(build.id, 2, "2026-09-10", "2026-09-10T20:00:00Z")

      [row] = S.build_summaries([build], fn _ -> "owner" end)
      assert row["rounds_closed"] == 2
      assert row["last_round_on"] == "2026-09-10"

      # A single-build refresh replaces the client's row wholesale, so it must
      # carry the rounds too or a running series drops out of the grid.
      single = S.build_summary(build, "owner")
      assert single["rounds_closed"] == 2
      assert single["last_round_on"] == "2026-09-10"
    end

    test "a series with no closed round says zero, anything else says nothing", %{owner: owner} do
      build = series(owner)
      [row] = S.build_summaries([build], fn _ -> "owner" end)
      assert row["rounds_closed"] == 0

      {:ok, dated} =
        Sandbox.create_build(%{prompt: "dinner", raw_code: @ast, owner_id: owner.id, title: "Dinner"})

      [row] = S.build_summaries([dated], fn _ -> "owner" end)
      assert row["rounds_closed"] == nil
      assert row["last_round_on"] == nil
    end

    test "a running series badges on its round close, never on the live round's uploads" do
      running = %{lifecycle: "recurring", lifecycle_param: "weekly:thu"}
      rounds = %{"count" => 3, "at" => "2026-09-10T20:00:00Z"}

      assert S.memories_stamp(running, "2026-09-12T09:00:00Z", rounds) == "2026-09-10T20:00:00Z"
      assert S.memories_stamp(running, nil, rounds) == "2026-09-10T20:00:00Z"
    end

    test "no closed round is the album stamp, exactly as before" do
      running = %{lifecycle: "recurring", lifecycle_param: "weekly:thu"}

      assert S.memories_stamp(running, "2026-09-12T09:00:00Z", %{"count" => 0, "at" => nil}) ==
               "2026-09-12T09:00:00Z"

      assert S.memories_stamp(%{lifecycle: "dated"}, "2026-09-12T09:00:00Z", nil) ==
               "2026-09-12T09:00:00Z"
    end

    test "an ended series takes the later of the two, so the stamp never moves backwards" do
      ended = %{lifecycle: "recurring", lifecycle_param: "weekly:thu", lifecycle_end: "2026-01-01"}
      assert Autogenesis.Occurrence.ended?(ended)
      rounds = %{"count" => 3, "at" => "2025-12-18T20:00:00Z"}

      assert S.memories_stamp(ended, "2025-12-26T09:00:00Z", rounds) == "2025-12-26T09:00:00Z"
      assert S.memories_stamp(ended, "2025-12-01T09:00:00Z", rounds) == "2025-12-18T20:00:00Z"
    end
  end

  describe "the memory itself" do
    test "is dated by the latest closed round, not the declared end", %{owner: owner} do
      build = series(owner)
      close_round(build.id, 1, "2026-09-03", "2026-09-03T20:00:00Z")
      close_round(build.id, 2, "2026-09-10", "2026-09-10T20:00:00Z")

      assert %{"when" => "2026-09-10"} = Autogenesis.Archive.memory(build, owner.id)
    end
  end

  describe "leaving a running series" do
    test "keeps the rounds that happened, and still frees the live seat", %{
      owner: owner,
      guest: guest
    } do
      build = series(owner)
      :ok = Sandbox.add_member(build, guest.id, "invite")
      {:ok, _} = Rsvps.set(build.id, to_string(guest.id), %{"status" => "going"})
      close_round(build.id, 1, "2026-09-03", "2026-09-03T20:00:00Z")

      assert {:ok, :released} = Memberships.release(build, guest.id, "left")

      assert Attendances.attended?(build.id, guest.id)
      assert build.id in Enum.map(Memberships.memory_builds(guest.id), & &1.id)

      assert Rsvps.counts(build.id).headcount == 0,
             "the live round's place is real and must not be held by somebody who left"
    end

    test "before any round has closed it is exactly what it always was", %{
      owner: owner,
      guest: guest
    } do
      build = series(owner)
      :ok = Sandbox.add_member(build, guest.id, "invite")

      Memberships.release(build, guest.id, "left")

      refute Attendances.attended?(build.id, guest.id)
    end
  end
end
