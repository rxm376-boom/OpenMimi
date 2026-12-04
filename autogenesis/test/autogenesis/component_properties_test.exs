defmodule Autogenesis.ComponentPropertiesTest do
  use ExUnit.Case, async: true
  alias Autogenesis.{AstWalker, ComponentProperties, ComponentReference, Templates}
  alias Autogenesis.AgentDrafts.Compiler

  test "every shipped Agenda preserves its row color selection and map when materialized" do
    selectors = fn tree ->
      AstWalker.reduce_nodes(tree, [], fn
        %{"type" => "Agenda", "tone" => key} = n, acc -> [{key, n["tone_map"]} | acc]
        _, acc -> acc
      end)
    end

    templates = Enum.filter(Templates.corpus(), &(selectors.(&1["ast"]) != []))
    assert length(templates) >= 8

    for template <- templates do
      assert selectors.(Templates.materialize_ast(template["ast"])) == selectors.(template["ast"]),
             template["slug"]
    end

    assert ComponentProperties.kinds("Agenda")["tone"] == "row_field"
    assert ComponentProperties.kinds("Text")["tone"] == "enum"
    assert ComponentProperties.kinds("Agenda")["tone_map"] == "object"
    assert ComponentProperties.kinds("Spinner")["is_loading"] == "binding"
    assert ComponentProperties.kinds("Text")["content"] == "text_or_binding"
    refute Map.has_key?(ComponentReference.enum_props_for("Agenda"), "tone")
  end

  test "agent patches identify the property and block, and accept the suggested change" do
    surface = Compiler.blank("Night")
    [%{"nid" => nid} | _] = surface["screens"]["home"]["children"]

    patch = fn props ->
      Compiler.edit(surface, %{"op" => "patch_node", "nid" => nid, "props" => props})
    end

    assert {:error,
            %{
              "code" => "unsupported_property",
              "nid" => ^nid,
              "property" => "aliggn",
              "suggestion" => "align"
            }} = patch.(%{"aliggn" => "center"})

    assert {:error, %{"code" => "invalid_property", "property" => "align"}} =
             patch.(%{"align" => "middle"})

    for value <- [42, %{"misplaced" => true}, ["center"]] do
      assert {:error, %{"code" => "invalid_property", "property" => "align"}} = patch.(%{"align" => value})
    end
    assert {:ok, _} = patch.(%{"align" => nil})
    assert {:ok, changed} = patch.(%{"align" => "center"})
    assert hd(changed["screens"]["home"]["children"])["align"] == "center"

    assert :ok =
             ComponentProperties.check_patch(%{"type" => "Agenda"}, %{
               "tone" => "status",
               "tone_map" => %{"finished" => "success", "en route" => "info"}
             })
  end

  test "an imported block cannot hide a near-miss inside a branch or row template" do
    node = %{
      "type" => "Match",
      "value" => "$state.confirmed",
      "cases" => %{"true" => %{"type" => "Text", "content" => "Ready", "aliggn" => "center"}}
    }

    assert {:error, %{"property" => "aliggn", "suggestion" => "align"}} =
             Compiler.edit(Compiler.blank("Night"), %{
               "op" => "replace_surface",
               "document" => %{"screens" => %{"home" => node}, "initial_screen" => "home"}
             })
  end

  test "gallery surface imports preserve every shipped contextual property" do
    for template <- Templates.corpus() do
      assert :ok == ComponentProperties.check_document(template["ast"]), template["slug"]

      assert :ok == ComponentProperties.check_document(Templates.materialize_ast(template["ast"])),
             template["slug"]
    end
  end

  test "native row-colour editing uses field selectors and preserves arbitrary status labels" do
    ast = %{
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            %{"type" => "Agenda", "data_source" => "$state.rows", "nid" => "agenda-row"}
          ]
        }
      }
    }

    props = %{
      "nid" => "agenda-row",
      "tone" => "progress",
      "tone_map" => %{"on time" => "success"}
    }

    assert {:ok, changed} =
             Autogenesis.Builds.Draft.apply_node_op(
               ast,
               "set_style",
               ["screens", "home", "children", 0],
               "Agenda",
               props
             )

    assert [node] = changed["screens"]["home"]["children"]
    assert node["tone"] == "progress"
    assert node["tone_map"] == %{"on time" => "success"}
  end
end
