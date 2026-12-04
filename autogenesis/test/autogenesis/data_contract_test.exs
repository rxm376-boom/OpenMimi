defmodule Autogenesis.DataContractTest do
  @moduledoc """
  DATA-PLAN §2. An evolve may redesign anything and must not lose an event's
  data. A DROP was already safe (SeedMerge keeps a live key the declaration no
  longer mentions); a RENAME was not — the rows sit under the old name, the
  page binds the new one, and every guest opens an empty event.

  Half of these tests are REFUSALS, and they are the important half. A wrong
  pairing does not lose one list, it pours one list into another, so the bar
  for carrying data is evidence rather than arithmetic.
  """
  use ExUnit.Case

  alias Autogenesis.{Collections, DataContract, Repo, Sandbox}

  # Module level, not inside the describe: a defp in a describe block is the
  # thing the defp-in-describe scan exists to catch.
  defp schema(type),
    do: %{"schemas" => %{"walks" => %{"fields" => %{"at" => type, "notes" => "text"}}}}

  defp skeleton do
    [%{"id" => "mains", "label" => "Mains"}, %{"id" => "sides", "label" => "Sides"}]
  end

  describe "carried - the declaration fingerprint" do
    test "a skeleton list is recognised by the row ids it declares" do
      base = %{"courses" => skeleton(), "dishes" => []}
      next = %{"menu" => skeleton(), "dishes" => []}

      stored = %{
        "courses" => Enum.map(skeleton(), &Map.put(&1, "taken_by", "Ana")),
        "dishes" => [%{"id" => "d1", "name" => "Bo"}]
      }

      {out, carried} = DataContract.migrate_state(base, next, stored)

      assert carried == [{"courses", "menu"}]
      assert Enum.at(out["menu"], 0)["taken_by"] == "Ana", "the claims come with it"
      assert Map.has_key?(out, "courses"), "the source is left in place, never deleted"
    end

    test "a declared scalar is recognised by its declared value" do
      base = %{"blurb" => "Bring a dish"}
      next = %{"intro" => "Bring a dish"}
      stored = %{"blurb" => "Bring a dish or a drink"}

      assert DataContract.renames(base, next, stored) == [{"blurb", "intro"}]
    end
  end

  describe "carried - the binding fingerprint" do
    test "a participation list is recognised by the nodes that read it" do
      # Declared [] on both sides, so there is nothing in the declaration to
      # match on. What identifies it is that the same nodes read it, and a node
      # keeps its id across a re-emission.
      base = %{"questions" => []}
      next = %{"asks" => []}
      stored = %{"questions" => [%{"id" => "q1", "body" => "Parking?", "created_by" => 7}]}
      binds = {%{"questions" => ["n-12", "n-9"]}, %{"asks" => ["n-9", "n-12"]}}

      {out, carried} = DataContract.migrate_state(base, next, stored, binds)

      assert carried == [{"questions", "asks"}]
      assert Enum.at(out["asks"], 0)["body"] == "Parking?"
    end

    test "bindings/1 reads the node ids that reference each key" do
      tree = %{
        "screens" => %{
          "home" => %{
            "type" => "Page",
            "children" => [
              %{"nid" => "n-1", "type" => "List", "data_source" => "$state.questions"},
              %{
                "nid" => "n-2",
                "type" => "Text",
                "content" => "{{$state.questions.length}} so far"
              },
              %{"nid" => "n-3", "type" => "Text", "content" => "no bindings here"}
            ]
          }
        }
      }

      assert DataContract.bindings(tree) == %{"questions" => ["n-1", "n-2"]}
    end
  end

  describe "refused - a wrong pairing is worse than no pairing" do
    test "a list holding answers is NOT poured into an unrelated empty list" do
      # The case that rules out a one-in-one-out fallback: exactly one key
      # dropped and one added, and pairing them would move forty answers into
      # a photo list.
      base = %{"questions" => []}
      next = %{"photos" => []}
      stored = %{"questions" => [%{"id" => "q1", "body" => "Parking?"}]}

      {out, carried} = DataContract.migrate_state(base, next, stored)

      assert carried == []
      assert out == stored, "the data stays where it is, invisible but recoverable"
    end

    test "different binding nodes refuse just as firmly" do
      base = %{"questions" => []}
      next = %{"photos" => []}
      stored = %{"questions" => [%{"id" => "q1"}]}
      binds = {%{"questions" => ["n-1"]}, %{"photos" => ["n-44"]}}

      assert DataContract.renames(base, next, stored, binds) == []
    end

    test "an ambiguous fingerprint pairs nothing" do
      rows = [%{"id" => "a", "label" => "A"}]
      base = %{"x" => rows, "y" => rows}
      next = %{"p" => rows, "q" => rows}
      stored = %{"x" => [%{"id" => "a", "c" => 1}], "y" => [%{"id" => "a", "c" => 2}]}

      assert DataContract.renames(base, next, stored) == []
    end

    test "a destination that already holds data is left alone" do
      base = %{"courses" => skeleton()}
      next = %{"menu" => skeleton()}
      stored = %{"courses" => [%{"id" => "mains"}], "menu" => [%{"id" => "other"}]}

      assert DataContract.renames(base, next, stored) == []
    end

    test "a list is never carried into a scalar, even on identical bindings" do
      base = %{"items" => []}
      next = %{"note" => ""}
      stored = %{"items" => [%{"id" => "i1"}]}
      binds = {%{"items" => ["n-3"]}, %{"note" => ["n-3"]}}

      assert DataContract.renames(base, next, stored, binds) == []
    end

    test "a key with nothing in it is not a rename worth making" do
      assert DataContract.renames(%{"a" => []}, %{"b" => []}, %{"a" => []}) == []
    end

    test "an unchanged declaration never fires" do
      base = %{"courses" => skeleton(), "dishes" => []}
      stored = %{"courses" => skeleton(), "dishes" => [%{"id" => "d1"}]}

      assert DataContract.renames(base, base, stored) == []
    end
  end

  describe "a date type a rewrite retyped away" do
    test "a date demoted to text is restored" do
      out = DataContract.carry_schema_types(schema("datetime"), schema("text"))
      assert out["schemas"]["walks"]["fields"]["at"] == "datetime"
      assert out["schemas"]["walks"]["fields"]["notes"] == "text", "everything else is left alone"
    end

    test "one direction only - gaining a date is the model's business" do
      out = DataContract.carry_schema_types(schema("text"), schema("date"))
      assert out["schemas"]["walks"]["fields"]["at"] == "date"
    end

    test "one direction only - an unrelated retype is left alone" do
      out = DataContract.carry_schema_types(schema("text"), schema("number"))
      assert out["schemas"]["walks"]["fields"]["at"] == "number"
    end

    test "swapping one date spelling for another is not a demotion" do
      out = DataContract.carry_schema_types(schema("datetime"), schema("date"))
      assert out["schemas"]["walks"]["fields"]["at"] == "date"
    end

    test "a collection the rewrite dropped is not resurrected" do
      out = DataContract.carry_schema_types(schema("date"), %{"schemas" => %{}})
      assert out == %{"schemas" => %{}}
    end

    test "the JSON form passes a non-binary straight through" do
      assert DataContract.carry_schema_types_json(nil, "x") == "x"
      assert DataContract.carry_schema_types_json("{}", %{}) == %{}
    end

    test "the JSON form restores through an encode/decode round trip" do
      old = Jason.encode!(schema("date"))
      new = Jason.encode!(schema("text"))

      assert DataContract.carry_schema_types_json(old, new)
             |> Jason.decode!()
             |> get_in(["schemas", "walks", "fields", "at"]) == "date"
    end
  end

  describe "collections carry their rows" do
    setup do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

      {:ok, owner} =
        Autogenesis.Accounts.register_user(%{
          email:
            "datacontract-#{System.os_time(:microsecond)}-#{System.unique_integer([:positive])}@example.com"
        })

      {:ok, build} =
        Sandbox.create_build(%{
          prompt: "friendsgiving potluck",
          raw_code:
            ~s({"initial_screen":"home","screens":{"home":{"type":"Page","children":[]}},"state":{}}),
          owner_id: owner.id
        })

      %{build: build}
    end

    test "a renamed collection keeps every row", %{build: build} do
      Collections.insert(build.id, "dishes", %{"id" => "d1", "dish" => "Lasagne"})
      Collections.insert(build.id, "dishes", %{"id" => "d2", "dish" => "Slaw"})

      fields = %{"fields" => %{"dish" => "text", "name" => "text"}}

      assert [{"dishes", "plates"}] =
               DataContract.migrate_collections(
                 build.id,
                 %{"dishes" => fields},
                 %{"plates" => fields}
               )

      assert Collections.count(build.id, "plates") == 2
      assert Collections.count(build.id, "dishes") == 0

      assert Enum.map(Collections.list(build.id, "plates"), & &1["dish"]) == [
               "Lasagne",
               "Slaw"
             ]
    end

    test "a differently-shaped collection is not a rename", %{build: build} do
      Collections.insert(build.id, "dishes", %{"id" => "d1", "dish" => "Lasagne"})

      assert DataContract.migrate_collections(
               build.id,
               %{"dishes" => %{"fields" => %{"dish" => "text"}}},
               %{"photos" => %{"fields" => %{"url" => "image"}}}
             ) == []

      assert Collections.count(build.id, "dishes") == 1
      assert Collections.count(build.id, "photos") == 0
    end

    test "rename refuses when the destination already holds rows", %{build: build} do
      Collections.insert(build.id, "dishes", %{"id" => "d1"})
      Collections.insert(build.id, "plates", %{"id" => "p1"})

      assert {:ok, 0} = Collections.rename(build.id, "dishes", "plates")
      assert Collections.count(build.id, "dishes") == 1
      assert Collections.count(build.id, "plates") == 1
    end
  end
end
