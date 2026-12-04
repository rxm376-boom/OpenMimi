defmodule Autogenesis.ComponentProperties do
  @moduledoc """
  Author-facing property contracts for typed UI nodes. Nested payloads and
  row dictionaries belong to their own consumers and retain their own keys.
  """
  alias Autogenesis.AstWalker
  alias Autogenesis.ComponentReference, as: Reference

  @shared ~w(accent accent2 span expanded visible_when hidden_when show hidden visible_roles tone_source tone_map write_action agent_interaction)
  @containers ~w(nid type children child template)
  # Older documents and normalization passes also use these contextual keys.
  @extra %{
    "Form" => ~w(own_only),
    "Timeline" => ~w(empty),
    "List" => ~w(fill title),
    "Scoreboard" => ~w(empty),
    "Alert" => ~w(title),
    "Modal" => ~w(title)
  }
  @structured ~w(tone_map agent_interaction slots)
  @word_props ~w(content title subtitle label heading eyebrow caption placeholder helper)

  def kinds(type) do
    Map.new(names(type), fn key ->
      kind =
        cond do
          key in Reference.row_selectors(type) -> "row_field"
          Map.has_key?(Reference.enum_props_for(type), key) -> "enum"
          key in @structured -> "object"
          String.starts_with?(Reference.binding_shapes(type)[key] || "", "$") -> "binding"
          key in @word_props -> "text_or_binding"
          true -> nil
        end

      {key, kind}
    end)
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  defp names(type) do
    label =
      if type in ~w(DatePicker NumberInput ProgressBar Select TextArea TextInput),
        do: ["label"],
        else: []

    font = if Reference.font_block?(type), do: ["font"], else: []
    payload = if Reference.action_payloads()[type], do: ["action_payload"], else: []

    presets = if Reference.part_contract(type), do: ["preset", "slots"], else: []

    Enum.uniq(
      presets ++
        Reference.props(type) ++
        Map.keys(Reference.enum_props_for(type)) ++
        @shared ++
        @containers ++ Map.get(@extra, type, []) ++ label ++ font ++ payload
    )
  end

  # Imports may contain other accepted or retired properties. Flag high-confidence
  # spelling errors before canonicalization, leaving unrelated document repairs intact.
  def check_document(ast) do
    AstWalker.reduce_nodes(ast, :ok, &check_spelling/2)
  end

  def check_subtree(node), do: AstWalker.reduce_node(node, :ok, &check_spelling/2)

  defp check_spelling(_node, {:error, _} = error), do: error

  defp check_spelling(%{"type" => type} = node, :ok) when is_binary(type) do
    allowed = names(type)

    Enum.find_value(Map.keys(node) -- allowed, :ok, fn key ->
      # The renderer exposes additional contextual properties for layout/editing.
      # Only an unambiguous, one-character typo of a real component property is
      # actionable in an imported document.
      candidates =
        Enum.filter(Reference.props(type), fn name ->
          String.length(key) >= 4 and abs(String.length(name) - String.length(key)) <= 1 and
            String.bag_distance(key, name) >= 0.75 and
            one_edit?(String.graphemes(key), String.graphemes(name))
        end)

      if length(candidates) == 1 && key not in Autogenesis.Builds.Draft.style_props() do
        {:error,
         %{
           "code" => "unsupported_property",
           "component" => type,
           "nid" => node["nid"],
           "property" => key,
           "suggestion" => hd(candidates),
           "message" => "#{type} does not declare #{key}. Did you mean #{hd(candidates)}?"
         }}
      end
    end)
  end

  defp check_spelling(_, :ok), do: :ok
  defp one_edit?([h | left], [h | right]), do: one_edit?(left, right)

  defp one_edit?([a | left], [b | right]),
    do: left == right or left == [b | right] or right == [a | left]

  defp one_edit?([_], []), do: true
  defp one_edit?([], [_]), do: true
  defp one_edit?(_, _), do: false

  def check_patch(%{"type" => type} = node, props) do
    allowed = names(type)
    enums = Reference.enum_props_for(type)

    Enum.find_value(Enum.sort(props), :ok, fn {key, value} ->
      reason =
        cond do
          key not in allowed && !Map.has_key?(node, key) ->
            closest = Enum.max_by(allowed, &String.jaro_distance(key, &1))
            near = if String.jaro_distance(key, closest) >= 0.83, do: closest
            {"unsupported_property", "This block does not declare that property.", near}

          key in Reference.row_selectors(type) && !(is_binary(value) && String.trim(value) != "") ->
            {"invalid_property", "Use the name of a field on each row.", nil}

          key in @structured && !is_map(value) ->
            {"invalid_property", "Supply an object with named entries.", nil}

          is_list(enums[key]) && !is_nil(value) && !is_binary(value) ->
            {"invalid_property", "Use a named value or a binding.", nil}

          is_list(enums[key]) && is_binary(value) && !String.starts_with?(value, "$") &&
              value not in enums[key] ->
            {"invalid_property", "Choose one of " <> Enum.join(enums[key], ", ") <> ".", nil}

          true ->
            nil
        end

      if reason do
        {code, message, suggestion} = reason

        {:error,
         %{
           "code" => code,
           "component" => type,
           "nid" => node["nid"],
           "property" => key,
           "message" => "#{type}.#{key}: #{message}"
         }
         |> then(fn error ->
           if suggestion, do: Map.put(error, "suggestion", suggestion), else: error
         end)}
      end
    end)
  end
end
