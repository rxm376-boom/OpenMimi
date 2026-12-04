defmodule Autogenesis.AgentEvents.NativeControls do
  @moduledoc "Resolve visible native button payloads from the same projected event rows the participant can see."
  alias Autogenesis.{ActionExecutor, CapabilityRegistry, AgentEvents.Privacy}
  alias Autogenesis.AgentEvents.DeclaredControls

  @identifier ~r/^[a-zA-Z][a-zA-Z0-9_]*$/

  # A native control may need local state or an OS dialog. Only execute
  # actions whose complete input can be established from the published page.
  def button(node, action, allowed? \\ fn _ -> true end) do
    if runnable?(action, allowed?) and
         node["requires"] in [nil, []] and is_nil(node["payload"]) and
         is_nil(node["action_payload"]) and not reads?(action, "$action_payload") do
      {:ok, node["action_id"], nil, confirmation(node)}
    else
      :device
    end
  end

  def rows(
        %{"data_source" => "$state." <> source, "template" => %{"type" => "ListRow"} = template} =
          list,
        e,
        allowed?
      ) do
    iter = list["iterator"] || "item"

    with true <- e.role in ~w(owner cohost) and "events:write" in e.ctx.scopes,
         true <- DeclaredControls.unfiltered?(Map.delete(list, "sort")),
         true <- Regex.match?(@identifier, iter),
         {:ok, title_key} <- field(template["title"], iter),
         true <- Privacy.display_field?(source, title_key, e.socket.assigns.scope_config),
         rows when is_list(rows) <- e.state[source] do
      counts = Enum.frequencies_by(Enum.filter(rows, &is_map/1), & &1["id"])

      for row when is_map(row) <- rows,
          id = row["id"],
          not is_nil(id) and counts[id] == 1,
          title = Privacy.safe_text(row[title_key], title_key),
          is_binary(title),
          row_visible?(template, iter, row),
          control when is_map(control) <- List.wrap(template["actions"]),
          row_visible?(control, iter, row),
          name when is_binary(name) <- [control["action_id"]],
          action when is_map(action) <- [e.ast["actions"][name]],
          action["host_only"] == true and allowed?.(action) and runnable?(action, allowed?),
          {:ok, payload} <- [row_payload(control["action_payload"], iter, row)],
          label when is_binary(label) <- [Privacy.safe_text(control["label"])],
          do:
            {label <> " · " <> String.slice(title, 0, 100), name, payload, confirmation(control)}
    else
      _ -> []
    end
  end

  def rows(_, _, _), do: []

  defp runnable?(action, allowed?) when is_map(action) do
    if action["type"] in CapabilityRegistry.generic_button_actions() and
         is_nil(action["then"]) and not reads?(action, "$local.") and
         (not (action["owner_only"] == true or action["host_only"] == true) or allowed?.(action)) do
      steps = Enum.flat_map(~w(steps on_true on_false), &List.wrap(action[&1]))

      if action["type"] in ~w(sequence conditional) do
        Enum.any?(steps, &runnable?(&1, allowed?)) and
          Enum.all?(steps, fn step ->
            runnable?(step, allowed?) or
              (is_map(step) and step["type"] in CapabilityRegistry.feedback_actions())
          end)
      else
        true
      end
    else
      false
    end
  end

  defp runnable?(_, _), do: false

  defp reads?(action, prefix), do: String.contains?(Jason.encode!(action), prefix)

  defp confirmation(%{"confirm" => message}) when is_binary(message), do: message
  defp confirmation(%{"confirm" => %{"message" => message}}) when is_binary(message), do: message

  defp confirmation(%{"confirm" => value}) when value not in [nil, false],
    do: "Confirm this event action."

  defp confirmation(_), do: nil

  defp field(ref, iter) when is_binary(ref) do
    prefix = "$" <> iter <> "."
    field = String.replace_prefix(ref, prefix, "")
    if field != ref and Regex.match?(@identifier, field), do: {:ok, field}, else: :error
  end

  defp field(_, _), do: :error

  defp row_payload(ref, iter, row) when is_binary(ref) do
    with {:ok, key} <- field(ref, iter),
         {:ok, value} <- Map.fetch(row, key),
         true <- is_binary(value) or is_number(value) or is_boolean(value),
         do: {:ok, value},
         else: (_ -> :error)
  end

  defp row_payload(fields, iter, row) when is_map(fields) do
    Enum.reduce_while(fields, {:ok, %{}}, fn {k, ref}, {:ok, acc} ->
      case row_payload(ref, iter, row) do
        {:ok, value} -> {:cont, {:ok, Map.put(acc, k, value)}}
        _ -> {:halt, :error}
      end
    end)
  end

  defp row_payload(_, _, _), do: :error

  defp row_visible?(node, iter, row) do
    Enum.all?(
      ~w(visible_roles enabled enabled_when disabled disabled_when disabled_when_empty
      requires opens_modal closes_modal own_only),
      &is_nil(node[&1])
    ) and node["hidden"] != true and
      gate?(Map.get(node, "show", node["visible_when"]), iter, row, true) and
      gate?(node["hidden_when"], iter, row, false)
  end

  defp gate?(nil, _, _, _), do: true
  defp gate?(val, _, _, wanted) when is_boolean(val), do: val == wanted

  defp gate?(expr, iter, row, wanted) when is_binary(expr) do
    # Only row predicates with literal operands can be reconstructed here.
    # Unsupported local/device-dependent expressions keep their native UI.
    prefix = Regex.escape("$" <> iter <> ".")
    operand = ~S/(?:-?\d+(?:\.\d+)?|true|false|"[^"\\&|]*"|'[^'\\&|]*')/
    comparison = "#{prefix}[a-zA-Z][a-zA-Z0-9_]*(?:\\s*(?:==|!=|>=|<=|>|<)\\s*#{operand})?"
    valid = Regex.compile!("^#{comparison}(?:\\s*(?:&&|\\|\\|)\\s*#{comparison})*$")

    and? = String.contains?(expr, "&&")
    or? = String.contains?(expr, "||")

    if Regex.match?(valid, expr) and not (and? and or?) do
      parts = String.split(expr, if(and?, do: "&&", else: "||"))

      values =
        Enum.map(parts, fn test ->
          ref = String.replace(String.trim(test), "$" <> iter <> ".", "$state.")
          ActionExecutor.condition_true?(ref, row)
        end)

      if(and?, do: Enum.all?(values), else: Enum.any?(values)) == wanted
    else
      false
    end
  end

  defp gate?(_, _, _, _), do: false
end
