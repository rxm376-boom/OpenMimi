defmodule Autogenesis.MCP.Input do
  @moduledoc """
  Validates tool arguments against the subset of JSON Schema used by Mimi's
  own tool definitions. Domain modules additionally validate page semantics,
  identity, resource ownership, and effects.
  """

  def validate(value, schema), do: check(value, schema, "$")

  defp check(value, schema, path) do
    cond do
      Map.has_key?(schema, "const") and value != schema["const"] ->
        {:error, path <> ": expected " <> Jason.encode!(schema["const"])}

      is_list(schema["enum"]) and value not in schema["enum"] ->
        {:error, path <> ": unsupported choice"}

      not matches_type?(value, schema["type"]) ->
        {:error, path <> ": expected " <> inspect(schema["type"])}

      is_list(schema["oneOf"]) and
          Enum.count(schema["oneOf"], &(check(value, &1, path) == :ok)) != 1 ->
        {:error, path <> ": expected exactly one supported option"}

      is_list(schema["anyOf"]) and
          not Enum.any?(schema["anyOf"], &(check(value, &1, path) == :ok)) ->
        {:error, path <> ": unsupported option"}

      is_map(value) ->
        object(value, schema, path)

      is_list(value) ->
        with :ok <- bounds(length(value), schema["minItems"], schema["maxItems"], path) do
          case schema["items"] do
            nil ->
              :ok

            items ->
              value
              |> Enum.with_index()
              |> first_error(fn {item, i} -> check(item, items, "#{path}[#{i}]") end)
          end
        end

      is_binary(value) ->
        bounds(String.length(value), schema["minLength"], schema["maxLength"], path)

      is_number(value) ->
        bounds(value, schema["minimum"], schema["maximum"], path)

      true ->
        :ok
    end
  end

  defp matches_type?(_, nil), do: true
  defp matches_type?(v, ts) when is_list(ts), do: Enum.any?(ts, &matches_type?(v, &1))
  defp matches_type?(v, "object"), do: is_map(v)
  defp matches_type?(v, "string"), do: is_binary(v)
  defp matches_type?(v, "integer"), do: is_integer(v)
  defp matches_type?(v, "number"), do: is_number(v)
  defp matches_type?(v, "array"), do: is_list(v)
  defp matches_type?(v, "boolean"), do: is_boolean(v)
  defp matches_type?(v, "null"), do: is_nil(v)
  defp matches_type?(_, _), do: false

  defp object(value, schema, path) do
    props = schema["properties"] || %{}

    case Enum.find(schema["required"] || [], &(not Map.has_key?(value, &1))) do
      nil ->
        first_error(value, fn {key, v} ->
          field = path <> "." <> String.slice(key, 0, 100)

          case Map.fetch(props, key) do
            {:ok, type} ->
              check(v, type, field)

            :error ->
              case schema["additionalProperties"] do
                false -> {:error, field <> ": unknown field"}
                type when is_map(type) -> check(v, type, field)
                _ -> :ok
              end
          end
        end)

      key ->
        {:error, path <> "." <> key <> ": required"}
    end
  end

  defp bounds(v, min, _, path) when is_number(min) and v < min,
    do: {:error, path <> ": below minimum"}

  defp bounds(v, _, max, path) when is_number(max) and v > max,
    do: {:error, path <> ": exceeds maximum"}

  defp bounds(_, _, _, _), do: :ok

  defp first_error(values, test) do
    Enum.reduce_while(values, :ok, fn item, _ ->
      case test.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end
end
