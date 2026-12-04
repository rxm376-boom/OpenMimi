defmodule Autogenesis.ScopedFragmentTest do
  @moduledoc """
  ONE-PASS N1 — the fragment contract.

  `apply_fragment/2` is the half that runs at the WRITE, which is where a
  concurrent addition is either safe or silently destructive. These are the
  guarantees the whole concurrency model rests on:

    * a fragment lands against the tree AS IT STANDS, not against the snapshot
      it was planned from;
    * two fragments do not lose each other, in either order;
    * every gate the one-shot path ran still runs — a vanished anchor and a
      name collision both escalate rather than landing something wrong.

  Pure: no DB, no model. `attempt_fragment/3` is the model half and is not
  exercised here.

  NOTE ON "either order". The guarantee is that both additions are PRESENT, not
  that the two documents are byte-identical: two fragments anchored at the same
  node legitimately interleave differently, and `canonicalize/1` stamps a fresh
  random nid on each new subtree. No-lost-update is the property; byte-equality
  is not, and asserting it would be asserting something false.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{ScopedEdit, StructuralEdit, Templates}

  setup do
    ast =
      "event-rsvp"
      |> Templates.get_by_slug()
      |> Map.fetch!("ast")
      |> Templates.materialize_ast()

    index = StructuralEdit.node_index(ast)
    refute index == [], "the fixture template indexed to nothing — fixture is wrong, not the code"

    {:ok, ast: ast, index: index}
  end

  # A minimal, valid addition: one Text node bound to the one state key it
  # brings with it. Bound rather than literal so the new key is READ by the
  # tree — an orphan state key is the kind of thing a validator may reject, and
  # this test is about the splice, not about smuggling a defect past it.
  defp fragment(anchor_nid, tag) do
    %{
      "anchor_nid" => anchor_nid,
      "position" => "after",
      "subtree" => %{"type" => "Text", "content" => "$state.frag_#{tag}"},
      "new_state" => %{"frag_#{tag}" => "seed #{tag}"},
      "new_actions" => %{},
      "new_derived" => %{},
      "summary" => "Added #{tag}"
    }
  end

  defp decode!({:ok, json, _summary}), do: Jason.decode!(json)

  defp nids(ast), do: ast |> StructuralEdit.node_index() |> Enum.map(& &1["nid"]) |> MapSet.new()

  # UX-AUDIT-3 H2: on a series an addition says which of its OWN new keys
  # reset each round, and they join the page's epochs block. Mirrored on
  # whether the plan named any.
  describe "per-round keys" do
    test "an addition's per-round keys join the epochs block", %{ast: ast, index: index} do
      anchor = hd(index)["nid"]
      frag = Map.put(fragment(anchor, "score"), "per_round", ["frag_score"])

      merged = decode!(ScopedEdit.apply_fragment(Map.delete(ast, "epochs"), frag))
      assert merged["epochs"]["state"] == ["frag_score"]
    end

    test "no per-round keys, no epochs block", %{ast: ast, index: index} do
      anchor = hd(index)["nid"]
      merged = decode!(ScopedEdit.apply_fragment(Map.delete(ast, "epochs"), fragment(anchor, "total")))
      refute Map.has_key?(merged, "epochs")
    end

    test "an existing block keeps its keys, and a bare list becomes the map it means" do
      assert ScopedEdit.merge_per_round(%{"epochs" => %{"state" => ["a"], "collections" => ["c"]}}, ["b"])["epochs"] ==
               %{"state" => ["a", "b"], "collections" => ["c"]}

      assert ScopedEdit.merge_per_round(%{"epochs" => ["a"]}, ["b"])["epochs"] == %{"state" => ["a", "b"]}
    end

    test "only keys the addition seeds may be named" do
      assert ScopedEdit.per_round_keys(["mine", "theirs", 3], %{"mine" => 0}) == ["mine"]
    end
  end

  describe "apply_fragment/2" do
    test "splices the subtree and merges its state additively", %{ast: ast, index: index} do
      anchor = hd(index)["nid"]
      before_nids = nids(ast)

      result = ScopedEdit.apply_fragment(ast, fragment(anchor, "a"))
      assert {:ok, json, "Added a"} = result

      merged = Jason.decode!(json)
      assert merged["state"]["frag_a"] == "seed a"
      assert String.contains?(json, "$state.frag_a")
      # The region really is a new node, not a rewritten one.
      assert MapSet.size(nids(merged)) == MapSet.size(before_nids) + 1
      # And nothing the fragment did not name was dropped.
      for {k, v} <- ast["state"], do: assert(merged["state"][k] == v)
    end

    test "accepts the AST as JSON as well as a map", %{ast: ast, index: index} do
      anchor = hd(index)["nid"]
      from_map = decode!(ScopedEdit.apply_fragment(ast, fragment(anchor, "a")))
      from_json = decode!(ScopedEdit.apply_fragment(Jason.encode!(ast), fragment(anchor, "a")))

      assert from_map["state"] == from_json["state"]
    end
  end

  describe "no lost update — the concurrency guarantee" do
    test "two fragments both land, whichever order they arrive in", %{ast: ast, index: index} do
      # Different anchors, so this is the ordinary case: two suggestions the
      # host accepted at once, planned against the same v1, landing whenever
      # their calls happen to finish.
      [a1, a2] = index |> Enum.take(2) |> Enum.map(& &1["nid"])
      refute a1 == a2

      f1 = fragment(a1, "one")
      f2 = fragment(a2, "two")

      forward =
        ast
        |> ScopedEdit.apply_fragment(f1)
        |> decode!()
        |> ScopedEdit.apply_fragment(f2)
        |> decode!()

      backward =
        ast
        |> ScopedEdit.apply_fragment(f2)
        |> decode!()
        |> ScopedEdit.apply_fragment(f1)
        |> decode!()

      # BOTH present in BOTH orders. Asserted per document rather than by
      # comparing the two, because two silently-escalated additions would make
      # the documents match each other perfectly.
      for doc <- [forward, backward] do
        assert doc["state"]["frag_one"] == "seed one"
        assert doc["state"]["frag_two"] == "seed two"
        json = Jason.encode!(doc)
        assert String.contains?(json, "$state.frag_one")
        assert String.contains?(json, "$state.frag_two")
      end

      # Same page either way, down to the state map.
      assert forward["state"] == backward["state"]
    end
  end

  describe "the gates still run at the write" do
    test "a fragment whose anchor is gone escalates", %{ast: ast, index: index} do
      anchor = hd(index)["nid"]
      frag = fragment(anchor, "a")

      # It works on the intact tree, so the escalation below is caused by the
      # missing anchor and not by a bad fixture.
      assert {:ok, _, _} = ScopedEdit.apply_fragment(ast, frag)

      orphaned = %{frag | "anchor_nid" => "nid_that_never_existed"}
      assert :escalate = ScopedEdit.apply_fragment(ast, orphaned)
    end

    test "a fragment that would redefine existing state escalates", %{ast: ast, index: index} do
      existing = ast["state"] |> Map.keys() |> hd()
      anchor = hd(index)["nid"]

      frag = %{fragment(anchor, "a") | "new_state" => %{existing => "clobbered"}}
      assert :escalate = ScopedEdit.apply_fragment(ast, frag)
      # Untouched: the caller still holds the document it passed in.
      refute ast["state"][existing] == "clobbered"
    end

    test "a sibling addition's name is seen too — this is the case N2 closes",
         %{ast: ast, index: index} do
      [a1, a2] = index |> Enum.take(2) |> Enum.map(& &1["nid"])

      # Both planned against v1, so neither's contract summary could know about
      # the other. They picked the same key.
      first = fragment(a1, "clash")
      second = %{fragment(a2, "other") | "new_state" => %{"frag_clash" => "second seed"}}

      after_first = decode!(ScopedEdit.apply_fragment(ast, first))
      assert after_first["state"]["frag_clash"] == "seed clash"

      # Escalates rather than overwriting the first addition's key, which is
      # the safe outcome — and the reason name reservation (ONE-PASS N2) has to
      # happen BEFORE the calls fire, since escalating here means the host's
      # accepted suggestion silently did nothing.
      assert :escalate = ScopedEdit.apply_fragment(after_first, second)
    end
  end

  # The Undo on the "Added …" notice (Sep 17 2026). It works on the page as it
  # is NOW, so a sibling that landed in between must survive it.
  describe "undo — remove_fragment/3" do
    test "finds the block an addition put in", %{ast: ast, index: index} do
      json = Jason.encode!(ast)
      {:ok, after_json, _} = ScopedEdit.apply_fragment(json, fragment(hd(index)["nid"], "a"))

      nid = ScopedEdit.added_root_nid(json, after_json)
      assert is_binary(nid)
      refute MapSet.member?(nids(ast), nid)
      assert Enum.find(StructuralEdit.node_index(Jason.decode!(after_json)), &(&1["nid"] == nid))["type"] == "Text"
    end

    test "takes out exactly that block and its names", %{ast: ast, index: index} do
      json = Jason.encode!(ast)
      {:ok, after_json, _} = ScopedEdit.apply_fragment(json, fragment(hd(index)["nid"], "a"))
      nid = ScopedEdit.added_root_nid(json, after_json)

      assert {:ok, undone} = ScopedEdit.remove_fragment(after_json, nid, %{"state" => ["frag_a"]})
      doc = Jason.decode!(undone)

      refute Map.has_key?(doc["state"], "frag_a")
      refute String.contains?(undone, "$state.frag_a")
      # Every node the page had before is still there, and nothing else is.
      assert nids(doc) == nids(Jason.decode!(after_json)) |> MapSet.delete(nid)
    end

    test "a sibling that landed afterwards survives the undo", %{ast: ast, index: index} do
      [a1, a2] = index |> Enum.take(2) |> Enum.map(& &1["nid"])
      json = Jason.encode!(ast)
      {:ok, one, _} = ScopedEdit.apply_fragment(json, fragment(a1, "one"))
      nid_one = ScopedEdit.added_root_nid(json, one)
      {:ok, both, _} = ScopedEdit.apply_fragment(one, fragment(a2, "two"))

      assert {:ok, undone} = ScopedEdit.remove_fragment(both, nid_one, %{"state" => ["frag_one"]})
      doc = Jason.decode!(undone)

      refute Map.has_key?(doc["state"], "frag_one")
      assert doc["state"]["frag_two"] == "seed two"
      assert String.contains?(undone, "$state.frag_two")
    end

    test "a name something else now uses is kept", %{ast: ast, index: index} do
      json = Jason.encode!(ast)
      {:ok, after_json, _} = ScopedEdit.apply_fragment(json, fragment(hd(index)["nid"], "a"))
      nid = ScopedEdit.added_root_nid(json, after_json)

      # The host wired a second block to the new key after it landed.
      rewired =
        after_json
        |> Jason.decode!()
        |> ScopedEdit.apply_fragment(%{
          fragment(hd(index)["nid"], "b")
          | "subtree" => %{"type" => "Text", "content" => "$state.frag_a"},
            "new_state" => %{}
        })
        |> decode!()

      assert {:ok, undone} = ScopedEdit.remove_fragment(Jason.encode!(rewired), nid, %{"state" => ["frag_a"]})
      assert Jason.decode!(undone)["state"]["frag_a"] == "seed a"
    end

    test "a block that is no longer there cannot be undone", %{ast: ast} do
      assert :escalate = ScopedEdit.remove_fragment(Jason.encode!(ast), "nid_that_never_existed", %{})
    end
  end

  describe "reserved names (ONE-PASS N2)" do
    test "the contract lists existing state, actions and derived keys", %{ast: ast} do
      c = ScopedEdit.contract_summary(ast)

      existing = ast["state"] |> Map.keys() |> MapSet.new()
      listed = c["state_keys"] |> Enum.map(& &1["key"]) |> MapSet.new()
      assert MapSet.subset?(existing, listed)
      # Shapes are inferred, not invented: a real key never reads as reserved.
      refute Enum.any?(c["state_keys"], &(&1["shape"] == "reserved"))
    end

    test "a name claimed by an addition still in flight reads as already taken", %{ast: ast} do
      taken = %{state: ["sibling_rows"], actions: ["sibling_add"], derived: ["sibling_count"]}
      c = ScopedEdit.contract_summary(ast, taken)

      assert %{"key" => "sibling_rows", "shape" => "reserved"} in c["state_keys"]
      assert %{"id" => "sibling_add", "type" => "reserved"} in c["action_ids"]
      assert "sibling_count" in c["derived_keys"]

      # It is presented as taken WITHOUT becoming part of the document: the
      # registry of in-flight additions is not a place state comes from.
      refute Map.has_key?(ast["state"], "sibling_rows")
    end

    test "reserved names do not displace the real ones", %{ast: ast} do
      plain = ScopedEdit.contract_summary(ast)
      with_taken = ScopedEdit.contract_summary(ast, %{state: ["sibling_rows"]})

      assert length(with_taken["state_keys"]) == length(plain["state_keys"]) + 1
      assert with_taken["action_ids"] == plain["action_ids"]
      assert with_taken["collections"] == plain["collections"]
      assert with_taken["screens"] == plain["screens"]
    end

    test "a malformed registry costs nothing — it must never crash planning", %{ast: ast} do
      plain = ScopedEdit.contract_summary(ast)

      for junk <- [%{}, %{state: nil}, %{state: [nil, "", :atom]}, %{other: ["x"]}, "not a map"] do
        assert ScopedEdit.contract_summary(ast, junk)["state_keys"] == plain["state_keys"],
               "registry #{inspect(junk)} changed the contract"
      end
    end
  end
end
