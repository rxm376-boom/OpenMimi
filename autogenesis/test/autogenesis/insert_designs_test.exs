defmodule Autogenesis.InsertDesignsTest do
  @moduledoc """
  READY DESIGNS (COMPONENT-CONTRACT-PLAN §6, Sep 24 2026).

  The cover, the bring list, the schedule, the poll and the host's FAQ each
  come in a few ready designs, every one an instant recipe — no model call,
  valid by construction. What is pinned here:

    * every design materializes, and lands through the REAL insert door
      (`Draft.apply_node_op/5`, the one edit mode uses) without introducing a
      single `ValidatorSuite` error — the same gate the channel applies;
    * the designs of a part differ in LAYOUT, not in a colour;
    * the bring list and the poll are instant now and declare their pointers,
      and they WORK: a guest's claim is theirs, a second guest cannot take it,
      only the holder hands it back; one vote each, and the platform reads the
      leader;
    * every old template id materializes exactly as it did;
    * `palette_for/1` hides every design of a part the page already has.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{ActionExecutor, Claims, ClaimsValidator, InsertTemplates, Poll, PollValidator, ValidatorSuite}
  alias Autogenesis.Builds.Draft

  @empty %{"state" => %{}, "screens" => %{"main" => %{"type" => "Page", "children" => []}}}

  # A minimal EVENT page: what a shell opens with, an RSVP and the date and place.
  @event %{
    "state" => %{},
    "screens" => %{"main" => %{"type" => "Page", "children" => [%{"type" => "Rsvp"}, %{"type" => "NextUp"}]}}
  }

  @parts ~w(hero page_header bring_list schedule poll faq)
  @pointers %{"bring_list" => "claims", "schedule" => "agenda"}

  defp all_designs, do: for(p <- @parts, d <- InsertTemplates.designs(p), do: {p, d["id"]})

  defp insert(id, ast \\ @event) do
    at = length(get_in(ast, ["screens", "main", "children"]))
    Draft.apply_node_op(ast, "insert", ["screens", "main", "children", at], id, %{})
  end

  defp insert!(id, ast \\ @event) do
    {:ok, out} = insert(id, ast)
    out
  end

  defp last_block(ast), do: ast |> get_in(["screens", "main", "children"]) |> List.last()

  # The shape of a block with every value but the types stripped: what the
  # host SEES laid out, independent of words and colours.
  defp skeleton(%{"type" => t} = node) do
    kids =
      node
      |> Map.drop(["type"])
      |> Map.values()
      |> Enum.flat_map(&skeleton_children/1)

    {t, kids}
  end

  defp skeleton_children(%{"type" => _} = n), do: [skeleton(n)]
  defp skeleton_children(l) when is_list(l), do: Enum.flat_map(l, &skeleton_children/1)
  defp skeleton_children(m) when is_map(m), do: m |> Map.values() |> Enum.flat_map(&skeleton_children/1)
  defp skeleton_children(_), do: []

  describe "the library" do
    test "every part the plan names comes in three or four designs, the old id first" do
      for part <- @parts do
        ids = Enum.map(InsertTemplates.designs(part), & &1["id"])
        assert length(ids) in 3..4, "#{part} has #{length(ids)} designs"
        assert hd(ids) == part, "#{part}'s default design must keep the part's own id"
        assert Enum.all?(tl(ids), &String.starts_with?(&1, part <> ".")), "#{part}: #{inspect(ids)}"
        assert Enum.all?(ids, &(InsertTemplates.part_of(&1) == part))
      end
    end

    test "the palette offers each design by id and label" do
      palette = InsertTemplates.palette()

      for part <- @parts do
        entry = Enum.find(palette, &(&1["id"] == part))
        assert entry, "#{part} is not offered"
        assert entry["tier"] == "instant"

        for d <- entry["designs"] do
          assert is_binary(d["id"]) and is_binary(d["label"]) and d["label"] != ""
        end

        assert Enum.map(entry["designs"], & &1["id"]) == Enum.map(InsertTemplates.designs(part), & &1["id"])
      end

      # A part with one look carries no picker.
      refute Map.has_key?(Enum.find(palette, &(&1["id"] == "text")), "designs")
    end

    test "labels read like the product: short, en dashes, no component names" do
      for part <- @parts, d <- InsertTemplates.designs(part) do
        text = d["label"] <> " " <> d["hint"]
        refute String.contains?(text, "—"), "#{d["id"]}: em dash"
        refute text =~ ~r/\b(phone|app|page)\b/i, "#{d["id"]}: #{text}"
        refute text =~ ~r/\b(HeroCard|Agenda|Flex|Band|Accordion|KeyValue|Chip)\b/, "#{d["id"]}: #{text}"
        assert String.length(d["label"]) <= 24, "#{d["id"]}: label too long"
      end
    end

    test "every design materializes" do
      for {_part, id} <- all_designs() do
        assert {:ok, %{"type" => _, "nid" => _}, seeds, extras} = InsertTemplates.materialize_fragment(id, @empty),
               "#{id} does not materialize"

        assert is_map(seeds) and is_map(extras)
      end
    end

    test "every design lands through the real insert door without a validator error" do
      for page <- [@empty, @event], {_part, id} <- all_designs() do
        base = ValidatorSuite.flat(page)
        assert {:ok, ast} = insert(id, page), "#{id} was refused"
        new = MapSet.difference(ValidatorSuite.flat(ast), base)
        assert MapSet.size(new) == 0, "#{id}: #{inspect(MapSet.to_list(new))}"
      end
    end

    test "the designs of a part differ in layout, not only in a colour" do
      for part <- @parts do
        shapes =
          for d <- InsertTemplates.designs(part) do
            {:ok, node, _, _} = InsertTemplates.materialize_fragment(d["id"], @empty)
            skeleton(node)
          end

        assert length(Enum.uniq(shapes)) == length(shapes), "two #{part} designs have the same layout"
      end
    end

    test "every word lands tap-editable or in the translation table" do
      table = Autogenesis.ScaffoldCopy.table("es")

      for {_part, id} <- all_designs() do
        {:ok, node, seeds, _} = InsertTemplates.materialize_fragment(id, @empty)
        words = Autogenesis.ScaffoldCopy.translatable(node) ++ Autogenesis.ScaffoldCopy.seed_copy(seeds)
        missing = Enum.reject(words, &Map.has_key?(table, &1))
        assert missing == [], "#{id} ships English with no Spanish: #{inspect(missing)}"
        refute String.contains?(Jason.encode!([node, seeds]), "—"), "#{id} drops an em dash"
      end
    end

    test "a picture in a design is bound to state, so the host gets the upload tile" do
      for id <- ~w(hero.photo hero.split) do
        {:ok, node, seeds, _} = InsertTemplates.materialize_fragment(id, @empty)
        [img] = for %{"type" => "Image"} = i <- node["children"], do: i
        assert "$state." <> k = img["src"]
        assert seeds[k] == ""
      end

      # Two covers never share a photo.
      twice = "hero.photo" |> insert!() |> then(&insert!("hero.split", &1))
      srcs = for %{"type" => "Image", "src" => s} <- List.flatten(Enum.map(get_in(twice, ["screens", "main", "children"]), &(&1["children"] || []))), do: s
      assert length(Enum.uniq(srcs)) == 2
    end
  end

  describe "old ids work exactly as before" do
    test "the cover, the page header and the schedule keep their recipes" do
      {:ok, hero, hs, _} = InsertTemplates.materialize_fragment("hero", @empty)
      assert Map.delete(hero, "nid") == %{"type" => "HeroCard", "title" => "$state._c1", "subtitle" => "$state._c2", "height" => 220, "scrim" => 0.35}
      assert hs == %{"_c1" => "Headline", "_c2" => "One line of context underneath."}

      {:ok, ph, _, _} = InsertTemplates.materialize_fragment("page_header", @empty)
      assert Map.delete(ph, "nid") == %{
               "type" => "PageHeader",
               "overline" => "$state._c1",
               "title" => "$state._c2",
               "subtitle" => "$state._c3",
               "back" => false
             }

      {:ok, agenda, seeds, extras} = InsertTemplates.materialize_fragment("schedule", @empty)
      assert agenda["type"] == "Agenda" and agenda["data_source"] == "$state.schedule"
      assert seeds == %{"schedule" => []}
      assert extras == %{"pointers" => %{"agenda" => %{"source" => "schedule", "at" => "at", "title" => "title", "detail" => "place"}}}
    end

    test "every palette id still materializes" do
      for t <- InsertTemplates.palette(), t["tier"] == "instant" do
        assert {:ok, _, _} = InsertTemplates.materialize(t["id"], @empty), "#{t["id"]}"
      end
    end

    test "an unknown design is refused like any unknown id" do
      assert :error = InsertTemplates.materialize("hero.nope", @empty)
      assert {:error, _} = insert("schedule.nope")
    end
  end

  describe "the bring list is instant and really claims" do
    test "instant, with no prompt, and every design declares the claims pointer" do
      entry = Enum.find(InsertTemplates.palette(), &(&1["id"] == "bring_list"))
      assert entry["tier"] == "instant"
      refute Map.has_key?(entry, "prompt_stub")

      for d <- InsertTemplates.designs("bring_list") do
        ast = insert!(d["id"])
        assert :ok = ClaimsValidator.validate(ast)
        spec = Claims.spec(ast)
        assert spec.holder == "claimed_by_name" and spec.holder_key == "claimed_by", d["id"]
        assert ast["state"][spec.source] == []
      end
    end

    test "a guest's claim is theirs; the next guest cannot take it; only they hand it back" do
      ast = insert!("bring_list")
      spec = Claims.spec(ast)
      k = spec.source
      [claim] = for {n, %{"type" => "array_update", "open_to" => "everyone", "match" => _}} <- ast["actions"], do: n
      [release] = for {n, %{"own_only" => true}} <- ast["actions"], do: n
      [add] = for {n, %{"type" => "array_push"}} <- ast["actions"], do: n
      assert ast["actions"][add]["host_only"] == true

      draft = ast["local"] |> Map.keys() |> hd()
      host = %{"caller_id" => "h1", "caller_name" => "Host", "is_owner" => true, "ast" => ast, "local_state" => %{draft => "Ice"}}
      ana = %{"caller_id" => "u1", "caller_name" => "Ana", "ast" => ast}
      bo = %{"caller_id" => "u2", "caller_name" => "Bo", "ast" => ast}

      run = fn state, name, ctx, payload ->
        ActionExecutor.execute(Map.put(ast["actions"][name], "payload", payload), state, ctx) |> elem(0)
      end

      s = run.(ast["state"], add, host, nil)
      [%{"id" => id, "label" => "Ice", "claimed_by_name" => ""}] = s[k]

      s = run.(s, claim, ana, id)
      s = run.(s, claim, bo, id)
      [row] = s[k]
      assert row["claimed_by_name"] == "Ana" and row["claimed_by"] == "u1", "the second claim took it"

      # The platform reads the same row the page shows.
      [item] = Claims.parse_items(s[k], [], spec)
      assert item.claimed? and item.holders == ["Ana"]
      assert [%{name: "Ana", key: "u1"}] = item.people

      # Bo cannot hand back Ana's claim; Ana can.
      s = run.(s, release, bo, id)
      assert hd(s[k])["claimed_by"] == "u1"
      s = run.(s, release, ana, id)
      assert hd(s[k])["claimed_by_name"] == ""

      # The row view marks the holder's own row, which is what shows them
      # "Hand it back" and nobody else.
      s = run.(s, claim, bo, id)
      [view] = Map.keys(ast["derived_keys"])
      seen_by = fn ctx -> Autogenesis.ActionExecutor.Values.recompute_derived_keys(Map.put(s, "$context", ctx), ast)[view] end
      assert [%{"is_mine" => true}] = seen_by.(bo)
      assert [%{"is_mine" => false}] = seen_by.(ana)
    end

    test "every look draws the claim, the hand-back and the hosts' add" do
      for d <- InsertTemplates.designs("bring_list") do
        ast = insert!(d["id"])
        text = Jason.encode!(last_block(ast))

        for {name, _} <- ast["actions"] do
          assert String.contains?(text, ~s("#{name}")), "#{d["id"]} never fires #{name}"
        end

        assert text =~ ~s("own_field":"claimed_by"), "#{d["id"]}: the hand-back is not the holder's"
      end
    end
  end

  describe "the poll is instant and counts one vote each" do
    test "instant, and every design declares the poll pointer" do
      entry = Enum.find(InsertTemplates.palette(), &(&1["id"] == "poll"))
      assert entry["tier"] == "instant"
      refute Map.has_key?(entry, "prompt_stub")

      for d <- InsertTemplates.designs("poll") do
        ast = insert!(d["id"])
        assert :ok = PollValidator.validate(ast)
        assert %{vote_key: "option_id", settles: nil} = Poll.spec(ast)
      end
    end

    test "one vote each, a second tap takes it back, and the platform reads the leader" do
      ast = insert!("poll")
      spec = Poll.spec(ast)
      [vote] = for {n, %{"type" => "vote"}} <- ast["actions"], do: n
      [add] = for {n, %{"type" => "array_push"}} <- ast["actions"], do: n
      draft = ast["local"] |> Map.keys() |> hd()

      run = fn state, name, ctx, payload ->
        ActionExecutor.execute(Map.put(ast["actions"][name], "payload", payload), state, Map.put(ctx, "ast", ast)) |> elem(0)
      end

      host = fn choice -> %{"caller_id" => "h1", "caller_name" => "Host", "is_owner" => true, "local_state" => %{draft => choice}} end
      s = run.(ast["state"], add, host.("Tacos"), nil)
      s = run.(s, add, host.("Pizza"), nil)
      [%{"id" => tacos}, %{"id" => pizza}] = s[spec.source]

      s = run.(s, vote, %{"caller_id" => "u1"}, %{"id" => tacos})
      s = run.(s, vote, %{"caller_id" => "u1"}, %{"id" => tacos})
      assert s[spec.votes] == [], "the same choice again should take the vote back"

      s = run.(s, vote, %{"caller_id" => "u1"}, %{"id" => pizza})
      s = run.(s, vote, %{"caller_id" => "u1"}, %{"id" => tacos})
      s = run.(s, vote, %{"caller_id" => "u2"}, %{"id" => tacos})
      assert length(s[spec.votes]) == 2, "one person, one vote"

      standings = Poll.tally(s[spec.source], s[spec.votes], spec)
      assert standings.leader.label == "Tacos" and standings.leader.count == 2
    end
  end

  describe "once per event covers every design" do
    defp offered(ast) do
      InsertTemplates.palette_for(%{raw_code: Jason.encode!(ast), lifecycle: "dated"}) |> Enum.map(& &1["id"])
    end

    # DAYS-AND-SLOTS-PLAN §B7 (Sep 29 2026): the bring list left this rule –
    # a page may declare several lists, so it is the schedule alone now.
    test "a page with one hides the part, whichever design it came from, and refuses the rest" do
      for {part, pointer} <- Map.delete(@pointers, "bring_list"), d <- InsertTemplates.designs(part) do
        assert part in offered(@event)
        ast = insert!(d["id"])
        assert Map.has_key?(ast, pointer)
        refute part in offered(ast), "#{d["id"]} left #{part} on offer"

        for other <- InsertTemplates.designs(part) do
          assert {:error, _} = insert(other["id"], ast), "#{other["id"]} landed a second #{pointer}"
        end
      end
    end

    # DAYS-AND-SLOTS-PLAN §B7: a second bring list, in any look, joins the
    # page's lists – each its own source – and the part stays on offer.
    test "the bring list stays on offer, and a second is its own list" do
      for d <- InsertTemplates.designs("bring_list") do
        one = insert!("bring_list")
        assert %{"source" => first} = one["claims"]
        assert "bring_list" in offered(one)

        two = insert!(d["id"], one)
        assert [%{"source" => ^first}, %{"source" => second}] = two["claims"]
        refute first == second
        assert :ok = Autogenesis.ClaimsValidator.validate(two)
        assert length(Autogenesis.Claims.specs(two)) == 2
      end
    end

    # COMPONENT-CONTRACT-PLAN §3b: an event carries several votes. The poll
    # stays on offer after one lands, and a second lands beside the first as a
    # vote of its own – its own options, its own votes, its own entry.
    test "the poll stays on offer, and a second is its own vote" do
      one = insert!("poll")
      assert "poll" in offered(one)

      two = insert!("poll.cards", one)
      assert [first, second] = two["poll"]
      refute first["source"] == second["source"]
      refute first["votes"] == second["votes"]
      assert :ok = PollValidator.validate(two)
      assert "poll" in offered(two)
    end

    test "a place vote on the page leaves the poll on offer" do
      placed = Map.put(@event, "poll", [%{"source" => "places", "votes" => "v", "vote_key" => "p", "settles" => "place"}])
      assert "poll" in offered(placed)
    end

    test "parts with no pointer stay on offer" do
      ast = "hero.photo" |> insert!() |> then(&insert!("faq.cards", &1))
      assert "hero" in offered(ast) and "faq" in offered(ast)
    end
  end
end
