defmodule Autogenesis.DeskAsksTest do
  use ExUnit.Case, async: true

  alias Autogenesis.DeskAsks

  @desk %{"phase" => "closing_in", "rows" => [], "concerns" => []}

  defp facts(overrides) do
    Map.merge(
      %{counts: %{going: 12}, spots_left: nil, unclaimed: [], next_date: ~D[2026-09-19], days_to_go: 5},
      overrides
    )
  end

  test "the open item and the day before the event, by name" do
    f = facts(%{unclaimed: [{"dishes", ["turkey", "pie"]}]})
    assert "Tell me if nobody claims “turkey” by Friday" in DeskAsks.for_facts(f, @desk)
  end

  test "no day to hold it to, so the example is the half that can be watched" do
    # EVENT-ALERTS-PLAN §3.5: "if nobody claims turkey" with no day is never
    # true at any moment, so the box does not promise it.
    f = facts(%{unclaimed: [{"dishes", ["turkey"]}], days_to_go: 1})
    assert "Tell me when someone takes “turkey”" in DeskAsks.for_facts(f, @desk)
  end

  test "every example the box can show is an alert the desk can really set up" do
    ctx = fn next_date ->
      %{
        facts: %{"going" => 12, "open_claims" => 2, "not_responded" => 3, "capacity" => 40, "spots_left" => 9},
        people: ["Sam"],
        items: ["turkey", "pie"],
        lifecycle: "dated",
        next_date: next_date,
        start_time: "18:00",
        end_time: "22:00",
        now: ~N[2026-09-14 12:00:00],
        title: "Potluck"
      }
    end

    for {f, next} <- [
          {facts(%{unclaimed: [{"dishes", ["turkey"]}], spots_left: 9}), ~D[2026-09-19]},
          {facts(%{unclaimed: [{"dishes", ["turkey"]}], days_to_go: 1}), ~D[2026-09-15]},
          {facts(%{}), ~D[2026-09-19]}
        ],
        {text, shape} <- DeskAsks.intended_shapes(f) do
      assert {:ok, _} = Autogenesis.EventAlert.preview(shape, ctx.(next)),
             "the box offers \"#{text}\" and it does not compile"
    end
  end

  test "the next round number above today's count, or nearly full when capped" do
    assert "Tell me when 15 people RSVP" in DeskAsks.for_facts(facts(%{}), @desk)
    assert "Tell me when 10 people RSVP" in DeskAsks.for_facts(facts(%{counts: %{going: 2}}), @desk)
    assert "Tell me when only 3 spots are left" in DeskAsks.for_facts(facts(%{spots_left: 9}), @desk)
    refute Enum.any?(DeskAsks.for_facts(facts(%{spots_left: 2}), @desk), &(&1 =~ "spots"))
  end

  test "watch and ask alternate, questions only where the desk justifies them" do
    desk = %{@desk | "rows" => [%{"id" => "chase"}, %{"id" => "unclaimed:dishes"}]}
    f = facts(%{unclaimed: [{"dishes", ["turkey"]}]})

    # AUTOMATIONS (Sep 25 2026): a "when…, do…" line rotates in after the
    # watches, so the host learns Mimi can act as well as tell.
    assert DeskAsks.for_facts(f, desk, ["Tell me when the bring list is full", "Remind everyone"]) == [
             "Tell me if nobody claims “turkey” by Friday",
             "Who hasn't answered yet?",
             "Tell me when 15 people RSVP",
             "What's still unclaimed?",
             "When the bring list is full, hide it"
           ]

    refute "Who hasn't answered yet?" in DeskAsks.for_facts(f, @desk)
  end

  test "a called-off event gets nothing, and junk never raises" do
    assert DeskAsks.for_facts(facts(%{}), %{"phase" => "cancelled"}) == []
    assert DeskAsks.for_facts(nil, @desk) == []
    assert DeskAsks.for_facts(%{}, %{"rows" => "nope"}) == ["Tell me when 10 people RSVP", "When 20 people are going, close RSVPs"]
  end

  test "the doing examples are this event's: a bring list it has, a limit only where it has none" do
    with_list = facts(%{unclaimed: [{"dishes", ["turkey"]}]})
    assert "When the bring list is full, hide it" in DeskAsks.for_facts(with_list, @desk)
    refute "When the bring list is full, hide it" in DeskAsks.for_facts(facts(%{}), @desk)

    # 12 going: the watch says 15, the limit sits a step past it.
    assert "When 25 people are going, close RSVPs" in DeskAsks.for_facts(facts(%{}), @desk)
    refute Enum.any?(DeskAsks.for_facts(facts(%{spots_left: 9}), @desk), &(&1 =~ "close RSVPs"))
  end
end
