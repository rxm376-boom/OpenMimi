defmodule Autogenesis.AgentDraftNodeEditsTest do
  use ExUnit.Case
  alias Autogenesis.{Accounts, AgentDrafts, Repo, Sandbox}
  alias Autogenesis.AgentDrafts.{Compiler, NodeEdits}
  alias Autogenesis.Sandbox.Store

  defp label(nid), do: %{"type" => "Text", "nid" => nid, "content" => nid}

  defp tree do
    %{
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "nid" => "home",
          "children" => [
            %{
              "type" => "Match",
              "nid" => "gate",
              "cases" => %{"yes" => [label("a"), label("b")]},
              "default" => label("no")
            },
            %{"type" => "List", "nid" => "list", "template" => label("row")},
            %{
              "type" => "TabView",
              "nid" => "tabs",
              "tabs" => [%{"label" => "One", "children" => [label("tab-child")]}]
            }
          ]
        },
        "day" => %{
          "type" => "Page",
          "nid" => "day",
          "children" => [
            %{
              "type" => "SplitView",
              "nid" => "split",
              "master" => label("left"),
              "detail" => %{
                "type" => "Column",
                "nid" => "right",
                "children" => [label("c"), label("d")]
              }
            }
          ]
        }
      },
      "initial_screen" => "home",
      "state" => %{"shifts" => [], "empty" => nil},
      "actions" => %{"guest_submit" => %{"type" => "show_toast", "message" => "Done"}}
    }
  end

  defp read_node(t, nid) do
    {:ok, %{"node" => n}} = NodeEdits.read(t, %{"view" => "node", "nid" => nid})
    n
  end

  defp move(nid, anchor, pos),
    do: %{"op" => "move_node", "nid" => nid, "anchor_nid" => anchor, "position" => pos}

  test "branch, template, tab and pane nodes share stable outline/read addresses" do
    t = tree()
    outline = NodeEdits.outline(t)

    for nid <- ~w(home gate a b no list row tabs tab-child day split left right c d) do
      assert Enum.count(outline, &(&1["nid"] == nid)) == 1
      assert read_node(t, nid)["nid"] == nid
    end

    assert {:ok, %{"node" => %{"nid" => "day"}}} =
             NodeEdits.read(t, %{"view" => "screen", "screen" => "day"})

    refute Enum.any?(outline, &(&1["type"] == "show_toast"))

    assert {:error, :missing_screen} =
             NodeEdits.read(t, %{"view" => "screen", "screen" => "absent"})
  end

  test "a named action reader is an actual control, including nested row controls, and excludes plain copy or payload data" do
    t = tree()
    rows = [%{"type" => "List", "nid" => "list", "row_action_id" => "guest_submit",
              "template" => label("row")},
            %{"type" => "Text", "nid" => "inert", "content" => "guest_submit"}]

    t = put_in(t, ["screens", "home", "children"], rows)
    t = put_in(t, ["actions", "other"], %{"type" => "collection_insert",
          "value_source" => %{"action_id" => "guest_submit", "target" => "guest_submit"}})
    assert {:ok, info} = NodeEdits.read(t, %{"view" => "definition", "family" => "action", "key" => "guest_submit"})
    assert [%{"nid" => "list"}] = info["readers"]
  end

  test "the agenda pointer names both its shared seed and its durable collection fallback" do
    t = tree() |> Map.put("agenda", %{"source" => "shifts", "label" => "task", "time" => "at"})
               |> Map.put("schemas", %{"shifts" => %{"fields" => %{"task" => "text", "at" => "datetime"}}})
    assert {:ok, info} = NodeEdits.read(t, %{"view" => "definition", "family" => "pointer", "key" => "agenda"})
    assert %{"family" => "seed", "key" => "shifts"} in info["dependencies"]
    assert %{"family" => "schema", "key" => "shifts"} in info["dependencies"]
    assert {:ok, schema} = NodeEdits.read(t, %{"view" => "definition", "family" => "schema", "key" => "shifts"})
    assert Enum.any?(schema["readers"], &(&1["path"] == ["agenda"]))
  end

  test "cross-screen and same-parent moves resolve the anchor after source removal" do
    t = tree()
    assert {:ok, moved} = NodeEdits.edit(t, move("b", "d", "before"))

    assert get_in(moved, ["screens", "home", "children", Access.at!(0), "cases", "yes"]) == [
             label("a")
           ]

    assert read_node(moved, "right")["children"] == Enum.map(~w(c b d), &label/1)
    assert {:ok, moved} = NodeEdits.edit(moved, move("c", "d", "after"))
    assert read_node(moved, "right")["children"] == Enum.map(~w(b d c), &label/1)

    assert {:ok, replaced} =
             NodeEdits.edit(moved, %{
               "op" => "replace_node",
               "nid" => "row",
               "subtree" => %{"type" => "Text", "content" => "fresh"}
             })

    assert read_node(replaced, "row") == %{"nid" => "row", "type" => "Text", "content" => "fresh"}
    assert {:ok, removed} = NodeEdits.edit(replaced, %{"op" => "remove_node", "nid" => "no"})
    refute Map.has_key?(read_node(removed, "gate"), "default")
    assert removed["actions"] == t["actions"]
    assert removed["state"] == t["state"]
  end

  test "cycles, accidental retargeting and unaddressable anchors are refused" do
    t = tree()
    assert {:error, :move_cycle} = NodeEdits.edit(t, move("gate", "b", "before"))
    assert {:error, :move_cycle} = NodeEdits.edit(t, move("b", "b", "after"))
    assert {:error, :invalid_anchor} = NodeEdits.edit(t, move("b", "day", "before"))
    assert {:ok, moved} = NodeEdits.edit(t, move("b", "row", "before"))
    assert Enum.map(read_node(moved, "list")["template"]["children"], & &1["nid"]) == ["b", "row"]
    assert {:error, :missing_anchor} = NodeEdits.edit(t, move("b", "missing", "after"))
    assert {:error, :missing_node} = NodeEdits.edit(t, move("missing", "b", "after"))
    assert {:error, :screen_root} = NodeEdits.edit(t, move("home", "d", "after"))
    assert {:error, :screen_root} = NodeEdits.edit(t, %{"op" => "remove_node", "nid" => "day"})

    assert {:error, :replacement_nid_mismatch} =
             NodeEdits.edit(t, %{"op" => "replace_node", "nid" => "b", "subtree" => label("a")})

    assert {:ok, _} =
             NodeEdits.edit(t, %{
               "op" => "replace_node",
               "nid" => "day",
               "subtree" => %{"type" => "Page", "children" => []}
             })

    assert {:ok, %{"value" => nil}} = NodeEdits.read(t, %{"view" => "seed", "key" => "empty"})

    assert {:error, :undeclared_seed} =
             NodeEdits.edit(t, %{"op" => "set_seed", "key" => "actual_guests", "value" => []})

    assert {:error, :reserved_seed} = NodeEdits.read(t, %{"view" => "seed", "key" => "_c1"})
  end

  test "a scoped edit stays on the selected fork, passes normal compiler checks and cannot duplicate a retained nid" do
    t = tree()
    doc = Autogenesis.Audiences.splice(t, "external", t)

    assert {:ok, result} =
             Compiler.edit(doc, Map.put(move("a", "d", "after"), "surface", "external"))

    assert Compiler.surface(result, "internal") == t
    guest = Compiler.surface(result, "external")
    assert Enum.map(read_node(guest, "right")["children"], & &1["nid"]) == ~w(c d a)
    duplicate = %{"type" => "Column", "children" => [label("c")]}

    assert {:error, diagnostics} =
             Compiler.edit(t, %{"op" => "replace_node", "nid" => "b", "subtree" => duplicate})

    assert Enum.any?(diagnostics, &(&1["code"] == "duplicate_node_id"))
  end

  test "replacing the original caller and adding the action to another control in the same batch preserves it" do
    button = %{"type" => "Button", "label" => "Confirm", "action_id" => "guest_submit"}

    original =
      put_in(tree(), ["screens", "day", "children"], [Map.put(button, "nid", "a1"), label("b1")])

    ops = [
      %{"op" => "remove_node", "nid" => "a1"},
      %{"op" => "replace_node", "nid" => "b1", "subtree" => button}
    ]

    edited =
      Enum.reduce(ops, original, fn op, doc ->
        {:ok, next} = Compiler.edit(doc, op)
        next
      end)

    final = Compiler.finalize_node_edits(original, edited, ops)
    assert read_node(final, "b1")["action_id"] == "guest_submit"
    assert final["actions"]["guest_submit"]["type"] == "show_toast"
  end

  test "insertion receipts resolve final root location, replacements and removal from the saved surface" do
    base = %{
      "screens" => %{
        "home" => %{"type" => "Page", "children" => [label("anchor")]},
        "day" => %{"type" => "Page", "children" => [label("target")]}
      },
      "initial_screen" => "home",
      "actions" => %{},
      "state" => %{}
    }

    op = %{
      "op" => "insert_recipe",
      "recipe" => "table",
      "surface" => "external",
      "anchor_nid" => "anchor"
    }

    assert {:ok, doc, nid} = Compiler.edit_with_receipt(base, op)
    {:ok, sign_doc, sign_id} = Compiler.edit_with_receipt(base, %{op | "recipe" => "opensign"})
    sign = %{"nid" => sign_id, "index" => 0, "recipe" => "opensign", "surface" => "external"}

    assert [%{"seed_keys" => ["taking_orders"]}] =
             Autogenesis.AgentDrafts.Insertions.attach(%{}, sign_doc, [sign])["insertions"]

    receipt = %{"nid" => nid, "index" => 0, "recipe" => op["recipe"], "surface" => op["surface"]}

    resolve = fn state ->
      hd(Autogenesis.AgentDrafts.Insertions.attach(%{}, state, [receipt])["insertions"])
    end

    assert %{"present" => true, "seed_keys" => [key], "collections" => [source]} = resolve.(doc)
    assert key == source

    assert {:ok, moved} =
             Compiler.edit(doc, Map.put(move(nid, "target", "after"), "surface", "external"))

    assert resolve.(moved)["screen"] == "day"

    assert {:ok, replaced} =
             Compiler.edit(moved, %{
               "op" => "replace_node",
               "surface" => "external",
               "nid" => nid,
               "subtree" => %{"type" => "Text", "content" => "Replaced"}
             })

    assert %{"present" => true, "type" => "Text", "seed_keys" => [], "collections" => []} =
             resolve.(replaced)

    assert {:ok, removed} =
             Compiler.edit(replaced, %{
               "op" => "remove_node",
               "surface" => "external",
               "nid" => nid
             })

    assert resolve.(removed) ==
             Map.merge(receipt, %{"present" => false, "seed_keys" => [], "collections" => []})
  end

  test "scoped MCP reads and seed edits respect revision, ownership and live participant records" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    {:ok, owner} = Accounts.register_user(%{email: "node-#{Ecto.UUID.generate()}@example.org"})
    actor = %{user_id: owner.id, client_id: "test-node"}

    {:ok, d} =
      AgentDrafts.call(
        "create_draft",
        %{"template_slug" => "potluck", "idempotency_key" => "new"},
        actor
      )

    read = fn id, args -> AgentDrafts.call("get_draft", Map.put(args, "draft_id", id), actor) end

    edit = fn draft, ops, key ->
      AgentDrafts.call(
        "edit_draft",
        %{
          "draft_id" => draft["draft_id"],
          "base_revision" => draft["revision"],
          "idempotency_key" => key,
          "operations" => ops
        },
        actor
      )
    end

    publish = fn draft, key ->
      AgentDrafts.call(
        "publish_draft",
        %{
          "draft_id" => draft["draft_id"],
          "base_revision" => draft["revision"],
          "idempotency_key" => key
        },
        actor
      )
    end

    {:ok, outline} = read.(d["draft_id"], %{})
    block = Enum.find(outline["outline"]["blocks"], &is_integer(List.last(&1["path"])))

    insert = %{"op" => "insert_recipe", "recipe" => "signup_slots", "anchor_nid" => block["nid"]}
    ops = [%{"op" => "set_title", "title" => "Crew"}, insert, insert]
    {:ok, recipe} = edit.(d, ops, "insert")

    assert [
             %{
               "index" => 1,
               "present" => true,
               "type" => "SlotBoard",
               "surface" => "internal",
               "seed_keys" => [key],
               "collections" => []
             } = board,
             %{"index" => 2, "seed_keys" => [other_key]} = other_board
           ] = recipe["insertions"]

    assert key != other_key
    assert board["nid"] != other_board["nid"]
    assert board["recipe"] == "signup_slots"

    assert {:error, :invalid_edit,
            %{
              "index" => 1,
              "op" => "patch_node",
              "nid" => rejected_nid,
              "code" => "structural_properties",
              "rejected_properties" => ["children"],
              "message" => message
            }} =
             edit.(
               recipe,
               [
                 %{"op" => "set_seed", "key" => key, "value" => ["must roll back"]},
                 %{
                   "op" => "patch_node",
                   "nid" => board["nid"],
                   "props" => %{"children" => [], "label" => "new"}
                 }
               ],
               "bad-structure"
             )

    assert rejected_nid == board["nid"]
    assert message =~ "view=node"
    assert message =~ "replace_node"

    assert {:error, :invalid_edit,
            %{"index" => 0, "code" => "undeclared_seed", "key" => "wrong", "message" => message}} =
             edit.(recipe, [%{"op" => "set_seed", "key" => "wrong", "value" => []}], "bad-seed")

    assert message =~ "seed_keys"

    assert {:ok,
            %{"node" => %{"data_source" => "$state." <> ^key}, "revision" => revision} = response} =
             read.(d["draft_id"], %{"view" => "node", "nid" => board["nid"]})

    {:ok, other} = Accounts.register_user(%{email: "other-#{Ecto.UUID.generate()}@example.org"})

    assert {:error, :not_found, _} =
             AgentDrafts.call(
               "get_draft",
               %{"draft_id" => d["draft_id"], "view" => "seed", "key" => key},
               %{actor | user_id: other.id}
             )

    refute Map.has_key?(response, "document")
    assert revision == recipe["revision"]
    assert {:ok, %{"value" => []}} = read.(d["draft_id"], %{"view" => "seed", "key" => key})

    rows = [
      %{
        "id" => "setup",
        "label" => "Set up tables",
        "available" => true,
        "who" => "",
        "name" => ""
      }
    ]

    set = %{"op" => "set_seed", "key" => key, "value" => rows}
    assert {:ok, seeded} = edit.(recipe, [set], "populate")
    refute Map.has_key?(seeded, "insertions")
    assert edit.(d, ops, "insert") == {:ok, recipe}
    assert {:error, :stale_revision, _} = edit.(recipe, [set], "stale")

    assert {:error, :missing_node, _} =
             read.(d["draft_id"], %{"view" => "node", "nid" => "absent"})

    assert {:error, :missing_screen, _} =
             read.(d["draft_id"], %{"view" => "screen", "screen" => "other"})

    assert {:ok, %{"node" => %{"type" => "Page"}}} =
             read.(d["draft_id"], %{"view" => "screen", "screen" => board["screen"]})

    assert {:ok, %{"event_id" => id}} = publish.(seeded, "first")
    saved = Sandbox.get_build!(id)

    live = %{
      key => [
        Map.merge(hd(rows), %{
          "who" => "account:42",
          "name" => "Actual attendee",
          "available" => false
        })
      ]
    }

    Store.put_quiet(id, "app_state", live)

    assert {:ok, followup} =
             AgentDrafts.call(
               "create_draft",
               %{"event_id" => id, "idempotency_key" => "next"},
               actor
             )

    assert {:ok, %{"value" => ^rows}} =
             read.(followup["draft_id"], %{"view" => "seed", "key" => key})

    assert {:ok, changed} =
             edit.(
               followup,
               [%{set | "value" => [%{hd(rows) | "label" => "Set up chairs"}]}],
               "new-design"
             )

    assert {:ok, _} = publish.(changed, "second")
    assert Store.get_raw(id, "app_state", %{}) == live
    assert Sandbox.get_build!(id).raw_code != saved.raw_code

    assert {:ok, retirement} =
             AgentDrafts.call(
               "create_draft",
               %{"event_id" => id, "idempotency_key" => "retire"},
               actor
             )

    assert {:ok, retired} =
             edit.(retirement, [%{"op" => "remove_node", "nid" => board["nid"]}], "retire-board")

    assert {:ok, report} =
             AgentDrafts.call("validate_draft", %{"draft_id" => retired["draft_id"]}, actor)

    assert Enum.any?(report["impacts"], &(&1["source"] == key and &1["records"] == 1))
    assert report["valid"]
    assert {:error, :data_review_required, _} = publish.(retired, "review-first")

    assert {:ok, %{"event_id" => ^id}} =
             AgentDrafts.call(
               "publish_draft",
               %{
                 "draft_id" => retired["draft_id"],
                 "base_revision" => retired["revision"],
                 "confirmed_impacts" => Enum.map(report["impacts"], & &1["id"]),
                 "idempotency_key" => "reviewed"
               },
               actor
             )

    assert Store.get_raw(id, "app_state", %{}) == live

    {:ok, cleanup} =
      AgentDrafts.call(
        "create_draft",
        %{"event_id" => id, "idempotency_key" => "same-batch"},
        actor
      )

    {:ok, baseline} = read.(cleanup["draft_id"], %{"view" => "document"})

    {:ok, uninserted} =
      edit.(
        cleanup,
        [insert, %{"op" => "replace_surface", "document" => baseline["document"]}],
        "insert-and-retire"
      )

    assert [%{"present" => false, "nid" => vanished, "seed_keys" => [], "collections" => []}] =
             uninserted["insertions"]

    assert {:error, :missing_node, _} =
             read.(cleanup["draft_id"], %{"view" => "node", "nid" => vanished})

    refute Jason.encode!(uninserted) =~ "Actual attendee"
  end
end
