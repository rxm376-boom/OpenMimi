defmodule Autogenesis.NestedVisualEditTest do
  use ExUnit.Case, async: true
  alias Autogenesis.Builds.Draft

  defp line(id), do: %{"type" => "Heading", "nid" => id, "content" => id}
  defp page(nodes), do: %{"screens" => %{"home" => %{"type" => "Page", "children" => nodes}}}
  defp value(tree, path), do: get_in(tree, Autogenesis.AgentDrafts.NodeEdits.access(path))
  @root ["screens", "home", "children", 0]

  test "a real Bowling Night outcome changes by its authored path; no event state is touched" do
    ast =
      File.read!("priv/templates/bowling-night.json")
      |> Jason.decode!()
      |> Map.fetch!("ast")
      |> Autogenesis.NodeIdentity.stamp()

    %{"nid" => id, "path" => path} =
      Enum.find(
        Autogenesis.AgentDrafts.NodeEdits.outline(ast),
        &(&1["label"] == "Not there yet" && List.last(&1["path"]) == "false")
      )

    assert {:ok, updated} =
             Draft.apply_node_op(ast, "set_style", path, "Callout", %{
               "nid" => id,
               "tone" => "info"
             })

    assert value(updated, path)["tone"] == "info"
    assert updated["state"] == ast["state"]

    assert {:error, :bad_path} =
             Draft.apply_node_op(ast, "set_style", path, "Callout", %{
               "nid" => "someone_else",
               "tone" => "info"
             })
  end

  test "the first adjacent insert beside a single outcome preserves it and the other cases" do
    ast =
      page([
        %{
          "type" => "Match",
          "cases" => %{"true" => line("yes"), "false" => [line("no")]},
          "default" => []
        }
      ])

    for choice <- ["before", "after"] do
      assert {:ok, where, actual} = Draft.insertion_paths(ast, @root ++ ["cases", "true"], choice)
      assert {:ok, new} = Draft.apply_node_op(ast, "insert", where, "text")
      assert value(new, actual)["type"] == "Text"
      assert Enum.any?(value(new, @root ++ ["cases", "true"]), &(&1 == line("yes")))
      assert value(new, @root ++ ["cases", "false"]) == [line("no")]
    end

    assert {:ok, new} = Draft.apply_node_op(ast, "insert", @root ++ ["default", 0], "text")
    assert value(new, @root ++ ["default", 0])["type"] == "Text"
  end

  test "tab content and blank tabs accept real list edits within the declared branch" do
    ast =
      page([
        %{
          "type" => "TabView",
          "tabs" => [%{"content" => [line("first"), line("second")]}, %{"children" => []}]
        }
      ])

    path = @root ++ ["tabs", 0, "content", 1]
    assert {:ok, new} = Draft.apply_node_op(ast, "move_up", path, "Heading", %{"nid" => "second"})
    assert value(new, @root ++ ["tabs", 0, "content", 0]) == line("second")

    assert {:ok, moved} =
             Draft.apply_node_op(ast, "move_node", path, "Heading", %{
               "nid" => "second",
               "to" => @root ++ ["tabs", 1, "children", 0]
             })

    assert value(moved, @root ++ ["tabs", 1, "children", 0]) == line("second")

    assert {:error, :bad_path} =
             Draft.apply_node_op(ast, "insert", @root ++ ["tabs", 0, "children", 0], "text")
  end

  test "a detail pane can gain a sibling while remaining a single renderable root" do
    ast =
      page([%{"type" => "SplitView", "master" => line("summary"), "detail" => line("details")}])

    pane = @root ++ ["detail"]
    assert {:ok, where, actual} = Draft.insertion_paths(ast, pane, "before")
    assert {:ok, edited} = Draft.apply_node_op(ast, "insert", where, "text")
    assert value(edited, actual)["type"] == "Text"
    assert value(edited, pane ++ ["children", 1]) == line("details")
    assert value(edited, @root ++ ["master"]) == line("summary")
  end

  test "a child can move alongside its single-node ancestor without losing its siblings" do
    section = %{
      "type" => "Section",
      "nid" => "summary",
      "children" => [line("move"), line("stay")]
    }

    for {parent, slot, expected} <- [
          {%{"type" => "Match", "default" => section}, ["default"], []},
          {%{"type" => "SplitView", "master" => section}, ["master"], ["children"]}
        ] do
      ast = page([parent])
      path = @root ++ slot

      assert {:ok, result} =
               Draft.apply_node_op(ast, "move_node", path ++ ["children", 0], "Heading", %{
                 "nid" => "move",
                 "to" => path ++ [1]
               })

      [original, moved] = value(result, path ++ expected)
      assert original["children"] == [line("stay")]
      assert moved == line("move")

      assert {:ok, ^ast} =
               Draft.apply_node_op(ast, "move_node", path, "Section", %{
                 "nid" => "summary",
                 "to" => path ++ [1]
               })

      assert {:error, :bad_path} =
               Draft.apply_node_op(ast, "move_node", path, "Section", %{
                 "nid" => "summary",
                 "to" => path ++ ["children", 1]
               })
    end
  end

  test "editor can add the first block to a tab declared with a label alone" do
    for tab <- [%{"label" => "Schedule"}, "Schedule"] do
      ast = page([%{"type" => "TabView", "tabs" => [tab]}])
      path = @root ++ ["tabs", 0, "children", 0]
      assert {:ok, edited} = Draft.apply_node_op(ast, "insert", path, "text")
      assert value(edited, path)["type"] == "Text"
      assert value(edited, @root ++ ["tabs", 0, "label"]) == "Schedule"
    end
  end

  test "deeply nested valid event blocks remain editable" do
    nested =
      Enum.reduce(1..7, line("deep"), fn _, child ->
        %{"type" => "Section", "children" => [child]}
      end)

    ast = page([nested])
    path = (@root ++ List.duplicate(["children", 0], 7)) |> List.flatten()

    assert {:ok, changed} =
             Draft.apply_node_op(ast, "set_style", path, "Heading", %{
               "nid" => "deep",
               "align" => "right"
             })

    assert value(changed, path)["align"] == "right"
  end

  test "Mimi can find an actual Bowling Night outcome and place a recipe beside it" do
    ast =
      File.read!("priv/templates/bowling-night.json")
      |> Jason.decode!()
      |> Map.fetch!("ast")
      |> Autogenesis.NodeIdentity.stamp()

    entry =
      Enum.find(Autogenesis.StructuralEdit.node_index(ast), &(&1["label"] == "Not there yet"))

    assert List.last(entry["path"]) == "false"

    assert {:ok, updated} =
             Autogenesis.StructuralEdit.replay(ast, [
               %{"op" => "insert", "after_nid" => entry["nid"], "template_id" => "text"}
             ])

    assert [original, %{"type" => "Text"}] = value(updated, entry["path"])
    assert original["nid"] == entry["nid"]
  end

  test "undoing Mimi's scoped pane addition preserves the original detail block" do
    ast =
      page([
        %{
          "type" => "SplitView",
          "nid" => "split",
          "master" => line("summary"),
          "detail" => line("details")
        }
      ])
      |> Map.put("initial_screen", "home")

    fragment = %{
      "anchor_nid" => "details",
      "position" => "after",
      "subtree" => %{"type" => "Text", "content" => "Bring socks"},
      "new_state" => %{},
      "new_actions" => %{},
      "new_derived" => %{},
      "summary" => "Added a note"
    }

    assert {:ok, json, _} = Autogenesis.ScopedEdit.apply_fragment(ast, fragment)
    nid = Autogenesis.ScopedEdit.added_root_nid(ast, json, fragment)
    assert is_binary(nid)
    index = Autogenesis.StructuralEdit.node_index(Jason.decode!(json))
    assert Enum.find(index, &(&1["nid"] == nid))["type"] == "Text"
    assert {:ok, undone} = Autogenesis.ScopedEdit.remove_fragment(json, nid, %{})
    restored = Autogenesis.StructuralEdit.node_index(Jason.decode!(undone))
    assert Enum.any?(restored, &(&1["nid"] == "details"))
    refute Enum.any?(restored, &(&1["nid"] == nid))
  end

  test "addresses into record data, undeclared cases and unrecognized tabs never become UI edits" do
    ast =
      page([
        %{
          "type" => "Form",
          "fields" => [line("private")],
          "cases" => %{"hidden" => line("secret")},
          "tabs" => [%{"content" => [line("data")]}]
        }
      ])

    for path <- [
          @root ++ ["fields", 0],
          @root ++ ["cases", "hidden"],
          @root ++ ["tabs", 0, "content", 0],
          ["screens", "home"]
        ] do
      assert {:error, :bad_path} =
               Draft.apply_node_op(ast, "set_style", path, "Heading", %{"align" => "center"})
    end

    assert {:error, :bad_path} =
             Draft.apply_node_op(ast, "insert", @root ++ ["tabs", 0, "content", 0], "text")
  end
end
