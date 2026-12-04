defmodule Autogenesis.ConfirmToneRepair do
  @moduledoc """
  Mechanical repair: every "Are you sure?" on a page says, in its button's
  colour, whether the tap destroys something.

  ## The observation

  A Button or a row action may carry `"confirm"` (a string, or a map with
  title, message, confirm_label and an optional tone). The renderer's dialog
  painted the confirming button red unless the tree said otherwise, and the
  doctrine never teaches a tone – so "Crown this call as the winner?",
  "Accept this offer?" and "Reveal the results?" asked in the colour of a
  delete. About fifteen shipped templates did. Red is a meaning on this
  platform (DESIGN-SYSTEM.md, Destructive actions), and a meaning shown on
  everything means nothing.

  ## Why this can be mechanical

  Whether a tap destroys is a fact of the action it fires, not of the words
  around it: a removal or a clear (`@destructive`) anywhere in its tree –
  sequence steps, conditional branches, dispatch cases, a named action it
  calls – makes the confirm `"danger"`. So does a control that already
  declares itself dangerous (`tone` / `variant` "danger", e.g. a row action
  "Not bringing it"). Everything else is `"accent"`: the event's own colour.

  A tone the tree already gives is kept. A string confirm becomes the map
  form with the same words as its message, which the renderer draws the same
  way. Idempotent; runs inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  @destructive ~w(array_remove array_clear collection_delete collection_clear clear_state void_order)

  # Top-level keys that hold no UI: actions are classified, never rewritten.
  @skip ~w(actions state derived_keys theme)

  def repair(ast) when is_map(ast) do
    actions = if is_map(ast["actions"]), do: ast["actions"], else: %{}

    Map.new(ast, fn
      {k, v} when k in @skip -> {k, v}
      {k, v} -> {k, walk(v, actions)}
    end)
  end

  def repair(other), do: other

  defp walk(node, actions) when is_map(node) do
    node
    |> maybe_tone(actions)
    |> Map.new(fn {k, v} -> {k, walk(v, actions)} end)
  end

  defp walk(list, actions) when is_list(list), do: Enum.map(list, &walk(&1, actions))
  defp walk(other, _actions), do: other

  defp maybe_tone(%{"confirm" => confirm, "action_id" => aid} = node, actions)
       when is_binary(aid) and confirm not in [nil, false] do
    case confirm do
      %{"tone" => t} when is_binary(t) and t != "" ->
        node

      _ ->
        tone = if dangerous_control?(node) or destructive?(aid, actions, MapSet.new()), do: "danger", else: "accent"
        Map.put(node, "confirm", with_tone(confirm, tone))
    end
  end

  defp maybe_tone(node, _actions), do: node

  defp with_tone(confirm, tone) when is_map(confirm), do: Map.put(confirm, "tone", tone)
  defp with_tone(confirm, tone) when is_binary(confirm), do: %{"message" => confirm, "tone" => tone}
  defp with_tone(_confirm, tone), do: %{"tone" => tone}

  defp dangerous_control?(node), do: node["tone"] == "danger" or node["variant"] == "danger"

  # ---- classification (the walk VisitorGateRepair uses) -----------------

  defp destructive?(%{"type" => "sequence", "steps" => steps}, actions, seen) when is_list(steps),
    do: Enum.any?(steps, &destructive?(&1, actions, seen))

  defp destructive?(%{"type" => "conditional"} = a, actions, seen),
    do: Enum.any?(List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]), &destructive?(&1, actions, seen))

  defp destructive?(%{"type" => "dispatch"} = a, actions, seen) do
    cases = if is_map(a["cases"]), do: Map.values(a["cases"]), else: []
    branches = if a["default"], do: [a["default"] | cases], else: cases

    Enum.any?(branches, fn
      steps when is_list(steps) -> Enum.any?(steps, &destructive?(&1, actions, seen))
      branch -> destructive?(branch, actions, seen)
    end)
  end

  defp destructive?(%{"type" => type}, _actions, _seen) when type in @destructive, do: true

  # A bare string names another action (an action_id, or a step that calls
  # one). Cycle-guarded.
  defp destructive?(name, actions, seen) when is_binary(name) do
    cond do
      MapSet.member?(seen, name) -> false
      not is_map(Map.get(actions, name)) -> false
      true -> destructive?(Map.get(actions, name), actions, MapSet.put(seen, name))
    end
  end

  defp destructive?(_other, _actions, _seen), do: false
end
