defmodule Autogenesis.AgentDrafts.Definitions do
  @moduledoc "Address a single named definition on an authored surface, independently of live participant data."
  alias Autogenesis.Pointers

  @maps %{"action" => "actions", "derivation" => "derived_keys", "schema" => "schemas"}
  def families, do: ["action", "derivation", "schema", "pointer"]

  def read(tree, %{"family" => family, "key" => key} = args) do
    with {:ok, path} <- path(family, key),
         {:ok, value} <- fetch(tree, path) do
      Autogenesis.AgentDrafts.DefinitionReferences.describe(tree, family, key, value, args)
    end
  end

  def read(tree, %{"family" => family} = args) do
    offset = Map.get(args, "offset", 0)
    limit = Map.get(args, "limit", 20)

    if family in families() and is_integer(offset) and offset >= 0 and is_integer(limit) and
         limit in 1..40 do
      keys =
        if family == "pointer" do
          Enum.filter(Pointers.all(), &Map.has_key?(tree, &1))
        else
          Map.keys(tree[@maps[family]] || %{})
        end
        |> Enum.sort()

      {:ok,
       %{
         "family" => family,
         "keys" => Enum.slice(keys, offset, limit),
         "total" => length(keys),
         "next_offset" => if(offset + limit < length(keys), do: offset + limit)
       }}
    else
      {:error, :invalid_definition_selector}
    end
  end

  def read(_, _), do: {:error, :missing_selector}

  def edit(tree, %{"op" => "set_definition", "family" => family, "key" => key, "value" => value}) do
    with {:ok, path} <- path(family, key),
         :ok <- shape(family, key, value) do
      case path do
        [name] -> {:ok, Map.put(tree, name, value)}
        [root, name] -> {:ok, Map.update(tree, root, %{name => value}, &Map.put(&1, name, value))}
      end
    end
  end

  def edit(tree, %{"op" => "remove_definition", "family" => family, "key" => key}) do
    with {:ok, path} <- path(family, key),
         {:ok, _} <- fetch(tree, path) do
      {_value, updated} = pop_in(tree, path)
      {:ok, updated}
    end
  end

  def edit(_, _), do: {:error, :invalid_definition}

  defp path("pointer", key) do
    if key in Pointers.all(), do: {:ok, [key]}, else: {:error, :unknown_pointer}
  end

  defp path(family, key) when is_binary(key) and byte_size(key) in 1..128 do
    case Map.fetch(@maps, family) do
      {:ok, root} -> {:ok, [root, key]}
      :error -> {:error, :unknown_definition_family}
    end
  end

  defp path(_, _), do: {:error, :invalid_definition_key}

  defp fetch(tree, path) do
    case get_in(tree, path) do
      nil -> {:error, :missing_definition}
      value -> {:ok, value}
    end
  end

  defp shape("pointer", "pulse", value) when is_binary(value), do: :ok

  defp shape("pointer", key, value) when key in ["claims", "poll"] and is_list(value) do
    if Enum.all?(value, &is_map/1), do: :ok, else: {:error, :invalid_pointer}
  end

  defp shape(_, _, value) when is_map(value), do: :ok
  defp shape(_, _, _), do: {:error, :invalid_definition}
end
