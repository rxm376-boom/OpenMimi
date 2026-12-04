defmodule Autogenesis.EpochHistoryTest do
  @moduledoc """
  ROUNDS: a round that has happened is a keepsake, not runtime state.

  The snapshot index was pruned FIFO at 24, which did not merely lose the
  oldest rounds — the round NUMBER is derived from that index, so a recurring
  event silently stopped counting: round 25 was labelled 24, and so was round
  200. Auto-rollover is the default, so it arrived by itself — a weekly in six
  months, a daily in twenty-four days — and it showed on the round label, the
  desk and the series goodbye.

  So nothing is pruned, each entry carries the round it WAS, and the READ is
  what got bounded instead, which is where the cost always was (two Store
  reads per round).

  The WRITE path (`persist_snapshot/5` — the stamping, the same-day re-roll,
  and that thirty rounds all survive with no delete issued) is covered by an
  extract-and-run harness against the real function; standing `rollover/2` up
  in the suite needs a StateServer and is its own pass.
  """
  use ExUnit.Case

  alias Autogenesis.{Epochs, Repo, Sandbox}

  @ast ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}})

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    {:ok, owner} =
      Autogenesis.Accounts.register_user(%{
        email: "epoch-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
      })

    {:ok, build} =
      Sandbox.create_build(%{
        prompt: "run club",
        raw_code: @ast,
        owner_id: owner.id,
        title: "Thursday Run Club"
      })

    %{build: build}
  end

  # One archived round, as the rollover writes it.
  defp seed_round(build_id, round, date, opts) do
    key = "epoch:internal:#{date}"

    Sandbox.Store.put_quiet(build_id, key, %{
      "surface" => "internal",
      "date" => date,
      "state" => %{"attendance" => round},
      "collections" => %{}
    })

    entry = %{"key" => key, "surface" => "internal", "date" => date}
    entry = if Keyword.get(opts, :stamped, true), do: Map.put(entry, "round", round), else: entry

    # `at` is the exact moment the round closed (MEMORIES §4's round windows).
    # Opt-in here so the "written before rounds were stamped" cases can leave
    # it off and exercise the start-of-day fallback.
    entry =
      case Keyword.get(opts, :at) do
        nil -> entry
        at -> Map.put(entry, "at", at)
      end

    existing =
      case Sandbox.Store.get_raw(build_id, "epochs_index", %{}) do
        %{"entries" => es} when is_list(es) -> es
        _ -> []
      end

    Sandbox.Store.put_quiet(build_id, "epochs_index", %{"entries" => existing ++ [entry]})
    :ok
  end

  defp seed_many(build_id, n, opts \\ []) do
    for i <- 1..n do
      seed_round(build_id, i, "2026-#{String.pad_leading("#{div(i - 1, 28) + 1}", 2, "0")}-#{String.pad_leading("#{rem(i - 1, 28) + 1}", 2, "0")}", opts)
    end

    :ok
  end

  describe "the round number survives past 24" do
    test "a long-running event keeps counting", %{build: build} do
      seed_many(build.id, 30)

      assert Epochs.total(build.id) == 30
      assert Epochs.round_number(build.id) == 31

      [newest | _] = Epochs.history(build.id)
      assert newest["round"] == 30
    end

    test "the number comes from the stamp, not from what a read returned", %{build: build} do
      seed_many(build.id, 30)

      # A page of five still knows which rounds they were.
      page = Epochs.history(build.id, %{}, true, "internal", limit: 5)
      assert Enum.map(page, & &1["round"]) == [30, 29, 28, 27, 26]
    end
  end

  describe "the read is bounded, the history is not" do
    test "it pages, newest first, and says how many there are", %{build: build} do
      seed_many(build.id, 30)

      first = Epochs.history(build.id, %{}, true, "internal", limit: 10)
      second = Epochs.history(build.id, %{}, true, "internal", limit: 10, offset: 10)

      assert length(first) == 10
      assert length(second) == 10
      assert hd(first)["round"] == 30
      assert hd(second)["round"] == 20
      # No round appears in two pages.
      assert MapSet.disjoint?(
               MapSet.new(Enum.map(first, & &1["round"])),
               MapSet.new(Enum.map(second, & &1["round"]))
             )

      assert Epochs.total(build.id) == 30
    end

    test "the default page is the old cap, so nothing that reads it changed", %{build: build} do
      seed_many(build.id, 30)
      assert length(Epochs.history(build.id)) == 24
    end

    test "reading does not delete anything", %{build: build} do
      seed_many(build.id, 30)
      _ = Epochs.history(build.id)

      assert Epochs.total(build.id) == 30
      # …and the oldest round's own row is still there to read.
      assert %{"state" => %{"attendance" => 1}} =
               Sandbox.Store.get_raw(build.id, "epoch:internal:2026-01-01", %{})
    end
  end

  describe "the rounds as time windows" do
    test "an event that has never rolled over is one live round", %{build: build} do
      assert [%{"round" => 1, "date" => nil, "from" => nil, "to" => nil}] =
               Epochs.windows(build.id)
    end

    test "closed rounds come back oldest first, with the live one last", %{build: build} do
      seed_round(build.id, 1, "2026-03-05", at: "2026-03-05T20:00:00Z")
      seed_round(build.id, 2, "2026-03-12", at: "2026-03-12T20:00:00Z")

      windows = Epochs.windows(build.id)

      assert Enum.map(windows, & &1["round"]) == [1, 2, 3]
      assert List.last(windows)["to"] == nil, "the live round has not closed"
      assert hd(windows)["from"] == nil, "the first round runs from the beginning"
    end

    test "a photograph lands in exactly one round", %{build: build} do
      seed_round(build.id, 1, "2026-03-05", at: "2026-03-05T20:00:00Z")
      seed_round(build.id, 2, "2026-03-12", at: "2026-03-12T20:00:00Z")
      windows = Epochs.windows(build.id)

      at = fn iso ->
        {:ok, dt, _} = DateTime.from_iso8601(iso)
        (Epochs.round_at(windows, dt) || %{})["round"]
      end

      assert at.("2026-03-01T12:00:00Z") == 1
      assert at.("2026-03-09T21:00:00Z") == 2
      assert at.("2026-03-12T20:00:00Z") == 3, "the rollover moment belongs to the round it opens"
      assert at.("2026-04-20T09:00:00Z") == 3
      assert Epochs.round_at(windows, nil) == nil, "an undated row gets no round at all"
    end

    test "an entry from before rollovers stamped the moment falls back to the day", %{
      build: build
    } do
      seed_round(build.id, 1, "2026-03-05", [])

      assert [first | _] = Epochs.windows(build.id)
      assert first["to"] == DateTime.new!(~D[2026-03-05], ~T[00:00:00], "Etc/UTC")
    end
  end

  describe "an index written before rounds were stamped" do
    test "falls back to position, which is exactly the old behaviour", %{build: build} do
      seed_many(build.id, 3, stamped: false)

      assert Epochs.round_number(build.id) == 4
      assert Enum.map(Epochs.history(build.id), & &1["round"]) == [3, 2, 1]
    end
  end
  # COMPONENT-CONTRACT-PLAN §4 – one past round's Memories page, from the
  # series tile in the memories gallery.
  describe "round_view/4" do
    test "a round's own records and its photo window, for someone allowed to see them", %{build: build} do
      seed_round(build.id, 1, "2026-09-03", at: "2026-09-04T09:00:00Z")
      seed_round(build.id, 2, "2026-09-10", at: "2026-09-11T09:00:00Z")

      view = Epochs.round_view(build.id, "2026-09-10")
      assert view["round"] == 2
      assert view["state"] == %{"attendance" => 2}
      # Its photographs are the ones taken between the two closes.
      assert view["from"] == "2026-09-04T09:00:00Z"
      assert view["to"] == "2026-09-11T09:00:00Z"
    end

    test "without the gate the records stay home; a date never archived is nil", %{build: build} do
      seed_round(build.id, 1, "2026-09-03", at: "2026-09-04T09:00:00Z")

      view = Epochs.round_view(build.id, "2026-09-03", false)
      assert view["round"] == 1
      assert view["state"] == %{}
      assert view["collections"] == %{}

      assert Epochs.round_view(build.id, "2026-01-01") == nil
    end
  end

  # Walk, Journey 33 (Oct 3 2026): last month's cup read "entrants: 4 entries ·
  # results: 3 entries". A host now gets the rows' own words – who played,
  # who won – with ids, keys and timestamps left at home; a member gets counts.
  describe "what a round held" do
    test "a host reads the records' words; a member reads the counts", %{build: build} do
      key = "epoch:internal:2026-10-01"

      Sandbox.Store.put_quiet(build.id, key, %{
        "surface" => "internal",
        "date" => "2026-10-01",
        "state" => %{},
        "collections" => %{
          "entrants" => [%{"id" => "e1", "name" => "Mia Kowalski", "user_id" => "guest:mia", "created_at" => "2026-10-01T20:00:00Z"}],
          "results" => [%{"id" => "x9", "match_id" => "r2m0", "winner" => "Sam Ortiz"}]
        }
      })

      Sandbox.Store.put_quiet(build.id, "epochs_index", %{"entries" => [%{"key" => key, "surface" => "internal", "date" => "2026-10-01", "round" => 1}]})

      [host_view] = Epochs.history(build.id)
      assert host_view["records"] == %{"entrants" => [%{"name" => "Mia Kowalski"}], "results" => [%{"winner" => "Sam Ortiz"}]}
      assert host_view["collections"] == %{"entrants" => 1, "results" => 1}

      [member_view] = Epochs.history(build.id, %{}, false)
      refute Map.has_key?(member_view, "records")
    end
  end
end
