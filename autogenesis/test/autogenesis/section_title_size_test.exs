defmodule Autogenesis.SectionTitleSizeTest do
  @moduledoc """
  A SECTION'S TITLE SIZE (owner, Sep 30 2026). Pinned: "title_size" is a
  Section prop the host's style sheet and Mimi's edit lanes write through the
  one style door, taught in the component table, cleared back to the default
  with "", and Mimi's changes are counted with their door.
  """
  use ExUnit.Case, async: false

  alias Autogenesis.{ComponentReference, Repo, Sandbox, StructuralEdit}
  alias Autogenesis.Builds.Draft

  defp style(props) do
    section = %{"type" => "Section", "nid" => "n1", "title" => "Where", "children" => []}
    ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => [section]}}}
    {:ok, ast} = Draft.apply_node_op(ast, "set_style", ["screens", "home", "children", 0], "Section", props)
    get_in(ast, ["screens", "home", "children", Access.at(0)])
  end

  test "a section takes the four type steps" do
    for size <- ~w(sm md lg xl), do: assert(style(%{"title_size" => size})["title_size"] == size)
  end

  test "a value outside the set is refused, and \"\" is the default" do
    refute Map.has_key?(style(%{"title_size" => "huge"}), "title_size")
    refute Map.has_key?(style(%{"title_size" => "16px"}), "title_size")
    refute Map.has_key?(style(%{"title_size" => ""}), "title_size")
  end

  test "every door reaches it, and the component table teaches it" do
    assert "title_size" in Draft.style_props()
    assert "title_size" in StructuralEdit.style_props(), "the edit lane cannot set it"
    assert ComponentReference.prop_enums()["Section"]["title_size"] == ~w(sm md lg xl)
  end

  describe "Mimi's changes are counted" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      uniq = rem(System.os_time(:microsecond), 100_000_000) + System.unique_integer([:positive])
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "title-#{uniq}@example.com"})

      {:ok, b} =
        Sandbox.create_build(%{
          prompt: "hoops",
          raw_code: ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id,
          title: "Pickup Basketball"
        })

      %{build: b}
    end

    test "a size, with its door; nothing changed, nothing counted", %{build: b} do
      page = fn props ->
        %{"screens" => %{"home" => %{"type" => "Page", "children" => [Map.merge(%{"type" => "Section", "nid" => "n1", "title" => "Where"}, props)]}}}
      end

      Autogenesis.PartLooks.track_changes(b.id, nil, page.(%{}), page.(%{"title_size" => "lg"}), "mimi")
      Autogenesis.PartLooks.track_changes(b.id, nil, page.(%{"title_size" => "lg"}), page.(%{"title_size" => "lg"}), "mimi")

      import Ecto.Query

      rows = Repo.all(from(e in "funnel_events", where: e.event == "section_title_size_set" and e.build_id == ^b.id, select: e.props))
      assert [%{"size" => "lg", "door" => "mimi"}] = rows
    end
  end
end
