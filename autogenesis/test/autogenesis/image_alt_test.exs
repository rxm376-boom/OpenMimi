defmodule Autogenesis.ImageAltTest do
  @moduledoc """
  UX-AUDIT-4 M6 — THE HOST'S "DESCRIBE THIS PICTURE".

  A screen reader's words for a picture are DERIVED by the renderer (an
  explicit `alt`, else the image search's query, else the list row's title,
  else the section's own words – `render_text_media.dart`), so the builder
  model is taught nothing new about it (owner's ruling, Sep 19 2026: don't make
  the build model's job harder). The one thing the server owns is the host's
  override: the edit sheet's box writes `alt` through the one prop writer
  (`Draft.apply_node_op/5` set_style), trimmed and capped, and an empty box
  clears it back to the derived words.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.Builds.Draft
  alias Autogenesis.ComponentReference

  defp ast(image) do
    %{"ui" => %{"type" => "Page", "children" => [image]}}
  end

  defp set(ast, props),
    do: Draft.apply_node_op(ast, "set_style", ["ui", "children", 0], "Image", props)

  defp alt_of({:ok, %{"ui" => %{"children" => [node]}}}), do: Map.get(node, "alt")

  test "alt is (still) a prop Image declares, so a page that has one validates" do
    assert {"Image", _cat, _required, optional} =
             Enum.find(ComponentReference.components(), &(elem(&1, 0) == "Image"))

    assert "alt" in optional
  end

  describe "the host's box" do
    test "writes the words, trimmed" do
      img = %{"type" => "Image", "src" => "https://x.test/a.jpg"}

      assert alt_of(set(ast(img), %{"alt" => "  Ana   blowing out\nthe candles "})) ==
               "Ana blowing out the candles"
    end

    test "is capped at 150" do
      img = %{"type" => "Image", "src" => "https://x.test/a.jpg"}
      long = String.duplicate("a", 400)
      assert String.length(alt_of(set(ast(img), %{"alt" => long}))) == 150
    end

    test "an empty box clears it, back to the derived words" do
      img = %{"type" => "Image", "src" => "https://x.test/a.jpg", "alt" => "Old words"}
      assert alt_of(set(ast(img), %{"alt" => ""})) == nil
      assert alt_of(set(ast(img), %{"alt" => "   "})) == nil
    end

    test "is one of the props the one writer takes" do
      assert "alt" in Draft.style_props()
    end
  end
end
