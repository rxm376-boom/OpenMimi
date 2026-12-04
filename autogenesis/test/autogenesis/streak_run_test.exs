defmodule Autogenesis.StreakRunTest do
  @moduledoc """
  `array_streak` has TWO forms, and until Sep 2026 it only had one.

  The day form is the HABIT streak: dedup by day, count back from today or
  yesterday, self-decay on a missed day. It structurally cannot answer "three
  wins in a row" — two wins tonight collapse into one, a day holding a win AND
  a loss still counts as a streak day, and a rest day zeroes it. A route-test
  agent building a darts ladder found that out and hand-rolled the mutable
  counter the habit recipe forbids, which is what made the gap worth closing
  rather than documenting.

  `"by":"row"` counts consecutive ROWS at the END of the list whose match_field
  holds match_value, with the same `group_key` (one run per person, which is
  what a ladder shows) and the same `"mode":"longest"`.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor

  defp derive(spec, state) do
    ast = %{"derived_keys" => %{"streak" => spec}}
    ActionExecutor.recompute_derived(state, ast)["streak"]
  end

  defp row_spec(over \\ %{}) do
    Map.merge(
      %{
        "from" => "array_streak",
        "by" => "row",
        "source" => "matches",
        "match_field" => "result",
        "match_value" => "W"
      },
      over
    )
  end

  defp m(r), do: %{"result" => r}

  defp day_spec(over \\ %{}),
    do: Map.merge(%{"from" => "array_streak", "source" => "logs", "date_field" => "date"}, over)

  defp on(days_ago), do: %{"date" => Date.to_iso8601(Date.add(Date.utc_today(), -days_ago))}


  describe "the result streak" do
    test "counts the run at the END of the list" do
      assert derive(row_spec(), %{"matches" => [m("W"), m("L"), m("W"), m("W"), m("W")]}) == 3
    end

    test "a loss at the end breaks it, and nothing decays it otherwise" do
      assert derive(row_spec(), %{"matches" => [m("W"), m("W"), m("L")]}) == 0
    end

    test "mode longest finds the best run anywhere in the list" do
      assert derive(row_spec(%{"mode" => "longest"}), %{"matches" => [m("W"), m("W"), m("L"), m("W")]}) == 2
    end

    test "match_value defaults to true, so a boolean column needs none" do
      spec = %{"from" => "array_streak", "by" => "row", "source" => "matches", "match_field" => "won"}
      assert derive(spec, %{"matches" => [%{"won" => false}, %{"won" => true}, %{"won" => true}]}) == 2
    end

    test "group_key gives one run per person — the ladder" do
      rows = [
        %{"who" => "ana", "result" => "W"},
        %{"who" => "bo", "result" => "L"},
        %{"who" => "ana", "result" => "W"},
        %{"who" => "bo", "result" => "W"}
      ]

      assert Enum.sort_by(derive(row_spec(%{"group_key" => "who"}), %{"matches" => rows}), & &1["key"]) ==
               [%{"key" => "ana", "streak" => 2}, %{"key" => "bo", "streak" => 1}]
    end

    # ORDER IS THE ONE TRAP: the run is counted from the end, so a query that
    # came back newest-first would otherwise answer a different question.
    test "a DECLARED date_field sorts oldest-first before counting" do
      rows = [
        %{"on" => "2026-09-05", "result" => "W"},
        %{"on" => "2026-09-03", "result" => "L"},
        %{"on" => "2026-09-04", "result" => "W"}
      ]

      assert derive(row_spec(%{"date_field" => "on"}), %{"matches" => rows}) == 2
    end

    test "with no date_field the list's own order stands" do
      assert derive(row_spec(), %{"matches" => [m("L"), m("W")]}) == 1
    end

    test "a spec naming no field counts nothing, rather than everything" do
      assert derive(row_spec(%{"match_field" => nil}), %{"matches" => [m("W"), m("W")]}) == 0
    end

    test "an empty, missing or junk source is 0 and never raises" do
      assert derive(row_spec(), %{"matches" => []}) == 0
      assert derive(row_spec(), %{}) == 0
      assert derive(row_spec(), %{"matches" => ["junk", m("W")]}) == 1
    end
  end

  # The day form is the one the whole habit recipe rests on; it must be exactly
  # what it was before the row form existed.
  describe "the day form is unchanged" do
    test "a run up to today counts" do
      assert derive(day_spec(), %{"logs" => [on(0), on(1), on(2)]}) == 3
    end

    test "a missed day still decays it to 0" do
      assert derive(day_spec(), %{"logs" => [on(5), on(6)]}) == 0
    end

    test "same-day duplicates still collapse" do
      assert derive(day_spec(), %{"logs" => [on(0), on(0), on(1)]}) == 2
    end

    test "mode longest still reads the history" do
      assert derive(day_spec(%{"mode" => "longest"}), %{"logs" => [on(10), on(11), on(12), on(20)]}) == 3
    end

    test "group_key still returns [{key, streak}]" do
      logs = [Map.put(on(0), "habit", "run"), Map.put(on(1), "habit", "run")]
      assert derive(day_spec(%{"group_key" => "habit"}), %{"logs" => logs}) == [%{"key" => "run", "streak" => 2}]
    end
  end
end
