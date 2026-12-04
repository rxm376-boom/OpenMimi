defmodule Autogenesis.AgentEvents.DetailControls do
  @moduledoc """
  Bind a visible list row to a control on its detail screen. The forward
  route and selected id come from the declared list action. User data can
  only fill the numeric input rendered beside the submit button. The result
  is independently readable when that action stamps an actor and value onto
  the same selected row, as the auction's compare-and-set does.
  """
  alias Autogenesis.AgentEvents.Privacy

  @passive ~w(conditional sequence array_update collection_insert notify show_toast trigger_haptic set_local_fields)
  def describe(node, source, e, visible, allowed) do
    iter = node["iterator"] || "item"
    template = node["template"]

    with true <- is_map(template) and visible.(template, e),
         true <- template["action_payload"] == "$" <> iter <> ".id",
         %{"type" => "set_local_fields", "fields" => fields, "then_navigate" => screen} = select
         when is_map(fields) <- get_in(e.ast, ["actions", template["action_id"]]),
         true <- select["host_only"] != true and select["owner_only"] != true,
         [{local_id, "$action_payload"}] <-
           Enum.filter(fields, fn {_k, v} -> v == "$action_payload" end),
         %{} = detail <- get_in(e.ast, ["screens", screen]),
         label_key when is_binary(label_key) <- label_field(template, iter),
         true <- Privacy.display_field?(source, label_key, e.socket.assigns[:scope_config]),
         rows when is_list(rows) <- e.state[source] do
      for row <- rows,
          is_map(row),
          row["id"] != nil,
          display when is_binary(display) <- [Privacy.safe_text(row[label_key], label_key)],
          matches?(row, node["where"] || []),
          numbered <- entries(detail, Map.put(e, :selected, %{local_id => row["id"]}), visible),
          act = get_in(e.ast, ["actions", numbered.action]),
          is_map(act),
          allowed.(act),
          {:ok, field, who, value_field} <- [effect(act, source, local_id, numbered.field)],
          not Privacy.sensitive_key?(field),
          Privacy.display_field?(source, value_field, e.socket.assigns[:scope_config]),
          do: %{
            label: numbered.label <> " · " <> String.slice(display, 0, 100),
            field: field,
            min: numbered.min,
            op: {:detail, numbered.action, source, row["id"], local_id, field, who, value_field}
          }
    else
      _ -> []
    end
  end

  defp entries(n, env, visible) do
    if is_map(n) and visible.(n, env) do
      kids = n["children"] || []

      forms =
        for %{"type" => "NumberInput", "bind" => "$local." <> field} = input <- kids,
            visible.(input, env),
            %{"type" => "Button", "action_id" => action, "label" => label, "requires" => requires} =
              button <- kids,
            visible.(button, env),
            is_binary(label),
            requires == ["$local." <> field],
            do: %{
              field: field,
              action: action,
              label: render(label, env.state),
              min: input["min"]
            }

      forms ++ Enum.flat_map(kids, &entries(&1, env, visible))
    else
      []
    end
  end

  # Only a direct, displayed Heading/Text/ListRow title is eligible as a row
  # label. Arbitrary fields on a projected record are not published as names.
  defp label_field(node, iter) do
    [node | List.wrap(node["children"])]
    |> Enum.find_value(fn n ->
      value =
        case n["type"] do
          t when t in ["Heading", "Text"] -> n["content"]
          "ListRow" -> n["title"]
          _ -> nil
        end

      prefix = "$" <> iter <> "."

      if is_binary(value) and String.starts_with?(value, prefix) and
           Enum.all?(
             ~w(show visible_when hidden_when visible_roles hidden),
             &(not Map.has_key?(n, &1))
           ) do
        field = String.replace_prefix(value, prefix, "")
        if Regex.match?(~r/^[A-Za-z][A-Za-z0-9_]*$/, field), do: field
      end
    end)
  end

  defp matches?(row, clauses) when is_list(clauses) do
    Enum.all?(clauses, fn
      %{"op" => "eq", "field" => f, "value" => v} when is_binary(f) -> row[f] == v
      _ -> false
    end)
  end

  defp matches?(_, _), do: false

  defp effect(action, source, local_id, field) do
    ops = flatten(action)

    if Enum.all?(ops, &(&1["type"] in @passive)) do
      Enum.find_value(ops, :unsupported, fn
        %{
          "type" => "array_update",
          "target" => ^source,
          "match" => match,
          "update_payload" => update
        }
        when is_map(match) and is_map(update) ->
          who = key_for(update, "$context.caller_id")
          value = key_for(update, "$local." <> field)

          if is_binary(who) and is_binary(value) and match["id"] == "$local." <> local_id,
            do: {:ok, field, who, value}

        _ ->
          nil
      end)
    end
  end

  defp key_for(map, expected), do: Enum.find_value(map, fn {k, v} -> if v == expected, do: k end)

  defp flatten(%{} = action) do
    [
      action
      | Enum.flat_map(~w(on_true on_false steps), fn key ->
          List.wrap(action[key]) |> Enum.flat_map(&flatten/1)
        end)
    ]
  end

  defp flatten(_), do: [%{}]
  defp render("$state." <> key, s), do: Privacy.safe_text(s[key], key) || "Submit"
  defp render(text, _), do: Privacy.safe_text(text) || "Submit"
end
