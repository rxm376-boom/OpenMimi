defmodule Autogenesis.AgentEvents.DeclaredControls do
  @moduledoc "Compile a Button's participation declaration against its actual native payload, action and visible list binding."
  alias Autogenesis.AgentEvents.Privacy
  alias Autogenesis.{Repo, Sandbox.CollectionRecord}

  @key ~r/^[a-zA-Z][a-zA-Z0-9_]{0,59}$/
  @identity ~w(id caller caller_id user user_id owner owner_id guest guest_id member member_key member_id
               participant participant_id actor actor_id bidder_id customer_token created_by granted_by
               role roles tier status_approval approved is_host is_owner is_admin recipient recipient_id)
  @control_keys ~w(description inputs row_label result)
  @action_keys ~w(type collection value_source open_to owner_only host_only requires_role requires_roles
                  toast)
  @error "Bind a visible Button to its real action and typed local inputs. A verified record must be inserted into the declared collection by this actor."

  def errors(tree) do
    walk(tree, tree, [], nil, [])
  end

  defp walk(map, tree, path, list, siblings) when is_map(map) do
    here =
      if Map.has_key?(map, "agent_interaction") and
           (not ui_path?(path) or not valid_node?(map, tree, list, siblings)) do
        [
          %{
            "code" => "invalid_agent_interaction",
            "path" => path ++ ["agent_interaction"],
            "message" => @error
          }
        ]
      else
        []
      end

    here ++
      Enum.flat_map(map, fn {key, val} ->
        parent = if map["type"] == "List" and key == "template", do: map, else: list
        # Immediately visible input siblings of the List remain available when
        # its row buttons are reached. Never import fields from another screen.
        peers =
          cond do
            key == "children" and is_list(val) -> val ++ siblings
            key == "template" and map["type"] == "List" -> shared_inputs(siblings)
            true -> []
          end

        walk(val, tree, path ++ [key], parent, peers)
      end)
  end

  defp walk(values, tree, path, list, siblings) when is_list(values),
    do:
      values
      |> Enum.with_index()
      |> Enum.flat_map(fn {v, i} -> walk(v, tree, path ++ [i], list, siblings) end)

  defp walk(_, _, _, _, _), do: []

  defp valid_node?(node, ast, list, siblings) do
    case describe(node, ast, list, siblings) do
      :device -> true
      {:ok, spec} -> fields_match?(spec, siblings)
      _ -> false
    end
  end

  def shared_inputs(peers),
    do:
      Enum.filter(
        peers,
        &match?(%{"type" => t} when t in ~w(NumberInput TextInput TextArea Toggle Select), &1)
      )

  def fields_match?(spec, fields) do
    label_visible?(spec.row, fields) and
      Enum.all?(spec.schema["properties"], fn {key, schema} ->
        matches = Enum.filter(fields, &(is_map(&1) && &1["bind"] == "$local." <> key))

        case matches do
          [field] ->
            Enum.all?(~w(write_action action_id options_source pattern), &is_nil(field[&1])) and
              field["email"] in [nil, false] and native_field?(field, schema)

          _ ->
            false
        end
      end)
  end

  defp label_visible?(nil, _), do: true

  defp label_visible?(%{iter: iter, label: label}, fields) do
    ref = "$" <> iter <> "." <> label

    Enum.any?(fields, fn
      %{"type" => type, "content" => ^ref} when type in ["Text", "Heading"] -> true
      _ -> false
    end)
  end

  defp native_field?(%{"type" => "NumberInput"} = field, %{"type" => t} = schema)
       when t in ~w(number integer) do
    (is_nil(field["min"]) or (is_number(field["min"]) and schema["minimum"] >= field["min"])) and
      (is_nil(field["max"]) or (is_number(field["max"]) and schema["maximum"] <= field["max"]))
  end

  defp native_field?(%{"type" => "Select", "options" => options}, %{"enum" => choices})
       when is_list(options) do
    values =
      Enum.map(options, fn
        %{"value" => value} -> value
        value when is_binary(value) -> value
        _ -> nil
      end)

    Enum.all?(choices, &(&1 in values))
  end

  defp native_field?(
         %{"type" => type} = field,
         %{"type" => "string", "maxLength" => max} = schema
       )
       when type in ~w(TextInput TextArea) do
    min = Map.get(schema, "minLength", 0)

    (is_nil(field["min_length"]) or
       (is_integer(field["min_length"]) and min >= field["min_length"])) and
      (is_nil(field["max_length"]) or
         (is_integer(field["max_length"]) and max <= field["max_length"])) and
      (field["required"] != true or min > 0)
  end

  defp native_field?(%{"type" => "Toggle"}, %{"type" => "boolean"}), do: true
  defp native_field?(_, _), do: false

  defp ui_path?(["screens", name | rest]) when is_binary(name), do: child_path?(rest)
  defp ui_path?(["ui" | rest]), do: child_path?(rest)
  defp ui_path?(_), do: false
  defp child_path?([]), do: true
  defp child_path?(["children", index | tail]) when is_integer(index), do: child_path?(tail)
  defp child_path?(["template" | tail]), do: child_path?(tail)
  defp child_path?(_), do: false

  def eligible?(%{"type" => "Button", "action_id" => id, "action_payload" => payload}, ast)
      when is_map(payload) and is_binary(id) do
    match?(%{"type" => "collection_insert"}, get_in(ast, ["actions", id])) and
      Enum.any?(payload, fn {key, value} -> value == "$local." <> key end)
  end

  def eligible?(_, _), do: false

  def describe(node, ast, list, fields) do
    d =
      if Map.has_key?(node, "agent_interaction") do
        node["agent_interaction"]
      else
        with true <- eligible?(node, ast) do
          %{
            "description" => node["label"],
            "result" => %{
              "kind" => "created_record",
              "collection" => ast["actions"][node["action_id"]]["collection"]
            }
          }
        end
      end

    describe_declared(node, ast, list, fields, d)
  end

  defp describe_declared(
         %{"type" => "Button", "action_id" => action} = node,
         ast,
         list,
         fields,
         d
       )
       when is_binary(action) and is_map(d) do
    with true <-
           plain_text?(d["description"]) and is_binary(node["label"]) and
             keys?(d, @control_keys) and is_map(get_in(ast, ["actions", action])) do
      case compile(d["result"], d, node, ast["actions"][action], list, fields) do
        {:ok, _spec} = ok ->
          # A page can choose its own name for the identity that owns a claim.
          # Only a server stamp may write it, including for custom controls.
          values = ast["actions"][action]["value_source"]

          claim_ids =
            Autogenesis.Claims.specs(ast)
            |> Enum.flat_map(&[&1[:holder_key], get_in(&1, [:via, :who_key])])

          if Enum.any?(
               claim_ids,
               &(is_binary(&1) and Map.has_key?(values, &1) and values[&1] != "$context.caller_id")
             ), do: :error, else: ok

        other ->
          other
      end
    else
      _ -> :error
    end
  end

  defp describe_declared(_, _, _, _, _), do: :error

  defp compile(%{"kind" => "device"} = result, d, _node, _action, _, _)
       when map_size(result) == 1 do
    if Map.drop(d, ["result", "description"]) == %{}, do: :device, else: :error
  end

  defp compile(
         %{"kind" => "created_record", "collection" => coll} = result,
         d,
         node,
         %{"type" => "collection_insert", "collection" => coll, "value_source" => values} = action,
         list,
         fields
       )
       when map_size(result) == 2 and is_map(values) do
    payload = node["action_payload"]
    inputs = infer_inputs(payload, Map.get(d, "inputs", %{}), fields)

    with true <-
           identifier?(coll) and not Privacy.sensitive_key?(coll) and
             is_map(inputs) and map_size(inputs) in 1..16 and is_map(payload),
         true <-
           keys?(action, @action_keys) and not Map.has_key?(node, "payload") and
             Enum.all?(inputs, fn {key, schema} ->
               input_key?(key) and input_schema?(schema) and payload[key] == "$local." <> key
             end),
         true <- guards?(node, inputs),
         {:ok, row} <-
           row_binding(
             list,
             Map.get_lazy(d, "row_label", fn -> infer_row_label(list, fields) end),
             Map.drop(payload, Map.keys(inputs))
           ),
         true <- valid_record?(values, payload) do
      {:ok,
       %{
         schema: %{
           "type" => "object",
           "additionalProperties" => false,
           "properties" => inputs,
           "required" => inputs |> Map.keys() |> Enum.sort()
         },
         required_values:
           Enum.map(node["requires"] || [], &String.replace_prefix(&1, "$local.", "")),
         action: node["action_id"],
         collection: coll,
         row: row,
         description: d["description"]
       }}
    else
      _ -> :error
    end
  end

  defp compile(_, _, _, _, _, _), do: :error

  # An explicit schema can narrow a visible control. Its bounds must still
  # satisfy fields_match?/2. Missing, ambiguous or dynamic fields stay in the UI.
  defp infer_inputs(payload, overrides, fields) when is_map(payload) and is_map(overrides) do
    Enum.reduce(payload, overrides, fn {key, ref}, schemas ->
      if ref == "$local." <> key do
        Map.put_new_lazy(schemas, key, fn ->
          case Enum.filter(fields, &(is_map(&1) and &1["bind"] == ref)) do
            [field] -> field_schema(field)
            _ -> nil
          end
        end)
      else
        schemas
      end
    end)
  end

  defp infer_inputs(_, _, _), do: nil

  defp field_schema(%{"type" => "NumberInput", "min" => min, "max" => max}),
    do: %{"type" => "number", "minimum" => min, "maximum" => max}

  defp field_schema(%{"type" => type, "max_length" => max} = f)
       when type in ~w(TextInput TextArea),
       do: %{
         "type" => "string",
         "minLength" => max(f["min_length"] || 0, if(f["required"] == true, do: 1, else: 0)),
         "maxLength" => max
       }

  defp field_schema(%{"type" => "Select", "options" => choices}) when is_list(choices),
    do: %{
      "type" => "string",
      "enum" =>
        Enum.map(choices, fn
          %{"value" => value} -> value
          value -> value
        end)
    }

  defp field_schema(%{"type" => "Toggle"}), do: %{"type" => "boolean"}
  defp field_schema(_), do: nil

  defp infer_row_label(nil, _), do: nil

  defp infer_row_label(list, fields) do
    prefix = "$" <> (list["iterator"] || "item") <> "."

    labels =
      for %{"type" => type, "content" => ref} <- fields,
          type in ["Text", "Heading"],
          is_binary(ref),
          String.starts_with?(ref, prefix),
          key = String.replace_prefix(ref, prefix, ""),
          identifier?(key),
          do: key

    case Enum.uniq(labels) do
      [label] -> label
      _ -> nil
    end
  end

  # A device can supply the local fields under its real visible control.
  # Never let a caller fill its identity, an arbitrary row ID or an unrelated local.
  defp guards?(node, inputs) do
    required = node["requires"] || []

    is_list(required) and
      Enum.all?(required, fn ref ->
        match?("$local." <> _, ref) and
          Map.has_key?(inputs, String.replace_prefix(ref, "$local.", ""))
      end)
  end

  def unfiltered?(list),
    do: Enum.all?(~w(where filter limit sort offset paginate searchable), &is_nil(list[&1]))

  defp row_binding(nil, nil, extras) when map_size(extras) == 0, do: {:ok, nil}

  defp row_binding(%{"data_source" => "$state." <> source} = list, label, extras) do
    iter = list["iterator"] || "item"

    with true <-
           unfiltered?(list) and identifier?(source) and
             identifier?(iter) and identifier?(label) and
             Privacy.display_field?(source, label, %{}),
         [{key, val}] <- Map.to_list(extras),
         true <- identifier?(key) and not reserved?(key) and val == "$" <> iter <> ".id" do
      {:ok, %{source: source, label: label, key: key, iter: iter}}
    else
      _ -> :error
    end
  end

  defp row_binding(_, _, _), do: :error

  defp valid_record?(values, payload) do
    present = Map.keys(payload)

    values["id"] in [nil, "$generate_id"] and values["created_by"] in [nil, "$context.caller_id"] and
      Enum.all?(present, &(values[&1] == "$action_payload." <> &1)) and
      Enum.all?(values, fn {dest, v} ->
        cond do
          dest == "id" -> v == "$generate_id"
          dest in ["created_by", "user_id"] -> v == "$context.caller_id"
          true -> dest in present and v == "$action_payload." <> dest
        end
      end)
  end

  defp input_schema?(%{"type" => "string", "enum" => items} = s) do
    map_size(s) == 2 and is_list(items) and length(items) in 1..30 and
      Enum.all?(items, &plain_text?/1)
  end

  defp input_schema?(%{"type" => "string", "maxLength" => max} = s),
    do:
      keys?(s, ~w(type minLength maxLength)) and is_integer(max) and max in 1..500 and
        is_integer(Map.get(s, "minLength", 0)) and Map.get(s, "minLength", 0) in 0..max

  defp input_schema?(%{"type" => type, "minimum" => min, "maximum" => max} = s)
       when type in ~w(integer number),
       do:
         map_size(s) == 3 and is_number(min) and is_number(max) and min <= max and
           (type == "number" or (is_integer(min) and is_integer(max)))

  defp input_schema?(%{"type" => "boolean"} = s), do: map_size(s) == 1
  defp input_schema?(_), do: false

  defp plain_text?(s),
    do:
      is_binary(s) and String.trim(s) != "" and byte_size(s) <= 300 and
        not is_nil(Privacy.safe_text(s))

  defp identifier?(k), do: is_binary(k) and Regex.match?(@key, k)
  defp keys?(map, keys), do: Enum.all?(Map.keys(map), &(&1 in keys))

  defp input_key?(key),
    do:
      identifier?(key) and not reserved?(key) and
        not String.ends_with?(key, ["_id", "_key", "_token"])

  defp reserved?(key), do: Macro.underscore(key) in @identity or Privacy.sensitive_key?(key)

  @doc "Bind this invocation's generated UUID to its authorized native insert. The marker is private to the MCP-created socket."
  def stamp(
        %{"type" => "collection_insert", "collection" => coll, "value_source" => values} = action,
        {coll, id}
      )
      when is_map(values) and is_binary(id), do: put_in(action, ["value_source", "id"], id)

  def stamp(action, _), do: action

  @doc "A private, stable correlation ID allows an interrupted receipt to confirm its exact native row."
  def record_id(grant_id, key, handle) do
    data = :erlang.term_to_binary({:declared_record_v1, grant_id, key, handle}, [:deterministic])
    mac = :crypto.mac(:hmac, :sha256, AutogenesisWeb.Endpoint.config(:secret_key_base), data)
    <<a::48, _::4, b::12, _::2, c::62, _::binary>> = mac
    Ecto.UUID.cast!(<<a::48, 8::4, b::12, 2::2, c::62>>)
  end

  def verify(build, surface, spec, id, actor, payload) do
    case Repo.get_by(CollectionRecord,
           build_id: build,
           surface: surface,
           collection: spec.collection,
           record_id: id
         ) do
      %{data: row} ->
        if to_string(row["created_by"]) == to_string(actor) and
             Map.take(row, Map.keys(payload)) == payload,
           do:
             {:ok,
              %{"outcome" => "created_record", "collection" => spec.collection, "record_id" => id}},
           else: :unconfirmed

      _ ->
        :unconfirmed
    end
  end
end
