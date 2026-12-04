defmodule Autogenesis.Walks3740Test do
  @moduledoc """
  WALK-LOG Journeys 37–40 (Oct 6 2026): a surprise 60th, a PTA 5K, a
  send-off and a bake sale, walked by hand. The pure halves of what the
  review fixed; each test fails on the code the walks ran.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.ActionExecutor.Derivations
  alias Autogenesis.{Agenda, Builds.Draft, Claims, DeskAsks, FactChange, InsertTemplates, Watchers}

  describe "array_filter – a literal blank, and its where (Journey 39)" do
    @jobs [
      %{"id" => "j1", "claimed_by" => "", "done" => false, "due" => "2020-01-01"},
      %{"id" => "j2", "claimed_by" => "7", "done" => false, "due" => "2999-01-01"},
      %{"id" => "j3", "claimed_by" => "", "done" => true, "due" => "2020-01-01"}
    ]

    test "a literal \"\" is the rows where the field is blank, not every row" do
      spec = %{"from" => "array_filter", "source" => "jobs", "match_key" => "claimed_by", "match_value" => ""}
      {:ok, rows} = Derivations.compute_derivation(spec, %{"jobs" => @jobs})
      assert Enum.map(rows, & &1["id"]) == ["j1", "j3"]
    end

    test "a binding that resolves to \"\" still shows everything – a picker left unset" do
      spec = %{"from" => "array_filter", "source" => "jobs", "match_key" => "claimed_by", "match_value" => "$state.pick"}
      {:ok, rows} = Derivations.compute_derivation(spec, %{"jobs" => @jobs, "pick" => ""})
      assert length(rows) == 3
    end

    test "where narrows an array_filter, as it does every other derivation" do
      spec = %{
        "from" => "array_filter",
        "source" => "jobs",
        "op" => "eq",
        "match_key" => "done",
        "match_value" => false,
        "where" => [%{"field" => "claimed_by", "op" => "neq", "value" => ""}]
      }

      {:ok, rows} = Derivations.compute_derivation(spec, %{"jobs" => @jobs})
      assert Enum.map(rows, & &1["id"]) == ["j2"]
    end

    test "the Send-Off's late jobs are the ones past their date, not every undone one" do
      spec = %{
        "from" => "array_filter",
        "source" => "jobs",
        "op" => "eq",
        "match_key" => "done",
        "match_value" => false,
        "where" => [%{"field" => "due", "window" => "past"}]
      }

      {:ok, rows} = Derivations.compute_derivation(spec, %{"jobs" => @jobs})
      assert Enum.map(rows, & &1["id"]) == ["j1"]
    end
  end

  describe "the plan's move on an event that had no date (Journey 39)" do
    test "the pure half still takes the first row when nothing better is known" do
      rows = [%{"at" => "2026-09-18T18:00:00"}, %{"at" => "2026-10-01T18:00:00"}]
      spec = %{source: "jobs", at: "at", title: "title", detail: nil, day_starts_at: 0}
      assert Agenda.plan_shift_for(rows, spec, nil, ~D[2026-10-22])["days"] == 34
    end

    test "given the day the seeds were filled, every job keeps its distance to the party" do
      # Seeded on Oct 6 against no date: "-18d" landed on Sep 18. A party on
      # Oct 22 moves everything 16 days – the room is booked Oct 4, not Oct 22.
      rows = [%{"at" => "2026-09-18T18:00:00"}, %{"at" => "2026-10-01T18:00:00"}]
      spec = %{source: "jobs", at: "at", title: "title", detail: nil, day_starts_at: 0}
      plan = Agenda.plan_shift_for(rows, spec, ~D[2026-10-06], ~D[2026-10-22])
      assert plan["days"] == 16
      moved = Agenda.shift_rows(rows, spec, plan["days"])
      assert Enum.map(moved, &String.slice(&1["at"], 0, 10)) == ["2026-10-04", "2026-10-17"]
    end
  end

  describe "a seating plan is not a bring list (Journey 37)" do
    @dinner %{
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [%{"type" => "SeatingChart", "data_source" => "$state.tables", "fills_source" => "$state.seats"}]
        }
      }
    }

    test "the tables a SeatingChart draws are seat lists" do
      assert Claims.seat_lists(@dinner) == MapSet.new(["tables"])
      assert Claims.seat_lists(%{raw_code: Jason.encode!(@dinner)}) == MapSet.new(["tables"])
      assert Claims.seat_lists(nil) == MapSet.new()
    end

    test "a vegetarian coming to a seated dinner is not a dish nobody is bringing" do
      facts = %{
        needs: %{"vegetarian" => 1},
        claims: [
          %{list: "tables", item: "Table 1", text: "Table 1", diet: [], claimed?: false},
          %{list: "tables", item: "Table 2", text: "Table 2", diet: [], claimed?: false}
        ]
      }

      assert Watchers.coverage(facts, %{title: "Elena at Sixty", raw_code: Jason.encode!(@dinner)}, Date.utc_today()) == []
    end

    test "a real bring list beside it still is" do
      facts = %{
        needs: %{"vegetarian" => 1},
        claims: [
          %{list: "tables", item: "Table 1", text: "Table 1", taken_text: "", diet: [], claimed?: false},
          %{list: "dishes", item: "Roast chicken", text: "Roast chicken", taken_text: "", diet: [], claimed?: false}
        ]
      }

      assert [%{id: "coverage:vegetarian"}] = Watchers.coverage(facts, %{title: "Potluck", raw_code: Jason.encode!(@dinner)}, Date.utc_today())
    end
  end

  describe "one guestbook, kept with the memory (Journeys 37 and 39)" do
    defp page(home_children, after_children) do
      %{
        "initial_screen" => "home",
        "state" => %{},
        "screens" => %{
          "home" => %{"type" => "Page", "children" => home_children},
          "after" => %{"type" => "Page", "children" => after_children}
        }
      }
    end

    test "a guestbook added on the plans page gets a door on the Memories page" do
      {:ok, ast} = Draft.apply_node_op(page([], []), "insert", ["screens", "home", "children", 0], "guestbook", %{})
      [book] = ast["screens"]["home"]["children"]
      [door] = ast["screens"]["after"]["children"]
      assert door["type"] == "Guestbook"
      assert door["collection"] == book["collection"]
      assert door["nid"] != book["nid"]
    end

    test "a page that keeps a book already gets a second door onto it, not a second book" do
      after_book = %{"type" => "Guestbook", "collection" => "messages", "title" => "What everyone wanted to say"}
      {:ok, ast} = Draft.apply_node_op(page([], [after_book]), "insert", ["screens", "home", "children", 0], "guestbook", %{})
      [book] = ast["screens"]["home"]["children"]
      assert book["collection"] == "messages"
      assert length(ast["screens"]["after"]["children"]) == 1
      refute Map.has_key?(ast["state"], "guestbook")
    end

    test "its title is the host's words from the first frame" do
      {:ok, node, seeds} = InsertTemplates.materialize("guestbook", page([], []))
      "$state." <> key = node["title"]
      assert seeds[key] == "Sign the guestbook"
    end

    test "a template's literal title is hoisted, so the host can retype it" do
      ast = Autogenesis.AI.hoist_content(%{"state" => %{}, "ui" => %{"type" => "Guestbook", "collection" => "g", "title" => "Leave Ines a note"}})
      "$state." <> key = ast["ui"]["title"]
      assert ast["state"][key] == "Leave Ines a note"
    end
  end

  describe "an add to the bag (Journey 40)" do
    test "the same treat twice is one line of two" do
      action = %{
        "type" => "array_push",
        "target" => "cart",
        "merge_on" => "item_id",
        "value_source" => %{"id" => "$generate_id", "item_id" => "$action_payload.id", "qty" => 1}
      }

      context = %{"caller_id" => 3, "is_owner" => false, "local_state" => %{}}
      {s1, _} = Autogenesis.ActionExecutor.execute(Map.put(action, "payload", %{"id" => "donuts"}), %{"cart" => []}, context)
      {s2, _} = Autogenesis.ActionExecutor.execute(Map.put(action, "payload", %{"id" => "donuts"}), s1, context)
      {s3, _} = Autogenesis.ActionExecutor.execute(Map.put(action, "payload", %{"id" => "pie"}), s2, context)

      assert [%{"item_id" => "donuts", "qty" => 2}, %{"item_id" => "pie", "qty" => 1}] =
               Enum.map(s3["cart"], &Map.take(&1, ["item_id", "qty"]))
    end

    test "without merge_on a push appends as always" do
      action = %{"type" => "array_push", "target" => "log", "value_source" => %{"item_id" => "a", "qty" => 1}}
      {s1, _} = Autogenesis.ActionExecutor.execute(action, %{"log" => []}, %{"local_state" => %{}})
      {s2, _} = Autogenesis.ActionExecutor.execute(action, s1, %{"local_state" => %{}})
      assert length(s2["log"]) == 2
    end
  end

  describe "the words a change of plan uses (Journey 39)" do
    test "a time is said as 6:30 PM, never 18:30" do
      build = %Autogenesis.Sandbox.Build{start_time: "18:30", end_time: nil, lifecycle: "dated", lifecycle_param: "2026-10-22"}
      [line] = FactChange.describe(build, %{"start_time" => "19:00"})
      assert line["from"] == "6:30 PM"
      assert line["to"] == "7 PM"
    end
  end

  describe "an event with no RSVP (Journey 40)" do
    test "is never offered an alert about RSVPs" do
      facts = %{asks_rsvp: false, counts: %{going: 2}, spots_left: nil}
      asks = DeskAsks.for_facts(facts, %{})
      refute Enum.any?(asks, &(is_binary(&1) and String.contains?(&1, "RSVP")))
    end
  end

  describe "the Send-Off's words are typeable (Journey 39)" do
    @path Path.expand("../../priv/templates/leaving-do.json", __DIR__)

    test "no sentence is built from a value the host cannot reach" do
      raw = File.read!(@path)
      refute raw =~ "$state.who"
      refute raw =~ "$state.leaving_for"
      refute raw =~ "$state.do_where"
      refute raw =~ "$state.whip_amount each"
    end
  end

  describe "the getting-in note (Journey 37)" do
    @templates Path.wildcard(Path.expand("../../priv/templates/*.json", __DIR__))

    test "every template that shows where the event is shows how to get in" do
      missing =
        for path <- @templates,
            raw = File.read!(path),
            %{} = doc = Jason.decode!(raw),
            screens = Jason.encode!(Map.get(Map.get(doc, "ast", doc), "screens") || %{}),
            screens =~ ~r/\$context\.event\.(address|markers|venue)\b/,
            not (screens =~ "$context.event.arrival_note"),
            do: Path.basename(path)

      assert missing == []
    end
  end
end
