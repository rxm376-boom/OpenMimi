defmodule Autogenesis.SeveralListsTest do
  @moduledoc """
  SEVERAL LISTS ON ONE EVENT (owner, Sep 30 2026). The claims pointer may be
  a list – a dish list, a carpool, a shift rota – and everything that speaks
  of "the bring list" has to say WHICH. Pinned: every list is named as the
  host knows it (the section that shows it); the watcher asking about a
  vegetarian dish reads only the lists about food; an alert on one list
  counts that list and says so, and without one says it counts them all; and
  the edit lanes ask "which one?" rather than guess.
  """
  # Not async: the lanes' model calls are answered through application env.
  use ExUnit.Case, async: false

  alias Autogenesis.{Claims, EventAlert, EventFacts, NodeIdentity, StructuralEdit, TargetedEdit}

  defp page do
    NodeIdentity.stamp(%{
      "initial_screen" => "home",
      "state" => %{
        "_c1" => "What are you bringing?",
        "dishes" => [%{"id" => "d1", "item" => "Dessert", "who" => ""}, %{"id" => "d2", "item" => "Drinks", "who" => "Ana"}],
        "rides" => [%{"id" => "r1", "item" => "Seat in Maya's car", "who" => ""}]
      },
      "derived_keys" => %{"dishes_open" => %{"op" => "array_filter", "source" => "dishes", "where" => %{"who" => ""}}},
      "claims" => [
        %{"source" => "dishes", "item" => "item", "holder" => "who"},
        %{"source" => "rides", "item" => "item", "holder" => "who"}
      ],
      "actions" => %{},
      "screens" => %{
        "home" => %{
          "type" => "Page",
          "children" => [
            # A host's tools never name a list.
            %{"type" => "Section", "title" => "Run the page", "visible_when" => "$context.is_host", "children" => [
              %{"type" => "List", "data_source" => "$state.dishes"}
            ]},
            %{"type" => "Section", "title" => "$state._c1", "children" => [%{"type" => "List", "data_source" => "$state.dishes_open"}]},
            %{"type" => "Section", "title" => "Carpool", "children" => [%{"type" => "List", "data_source" => "$state.rides"}]}
          ]
        }
      }
    })
  end

  describe "a list's name" do
    test "the section that shows it – through a view, in the host's own words – never a host's tools" do
      assert Claims.list_names(page()) == %{"dishes" => "What are you bringing?", "rides" => "Carpool"}
    end

    test "renaming the section renames the list; a list no section names reads as its key" do
      renamed = Claims.list_names(page(), %{"_c1" => "The table"})
      assert renamed["dishes"] == "The table"

      bare = put_in(page(), ["screens", "home", "children"], [])
      assert Claims.list_names(bare) == %{"dishes" => "Dishes", "rides" => "Rides"}
    end

    test "each item carries its list's name" do
      items = Claims.items_from(page(), page()["state"], nil)
      assert Enum.find(items, &(&1.item == "Dessert")).list_name == "What are you bringing?"
      assert Enum.find(items, &(&1.item == "Seat in Maya's car")).list_name == "Carpool"
    end
  end

  describe "the veggie watcher reads the lists about food" do
    test "a carpool's seats are not dishes" do
      items = Claims.items_from(page(), page()["state"], nil)
      assert Enum.map(Claims.food_items(items), & &1.item) |> Enum.sort() == ["Dessert", "Drinks"]
    end

    test "mirror: one list, or none that reads as food, keeps every item – the watcher is never silenced by a guess" do
      one = [%{item: "Tent", list: "kit", list_name: "Kit", diet: []}]
      assert Claims.food_items(one) == one

      none = [%{item: "Tent", list: "kit", list_name: "Kit", diet: []}, %{item: "Seat", list: "rides", list_name: "Carpool", diet: []}]
      assert Claims.food_items(none) == none
    end
  end

  describe "an alert on one list" do
    defp ctx(extra \\ %{}) do
      now = ~N[2026-09-14 12:00:00]
      build = %{lifecycle: "dated", lifecycle_param: "2026-09-19", start_time: "19:00", end_time: "23:00"}

      Map.merge(
        %{
          facts:
            Map.merge(EventFacts.time_facts(build, now), %{
              "open_claims" => 2,
              "lists" => %{"dishes" => %{"name" => "What are you bringing?", "open_claims" => 1}, "rides" => %{"name" => "Carpool", "open_claims" => 1}}
            }),
          people: [],
          items: ["Dessert", "Seat in Maya's car"],
          lists: %{"dishes" => "What are you bringing?", "rides" => "Carpool"},
          lifecycle: "dated",
          now: now,
          title: "Potluck"
        },
        extra
      )
    end

    test "names the list, counts only it, and its push says which" do
      assert {:ok, p} = EventAlert.preview(%{"kind" => "count", "fact" => "open_claims", "op" => "lte", "value" => 2, "on" => "carpool"}, ctx())
      assert p.sentence =~ "on “Carpool”"
      refute p.sentence =~ "bring-list"
      assert [%{"left" => "$state.event.lists.rides.open_claims"}] = p.attrs["trigger_clauses"]
    end

    test "without a list named, it says it counts them all" do
      assert {:ok, p} = EventAlert.preview(%{"kind" => "count", "fact" => "open_claims", "op" => "lte", "value" => 2}, ctx())
      assert p.sentence =~ "across all your lists"
      assert [%{"left" => "$state.event.open_claims"}] = p.attrs["trigger_clauses"]
    end

    test "a list that isn't there is refused with the names there are" do
      assert {:error, msg} = EventAlert.preview(%{"kind" => "count", "fact" => "open_claims", "op" => "lte", "value" => 2, "on" => "Snacks"}, ctx())
      assert msg =~ "Carpool"
    end

    test "mirror: one list reads exactly as before" do
      one = ctx(%{lists: %{"dishes" => "What are you bringing?"}})
      assert {:ok, p} = EventAlert.preview(%{"kind" => "count", "fact" => "open_claims", "op" => "lte", "value" => 2, "on" => "whatever"}, one)
      refute p.sentence =~ "on “"
      refute p.sentence =~ "across"
      assert [%{"left" => "$state.event.open_claims"}] = p.attrs["trigger_clauses"]
    end
  end

  describe "the desk's look-up" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Autogenesis.Repo, :manual) end)
      :ok
    end

    test "each list under its own name – a carpool's seats never read as dishes" do
      uniq = System.unique_integer([:positive])
      {:ok, owner} = Autogenesis.Accounts.register_user(%{email: "lists-#{uniq}@example.com"})
      {:ok, b} = Autogenesis.Sandbox.create_build(%{prompt: "potluck", raw_code: Jason.encode!(page()), owner_id: owner.id, title: "Potluck"})

      Process.delete(:ask_facts)
      {text, nil} = Autogenesis.AskMimi.run_tool(%{"name" => "look_up_bring_list", "input" => %{}}, %{build: b})

      assert text =~ ~s(On "What are you bringing?":)
      assert text =~ ~s(On "Carpool":)
      [dishes, rides] = String.split(text, "\n\n")
      assert dishes =~ "Dessert" and not (dishes =~ "Seat")
      assert rides =~ "Seat in Maya's car"
    end
  end

  describe "the lanes ask which one" do
    setup do
      on_exit(fn -> Application.delete_env(:autogenesis, :tool_call_fixture) end)
    end

    defp answer(input) do
      Application.put_env(:autogenesis, :tool_call_fixture, fn _name, _s, _u -> {:ok, input, %{input_tokens: 5, output_tokens: 5}} end)
    end

    test "the move lane and the patch lane answer the question, and nothing changes" do
      q = "Which one – “What are you bringing?” or “Carpool”?"
      answer(%{"decision" => "ask", "question" => q})

      json = Jason.encode!(page())
      assert StructuralEdit.attempt_evolve(json, "put the bring list on Memories") == {:unchanged, q}
      assert TargetedEdit.attempt_evolve(json, "make the bring list red") == {:unchanged, q}
    end

    test "mirror: an ask with no question is a decline, and escalates as before" do
      answer(%{"decision" => "ask"})
      assert StructuralEdit.attempt_evolve(Jason.encode!(page()), "put the bring list on Memories") == :escalate
    end
  end
end
