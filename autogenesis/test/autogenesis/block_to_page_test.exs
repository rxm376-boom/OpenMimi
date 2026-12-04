defmodule Autogenesis.BlockToPageTest do
  @moduledoc """
  A BLOCK TO THE OTHER PAGE (owner, Sep 30 2026). Plans and Memories are two
  screens of one event, sharing its data and never a block. Pinned: a block
  moves or is copied to the other page as ONE op, landing at its end; a copy
  gets fresh identities and its own word slots (seeded with the words it
  shows now, unsaved edits included) so editing one leaves the other alone;
  the first block sent to Memories starts it; what only works before the
  event never goes there; and Mimi's move lane reaches it through the same
  op, counted with its door.
  """
  # Not async: the lane's model call is answered through application env.
  use ExUnit.Case, async: false

  alias Autogenesis.{EventPages, NodeIdentity, StructuralEdit}
  alias Autogenesis.Builds.Draft

  defp page(after_kids \\ nil) do
    screens = %{
      "home" => %{
        "type" => "Page",
        "children" => [
          %{"type" => "Section", "title" => "$state._c1", "children" => [
            %{"type" => "List", "data_source" => "$state.dishes", "iterator" => "d", "template" => %{"type" => "Text", "content" => "$d.name"}}
          ]},
          %{"type" => "Rsvp"},
          %{"type" => "Section", "title" => "$state._c2", "children" => [%{"type" => "Countdown"}]}
        ]
      }
    }

    screens = if after_kids, do: Map.put(screens, "after", %{"type" => "Page", "children" => after_kids}), else: screens

    NodeIdentity.stamp(%{
      "initial_screen" => "home",
      "state" => %{"_c1" => "What everyone's bringing", "_c2" => "Almost time", "dishes" => [%{"name" => "Pie"}]},
      "actions" => %{},
      "screens" => screens
    })
  end

  defp at(ast, screen, i), do: Enum.at(ast["screens"][screen]["children"], i)
  defp kids(ast, screen), do: ast["screens"][screen]["children"]

  defp send_block(ast, i, props, opts \\ []) do
    node = at(ast, "home", i)
    Draft.apply_node_op(ast, "to_page", ["screens", "home", "children", i], node["type"], Map.put(props, "nid", node["nid"]), opts)
  end

  test "a move takes the block to the end of Memories – and starts Memories when there is none" do
    ast = page()
    moved = at(ast, "home", 0)
    assert {:ok, out} = send_block(ast, 0, %{"page" => "after"})

    assert length(kids(out, "home")) == 2
    assert List.last(kids(out, "after")) == moved, "the same block, identity and all"
  end

  test "it lands at the END of a Memories page that has blocks" do
    ast = page([%{"type" => "Text", "content" => "Thanks for coming"}])
    assert {:ok, out} = send_block(ast, 0, %{"page" => "after"})
    assert [%{"type" => "Text"}, %{"type" => "Section"}] = kids(out, "after")
  end

  test "a copy is a second block: fresh nids, its own word slots with the words it shows now, the same data" do
    ast = page()
    original = at(ast, "home", 0)
    # An unsaved inline edit to the title, held in the draft's overrides.
    assert {:ok, out} = send_block(ast, 0, %{"page" => "after", "copy" => true}, overrides: %{"_c1" => "Who brought what"})

    assert at(out, "home", 0) == original, "the original stays as it was"
    copy = List.last(kids(out, "after"))

    refute copy["nid"] == original["nid"]
    refute hd(copy["children"])["nid"] == hd(original["children"])["nid"]
    "$state." <> key = copy["title"]
    refute key == "_c1", "its own slot – editing one leaves the other alone"
    assert out["state"][key] == "Who brought what", "the words it showed, unsaved edit included"
    assert out["state"]["_c1"] == "What everyone's bringing"
    assert hd(copy["children"])["data_source"] == "$state.dishes", "the same data"
  end

  test "what only works before the event never goes to Memories – nor a block holding it" do
    assert {:error, :plans_only} = send_block(page(), 1, %{"page" => "after"})
    assert {:error, :plans_only} = send_block(page(), 2, %{"page" => "after", "copy" => true})
    assert EventPages.plans_only?(%{"type" => "Section", "children" => [%{"type" => "Countdown"}]})
    refute EventPages.plans_only?(%{"type" => "Section", "children" => [%{"type" => "PhotoDrop"}]})
  end

  test "mirror: from Memories back to Plans, anything goes; the same page is not a send" do
    ast = page([%{"type" => "Text", "content" => "Thanks"}])
    text = at(ast, "after", 0)
    assert {:ok, out} = Draft.apply_node_op(ast, "to_page", ["screens", "after", "children", 0], "Text", %{"page" => "before", "nid" => text["nid"]})
    assert List.last(kids(out, "home")) == text
    assert kids(out, "after") == []

    assert {:error, :bad_path} = send_block(ast, 0, %{"page" => "before"})
    assert {:error, :bad_path} = send_block(ast, 0, %{"page" => "sideways"})
  end

  test "the app's list of what stays on Plans is the server's" do
    dart = File.read!(Path.expand("../autogenesis_frontend/lib/renderer/ast_renderer/block_edit_controls.dart", File.cwd!()))
    [_, body] = Regex.run(~r/const kPlansOnlyTypes = \{([^}]*)\}/, dart)
    app = Regex.scan(~r/'(\w+)'/, body) |> Enum.map(&List.last/1) |> Enum.sort()
    assert app == Enum.sort(EventPages.plans_only_types())
  end

  describe "Mimi's move lane" do
    setup do
      on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)
    end

    defp lane(ops) do
      Application.put_env(:autogenesis, :tool_call_fixture, fn _name, _s, _u ->
        {:ok, %{"decision" => "edit", "ops" => ops, "summary" => "Sent it"}, %{input_tokens: 5, output_tokens: 5}}
      end)
    end

    test "to_page reaches the same op, and the send is noted for the funnel" do
      ast = page()
      nid = at(ast, "home", 0)["nid"]
      lane([%{"op" => "to_page", "nid" => nid, "page" => "after", "copy" => true}])

      assert {:ok, json, "Sent it"} = StructuralEdit.attempt_evolve(Jason.encode!(ast), "put the bring list on Memories too")
      out = Jason.decode!(json)
      assert length(kids(out, "home")) == 3
      assert [%{"type" => "Section"}] = kids(out, "after")
      assert StructuralEdit.sent_to_pages() == [%{"block" => "Section", "page" => "after", "copy" => true}]
      assert StructuralEdit.sent_to_pages() == [], "read once"
    end

    test "mirror: the RSVP to Memories is refused, the batch lands nothing and counts nothing" do
      ast = page()
      lane([%{"op" => "to_page", "nid" => at(ast, "home", 1)["nid"], "page" => "after"}])

      assert :escalate = StructuralEdit.attempt_evolve(Jason.encode!(ast), "move the rsvp to memories")
      assert StructuralEdit.sent_to_pages() == []
    end
  end
end
