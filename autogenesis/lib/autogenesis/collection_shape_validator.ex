defmodule Autogenesis.CollectionShapeValidator do
  @moduledoc """
  Enforces the optional top-level `"schemas"` declaration — the record shape
  of each collection — against every collection operation in the AST.

  THE PROBLEM. Collections had no declared shape: the field names on a record
  existed only as strings scattered across inserts, queries, triggers and
  bindings, so a one-character drift ("fed_at" written, "feed_at" queried)
  shipped as an app whose list is silently empty forever. RowFieldValidator
  catches the binding-side of this by INFERENCE; nothing at all checked the
  collection-op side, where the collection is named EXPLICITLY on every op —
  the easiest place in the entire AST to be exact.

  THE DECLARATION (optional, per collection):

      "schemas": {
        "walks": {"fields": {"started_at": "datetime",
                             "duration_seconds": "number",
                             "notes": "text"}}
      }

  Types: #{"text number boolean date datetime list map"}. The schema is a
  VALIDATION contract, not a runtime one — the executor stays permissive
  (validators gate, runtime tolerates), the renderer ignores the key, and a
  collection with no schema is checked by nobody, exactly as before. The
  `collections` CRUD macro publishes a schema for what it builds
  (AstMacros.put_schema), so macro-built apps get this for free.

  WHAT IS CHECKED, for every op naming a declared collection (found anywhere
  — actions, trigger `do` lists, trigger `due` specs):

    * write payload keys (`value_source`, `update_payload`) exist in the
      schema (plus the server-stamped id / created_by / created_at);
    * `field`, `match_key`, `order_by`, and every `where` entry's field
      exist in the schema;
    * the declaration itself is well-formed (unknown type = error, because a
      typo'd type would silently weaken every later consumer of the schema).

  Walks the base tree and every `audiences` fork; a fork inherits the base
  schemas (surfaces partition the DATA, not the shape) and may extend them.
  """

  # "image" is a hosted-image-URL string (what a "photo" form field submits) —
  # distinct from "text" so consumers (form inference, exports, share cards)
  # can treat it as a picture rather than prose.
  @field_types ~w(text number boolean date datetime list map image)
  # Server-stamped on every record — always legal to reference, never declared.
  @auto_fields ~w(id created_by created_at)

  # Op keys whose value is a map of record fields.
  @payload_keys ~w(value_source update_payload)
  # Op keys whose value is a single field name.
  @field_keys ~w(field match_key order_by)

  def validate(ast) when is_map(ast) do
    base_schemas = schemas_of(ast)

    errors =
      ast
      |> trees()
      |> Enum.flat_map(fn {label, tree} ->
        schemas = Map.merge(base_schemas, schemas_of(tree))
        declaration_errors(schemas_of(tree), label) ++ op_errors(tree, schemas, label)
      end)
      |> Enum.uniq()

    case errors do
      [] -> :ok
      list -> {:error, list}
    end
  end

  def validate(_), do: :ok

  # ------------------------------------------------------------------

  defp trees(ast) do
    forks =
      case Map.get(ast, "audiences") do
        %{} = a ->
          a
          |> Enum.filter(fn {_tier, tree} -> is_map(tree) end)
          |> Enum.map(fn {tier, tree} -> {"audiences.#{tier} ", tree} end)

        _ ->
          []
      end

    [{"", ast} | forks]
  end

  defp schemas_of(tree) do
    case Map.get(tree, "schemas") do
      %{} = s -> s
      _ -> %{}
    end
  end

  # ------------------------------------------------------------------
  # The declaration itself.

  defp declaration_errors(schemas, label) do
    Enum.flat_map(schemas, fn
      {name, %{"fields" => fields} = spec} when is_map(fields) and map_size(fields) > 0 ->
        Enum.flat_map(fields, fn
          {_f, type} when type in @field_types ->
            []

          {f, type} ->
            [
              "#{label}schemas.#{name} declares field '#{f}' with type #{inspect(type)}, " <>
                "which is not a schema type. Valid types: #{Enum.join(@field_types, ", ")}."
            ]
        end) ++ names_errors(spec, fields, name, label)

      {name, _} ->
        [
          "#{label}schemas.#{name} must be {\"fields\": {\"<name>\": \"<type>\"}} with at " <>
            "least one field — an empty or malformed schema protects nothing."
        ]
    end)
  end

  # `"names"` — the fields holding a person's name (Autogenesis.GuestNames
  # cuts them at egress for viewers the list's level does not admit). A name
  # the schema does not declare protects nobody, so it is an error, not a
  # warning: the cut would look for a field no row carries.
  defp names_errors(%{"names" => names}, fields, name, label) do
    listed = if is_binary(names), do: [names], else: names

    cond do
      not is_list(listed) or not Enum.all?(listed, &(is_binary(&1) and &1 != "")) ->
        ["#{label}schemas.#{name}.names must be a list of field names, e.g. \"names\": [\"name\"]."]

      true ->
        for f <- listed, not Map.has_key?(fields, f) do
          "#{label}schemas.#{name}.names lists '#{f}', which is not one of its declared fields " <>
            "(#{fields |> Map.keys() |> Enum.sort() |> Enum.join(", ")}). Name the field that holds the person's name."
        end
    end
  end

  defp names_errors(_spec, _fields, _name, _label), do: []

  # ------------------------------------------------------------------
  # Every op that names a declared collection, wherever it lives.

  defp op_errors(tree, schemas, label) when map_size(schemas) > 0 do
    # Deliberately NOT walking "screens": a UI node with a "collection" prop
    # (CollectionForm, CommentThread) declares its fields for humans, and the
    # binding side is RowFieldValidator's job. Ops live in actions, triggers
    # and scheduled_actions.
    ["actions", "triggers", "scheduled_actions", "on_mount"]
    |> Enum.map(&Map.get(tree, &1))
    |> Enum.flat_map(&collect_ops/1)
    |> Enum.flat_map(&check_op(&1, schemas, label))
  end

  defp op_errors(_tree, _schemas, _label), do: []

  defp collect_ops(node) when is_map(node) do
    own = if is_binary(node["collection"]), do: [node], else: []
    own ++ Enum.flat_map(Map.values(node), &collect_ops/1)
  end

  defp collect_ops(list) when is_list(list), do: Enum.flat_map(list, &collect_ops/1)
  defp collect_ops(_), do: []

  defp check_op(op, schemas, label) do
    name = op["collection"]

    case get_in(schemas, [name, "fields"]) do
      fields when is_map(fields) ->
        known = Map.keys(fields) ++ @auto_fields
        what = op_desc(op)

        payload_errs =
          for pk <- @payload_keys,
              payload = op[pk],
              is_map(payload),
              {k, _v} <- payload,
              k not in known do
            "#{label}#{what} on '#{name}' writes field '#{k}', which is not in the " <>
              "collection's declared shape — declared: #{Enum.join(Map.keys(fields), ", ")}. " <>
              "Fix the name, or add it to schemas.#{name}.fields; a misspelled field is " <>
              "stored but never read, and the read side stays nil forever."
          end

        field_errs =
          for fk <- @field_keys,
              f = op[fk],
              is_binary(f),
              not dynamic?(f),
              f not in known do
            "#{label}#{what} on '#{name}' references field '#{f}' (as #{fk}), which is not " <>
              "in the collection's declared shape — declared: " <>
              "#{Enum.join(Map.keys(fields), ", ")}. A mistyped field here matches nothing: " <>
              "the query returns every row or none, silently."
          end

        where_errs =
          case op["where"] do
            clauses when is_list(clauses) ->
              for c <- clauses,
                  is_map(c),
                  f = c["field"],
                  is_binary(f),
                  not dynamic?(f),
                  f not in known do
                "#{label}#{what} on '#{name}' filters where.field '#{f}', which is not in " <>
                  "the collection's declared shape — declared: " <>
                  "#{Enum.join(Map.keys(fields), ", ")}."
              end

            _ ->
              []
          end

        payload_errs ++ field_errs ++ where_errs

      _ ->
        []
    end
  end

  # A $-path in a field position resolves at runtime — not checkable here.
  defp dynamic?(v), do: String.starts_with?(v, "$")

  defp op_desc(%{"type" => t}) when is_binary(t), do: "#{t}"
  defp op_desc(_), do: "collection op"
end
