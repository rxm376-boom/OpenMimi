defmodule Autogenesis.RecipeInputs do
  @moduledoc "Public configuration fields for instant recipes. The insertion owns its collision-resolved state keys."

  alias Autogenesis.MCP.Input
  @id %{"type" => "string", "minLength" => 1, "maxLength" => 96}
  @label %{"type" => "string", "minLength" => 1, "maxLength" => 240}
  @time %{"type" => "string", "minLength" => 1, "maxLength" => 80}

  def schema("signup_slots"),
    do: rows("choices", %{"id" => @id, "label" => @label, "at" => @time}, ~w(id label))

  def schema("schedule"),
    do:
      rows(
        "entries",
        %{"id" => @id, "title" => @label, "at" => @time, "place" => @label},
        ~w(id title at)
      )

  def schema(_), do: %{"type" => "object", "properties" => %{}, "additionalProperties" => false}

  defp rows(field, props, required) do
    item = %{
      "type" => "object",
      "properties" => props,
      "required" => required,
      "additionalProperties" => false
    }

    %{
      "type" => "object",
      "properties" => %{field => %{"type" => "array", "maxItems" => 200, "items" => item}},
      "additionalProperties" => false
    }
  end

  def seed(_recipe, _node, initial, inputs) when inputs == %{}, do: {:ok, initial}

  def seed(recipe, node, initial, inputs) do
    with :ok <- Input.validate(inputs, schema(recipe)),
         [{_, rows}] <- Map.to_list(inputs),
         true <-
           Enum.all?(rows, fn row -> Enum.all?(row, fn {_, v} -> String.trim(v) != "" end) end),
         true <- Enum.uniq_by(rows, & &1["id"]) == rows,
         "$state." <> key <- node["data_source"],
         true <- Map.has_key?(initial, key) do
      choices =
        if recipe == "signup_slots" do
          Enum.map(rows, &Map.merge(&1, %{"available" => true, "who" => "", "name" => ""}))
        else
          rows
        end

      {:ok, Map.put(initial, key, choices)}
    else
      _ -> {:error, :invalid_recipe_inputs}
    end
  end
end
