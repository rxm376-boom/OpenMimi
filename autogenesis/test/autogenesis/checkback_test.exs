defmodule Autogenesis.CheckbackTest do
  @moduledoc """
  CHECKBACK-PLAN §1/§2 — the measure Mimi records when she acts, and the line
  the desk reads back.

  All of it is pure: the writer takes a brief's facts, the reader takes a log
  row and a brief's facts, and neither touches the database. The fact SHAPES
  here are the real ones EventBrief.assemble/7 produces — a tuple list for
  `unclaimed`, `%{count:}` rows for `asks_owing`, `%{missing:}` rows for
  `guests_owing` — because a fixture that is not the shape it stands in for
  verifies a world that does not exist.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Checkback

  defp facts(over \\ %{}) do
    Map.merge(
      %{
        not_responded: 4,
        pending: 2,
        unclaimed: [{"food", ["salad", "bread"]}, {"drinks", ["ice"]}],
        asks_owing: [%{key: "diet", count: 3}, %{key: "song", count: 1}],
        guests_owing: [%{missing: 2}, %{missing: 1}]
      },
      over
    )
  end

  describe "the table is closed and every key is real" do
    test "every key is a family a watcher emits or a verb Manager runs" do
      families =
        ~w(weather hello shape yours waitlist transport roundup questions photos
           nudge guests coverage conditions chase asks announce access)

      for {key, _measure} <- Checkback.measure_for() do
        assert key in families or key in Autogenesis.Manager.verbs(),
               "#{key} is neither a watcher family nor a manager verb, so it can never fire"
      end
    end

    test "a family with nothing countable makes no claim" do
      # Telling somebody it will rain has no answer to count. %{} is the whole
      # of "say nothing afterwards".
      assert Checkback.stamp("weather", facts()) == %{}
      assert Checkback.stamp("hello", facts()) == %{}
      assert Checkback.stamp("access", facts()) == %{}
    end
  end

  describe "stamp/2" do
    test "records the fact and what it read" do
      assert Checkback.stamp("chase", facts()) == %{"measure" => "responded", "was" => 4}
      assert Checkback.stamp("coverage", facts()) == %{"measure" => "unclaimed", "was" => 3}
      assert Checkback.stamp("asks", facts()) == %{"measure" => "asks_owing", "was" => 4}
      assert Checkback.stamp("guests", facts()) == %{"measure" => "guests_owing", "was" => 3}
      assert Checkback.stamp("waitlist", facts()) == %{"measure" => "pending", "was" => 2}
    end

    test "a list takes the first name that has a measure" do
      # An act arrives under a family AND a verb. The family wins when it has
      # one; the verb answers when the family does not.
      assert Checkback.stamp(["coverage", "send_blast"], facts()) ==
               %{"measure" => "unclaimed", "was" => 3}

      assert Checkback.stamp(["weather", "send_blast"], facts()) ==
               %{"measure" => "responded", "was" => 4}

      assert Checkback.stamp(["weather", "post_chat"], facts()) == %{}
    end

    test "a fact the brief does not carry is not invented" do
      assert Checkback.stamp("chase", %{}) == %{}
      assert Checkback.stamp("coverage", facts(%{unclaimed: nil})) == %{}
    end
  end

  describe "since/2" do
    test "down is a move, and it reports how far" do
      row = %{"measure" => "responded", "was" => 4}
      assert Checkback.since(row, facts(%{not_responded: 1})) == {:moved, 3}
    end

    test "unchanged is flat, and reports where it stands" do
      row = %{"measure" => "responded", "was" => 4}
      assert Checkback.since(row, facts()) == {:flat, 4}
    end

    test "up is not a move" do
      row = %{"measure" => "responded", "was" => 4}
      assert Checkback.since(row, facts(%{not_responded: 6})) == {:rose, 6}
    end

    test "a row with no measure, or a fact gone missing, is unknown" do
      assert Checkback.since(%{"title" => "Told them about the rain"}, facts()) == :unknown
      assert Checkback.since(%{"measure" => "responded", "was" => 4}, %{}) == :unknown
      assert Checkback.since(%{"measure" => "responded"}, facts()) == :unknown
    end
  end

  describe "line/2 — the words" do
    test "states the number and never a verdict" do
      assert Checkback.line(%{"measure" => "responded", "was" => 4}, facts(%{not_responded: 1})) ==
               "3 answered since"

      assert Checkback.line(%{"measure" => "unclaimed", "was" => 3}, facts(%{unclaimed: []})) ==
               "3 claimed since"

      assert Checkback.line(%{"measure" => "pending", "was" => 2}, facts(%{pending: 1})) ==
               "1 let in since"

      assert Checkback.line(%{"measure" => "guests_owing", "was" => 3}, facts(%{guests_owing: []})) ==
               "3 named since"
    end

    test "nothing moved says where it stands" do
      assert Checkback.line(%{"measure" => "responded", "was" => 4}, facts()) == "still 4 to answer"

      assert Checkback.line(%{"measure" => "unclaimed", "was" => 3}, facts()) ==
               "still 3 unclaimed"
    end

    test "nothing outstanding and nothing moved says nothing at all" do
      # was 0, is 0: there was never anything to report.
      assert Checkback.line(
               %{"measure" => "responded", "was" => 0},
               facts(%{not_responded: 0})
             ) == nil
    end

    test "an act with no measure never gets a line" do
      assert Checkback.line(%{"title" => "Told the group about the rain"}, facts()) == nil
      assert Checkback.line(%{}, facts()) == nil
    end
  end

  describe "annotate/2 — one writer for both logs" do
    test "adds the result and whether it moved, and leaves the rest alone" do
      settings = %{
        "on" => true,
        "log" => [
          %{"title" => "Asked about the bring list", "measure" => "unclaimed", "was" => 5},
          %{"title" => "Told the group about the rain"}
        ]
      }

      %{"log" => [first, second]} = out = Checkback.annotate(settings, facts())

      assert out["on"] == true
      assert first["result"] == "2 claimed since"
      assert first["result_moved"] == true
      assert first["title"] == "Asked about the bring list"

      refute Map.has_key?(second, "result")
      refute Map.has_key?(second, "result_moved")
    end

    test "a flat result is marked as not moved" do
      settings = %{"log" => [%{"measure" => "responded", "was" => 4}]}
      %{"log" => [row]} = Checkback.annotate(settings, facts())

      assert row["result"] == "still 4 to answer"
      assert row["result_moved"] == false
    end

    test "a settings map with no log is returned untouched" do
      assert Checkback.annotate(%{"on" => false}, facts()) == %{"on" => false}
      assert Checkback.annotate(%{"log" => "not a list"}, facts()) == %{"log" => "not a list"}
    end
  end
end
