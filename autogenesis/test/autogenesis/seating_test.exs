defmodule Autogenesis.SeatingTest do
  @moduledoc """
  SEAT-PLAN §2. Seating is not a new data model — it is the quota claim shape
  with a picture on it, so what these tests pin is the JOIN between the two:
  the chart draws the lists the `claims` pointer names, and a host assignment
  writes where the pointer reads.
  """
  use ExUnit.Case, async: true

  alias Autogenesis.{Claims, ComponentReference, ComponentTypeValidator, RequiredPropsValidator, Templates}

  describe "where a claim list lives" do
    test "a schema-declared list is a collection, whatever state holds" do
      ast = %{"schemas" => %{"seats" => %{"fields" => %{"name" => "text"}}}}

      assert Claims.storage(ast, "seats") == :collection
    end

    test "a plain seeded array is state" do
      assert Claims.storage(%{"state" => %{"seats" => []}}, "seats") == :state
    end

    test "the declaration wins over what state happens to hold" do
      # THE BUG THIS EXISTS FOR: a collection-backed list is hydrated INTO
      # state by its on_mount collection_query, so "state has rows" is true of
      # both shapes. Deciding on that would send a host's assignment to the
      # screen and lose it on the next load.
      ast = %{
        "schemas" => %{"seats" => %{"fields" => %{"name" => "text"}}},
        "state" => %{"seats" => [%{"name" => "Ana"}]}
      }

      assert Claims.storage(ast, "seats") == :collection
    end

    test "an unknown list is state, never a collection that doesn't exist" do
      assert Claims.storage(%{}, "nothing") == :state
    end
  end

  describe "the SeatingChart component" do
    test "is admitted, taught, and its required props are enforced" do
      assert "SeatingChart" in ComponentTypeValidator.valid_components()
      assert "SeatingChart" in ComponentReference.component_names()

      required = ComponentReference.required_props("SeatingChart")
      assert Enum.sort(required) == ~w(data_source fills_source key_field)

      enforced = Map.get(RequiredPropsValidator.required_props(), "SeatingChart", [])
      assert Enum.sort(enforced) == Enum.sort(required),
             "a chart missing one of these draws nothing — it must be a real gate"
    end

    test "a chart without its three props is escalated, not repaired" do
      ast = %{
        "screens" => %{"home" => %{"type" => "Page", "children" => [%{"type" => "SeatingChart"}]}}
      }

      assert {:error, _} = RequiredPropsValidator.validate(ast)
    end
  end

  describe "the exemplar" do
    setup do
      %{template: Templates.get_by_slug("seated-dinner")}
    end

    test "exists and is routable", %{template: template} do
      assert template, "seated-dinner is missing — did templates.ex get touched after adding it?"
      assert "seated-dinner" in Templates.routable_slugs()
    end

    test "the chart draws the lists the pointer names", %{template: template} do
      ast = template["ast"]
      spec = Claims.spec(ast)
      chart = find_type(ast, "SeatingChart")

      assert spec, "the exemplar must declare the pointer, or the desk is blind to the room"
      assert spec.via, "seating is the QUOTA shape — seats keyed back to a table"

      # This is the whole invariant. Draw one pair of lists and declare
      # another and the page looks right while the organizer's desk counts
      # something else.
      assert chart["data_source"] == "$state.#{spec.source}"
      assert chart["fills_source"] == "$state.#{spec.via.source}"
      assert chart["key_field"] == spec.via.key
      assert chart["who_field"] == spec.via.who
      assert chart["capacity_field"] == spec.needed
      assert chart["label_field"] == spec.item
    end

    test "its seeded room reads as claimable items", %{template: template} do
      ast = template["ast"]
      spec = Claims.spec(ast)
      items = Claims.parse_items(ast["state"]["tables"], ast["state"]["seats"], spec)

      # Two tables of four (WALK-LOG Journey 32: the old 8+8+6+6 offered 28
      # seats for an 8-spot dinner).
      assert length(items) == 2
      assert Enum.all?(items, &(&1.needed > 0)), "a table with no seats is not a table"
    end

    test "it teaches asks and the Q&A alongside", %{template: template} do
      rsvp = find_type(template["ast"], "Rsvp")

      assert is_list(rsvp["asks"]) and rsvp["asks"] != [],
             "the sit-down is where a menu choice is asked — it should teach it"

      assert Enum.any?(rsvp["asks"], & &1["required"])
      assert find_type(template["ast"], "QABox"), "the formal exemplar answers the same questions once"
    end

    test "a guest's own seat is taken and given up by the page's own actions", %{template: template} do
      ast = template["ast"]
      chart = find_type(ast, "SeatingChart")

      for prop <- ~w(claim_action release_action) do
        assert Map.has_key?(ast["actions"], chart[prop]),
               "#{prop} names an action the page doesn't have"
      end
    end
  end

  describe "the Q&A pass" do
    test "the formal exemplars carry the box the platform already answers through" do
      for slug <- ~w(event-rsvp camping-weekend move-day seated-dinner) do
        ast = Templates.get_by_slug(slug)["ast"]

        assert find_type(ast, "QABox"), "#{slug} has no QABox"

        assert "load_questions" in (ast["on_mount"] || []),
               "#{slug}'s questions never load"
      end
    end
  end

  defp find_type(node, type) when is_map(node) do
    if node["type"] == type do
      node
    else
      node |> Map.values() |> Enum.find_value(&find_type(&1, type))
    end
  end

  defp find_type(list, type) when is_list(list), do: Enum.find_value(list, &find_type(&1, type))
  defp find_type(_, _), do: nil
end
