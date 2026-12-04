defmodule Autogenesis.MatchWatchTest do
  # LIVE-DATA-PLAN §4 — the watch party, by convention. The reader finds the
  # page's own matchup fetch; the watcher speaks when the match moved, was
  # called off, or kicks off before the party starts. Pure: the provider half
  # was probed live on Sep 13 2026 (Bournemouth vs Liverpool, Sep 20, 13:00Z —
  # on its day, and from a party a day early).
  use ExUnit.Case, async: true

  alias Autogenesis.{Conditions, Watchers}

  defp build(actions, attrs \\ %{}) do
    Map.merge(
      %{id: nil, title: "Watch party", lifecycle: "dated", lifecycle_param: "2026-09-20", start_time: "13:30", raw_code: Jason.encode!(%{"actions" => actions})},
      attrs
    )
  end

  describe "match_spec/1 — the convention" do
    test "a matchup fetch is the match, in fetch_data or a bundle, inside a sequence" do
      direct = %{"a" => %{"type" => "fetch_data", "topic" => "sports", "target" => "m", "params" => %{"league" => "epl", "home" => "BOU", "away" => "LIV"}}}
      assert Conditions.match_spec(build(direct)) == %{"league" => "epl", "home" => "BOU", "away" => "LIV"}

      bundled = %{"a" => %{"type" => "sequence", "steps" => [%{"type" => "fetch_bundle", "sources" => [%{"topic" => "sports", "target" => "m", "params" => %{"league" => "nba", "home" => "LAL", "away" => "BOS"}}]}]}}
      assert Conditions.match_spec(build(bundled)) == %{"league" => "nba", "home" => "LAL", "away" => "BOS"}
    end

    test "a league slate, standings, another topic or no page at all is no match" do
      assert Conditions.match_spec(build(%{"a" => %{"type" => "fetch_data", "topic" => "sports", "target" => "g", "params" => %{"league" => "epl"}}})) == nil
      assert Conditions.match_spec(build(%{"a" => %{"type" => "fetch_data", "topic" => "weather", "target" => "w", "params" => %{}}})) == nil
      assert Conditions.match_spec(%{raw_code: nil}) == nil
    end

    test "an undated event has no day to hold a match against" do
      direct = %{"a" => %{"type" => "fetch_data", "topic" => "sports", "target" => "m", "params" => %{"league" => "epl", "home" => "BOU", "away" => "LIV"}}}
      assert Conditions.match(build(direct, %{lifecycle: "ongoing", lifecycle_param: nil})) == nil
    end
  end

  describe "fixture/3 — what the host hears" do
    @on %{"home_team" => "Bournemouth", "away_team" => "Liverpool", "status" => "Scheduled", "date" => "2026-09-20", "on_event_day" => true, "kickoff" => "14:00"}

    defp concern(match, attrs \\ %{}), do: Watchers.fixture(%{conditions: %{"match" => match}}, build(%{}, attrs), ~D[2026-09-14])

    test "quiet when the party starts before kickoff" do
      assert concern(@on) == nil
    end

    test "a start after kickoff is named" do
      c = concern(@on, %{start_time: "14:30"})
      assert c.family == "match"
      assert c.title == "Kickoff is 2 PM – Watch party starts at 2:30 PM"
      assert c.proposal.kind == :details
    end

    test "a moved match is urgent and names the day it moved to" do
      moved = %{@on | "on_event_day" => false, "status" => "Not scheduled yet"} |> Map.delete("kickoff") |> Map.put("moved_to", %{"date" => "2026-09-21", "kickoff" => "20:00"})
      c = concern(moved)
      assert c.severity == :urgent
      assert c.title == "Bournemouth vs Liverpool is on Monday at 8 PM"
      assert c.id == "match:moved:2026-09-21"
    end

    test "a called-off match outranks everything else about it" do
      c = concern(%{@on | "status" => "Postponed"}, %{start_time: "14:30"})
      assert c.title == "Bournemouth vs Liverpool is postponed"
      assert c.severity == :urgent
    end

    test "no match, no word" do
      assert Watchers.fixture(%{conditions: %{}}, build(%{}), ~D[2026-09-14]) == nil
    end
  end

  test "the brief says when it kicks off, or where it went" do
    assert Conditions.lines(%{"match" => @on}, build(%{})) == ["Bournemouth vs Liverpool kicks off at 2 PM"]

    moved = %{@on | "on_event_day" => false} |> Map.put("moved_to", %{"date" => "2026-09-21"})
    assert Conditions.lines(%{"match" => moved}, build(%{})) == ["Bournemouth vs Liverpool is listed for Mon, not the event's day"]
  end
end
