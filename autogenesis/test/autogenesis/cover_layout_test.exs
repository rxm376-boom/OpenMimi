defmodule Autogenesis.CoverLayoutTest do
  @moduledoc """
  THE OPENING BANNER'S COVER (COVER-PLAN §4, owner Sep 29 2026). Pinned:
  where the cover sits and how big it is are two props on the banner, written
  by the host's style sheet and Mimi's edit lane through the one style door,
  taught in the component table, cleared back to Auto with "", and Mimi's
  changes are counted with their door.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{ComponentReference, Repo, Sandbox, StructuralEdit}
  alias Autogenesis.Builds.Draft

  defp style(props) do
    band = %{"type" => "Band", "nid" => "n1", "children" => []}
    ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => [band]}}}
    {:ok, ast} = Draft.apply_node_op(ast, "set_style", ["screens", "home", "children", 0], "Band", props)
    get_in(ast, ["screens", "home", "children", Access.at(0)])
  end

  test "the banner takes a cover layout and a cover size" do
    for layout <- ~w(top left right card over none) do
      assert style(%{"cover_layout" => layout})["cover_layout"] == layout
    end

    for size <- ~w(small medium large full) do
      assert style(%{"cover_size" => size})["cover_size"] == size
    end
  end

  test "a value outside the set is refused, and \"\" is Auto" do
    refute Map.has_key?(style(%{"cover_layout" => "poster"}), "cover_layout")
    refute Map.has_key?(style(%{"cover_size" => "huge"}), "cover_size")
    refute Map.has_key?(style(%{"cover_layout" => ""}), "cover_layout")
    refute Map.has_key?(style(%{"cover_size" => ""}), "cover_size")
  end

  test "both doors reach them, and the component table teaches them" do
    for prop <- ~w(cover_layout cover_size) do
      assert prop in Draft.style_props()
      assert prop in StructuralEdit.style_props(), "the edit lane cannot set #{prop}"
    end

    band = ComponentReference.prop_enums()["Band"]
    assert band["cover_layout"] == ~w(top left right card over none)
    assert band["cover_size"] == ~w(small medium large full)
  end

  describe "Mimi's changes are counted" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      uniq = rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "layout-#{uniq}@example.com"})

      {:ok, b} =
        Sandbox.create_build(%{
          prompt: "hoops",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id,
          title: "Pickup Basketball"
        })

      %{build: b}
    end

    test "a layout and a size, each with its door", %{build: b} do
      band = fn props ->
        %{"screens" => %{"home" => %{"type" => "Page", "children" => [Map.merge(%{"type" => "Band", "nid" => "n1"}, props)]}}}
      end

      Autogenesis.PartLooks.track_changes(b.id, nil, band.(%{}), band.(%{"cover_layout" => "left", "cover_size" => "small"}), "mimi")
      # Nothing changed: nothing counted.
      Autogenesis.PartLooks.track_changes(b.id, nil, band.(%{"cover_layout" => "left"}), band.(%{"cover_layout" => "left"}), "mimi")

      import Ecto.Query

      rows = fn event ->
        Repo.all(from(e in "funnel_events", where: e.event == ^event and e.build_id == ^b.id, select: e.props))
      end

      assert [%{"layout" => "left", "door" => "mimi"}] = rows.("banner_look_set")
      assert [%{"size" => "small", "door" => "mimi"}] = rows.("cover_size_set")
    end
  end
end
