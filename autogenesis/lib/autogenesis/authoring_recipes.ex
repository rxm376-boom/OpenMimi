defmodule Autogenesis.AuthoringRecipes do
  @moduledoc """
  Ready interactive blocks. A recipe owns its data and action names, allocated
  against the target document at insert time. Names inside double braces are
  declared by the recipe. Literal field names and host copy pass through.
  """
  @source Path.expand("../../priv/agent_reference/recipes.json", __DIR__)
  @external_resource @source
  @recipes @source |> File.read!() |> Jason.decode!()

  def build(id, key, action) do
    case @recipes[id] do
      nil ->
        :error

      recipe ->
        names = Map.new(recipe["keys"], &{&1, key.(&1)})
        names = Enum.into(recipe["action_ids"], names, &{&1, action.(&1)})

        {resolve(recipe["node"], names), resolve(recipe["seeds"], names),
         resolve(recipe["extras"], names)}
    end
  end

  defp resolve(value, names) when is_map(value) do
    Map.new(value, fn {k, v} -> {resolve(k, names), resolve(v, names)} end)
  end

  defp resolve(value, names) when is_list(value), do: Enum.map(value, &resolve(&1, names))

  defp resolve(value, names) when is_binary(value) do
    Regex.replace(~r/\{\{([a-z_]+)\}\}/, value, fn _, id -> Map.fetch!(names, id) end)
  end

  defp resolve(value, _), do: value
end
