defmodule Autogenesis.NextRoundTest do
  @moduledoc """
  THE NEXT ROUND (walk, Journey 16; owner, Oct 2 2026). A monthly beach
  cleanup turned over from October to November and every surface spoke as if
  nothing had: the home row said "THIS MONTH", the desk "This month's day",
  the date notice asked Kwame – a yes to every month – "Still coming?", the
  card said "Moved from the usual day" of a series with no usual day, and
  Next up took the page's opening.

  2026-10-02 is a Friday, the day after October's round.
  """
  use ExUnit.Case

  alias Autogenesis.{DayMove, Occurrence, Repo, Sandbox, Watchers}
  alias Autogenesis.AstRepair.Navigation
  alias Autogenesis.Sandbox.Rsvp

  @fri ~D[2026-10-02]

  defp series(cadence, extra \\ %{}),
    do: Map.merge(%{lifecycle: "recurring", lifecycle_param: cadence, skipped_dates: [], next_date: nil, lifecycle_end: nil}, extra)

  describe "the round is named by its own window" do
    test "October's round over, the open round is November's" do
      assert Occurrence.round_day(series("monthly:any", %{next_date: "2026-10-01"}), @fri) == "November's day"
      assert Occurrence.round_day(series("monthly:any"), @fri) == "this month's day"
    end

    test "a week that hasn't started is next week's" do
      # This week's meeting was Wednesday; the open round starts Monday.
      assert Occurrence.round_day(series("weekly:any", %{next_date: "2026-09-30"}), @fri) == "next week's day"
      assert Occurrence.round_day(series("weekly:any"), @fri) == "this week's day"
    end

    test "a round with its day, or a fixed series, has no open round to name" do
      assert Occurrence.round_day(series("monthly:any", %{next_date: "2026-11-07"}), @fri) == nil
      assert Occurrence.round_day(series("weekly:thu"), @fri) == nil
    end
  end

  describe "a series whose day varies has no usual day" do
    test "its round's day is never 'moved from the usual day'; a fixed series' override still is" do
      refute Occurrence.overridden?(series("monthly:any", %{next_date: "2026-11-07"}), @fri)
      assert Occurrence.overridden?(series("weekly:thu", %{next_date: "2026-10-09"}), @fri)
    end
  end

  describe "a new round's day is news" do
    test "the desk says who hasn't heard the day, not who has the old details" do
      facts = %{announce: %{id: "announce:x", changes: ["date"], draft: "Shoreline Saturday is on Sat, Nov 7.", count: 3, everyone: 3, first_day: true}}
      assert %{title: "You set the day – 3 people haven't heard it yet"} = Watchers.announce(facts, %{}, @fri)

      moved = put_in(facts, [:announce, :first_day], false)
      assert %{title: "You moved the date – 3 people still have the old details"} = Watchers.announce(moved, %{}, @fri)
    end

    test "a standing yes is never asked 'Still coming?'" do
      at = ~U[2026-10-02 10:00:00Z]
      before = ~U[2026-10-02 09:00:00Z]
      assert DayMove.before_move?(%{status: "going", item_key: "", status_at: before}, at)
      refute DayMove.before_move?(%{status: "going", item_key: "", status_at: before, set_by: "standing"}, at)
    end
  end

  describe "against a real series" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email: "next-round-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "beach cleanup",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id,
          title: "Shoreline Saturday"
        })

      {:ok, build} = Sandbox.set_lifecycle(build.id, "recurring", "monthly:any")
      %{build: build}
    end

    test "the regular is counted, and only a one-off yes from before the day is asked", %{build: build} do
      answered = DateTime.utc_now() |> DateTime.add(-3600) |> DateTime.truncate(:second)
      Repo.insert!(%Rsvp{build_id: build.id, member_key: "kwame", status: "going", item_key: "", set_by: "standing", status_at: answered})
      Repo.insert!(%Rsvp{build_id: build.id, member_key: "priya", status: "going", item_key: "", status_at: answered})

      build |> Ecto.Changeset.change(day_moved_at: DateTime.utc_now() |> DateTime.truncate(:second)) |> Repo.update!()

      assert DayMove.standing_count(build.id) == 1
      assert DayMove.unconfirmed_keys(build.id) == ["priya"]
    end
  end

  describe "Next up never takes the opening" do
    @opening %{"type" => "Band", "background" => "accent", "children" => [%{"type" => "Heading", "content" => "Shoreline Saturday"}]}

    test "a Next up the model put first goes right after the opening banner" do
      ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "NextUp"}, @opening, %{"type" => "Text"}]}}}
      assert [%{"type" => "Band"}, %{"type" => "NextUp"}, %{"type" => "Text"}] = Navigation.next_up_after_opening(ast)["screens"]["home"]["children"]
    end

    test "a page with no opening banner keeps Next up where it is" do
      ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "NextUp"}, %{"type" => "Text"}]}}}
      assert Navigation.next_up_after_opening(ast) == ast
    end
  end
end
