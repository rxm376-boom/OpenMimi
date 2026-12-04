defmodule Autogenesis.SchemaDateRepair do
  @moduledoc """
  Mechanical repair: a collection field that demonstrably holds a DATE must be
  declared as one in the app's top-level `schemas`.

  The declared type isn't decoration: it is how the page and the platform agree
  a field holds a date. (It first mattered to the calendar index behind the
  bell's Upcoming view, which read only date-typed fields; that index was
  deleted in Sep 2026.)

  That is exactly how the Big Days template shipped: a `DatePicker` writing
  into a `big_days.date` collection field declared `"date": "text"`. Everything
  else about it was right — durable collection, conventional field name,
  ISO `YYYY-MM-DD` values, owner-scoped — and the whole feature silently did
  nothing on the strength of one word.

  The evidence used here is STRUCTURAL, never the field's name. A field is
  retyped only when a date input actually feeds it:

    * a `DatePicker` (or `DateTimePicker` / `TimePicker`) binds a draft key, and
      a `collection_insert` / `collection_upsert` / `collection_update` writes
      that key into the field, or
    * such a picker binds the row field directly (`$item.<field>` inside a
      collection-scoped form).

  Only `"text"` (or a missing type) is upgraded — a field the model already
  typed is left alone, so this can never downgrade or fight a deliberate
  choice. Idempotent: a second pass finds the type already correct and returns
  the AST unchanged.

  Runs inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  # mode → the schema type it implies. A DatePicker with no mode is a date.
  @mode_types %{
    "date" => "date",
    "datetime" => "datetime",
    "date_time" => "datetime",
    "time" => "time"
  }

  @date_components ~w(DatePicker DateTimePicker TimePicker DateField)

  @writers ~w(collection_insert collection_upsert collection_update)

  # Types we're allowed to overwrite. Anything else was a deliberate choice.
  @weak_types ["text", "string", ""]

  def repair(%{"schemas" => schemas} = ast) when is_map(schemas) and map_size(schemas) > 0 do
    bindings = date_bindings(ast)

    if bindings == %{} do
      ast
    else
      case field_types(ast, bindings) do
        types when map_size(types) == 0 -> ast
        types -> Map.put(ast, "schemas", apply_types(schemas, types))
      end
    end
  end

  def repair(ast), do: ast

  # --------------------------------------------------------------------------
  # 1. Every state/local path a date input writes into, and what kind of date.

  defp date_bindings(ast) do
    ast
    |> ui_roots()
    |> Enum.reduce(%{}, &collect_bindings/2)
  end

  defp collect_bindings(%{"type" => type} = node, acc)
       when is_binary(type) do
    acc =
      if type in @date_components do
        case node["bind"] do
          bind when is_binary(bind) and bind != "" ->
            Map.put_new(acc, bind, Map.get(@mode_types, to_string(node["mode"] || "date"), "date"))

          _ ->
            acc
        end
      else
        acc
      end

    Enum.reduce(node, acc, fn {_k, v}, a -> collect_bindings(v, a) end)
  end

  defp collect_bindings(node, acc) when is_map(node),
    do: Enum.reduce(node, acc, fn {_k, v}, a -> collect_bindings(v, a) end)

  defp collect_bindings(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_bindings/2)

  defp collect_bindings(_other, acc), do: acc

  defp ui_roots(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) -> Map.values(screens)
      _ -> List.wrap(Map.get(ast, "ui"))
    end
  end

  # --------------------------------------------------------------------------
  # 2. Which {collection, field} pairs those bindings land in.

  defp field_types(ast, bindings) do
    direct = direct_row_bindings(bindings)

    ast
    |> Map.get("actions", %{})
    |> case do
      actions when is_map(actions) -> Map.values(actions)
      _ -> []
    end
    |> Enum.reduce(direct, fn action, acc -> scan_action(action, bindings, acc) end)
  end

  # A picker bound straight at a row field — "$item.due" inside a collection
  # form. The collection isn't named on the binding, so it applies to every
  # schema that declares that field; apply_types/2 only touches weak types, so
  # a same-named text field elsewhere is the one risk, and it is a small one.
  defp direct_row_bindings(bindings) do
    Enum.reduce(bindings, %{}, fn {bind, type}, acc ->
      case bind do
        "$item." <> field when field != "" -> Map.put(acc, {:any, field}, type)
        _ -> acc
      end
    end)
  end

  defp scan_action(%{"type" => type, "collection" => collection} = action, bindings, acc)
       when type in @writers and is_binary(collection) do
    values =
      case action["value_source"] || action["values"] do
        m when is_map(m) -> m
        _ -> %{}
      end

    acc =
      Enum.reduce(values, acc, fn {field, source}, a ->
        case is_binary(source) && Map.get(bindings, source) do
          nil -> a
          false -> a
          date_type -> Map.put(a, {collection, field}, date_type)
        end
      end)

    scan_children(action, bindings, acc)
  end

  defp scan_action(action, bindings, acc) when is_map(action),
    do: scan_children(action, bindings, acc)

  defp scan_action(list, bindings, acc) when is_list(list),
    do: Enum.reduce(list, acc, fn a, x -> scan_action(a, bindings, x) end)

  defp scan_action(_action, _bindings, acc), do: acc

  # Writers hide inside sequence steps and conditional branches.
  defp scan_children(action, bindings, acc) do
    Enum.reduce(action, acc, fn {_k, v}, a ->
      if is_map(v) or is_list(v), do: scan_action(v, bindings, a), else: a
    end)
  end

  # --------------------------------------------------------------------------
  # 3. Write the types back, upgrading weak declarations only.

  defp apply_types(schemas, types) do
    Map.new(schemas, fn {collection, schema} ->
      {collection, apply_to_schema(collection, schema, types)}
    end)
  end

  defp apply_to_schema(collection, %{"fields" => fields} = schema, types)
       when is_map(fields) do
    updated =
      Map.new(fields, fn {field, declared} ->
        wanted =
          Map.get(types, {collection, field}) || Map.get(types, {:any, field})

        if is_binary(wanted) and weak?(declared) do
          {field, wanted}
        else
          {field, declared}
        end
      end)

    Map.put(schema, "fields", updated)
  end

  defp apply_to_schema(_collection, schema, _types), do: schema

  defp weak?(declared) when is_binary(declared),
    do: String.downcase(String.trim(declared)) in @weak_types

  defp weak?(nil), do: true
  defp weak?(_), do: false
end
