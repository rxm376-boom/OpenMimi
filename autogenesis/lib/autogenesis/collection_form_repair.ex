defmodule Autogenesis.CollectionFormRepair do
  @moduledoc """
  Wires a `CollectionForm` to its own collection when the author didn't.

  The add/edit round-trip is a FOUR-JOINT contract spread across four places in
  the AST — the action that opens the editor, the key it seeds, the form's
  `record` prop, and a submit action whose `match_value` must agree with an id
  the form controls. Every joint fails silently, and three consecutive
  generations of the same app got a different one wrong: `then` on a conditional
  that never navigated; a `record` that resolved to a bare id so the form never
  prefilled; a submit whose payload carried no id so the update matched no row.

  The form already knows everything needed to close the loop: `collection`, its
  own `fields`, and whether it is editing. That prop is emitted by the generator
  on essentially every CollectionForm — and until now nothing, on either side of
  the wire, read it. This makes it load-bearing.

  Fires when a CollectionForm declares `collection` and its `submit_action` is
  MISSING or DANGLING (names an action that does not exist). A dangling submit
  is the interesting case: `RequiredPropsValidator` checks the prop is present
  but nothing checks it resolves, and `AstIntegrityValidator` doesn't cover
  `submit_action`/`delete_action` at all — so the form rendered fine and the tap
  came back `action_not_found`.

  STRICTLY ADDITIVE. It never rewrites an action the author wrote: synthesized
  actions are merged UNDER the existing map, and a `submit_action` pointing at a
  real action is left alone. The worst case is a no-op.

  The shapes are `AstMacros.save_action/2`'s, proven by the collections macro:

    * SAVE — one `collection_upsert` matched on `id`, which covers add AND edit
      with no branching. A new record carries id "" → matches nothing → inserted
      with a fresh auto-id. `value_source` is built per-field and deliberately
      OMITS `id`; passing the payload whole would write id "" onto new rows and
      defeat id generation.
    * DELETE — only when the form already asked for one (`delete_action` or
      `delete_label` present); this never adds a delete button that wasn't
      wanted. Note the payload asymmetry, which is easy to get wrong by hand:
      submit sends the assembled RECORD (`$action_payload.id`), while the delete
      button sends the BARE id (`$action_payload`).

  Mutations stay in the Action vocabulary — the component does not write. What
  ships is a complete, explicit AST that `authorize_action` gates exactly as
  before; the model simply no longer has to hand-write it.

  Idempotent (a second pass finds a real action and no-ops). Runs inside
  `AstRepair.repair_all`, wrapped in `safe`.
  """

  def repair(ast) when is_map(ast) do
    existing = ast |> Map.get("actions") |> map_or_empty() |> Map.keys() |> MapSet.new()

    {ast, synthesized} = walk_roots(ast, existing)

    if map_size(synthesized) == 0 do
      ast
    else
      actions = ast |> Map.get("actions") |> map_or_empty()
      # Author-written actions ALWAYS win.
      Map.put(ast, "actions", Map.merge(synthesized, actions))
    end
  end

  def repair(ast), do: ast

  # ------------------------------------------------------------------

  defp walk_roots(ast, existing) do
    case Map.get(ast, "screens") do
      %{} = screens when map_size(screens) > 0 ->
        {out, acc} =
          Enum.reduce(screens, {%{}, %{}}, fn {name, root}, {out, acc} ->
            {root, acc} = walk(root, existing, acc)
            {Map.put(out, name, root), acc}
          end)

        {Map.put(ast, "screens", out), acc}

      _ ->
        case Map.get(ast, "ui") do
          %{} = ui ->
            {ui, acc} = walk(ui, existing, %{})
            {Map.put(ast, "ui", ui), acc}

          _ ->
            {ast, %{}}
        end
    end
  end

  defp walk(%{"type" => "CollectionForm"} = node, existing, acc) do
    {node, acc} = ensure_submit(node, existing, acc)
    {node, acc} = ensure_delete(node, existing, acc)
    walk_children(node, existing, acc)
  end

  defp walk(%{} = node, existing, acc), do: walk_children(node, existing, acc)

  defp walk(list, existing, acc) when is_list(list) do
    Enum.map_reduce(list, acc, fn item, a -> walk(item, existing, a) end)
  end

  defp walk(other, _existing, acc), do: {other, acc}

  defp walk_children(%{} = node, existing, acc) do
    {pairs, acc} =
      Enum.map_reduce(node, acc, fn {k, v}, a ->
        {v2, a2} = walk(v, existing, a)
        {{k, v2}, a2}
      end)

    {Map.new(pairs), acc}
  end

  # ------------------------------------------------------------------

  defp ensure_submit(node, existing, acc) do
    keys = field_keys(node)

    with name when is_binary(name) and name != "" <- node["collection"],
         true <- keys != [],
         true <- dangling?(node["submit_action"], existing, acc) do
      id = "save_#{name}"
      {Map.put(node, "submit_action", id), Map.put_new(acc, id, save_action(name, keys))}
    else
      _ -> {node, acc}
    end
  end

  defp ensure_delete(node, existing, acc) do
    wants? = Map.has_key?(node, "delete_action") or Map.has_key?(node, "delete_label")

    with name when is_binary(name) and name != "" <- node["collection"],
         true <- wants?,
         true <- dangling?(node["delete_action"], existing, acc) do
      id = "delete_#{name}"
      {Map.put(node, "delete_action", id), Map.put_new(acc, id, delete_action(name))}
    else
      _ -> {node, acc}
    end
  end

  # Absent, or naming an action that exists in neither the AST nor this pass.
  defp dangling?(nil, _existing, _acc), do: true
  defp dangling?("", _existing, _acc), do: true

  defp dangling?(id, existing, acc) when is_binary(id),
    do: not MapSet.member?(existing, id) and not Map.has_key?(acc, id)

  defp dangling?(_other, _existing, _acc), do: false

  defp save_action(name, keys) do
    %{
      "type" => "collection_upsert",
      "collection" => name,
      "match_key" => "id",
      "match_value" => "$action_payload.id",
      "value_source" => Map.new(keys, fn k -> {k, "$action_payload.#{k}"} end)
    }
  end

  # The form's delete button sends rec["id"] as the payload — the BARE id, not
  # the record. (The submit path sends the whole assembled record; getting these
  # two the same way round by hand is a coin flip.)
  defp delete_action(name) do
    %{
      "type" => "collection_delete",
      "collection" => name,
      "match_key" => "id",
      "match_value" => "$action_payload"
    }
  end

  # A `fields` bound to a $path (runtime-built forms) yields no keys, so no
  # save is synthesized — we will not guess a record shape we cannot see.
  defp field_keys(node) do
    case Map.get(node, "fields") do
      fields when is_list(fields) ->
        fields
        |> Enum.filter(&is_map/1)
        |> Enum.map(& &1["key"])
        |> Enum.filter(&(is_binary(&1) and &1 != "" and &1 != "id"))
        |> Enum.uniq()

      _ ->
        []
    end
  end

  defp map_or_empty(m) when is_map(m), do: m
  defp map_or_empty(_), do: %{}
end
