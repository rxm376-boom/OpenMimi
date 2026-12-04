defmodule Autogenesis.TopBandSizesTest do
  @moduledoc """
  JOURNEY 10 (Oct 1 2026) – the two lines every event's top band is made of,
  sized from both doors. A host could size a Text and a Heading from a block's
  style sheet, and not the event's name (an EditInline drawn as a heading) or
  the small line above it (an Overline). Pinned: both take their steps through
  the one style door, a value outside the set is refused, the older spellings
  templates carry stay legal, and the component table teaches all of it.

  And the Big header ("Just the words") arrives as a Container – one block
  with an edge of its own, so a host can take and move the whole header.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{ComponentReference, InsertTemplates}
  alias Autogenesis.Builds.Draft

  defp style(node, props) do
    ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => [node]}}}
    {:ok, ast} = Draft.apply_node_op(ast, "set_style", ["screens", "home", "children", 0], node["type"], props)
    get_in(ast, ["screens", "home", "children", Access.at(0)])
  end

  @title %{"type" => "EditInline", "nid" => "n1", "value" => "$state.name", "variant" => "display"}
  @overline %{"type" => "Overline", "nid" => "n2", "content" => "It's their birthday"}

  test "the event's name takes the five title steps" do
    for v <- ~w(h4 h3 h2 h1 display2), do: assert(style(@title, %{"variant" => v})["variant"] == v)
  end

  test "a card's variant is not a title's, and a stranger is refused" do
    assert style(@title, %{"variant" => "elevated"})["variant"] == "display"
    assert style(@title, %{"variant" => "48px"})["variant"] == "display"
  end

  test "the older spellings stay legal, so nothing stored is repaired away" do
    variants = ComponentReference.prop_enums()["EditInline"]["variant"]
    for v <- ~w(display heading), do: assert(v in variants)
  end

  test "the line above it takes the four type steps, and \"\" is the default" do
    for size <- ~w(sm md lg xl), do: assert(style(@overline, %{"size" => size})["size"] == size)
    refute Map.has_key?(style(Map.put(@overline, "size", "lg"), %{"size" => ""}), "size")
    assert ComponentReference.prop_enums()["Overline"]["size"] == ~w(sm md lg xl)
  end

  test "a Big header in words alone is one Container with its three lines" do
    ast = %{"screens" => %{"home" => %{"type" => "Page", "children" => []}}, "state" => %{}}
    {:ok, node, seeds, _} = InsertTemplates.materialize_fragment("hero.type", ast)

    assert node["type"] == "Container"
    assert node["padding"] == "normal"
    assert Enum.map(node["children"], & &1["type"]) == ~w(Overline Heading Text)
    assert seeds |> Map.values() |> Enum.sort() == Enum.sort(["You're invited", "Headline", "One line of context underneath."])
  end
end
