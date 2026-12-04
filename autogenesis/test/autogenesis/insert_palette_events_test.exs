defmodule Autogenesis.InsertPaletteEventsTest do
  use ExUnit.Case, async: true

  alias Autogenesis.{InsertTemplates, ComponentReference, ValidatorSuite}

  @empty %{"state" => %{}, "screens" => %{"main" => %{"type" => "Page", "children" => []}}}

  defp types(node) do
    walk = fn
      walk, %{"type" => t} = m, acc when is_binary(t) -> Enum.reduce(Map.values(m), [t | acc], &walk.(walk, &1, &2))
      walk, m, acc when is_map(m) -> Enum.reduce(Map.values(m), acc, &walk.(walk, &1, &2))
      walk, l, acc when is_list(l) -> Enum.reduce(l, acc, &walk.(walk, &1, &2))
      _, _, acc -> acc
    end

    walk.(walk, node, [])
  end

  test "no offered instant block inserts a retired component" do
    retired = ComponentReference.retired_from_index()

    for t <- InsertTemplates.palette(), t["tier"] == "instant" do
      assert {:ok, node, _} = InsertTemplates.materialize(t["id"], @empty), "#{t["id"]} does not materialize"
      bad = Enum.filter(types(node), &(&1 in retired))
      assert bad == [], "#{t["id"]} inserts retired #{inspect(bad)}"
    end

    # Negative control: a hidden entry still materializes, and IS retired.
    assert {:ok, node, _} = InsertTemplates.materialize("codeblock", @empty)
    assert "CodeBlock" in types(node) and "CodeBlock" in retired
  end

  test "interactive starters insert by hand and still offer their Mimi prompts" do
    ids = ~w(availability seating map scores bracket button list table chart form countdown statusflow opensign)
    palette = InsertTemplates.palette()
    base = ValidatorSuite.flat(@empty)

    for id <- ids do
      assert %{"tier" => "instant", "prompt_stub" => stub} = Enum.find(palette, &(&1["id"] == id))
      assert is_binary(stub) and stub != ""
      assert MapSet.difference(ValidatorSuite.flat(insert(id)), base) == MapSet.new(), id
    end

    assert InsertTemplates.recipe_palette() == Enum.map(palette, &Map.delete(&1, "prompt_stub"))

    # The bring list was the example here until READY DESIGNS (Sep 24 2026)
    # made it an instant recipe; "When's everyone free" still names its card.
    free = Enum.find(InsertTemplates.palette(), &(&1["id"] == "availability"))
    card = Enum.find(Autogenesis.CapabilityCards.all(), &(&1.id == "slot_poll"))
    assert free["prompt_stub"] == card.prompt
  end

  # Through the REAL insert path, so a fragment's actions, on_mount and
  # pointer are merged exactly as edit mode merges them.
  defp insert(id, ast \\ @empty) do
    {:ok, out} = Autogenesis.Builds.Draft.apply_node_op(ast, "insert", ["screens", "main", "children", 0], id, %{})
    out
  end

  test "every Event block inserts a valid page through the real insert path" do
    base = ValidatorSuite.flat(@empty)

    for t <- InsertTemplates.palette(), t["group"] == "Event", t["tier"] == "instant" do
      ast = insert(t["id"])
      new = MapSet.difference(ValidatorSuite.flat(ast), base)
      assert MapSet.size(new) == 0, "#{t["id"]}: #{inspect(MapSet.to_list(new))}"
    end
  end

  describe "CRUD-PLAN §4E: blocks that arrive working" do
    test "a checklist brings a tick guests may use" do
      ast = insert("checklist")
      [node] = ast["screens"]["main"]["children"]
      action = ast["actions"][node["action_id"]]
      assert action["type"] == "array_toggle_field"
      assert action["open_to"] == "everyone"
      assert ast["state"]["checklist"] == []
    end

    test "a schedule brings its agenda pointer, and a page with one is not offered a second" do
      ast = insert("schedule")
      assert ast["agenda"]["source"] == "schedule"
      assert Autogenesis.Agenda.spec(ast).source == "schedule"

      ids = fn a -> Enum.map(InsertTemplates.palette_for(%{raw_code: Jason.encode!(a), lifecycle: "dated"}), & &1["id"]) end
      assert "schedule" in ids.(@empty)
      refute "schedule" in ids.(ast)
      assert {:error, _} = Autogenesis.Builds.Draft.apply_node_op(ast, "insert", ["screens", "main", "children", 0], "schedule", %{})
    end

    test "a date poll brings its vote load on mount" do
      ast = insert("date_poll")
      [load] = ast["on_mount"]
      assert ast["actions"][load]["type"] == "collection_query"
      assert ast["actions"][load]["collection"] == "date_votes"
    end

    test "sign-up slots: taking is compare-and-set for guests, freeing is the hosts'" do
      ast = insert("signup_slots")
      [node] = ast["screens"]["main"]["children"]
      take = ast["actions"][node["book_action"]]
      free = ast["actions"][node["free_action"]]
      assert take["match"] == %{"id" => "$action_payload.id", "available" => true}
      assert take["open_to"] == "everyone"
      assert free["host_only"] == true
    end

    test "a second copy gets fresh names and never shares the first's data" do
      twice = "checklist" |> insert() |> then(&insert("checklist", &1))
      [a, b] = twice["screens"]["main"]["children"]
      refute a["data_source"] == b["data_source"]
      refute a["action_id"] == b["action_id"]
      assert map_size(twice["actions"]) == 2
    end

    test "the blocks are hosts-editable lists (CRUD-PLAN §4D)" do
      for id <- ~w(checklist schedule date_poll signup_slots) do
        ast = insert(id)
        [node] = ast["screens"]["main"]["children"]
        assert {:ok, _} = Autogenesis.HostEditors.source_key(ast, node), "#{id} has no host editor"
      end
    end
  end

  test "hidden entries are not offered" do
    ids = Enum.map(InsertTemplates.palette(), & &1["id"])
    for id <- ~w(codeblock milestones columns waitlist reviews currently social_row calculator minesweeper slide_merge sliding_puzzle),
        do: refute(id in ids, "#{id} is still offered")

    assert "countdown_to" in ids
    assert Enum.count(ids, &(&1 == "poll")) == 1
  end

  test "the Games group is hidden whole, and its blocks still materialize" do
    palette = InsertTemplates.palette()
    refute Enum.any?(palette, &(&1["group"] == "Games")), "a Games tile is still offered"

    # Hidden, not deleted: a page or an edit that names one still gets it.
    for id <- ~w(timer interval_timer dice spinwheel tictactoe connectfour memory carddeck) do
      refute Enum.any?(palette, &(&1["id"] == id)), "#{id} is still offered"
      assert {:ok, %{"type" => _}, _} = InsertTemplates.materialize(id, @empty), "#{id} no longer materializes"
    end
  end

  test "palette_for drops a second RSVP, date block and vote – and offers the vote tiles on a dated event" do
    page = fn children ->
      Jason.encode!(put_in(@empty, ["screens", "main", "children"], children))
    end

    ids = fn build -> Enum.map(InsertTemplates.palette_for(build), & &1["id"]) end

    bare = %{raw_code: page.([]), lifecycle: "dated"}
    assert "rsvp" in ids.(bare) and "next_up" in ids.(bare)
    # GROUP-PICKS (2026-09-13): the tiles are "platform" tier now — on a dated
    # event the tap asks to let the group pick, so they ARE offered there.
    assert "date_poll" in ids.(bare) and "place_vote" in ids.(bare)

    full = %{raw_code: page.([%{"type" => "Rsvp"}, %{"type" => "NextUp"}]), lifecycle: "tbd"}
    refute "rsvp" in ids.(full)
    refute "next_up" in ids.(full)
    assert "date_poll" in ids.(full)

    polled = %{raw_code: page.([%{"type" => "DatePoll"}]), lifecycle: "tbd"}
    refute "date_poll" in ids.(polled)

    place = %{"source" => "places", "votes" => "v", "vote_key" => "p", "settles" => "place"}
    placed = %{raw_code: Jason.encode!(Map.put(Jason.decode!(page.([])), "poll", [place])), lifecycle: "dated"}
    refute "place_vote" in ids.(placed)
    # §3b: an ordinary poll on the page does not stand the place vote down.
    polled = %{raw_code: Jason.encode!(Map.put(Jason.decode!(page.([])), "poll", [Map.delete(place, "settles")])), lifecycle: "dated"}
    assert "place_vote" in ids.(polled)
    refute "place_vote" in ids.(%{raw_code: page.([]), lifecycle: "dated", channel: "virtual"})

    for t <- InsertTemplates.palette(), t["id"] in ~w(date_poll place_vote),
        do: assert(t["tier"] == "platform", "#{t["id"]} must switch the fact, not insert a block")
  end

  test "no em dash in copy a block drops onto the page" do
    for t <- InsertTemplates.palette(), t["tier"] == "instant" do
      {:ok, node, seeds} = InsertTemplates.materialize(t["id"], @empty)
      text = Jason.encode!([node, seeds])
      refute String.contains?(text, "—"), "#{t["id"]} drops an em dash"
    end
  end
end
