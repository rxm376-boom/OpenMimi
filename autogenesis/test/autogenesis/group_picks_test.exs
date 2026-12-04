defmodule Autogenesis.GroupPicksTest do
  use ExUnit.Case, async: true

  alias Autogenesis.ValidatorSuite

  @empty %{"state" => %{}, "screens" => %{"main" => %{"type" => "Page", "children" => []}}}

  defp insert(id, ast \\ @empty) do
    Autogenesis.Builds.Draft.apply_node_op(ast, "insert", ["screens", "main", "children", 0], id, %{})
  end

  describe "the three vote blocks" do
    for id <- ~w(group_pick_day group_pick_night group_pick_place) do
      test "#{id} inserts through the real path and adds no validator error" do
        base = ValidatorSuite.flat(@empty)
        assert {:ok, ast} = insert(unquote(id))
        new = MapSet.difference(ValidatorSuite.flat(ast), base)
        assert MapSet.size(new) == 0, inspect(MapSet.to_list(new))
      end
    end

    # THE PLACE VOTE IS A PRIMITIVE (owner, Sep 25 2026): one PlaceVote the
    # platform draws and writes – no pointer, no lists, no lock button. The
    # page only declares its collection and loads it, as for a DatePoll.
    test "the place vote is one PlaceVote whose collection the page declares and loads" do
      {:ok, ast} = insert("group_pick_place")
      assert ast["poll"] == nil
      assert [collection] = Autogenesis.PlaceVote.collections(ast)
      assert ast["state"][collection] == []
      assert [load] = ast["on_mount"]
      assert %{"type" => "collection_query", "collection" => ^collection, "target" => ^collection} = ast["actions"][load]
      refute Jason.encode!(ast) =~ "__poll_lock__"
    end

    test "a second place vote is refused rather than giving guests two" do
      {:ok, ast} = insert("group_pick_place")
      assert {:error, _} = insert("group_pick_place", ast)
    end

    test "a place vote is refused beside a page's older pointer vote that settles the place" do
      legacy =
        Map.merge(@empty, %{
          "state" => %{"places" => [], "place_votes" => []},
          "poll" => [%{"source" => "places", "votes" => "place_votes", "vote_key" => "place_id", "settles" => "place"}]
        })

      assert {:error, _} = insert("group_pick_place", legacy)
    end

    test "the builder is told to keep ONE place vote" do
      {:ok, ast} = insert("group_pick_place")
      assert :ok = Autogenesis.PlaceVoteValidator.validate(ast)

      second = %{"type" => "PlaceVote", "collection" => "other_votes"}
      two = update_in(ast, ["screens", "main", "children"], &(&1 ++ [second]))
      assert {:error, [msg]} = Autogenesis.PlaceVoteValidator.validate(two)
      assert msg =~ "ONE PlaceVote"

      # The same vote repeated over the same rows (an audience fork) is one vote.
      same = %{"type" => "PlaceVote", "collection" => hd(Autogenesis.PlaceVote.collections(ast))}
      assert :ok = Autogenesis.PlaceVoteValidator.validate(update_in(ast, ["screens", "main", "children"], &(&1 ++ [same])))

      pointer = Map.put(ast, "poll", [%{"source" => "places", "votes" => "pv", "vote_key" => "place_id", "settles" => "place"}])
      assert {:error, [msg]} = Autogenesis.PlaceVoteValidator.validate(pointer)
      assert msg =~ "settles the place"
    end

    test "not offered in the add-block palette, and the date poll tile still is on a tbd page" do
      ids = fn l -> Enum.map(Autogenesis.InsertTemplates.palette_for(%{raw_code: Jason.encode!(@empty), lifecycle: l}), & &1["id"]) end
      assert "date_poll" in ids.("tbd")
    end

    test "not offered in the add-block palette" do
      ids = Enum.map(Autogenesis.InsertTemplates.palette(), & &1["id"])
      refute Enum.any?(ids, &String.starts_with?(&1, "group_pick_"))
    end
  end

  alias Autogenesis.GroupPicks

  defp page(children), do: %{"state" => %{}, "initial_screen" => "home", "screens" => %{"home" => %{"type" => "Page", "children" => children}}}
  defp kids(ast), do: ast["screens"]["home"]["children"]

  @band %{"type" => "Band", "background" => "accent", "children" => []}
  @section %{"type" => "Section", "title" => "Who's in", "children" => [%{"type" => "Rsvp"}]}

  describe "what an event owes" do
    test "a tbd day owes the day vote, a tbd repeat the night vote, a dated event nothing" do
      assert GroupPicks.wanted(%{lifecycle: "tbd", lifecycle_param: nil}) == ["day"]
      assert GroupPicks.wanted(%{lifecycle: "tbd", lifecycle_param: "recurring"}) == ["night"]
      assert GroupPicks.wanted(%{lifecycle: "dated", lifecycle_param: "2026-10-01"}) == []
    end
  end

  describe "directly under the opening" do
    test "after a masthead band" do
      {ast, added} = GroupPicks.ensure(page([@band, @section]), ["day"])
      assert Enum.map(kids(ast), & &1["type"]) == ["Band", "Section", "Section"]
      assert Enum.at(kids(ast), 1)["title"] == "When are we doing this?"
      assert added["day"]["nid"] == Enum.at(kids(ast), 1)["nid"]
    end

    test "first, on a page that opens on content (the platform's artwork band is the opening)" do
      {ast, _} = GroupPicks.ensure(page([@section]), ["place"])
      assert hd(kids(ast))["title"] == "Where should we go?"
    end

    test "a page that already has the instrument is left alone" do
      poll = %{"type" => "Section", "children" => [%{"type" => "DatePoll", "collection" => "v", "options" => "$state.d"}]}
      ast = page([@band, poll])
      assert GroupPicks.ensure(ast, ["day"]) == {ast, %{}}
    end

    test "two votes at once both land, the second above the first" do
      {ast, added} = GroupPicks.ensure(page([@band, @section]), ["day", "place"])
      assert Map.keys(added) |> Enum.sort() == ["day", "place"]
      assert Enum.map(kids(ast), & &1["title"]) |> Enum.take(3) == [nil, "Where should we go?", "When are we doing this?"]
    end
  end

  describe "taking back what the platform put there" do
    test "retract removes the section AND everything it brought, leaving the page as it was" do
      before = page([@band, @section])
      {ast, added} = GroupPicks.ensure(before, ["place"])
      back = GroupPicks.retract(ast, added["place"])

      assert kids(back) == kids(before)
      refute Map.has_key?(back, "poll")
      assert (back["actions"] || %{}) == %{}
      assert (back["derived_keys"] || %{}) == %{}
      assert (back["schemas"] || %{}) == %{}
      assert (back["on_mount"] || []) == []
    end

    # Walk, Journey 34 (Oct 3 2026): a trip host dragged an RSVP – with their
    # own "Where do you want to sleep?" question – and a heading in under the
    # date vote, into the platform's "Still open" section. Locking the day in
    # took the section back and the RSVP with it: gone from the page and the
    # saved event, so nobody could say they were coming. What the host put in
    # the section is theirs, and stays where the section was.
    test "retract keeps what the host added inside the section, where it stood" do
      before = page([@band, @section])
      {ast, added} = GroupPicks.ensure(before, ["day"])
      nid = added["day"]["nid"]
      heading = %{"type" => "Heading", "nid" => "h1", "content" => "Are you in?"}
      rsvp = %{"type" => "Rsvp", "nid" => "r1"}

      ast =
        update_in(ast, ["screens", "home", "children"], fn kids ->
          Enum.map(kids, fn
            %{"nid" => ^nid} = s -> Map.update!(s, "children", &(&1 ++ [heading, rsvp]))
            other -> other
          end)
        end)

      back = GroupPicks.retract(ast, added["day"])

      assert kids(back) == [@band, heading, rsvp, @section]
      refute Jason.encode!(back) =~ "DatePoll"
    end

    test "retract leaves a model-written poll it did not insert" do
      poll = %{"type" => "Section", "nid" => "model1", "children" => [%{"type" => "DatePoll"}]}
      ast = page([@band, poll])
      assert GroupPicks.retract(ast, %{"nid" => "other"}) == ast
    end

    test "the retracted page validates no worse than before the vote went in" do
      before = page([@band, @section])
      {ast, added} = GroupPicks.ensure(before, ["day", "night", "place"])

      back =
        Enum.reduce(Map.values(added), ast, &GroupPicks.retract(&2, &1))

      assert ValidatorSuite.flat(back) |> MapSet.difference(ValidatorSuite.flat(before)) |> MapSet.size() == 0
    end
  end

  describe "a restored version: our votes read off the tree, and the facts win" do
    defp sorted(rec), do: Map.new(rec, fn {k, v} -> {k, if(is_list(v), do: Enum.sort(v), else: v)} end)

    # A vote placed before the nid prefix: same section, an ordinary nid.
    defp legacy(ast), do: update_in(ast, ["screens", "home", "children"], fn kids -> Enum.map(kids, &unprefix/1) end)
    defp unprefix(%{"nid" => "gp_" <> _} = n), do: Map.put(n, "nid", "abcd1234")
    defp unprefix(n), do: n

    test "every vote the platform places carries its kind in the nid" do
      {ast, added} = GroupPicks.ensure(page([@band, @section]), ["day", "place"])
      assert String.starts_with?(added["day"]["nid"], "gp_day_")
      assert String.starts_with?(added["place"]["nid"], "gp_place_")
      assert Enum.sort(Enum.map(GroupPicks.platform_votes(ast), &elem(&1, 0))) == ["day", "place"]
    end

    for kind <- ~w(day night place) do
      test "the #{kind} record rebuilt from the tree is exactly the one the insert kept" do
        {ast, added} = GroupPicks.ensure(page([@band, @section]), [unquote(kind)])
        [{unquote(kind), node}] = GroupPicks.platform_votes(ast)
        assert sorted(GroupPicks.derive_record(ast, node)) == sorted(added[unquote(kind)])
      end
    end

    test "all three at once: each rebuilt record names only its own vote's names" do
      {ast, added} = GroupPicks.ensure(page([@band, @section]), ["day", "night", "place"])

      for {kind, node} <- GroupPicks.platform_votes(ast) do
        assert sorted(GroupPicks.derive_record(ast, node)) == sorted(added[kind])
      end
    end

    test "a vote the facts no longer owe comes out even when its record is long gone" do
      before = page([@band, @section])
      {ast, _} = GroupPicks.ensure(before, ["day", "place"])

      assert {back, %{}} = GroupPicks.restore(ast, [], %{})
      assert kids(back) == kids(before)
      refute Map.has_key?(back, "poll")
      assert (back["actions"] || %{}) == %{}
      assert (back["on_mount"] || []) == []
      assert ValidatorSuite.flat(back) |> MapSet.difference(ValidatorSuite.flat(before)) |> MapSet.size() == 0
    end

    test "a vote placed before the nid prefix is still recognised by its section" do
      before = page([@band, @section])
      {ast, _} = GroupPicks.ensure(before, ["day"])
      assert {back, %{}} = GroupPicks.restore(legacy(ast), [], %{})
      assert kids(back) == kids(before)
    end

    test "a restore is never read as the host deleting the vote: an owed vote missing from the tree goes back in" do
      {_ast, added} = GroupPicks.ensure(page([@band, @section]), ["day"])

      # The store still remembers the vote; the restored tree predates it.
      {back, inserted} = GroupPicks.restore(page([@band, @section]), ["day"], added)
      assert Enum.at(kids(back), 1)["title"] == "When are we doing this?"
      assert inserted["day"]["nid"] == Enum.at(kids(back), 1)["nid"]
    end

    test "an owed vote already on the page stays put and is recorded from the tree" do
      {ast, added} = GroupPicks.ensure(page([@band, @section]), ["night"])
      assert {^ast, inserted} = GroupPicks.restore(ast, ["night"], %{})
      assert sorted(inserted["night"]) == sorted(added["night"])
    end

    test "a model-written poll is not ours: never removed, and it still counts as the day's vote" do
      poll = %{"type" => "Section", "nid" => "model1", "title" => "Pick a day", "children" => [%{"type" => "DatePoll", "collection" => "v", "options" => "$state.d"}]}
      ast = page([@band, poll])
      assert GroupPicks.platform_votes(ast) == []
      assert GroupPicks.restore(ast, [], %{}) == {ast, %{}}
      assert GroupPicks.restore(ast, ["day"], %{}) == {ast, %{}}
    end

    test "a host who retitled our section made it theirs" do
      {ast, _} = GroupPicks.ensure(page([@band, @section]), ["day"])
      ast = ast |> legacy() |> update_in(["screens", "home", "children"], &List.update_at(&1, 1, fn s -> Map.put(s, "title", "Dates") end))
      assert GroupPicks.platform_votes(ast) == []
    end
  end
end
