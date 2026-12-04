defmodule Autogenesis.EventPagesInsertTest do
  @moduledoc """
  COMPONENT-CONTRACT-PLAN §1 (Sep 24 2026) – each page is its own screen, and
  the host's palette adds to the page they are on through the real insert door
  (`Draft.apply_node_op/5`). The one case the door has to make room for: the
  first block added on the Memories tab of an event with no Memories page yet
  starts that page – an empty screen named "after" – instead of failing or
  landing on Plans.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Builds.Draft

  @plans_only %{
    "initial_screen" => "home",
    "state" => %{},
    "actions" => %{},
    "screens" => %{
      "home" => %{"type" => "Page", "children" => [%{"type" => "Heading", "content" => "Dinner"}]}
    }
  }

  test "the first add on the Memories tab starts the Memories page" do
    {:ok, out} = Draft.apply_node_op(@plans_only, "insert", ["screens", "after", "children", 0], "heading", %{})

    assert [%{"type" => "Heading"}] = get_in(out, ["screens", "after", "children"])
    assert get_in(out, ["screens", "after", "type"]) == "Page"
    # Plans is untouched.
    assert get_in(out, ["screens", "home", "children"]) == get_in(@plans_only, ["screens", "home", "children"])
    refute Jason.encode!(out) =~ ~s("placement")
  end

  test "an add on Plans lands on Plans and starts nothing" do
    {:ok, out} = Draft.apply_node_op(@plans_only, "insert", ["screens", "home", "children", 1], "heading", %{})

    assert length(get_in(out, ["screens", "home", "children"])) == 2
    refute Map.has_key?(out["screens"], "after")
  end

  test "an existing Memories page is added to, not replaced" do
    ast = put_in(@plans_only, ["screens", "after"], %{"type" => "Page", "children" => [%{"type" => "Text", "content" => "Thanks"}]})
    {:ok, out} = Draft.apply_node_op(ast, "insert", ["screens", "after", "children", 1], "heading", %{})

    assert [%{"type" => "Text"}, %{"type" => "Heading"}] = get_in(out, ["screens", "after", "children"])
  end

  describe "the photo drop as a block (COMPONENT-CONTRACT-PLAN §5)" do
    defp palette_ids(ast), do: Autogenesis.InsertTemplates.palette_for(%{raw_code: Jason.encode!(ast)}) |> Enum.map(& &1["id"])

    test "the palette offers it once, and inserts it with nothing to wire" do
      assert "photo_drop" in palette_ids(@plans_only)

      {:ok, out} = Draft.apply_node_op(@plans_only, "insert", ["screens", "after", "children", 0], "photo_drop", %{})
      assert [%{"type" => "PhotoDrop"}] = get_in(out, ["screens", "after", "children"])

      refute "photo_drop" in palette_ids(out)
    end

    test "a placed drop accepts editable display blocks around the platform controls" do
      path = ["screens", "after", "children", 0]
      assert {:ok, ast} = Draft.apply_node_op(@plans_only, "insert", path, "photo_drop", %{})
      add = fn ast, slot, id -> Draft.apply_node_op(ast, "insert", path ++ ["slots", slot, 0], id, %{}) end
      assert {:ok, ast} = add.(ast, "header", "heading")
      assert {:ok, ast} = add.(ast, "footer", "text")
      [drop] = ast["screens"]["after"]["children"]
      assert [%{"type" => "Heading", "nid" => _}] = drop["slots"]["header"]
      assert [%{"type" => "Text", "nid" => _}] = drop["slots"]["footer"]
      assert :ok = Autogenesis.PartSlotValidator.validate(ast)
      assert {:error, _} = add.(ast, "aside", "text")
      assert {:error, _} = add.(ast, "footer", "button")
    end

    test "a page whose own gallery is the photo home is not offered one" do
      refute "photo_drop" in palette_ids(Map.put(@plans_only, "memories", %{"source" => "gallery"}))
    end

    test "its looks come from the part table" do
      assert Autogenesis.ComponentReference.presets_for("PhotoDrop") == ~w(sheet wall strip)
    end
  end

  test "a tree with no screens at all is not given one" do
    ui = %{"ui" => %{"type" => "Page", "children" => []}, "state" => %{}, "actions" => %{}}
    assert Draft.apply_node_op(ui, "insert", ["screens", "after", "children", 0], "heading", %{}) |> elem(0) == :error
  end
end
