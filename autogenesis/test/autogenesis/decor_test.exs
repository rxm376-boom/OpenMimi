defmodule Autogenesis.DecorTest do
  @moduledoc """
  DECORATE-PLAN (owner, Sep 29 2026). Pinned: a decoration is validated on
  every way in, lives on the block it was dropped on, moves to another block
  as one op, is the host's (a model never sees it and a rewrite keeps it),
  and Mimi adds at a named spot and removes by what it is.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{Decor, NodeIdentity, Repo, Sandbox, StructuralEdit}
  alias Autogenesis.Builds.Draft

  @gif "https://media2.giphy.com/media/abc/giphy.gif"

  defp page(blocks), do: %{"screens" => %{"home" => %{"type" => "Page", "children" => blocks}}}
  defp band(nid, extra \\ %{}), do: Map.merge(%{"type" => "Band", "nid" => nid, "children" => []}, extra)
  defp block(ast, i), do: get_in(ast, ["screens", "home", "children", Access.at(i)])
  defp path(i), do: ["screens", "home", "children", i]

  describe "one item" do
    test "each kind is checked for what it is" do
      assert {:ok, %{"kind" => "sticker", "value" => "🎉"}} = Decor.item(%{"kind" => "sticker", "value" => "🎉"})
      assert :error = Decor.item(%{"kind" => "sticker", "value" => "hi"})
      assert :error = Decor.item(%{"kind" => "sticker", "value" => "🎉🎉"})

      assert {:ok, %{"value" => "BYOB!", "font" => "display", "tone" => "text"}} =
               Decor.item(%{"kind" => "words", "value" => "  BYOB!\n"})

      assert :error = Decor.item(%{"kind" => "words", "value" => "   "})
      assert {:ok, w} = Decor.item(%{"kind" => "words", "value" => String.duplicate("a", 200)})
      assert String.length(w["value"]) == 80

      assert {:ok, %{"frame" => "plain"}} = Decor.item(%{"kind" => "photo", "value" => "https://x.example/p.jpg"})
      assert :error = Decor.item(%{"kind" => "photo", "value" => "javascript:alert(1)"})
      assert {:ok, _} = Decor.item(%{"kind" => "gif", "value" => @gif, "frame" => "print"})
      assert :error = Decor.item(%{"kind" => "gif", "value" => "https://x.example/a.gif"}), "a GIF comes from GIPHY"

      assert {:ok, %{"value" => "2"}} = Decor.item(%{"kind" => "drawing", "value" => 2})
      assert :error = Decor.item(%{"kind" => "drawing", "value" => "99"})
      assert :error = Decor.item(%{"kind" => "banner", "value" => "x"})
    end

    test "numbers are held to the block, with a little overhang" do
      {:ok, i} = Decor.item(%{"kind" => "sticker", "value" => "⭐", "x" => 7, "y" => "-3", "size" => 9, "rot" => 400})
      assert i["x"] == 1.1
      assert i["y"] == -0.1
      assert i["size"] == 0.8
      assert i["rot"] == 180
      assert is_binary(i["id"])
    end

    test "Mimi's named spot and size in words" do
      {:ok, i} = Decor.item(%{"kind" => "sticker", "value" => "🎉", "at" => "top-right", "size" => "large"})
      assert {i["x"], i["y"]} == {0.88, 0.15}
      assert i["size"] == 0.18
    end

    test "a block keeps at most twelve, ids unique" do
      items = for n <- 1..20, do: %{"id" => "a#{rem(n, 15)}", "kind" => "sticker", "value" => "⭐"}
      list = Decor.normalize(items)
      assert length(list) == 12
      assert length(Enum.uniq_by(list, & &1["id"])) == 12
    end
  end

  describe "the style door" do
    defp style(ast, i, props) do
      {:ok, ast} = Draft.apply_node_op(ast, "set_style", path(i), "Band", props)
      ast
    end

    test "the host's whole list, cleared with [] or \"\"" do
      ast = style(page([band("a")]), 0, %{"decor" => [%{"id" => "s1", "kind" => "sticker", "value" => "🎉", "x" => 0.2, "y" => 0.3}]})
      assert [%{"id" => "s1", "x" => 0.2}] = block(ast, 0)["decor"]

      # A list of nothing usable is a broken write: what they had stays.
      assert block(style(ast, 0, %{"decor" => [%{"kind" => "nope"}]}), 0)["decor"] == block(ast, 0)["decor"]
      refute Map.has_key?(block(style(ast, 0, %{"decor" => []}), 0), "decor")
      refute Map.has_key?(block(style(ast, 0, %{"decor" => ""}), 0), "decor")
    end

    test "Mimi adds at a spot and removes by what it is" do
      ast = style(page([band("a")]), 0, %{"decor_add" => [%{"kind" => "sticker", "value" => "🎉", "at" => "top-left"}]})
      ast = style(ast, 0, %{"decor_add" => [%{"kind" => "words", "value" => "BYOB!", "at" => "bottom"}]})
      assert ["🎉", "BYOB!"] = Enum.map(block(ast, 0)["decor"], & &1["value"])

      ast = style(ast, 0, %{"decor_remove" => "byob!"})
      assert ["🎉"] = Enum.map(block(ast, 0)["decor"], & &1["value"])
      refute Map.has_key?(block(style(ast, 0, %{"decor_remove" => "🎉"}), 0), "decor")
    end
  end

  describe "moving to another block" do
    setup do
      ast = page([band("a", %{"decor" => [%{"id" => "s1", "kind" => "sticker", "value" => "🎉", "x" => 0.5, "y" => 0.5, "size" => 0.1, "rot" => 0}]}), band("b")])
      %{ast: ast}
    end

    test "out of one and into the other, at its new place, in one op", %{ast: ast} do
      {:ok, moved} = Draft.apply_node_op(ast, "move_decor", path(0), "Band", %{"nid" => "a", "id" => "s1", "to" => path(1), "to_nid" => "b", "x" => 0.1, "y" => 0.9})
      refute Map.has_key?(block(moved, 0), "decor")
      assert [%{"id" => "s1", "x" => 0.1, "y" => 0.9}] = block(moved, 1)["decor"]
    end

    test "refused on a stale block, an unknown decoration, or a full block", %{ast: ast} do
      assert {:error, _} = Draft.apply_node_op(ast, "move_decor", path(0), "Band", %{"nid" => "a", "id" => "s1", "to" => path(1), "to_nid" => "zz"})
      assert {:error, _} = Draft.apply_node_op(ast, "move_decor", path(0), "Band", %{"nid" => "a", "id" => "nope", "to" => path(1)})

      full = for n <- 1..12, do: %{"id" => "f#{n}", "kind" => "sticker", "value" => "⭐"}
      ast = put_in(ast, ["screens", "home", "children", Access.at(1), "decor"], full)
      assert {:error, _} = Draft.apply_node_op(ast, "move_decor", path(0), "Band", %{"nid" => "a", "id" => "s1", "to" => path(1)})
    end
  end

  test "decorations are the host's: a model never sees them, and a rewrite keeps them" do
    decor = [%{"id" => "s1", "kind" => "sticker", "value" => "🎉", "x" => 0.5, "y" => 0.5, "size" => 0.1, "rot" => 0}]
    ast = page([band("a", %{"decor" => decor, "background" => "accent"})])
    refute Map.has_key?(block(NodeIdentity.strip_for_model(ast), 0), "decor")

    rewritten = page([band("fresh", %{"background" => "accent"})])
    assert block(NodeIdentity.reassociate(ast, rewritten), 0)["decor"] == decor
  end

  test "Mimi's edit lane may write them" do
    for prop <- ~w(decor decor_add decor_remove) do
      assert prop in Draft.style_props()
      assert prop in StructuralEdit.style_props(), "the edit lane cannot set #{prop}"
    end

    assert StructuralEdit.__system_prompt__() =~ "decor_add"
  end

  describe "telemetry" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)
      uniq = rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "decor-#{uniq}@example.com"})

      {:ok, b} =
        Sandbox.create_build(%{
          prompt: "hoops",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id,
          title: "Pickup Basketball"
        })

      %{build: b}
    end

    test "added, moved to another block, removed – each with its door", %{build: b} do
      s = %{"id" => "s1", "kind" => "sticker", "value" => "🎉", "x" => 0.5, "y" => 0.5}
      one = page([band("a", %{"decor" => [s]}), band("b")])
      two = page([band("a"), band("b", %{"decor" => [s]})])

      Decor.track_changes(b.id, nil, page([band("a"), band("b")]), one, "mimi")
      Decor.track_changes(b.id, nil, one, two, "host")
      Decor.track_changes(b.id, nil, two, page([band("a"), band("b")]), "host")

      import Ecto.Query
      rows = fn event -> Repo.all(from(e in "funnel_events", where: e.event == ^event and e.build_id == ^b.id, select: e.props)) end

      assert [%{"kind" => "sticker", "door" => "mimi"}] = rows.("decoration_added")
      assert [%{"what" => "repinned", "door" => "host"}] = rows.("decoration_changed")
      assert [%{"kind" => "sticker", "door" => "host"}] = rows.("decoration_removed")
    end
  end
end
