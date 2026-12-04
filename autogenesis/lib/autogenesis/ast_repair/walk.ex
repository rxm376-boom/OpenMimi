defmodule Autogenesis.AstRepair.Walk do
  @moduledoc """
  Tree walkers and small shared helpers every repair pass leans on.

  Split out of `Autogenesis.AstRepair` (CLEANUP-PLAN, section 7): the passes
  are listed and ordered in `Autogenesis.AstRepair.steps/0`.
  """


  # ====================================================================
  # ACTION SHAPE NORMALIZATION — key synonyms/defaults with exactly one correct
  # reading. The executor pattern-matches clause heads, so a wrong key name is a
  # SILENT no-op at runtime (the dead-button class). Fix mechanically what needs
  # no intent; ActionShapeValidator catches the rest and routes to fix_code.
  #   • "value" -> "value_source" on types whose clause requires value_source
  #     (scoped: array_set_field/collection_set_field/array_set_all_field
  #     legitimately use "value" — never touched)
  #   • array_sort action: "key"/"by" -> "sort_by"; default "order" to "asc"
  #     (mirrors the derived-key spelling the model already knows)
  #   • conditional: default a missing on_true/on_false branch to []
  # Walks every place an inline step can hide: top-level actions, sequence
  # steps, conditional branches, dispatch cases, subscribe on_fire, trigger /
  # schedule_once "do" lists.
  # ====================================================================
  @value_source_types ~w(update_state append_string cast_number array_push
    array_upsert array_toggle_item collection_insert collection_upsert
    copy_to_clipboard)

  def strip_state_prefix("$state." <> rest), do: rest
  def strip_state_prefix(other), do: other

  # Normalize an id / action_id to its semantic core so near-misses unify:
  # "open_pay_modal" | "pay_modal" | "modal_pay" | "payModal" -> "pay".
  def modal_key(s) when is_binary(s) do
    s
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "")
    |> String.replace(~r/^(open|show|launch|toggle|close|dismiss)/, "")
    |> String.replace(~r/(modal|dialog|sheet|popup)$/, "")
    |> String.replace(~r/^(modal|dialog|sheet|popup)/, "")
  end

  def modal_key(_), do: ""

  def wire_taps(node, actions, by_key, screen_json, derived_json) when is_map(node) do
    node =
      with aid when is_binary(aid) and aid != "" <- Map.get(node, "action_id"),
           false <- is_binary(Map.get(node, "opens_modal")) and Map.get(node, "opens_modal") != "",
           %{"type" => "set_local_fields"} = action <- Map.get(actions, aid),
           nil <- Map.get(action, "then_navigate"),
           keys <- action |> Map.get("fields", %{}) |> Map.keys() |> Enum.filter(&is_binary/1),
           false <- keys == [],
           false <-
             Enum.any?(keys, fn k ->
               String.contains?(screen_json, k) or String.contains?(derived_json, k)
             end),
           target when is_binary(target) <- Map.get(by_key, modal_key(aid)) do
        Map.put(node, "opens_modal", target)
      else
        _ -> node
      end

    Map.new(node, fn {k, v} -> {k, wire_taps(v, actions, by_key, screen_json, derived_json)} end)
  end

  def wire_taps(list, actions, by_key, sj, dj) when is_list(list),
    do: Enum.map(list, &wire_taps(&1, actions, by_key, sj, dj))

  def wire_taps(other, _a, _b, _s, _d), do: other

  def repair_ui_roots(ast, fun) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(
          ast,
          "screens",
          Map.new(screens, fn {k, root} -> {k, repair_ui_node(root, fun)} end)
        )

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", repair_ui_node(ui, fun))
          _ -> ast
        end
    end
  end

  def repair_ui_roots(ast, _fun), do: ast

  def repair_ui_node(node, fun) when is_map(node) do
    node
    |> fun.()
    |> Map.new(fn {k, v} -> {k, repair_ui_node(v, fun)} end)
  end

  def repair_ui_node(list, fun) when is_list(list), do: Enum.map(list, &repair_ui_node(&1, fun))
  def repair_ui_node(other, _fun), do: other

  def update_present(map, key, fun) when is_map(map) do
    case Map.get(map, key) do
      nil -> map
      val -> Map.put(map, key, safe_apply(fun, val))
    end
  end

  def update_present(other, _key, _fun), do: other

  # A malformed value must never crash the pipeline — leave it for validators.
  def safe_apply(fun, val) do
    fun.(val)
  rescue
    _ -> val
  catch
    _, _ -> val
  end

  def normalize_step_list(steps) when is_list(steps),
    do: Enum.map(steps, &normalize_action_node/1)

  def normalize_step_list(other), do: other

  def put_if_present(map, _key, nil), do: map
  def put_if_present(map, key, v), do: Map.put(map, key, v)

  def normalize_action_node(%{"type" => type} = action) when is_binary(type) do
    action
    |> rename_value_key(type)
    |> normalize_array_sort(type)
    |> normalize_conditional(type)
    |> normalize_fetch_data(type)
    |> update_present("steps", &normalize_step_list/1)
    |> update_present("on_true", &normalize_step_list/1)
    |> update_present("on_false", &normalize_step_list/1)
    |> update_present("on_fire", &normalize_step_list/1)
    |> update_present("do", &normalize_step_list/1)
    |> update_present("cases", fn
      cases when is_map(cases) ->
        Map.new(cases, fn
          {k, steps} when is_list(steps) -> {k, normalize_step_list(steps)}
          {k, other} -> {k, other}
        end)

      other ->
        other
    end)
  end

  def normalize_action_node(other), do: other

  def rename_value_key(action, type) when type in @value_source_types do
    if Map.has_key?(action, "value") and not Map.has_key?(action, "value_source") do
      action |> Map.put("value_source", action["value"]) |> Map.delete("value")
    else
      action
    end
  end

  def rename_value_key(action, _type), do: action

  def normalize_array_sort(action, "array_sort") do
    action =
      cond do
        Map.has_key?(action, "sort_by") -> action
        is_binary(action["key"]) -> Map.put(action, "sort_by", action["key"])
        is_binary(action["by"]) -> Map.put(action, "sort_by", action["by"])
        true -> action
      end

    Map.put_new(action, "order", "asc")
  end

  def normalize_array_sort(action, _type), do: action

  def normalize_conditional(action, "conditional") do
    action
    |> Map.put_new("on_true", [])
    |> Map.put_new("on_false", [])
  end

  def normalize_conditional(action, _type), do: action

  # A fetch_data with no "params" is the documented empty-params form (runtime
  # injects device location/defaults) — but the executor clause requires the
  # key, so seed it rather than fail the build.
  def normalize_fetch_data(action, "fetch_data"), do: Map.put_new(action, "params", %{})
  def normalize_fetch_data(action, _type), do: action

  # %{action_id => %{has_field: bool, payload_keys: [k]}} for every EditInline.
  # If two EditInlines share an action, merge conservatively (has_field only
  # when ALL set it; payload_keys only when identical) so we never rewrite a
  # read that is correct for one of the callers.
  def collect_editinline_metas(ast) do
    Autogenesis.AstRoots.roots(ast)
    |> Enum.reduce(%{}, fn root, acc -> walk_editinline(root, acc) end)
  end

  def walk_editinline(%{"type" => "EditInline", "action_id" => id} = node, acc)
       when is_binary(id) do
    meta = %{
      has_field: is_binary(node["field"]),
      payload_keys: (is_map(node["payload"]) && Map.keys(node["payload"])) || []
    }

    merged =
      case Map.get(acc, id) do
        nil ->
          meta

        prev ->
          %{
            has_field: prev.has_field and meta.has_field,
            payload_keys:
              if(prev.payload_keys == meta.payload_keys, do: meta.payload_keys, else: [])
          }
      end

    walk_editinline_children(node, Map.put(acc, id, merged))
  end

  def walk_editinline(node, acc) when is_map(node), do: walk_editinline_children(node, acc)

  def walk_editinline(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &walk_editinline/2)

  def walk_editinline(_other, acc), do: acc

  def walk_editinline_children(node, acc) do
    Enum.reduce(node, acc, fn {_k, v}, a -> walk_editinline(v, a) end)
  end

  def rewrite_payload_reads(node, meta) when is_map(node) do
    Map.new(node, fn {k, v} ->
      {k, rewrite_payload_read(k, rewrite_payload_reads(v, meta), meta)}
    end)
  end

  def rewrite_payload_reads(list, meta) when is_list(list),
    do: Enum.map(list, &rewrite_payload_reads(&1, meta))

  def rewrite_payload_reads(other, _meta), do: other

  def rewrite_payload_read(k, "$action_payload", _meta) when k in ["value", "value_source"],
    do: "$action_payload.value"

  def rewrite_payload_read("field", "$action_payload", %{has_field: true}),
    do: "$action_payload.field"

  def rewrite_payload_read("match_value", "$action_payload", %{payload_keys: [key]}),
    do: "$action_payload.#{key}"

  def rewrite_payload_read(_k, v, _meta), do: v

  def state_key_names(ast) do
    case Map.get(ast, "state") do
      s when is_map(s) -> Map.keys(s)
      _ -> []
    end
  end

  def rewrite_strings(value, renames) when is_binary(value) do
    Enum.reduce(renames, value, fn {re, to}, acc -> Regex.replace(re, acc, to) end)
  end

  def rewrite_strings(value, renames) when is_map(value),
    do: Map.new(value, fn {k, v} -> {k, rewrite_strings(v, renames)} end)

  def rewrite_strings(value, renames) when is_list(value),
    do: Enum.map(value, &rewrite_strings(&1, renames))

  def rewrite_strings(value, _renames), do: value

  def gate_roots(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 -> Map.values(screens)
      _ -> List.wrap(Map.get(ast, "ui"))
    end
  end
end
