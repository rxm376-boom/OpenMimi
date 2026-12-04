defmodule Autogenesis.ActionShapeRepair do
  @moduledoc """
  Two mechanical repairs on the ACTION layer, both for shapes the executor
  silently ignores rather than rejecting.

  1. `then` ON A CONDITIONAL.
     The `conditional` clause reads only `condition` / `on_true` / `on_false`.
     `then` is real, but only on the array/collection write actions, and only as
     a STRING screen name (`add_navigate_effect/2` no-ops on anything else). So
     a `{"type":"conditional", …, "then":[{"type":"navigate","screen":"home"}]}`
     saves the record and then never navigates — and `ActionShapeValidator`
     doesn't even shape-check the orphan, because `flatten_one/1` descends into
     steps/on_true/on_false but not `then`. Wrapping the conditional and its
     `then` in a `sequence` preserves the author's exact ordering.

  2. STRING CONCATENATION IN `update_state.value_source`.
     `value_source` is resolved as a PATH, never evaluated as an expression, so
     `"$local.draft + ' 📍 Cape Coral, FL'"` writes either the literal string
     (client lane) or nil (server lane) — the "the input now contains its own
     binding" bug. When the concatenated path is the SAME key being written, the
     intent is exactly `append_string` and the rewrite is unambiguous.

     Deliberately narrow: only `"$path + 'literal'"` where the path equals the
     target. A prefix concat, a two-path concat, or a ternary needs intent to
     restructure (a derived key, a formatter pipe, a denormalized field), so it
     falls through to `UiExpressionValidator` and fix_code.

  Both are idempotent — a second pass sees a `sequence` / an `append_string` and
  no-ops. Runs inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  # "$a.b + 'literal'"  /  "$a.b + \"literal\""
  @suffix_concat ~r/^\s*(\$[A-Za-z_][\w.]*)\s*\+\s*(['"])(.*)\2\s*$/s

  # "!$state.flag" — a GATE-grammar negation sitting in an EXPRESSION slot.
  # Declared up here, before its first use: a module attribute read above its
  # own definition inlines as nil, silently disarming every clause below it.
  @negated_path ~r/^\s*!\s*(\$[A-Za-z_][\w.]*)\s*$/

  def repair(ast) when is_map(ast) do
    case Map.get(ast, "actions") do
      actions when is_map(actions) ->
        Map.put(ast, "actions", Map.new(actions, fn {id, a} -> {id, fix(a)} end))

      _ ->
        ast
    end
  end

  def repair(ast), do: ast

  # ------------------------------------------------------------------

  defp fix(%{"type" => "conditional", "then" => then_steps} = action) when then_steps != nil do
    tail = normalize_then(then_steps)

    case tail do
      [] ->
        action |> Map.delete("then") |> fix()

      steps ->
        %{
          "type" => "sequence",
          "steps" => [action |> Map.delete("then") |> fix() | steps]
        }
    end
  end

  # ====================================================================
  # ARITHMETIC WHERE A BINDING GOES — the update_state that writes a Map.
  #
  # `update_state` takes a $path or a literal; it has no expression form. Models
  # reach for two invented shapes, and BOTH ship silently today:
  #
  #   "value_source": {"compute": "$state.total + $state.step"}   (a nested action)
  #   "value_source": "$state.total + $state.step"                (a bare expression)
  #
  # The map form is accepted because resolve_action_value/3 recurses into ANY
  # map. Inside it, the string matches the `"$state." <> path` clause with
  # path = "total + $state.step", which deep_gets on a split of that — no such
  # key — so the write lands as %{"compute" => nil}. A Heading bound to that key
  # then renders the Map's toString: "{compute: }" on screen. The bare-string
  # form takes the same path and quietly writes nil instead.
  #
  # Nothing catches either: ActionShapeValidator only asks that value_source be
  # PRESENT, UiExpressionValidator's action check inspects `is_binary(v)` so a
  # map skips it, and garbage_expression?/1 looks for ternaries and concat, not
  # arithmetic. The build logs success with zero retries.
  #
  # `compute` is the real action and takes the same `target`, so this is a 1:1
  # rewrite with exactly one correct answer.
  # ====================================================================

  # The nested-action form. Intent is unambiguous — the model NAMED compute — so
  # convert whatever string it holds; a bad expression then gets a proper error
  # from ExpressionValidator instead of writing a Map into state.
  defp fix(%{"type" => "update_state", "target" => target, "value_source" => %{} = src} = action)
       when is_binary(target) do
    case nested_expression(src) do
      expr when is_binary(expr) -> to_compute(action, target, expr)
      _ -> action
    end
  end

  defp fix(%{"type" => "update_state", "target" => target, "value_source" => src} = action)
       when is_binary(target) and is_binary(src) do
    cond do
      # "!$state.flag" in a value_source is the same mistake as in a compute
      # expression, and has the same one right answer.
      rewritten = denegate(action, target, src) ->
        rewritten

      numeric_expression?(src) ->
        to_compute(action, target, src)

      true ->
        case Regex.run(@suffix_concat, src) do
          [_, path, _q, literal] ->
            if same_key?(path, target) do
              action
              |> Map.put("type", "append_string")
              |> Map.put("value_source", literal)
            else
              action
            end

          _ ->
            action
        end
    end
  end

  # ====================================================================
  # NEGATION WHERE THE EVALUATOR HAS NONE — "!$state.flag".
  #
  # The platform has TWO conditional vocabularies and only one of them knows
  # unary `!`:
  #
  #   GATES (visible_when / hidden_when / disabled_when) — StateResolver._cmp
  #   matches an optional leading '!', so "!$item.done" is correct and idiomatic.
  #
  #   EXPRESSIONS (compute / derived / row_compute) — ExpressionValidator's
  #   tokenizer has clauses for != <= >= < > + - * / % $ " and digits, and
  #   NOTHING for a bare '!'. So "!$state.accepting_orders" dies on
  #   `unexpected character: !`.
  #
  # The two slots look identical in an AST and the model reasonably assumes one
  # grammar, so it writes the gate form into a compute. Observed live: a
  # "Pause / Open orders" toggle spent a full fix_code pass on exactly this.
  #
  # Both rewrites are 1:1 and total:
  #
  #   compute target:"x", expression:"!$state.x"  ->  toggle_boolean target:"x"
  #   compute target:"y", expression:"!$state.x"  ->  compute "$state.x == false"
  #
  # The first is the overwhelmingly common case (a flag flipping itself), and
  # toggle_boolean is strictly better than the compute it replaces: it is
  # atomic, so two people tapping at once can't both read the same old value.
  # ====================================================================

  defp fix(%{"type" => "compute", "target" => target, "expression" => expr} = action)
       when is_binary(target) and is_binary(expr) do
    denegate(action, target, expr) || action
  end

  # Returns the rewritten action, or nil when `expr` is not a bare negation —
  # so callers can `|| fall_through`. Shared by the compute clause above and
  # the update_state value_source clause below, which reach it by different
  # routes but mean exactly the same thing.
  defp denegate(action, target, expr) do
    case Regex.run(@negated_path, expr) do
      [_, path] ->
        if same_state_key?(path, target) do
          action
          |> Map.drop(["expression", "value_source", "value"])
          |> Map.put("type", "toggle_boolean")
        else
          action
          |> Map.drop(["value_source", "value"])
          |> Map.put("type", "compute")
          |> Map.put("expression", "#{path} == false")
        end

      _ ->
        nil
    end
  end

  # "$state.accepting_orders" vs target "accepting_orders" — update_state and
  # compute both accept a BARE key for shared state, so the $state. prefix is
  # optional on one side of the comparison and never present on the other.
  defp same_state_key?(path, target) do
    strip = fn s -> s |> String.trim() |> String.replace_prefix("$state.", "") end
    strip.(path) == strip.(target)
  end

  # Single-key {"compute"|"expression": "<string>"} only. A multi-key map is a
  # genuine object value (update_state may legitimately write one).
  defp nested_expression(%{"compute" => e}) when is_binary(e), do: e
  defp nested_expression(%{"expression" => e}) when is_binary(e), do: e
  defp nested_expression(_), do: nil

  defp to_compute(action, target, expr) do
    action
    |> Map.drop(["value_source", "value"])
    |> Map.put("type", "compute")
    |> Map.put("target", target)
    |> Map.put("expression", String.trim(expr))
  end

  @path_token ~r/\$[a-zA-Z_][A-Za-z0-9_.]*/
  @arith_op ~r/[-+*\/%]/

  # PURELY numeric: at least one $path, at least one arithmetic operator, and
  # nothing left over once paths, numbers, operators, parens and whitespace are
  # removed. A quote anywhere means string CONCATENATION, which belongs in
  # format_string, not Abacus — those are left for garbage_expression?/1 to
  # reject rather than silently mis-converted into arithmetic.
  defp numeric_expression?(src) do
    String.contains?(src, "$") and Regex.match?(@arith_op, src) and
      not String.contains?(src, "\"") and not String.contains?(src, "'") and
      residue_empty?(src)
  end

  defp residue_empty?(src) do
    src
    |> String.replace(@path_token, "")
    |> String.replace(~r/\d+(?:\.\d+)?/, "")
    |> String.replace(~r/[-+*\/%()\s]/, "")
    |> Kernel.==("")
  end

  # open_url reads "url" and falls back to "payload" — but models overwhelmingly
  # write "action_payload", the name every UI node uses for the value it hands
  # an action. The executor then finds neither and no-ops, so a link button taps
  # and nothing opens. One correct fix, and it is a rename — which is why this
  # is a repair and only the genuinely-empty case reaches the validator.
  defp fix(%{"type" => "open_url"} = action) do
    has? = fn k -> is_binary(action[k]) and String.trim(action[k]) != "" end

    if has?.("url") or has?.("payload") or not has?.("action_payload"),
      do: action,
      else: Map.put(action, "url", action["action_payload"])
  end

  defp fix(%{} = action) do
    ~w(steps on_true on_false on_fire do)
    |> Enum.reduce(action, fn k, acc ->
      case Map.get(acc, k) do
        l when is_list(l) -> Map.put(acc, k, l |> Enum.map(&fix/1) |> fold_moves())
        _ -> acc
      end
    end)
  end

  defp fix(other), do: other

  # 3. A MOVE WRITTEN AS DELETE-THEN-INSERT (MANUAL-LIFECYCLE-AUDIT F97,
  #    Journey 72). "Drop my row, then add my row" is one row per caller, and
  #    as two steps it is not safe: the delete is durable before the insert
  #    is checked, so an insert refused at the quota (the last two chairs at
  #    Garden, taken a moment earlier) left the guest with no seat at all.
  #    collection_upsert keyed on the caller is the same intent in one write –
  #    a refused move keeps the old row. Narrow: the delete matches exactly
  #    the caller on one key, the insert writes the caller into that key, both
  #    on one collection, and the insert claims nothing of its own (unique_by
  #    is a different contract).
  defp fold_moves([%{"type" => "collection_delete"} = del, %{"type" => "collection_insert"} = ins | rest]) do
    case caller_key(del) do
      key when is_binary(key) ->
        if del["collection"] == ins["collection"] and is_binary(ins["collection"]) and
             is_map(ins["value_source"]) and ins["value_source"][key] == "$context.caller_id" and
             not Map.has_key?(ins, "unique_by") do
          upsert =
            ins
            |> Map.merge(%{"type" => "collection_upsert", "match_key" => key, "match_value" => "$context.caller_id"})
            |> Map.delete("match")

          [upsert | fold_moves(rest)]
        else
          [del | fold_moves([ins | rest])]
        end

      _ ->
        [del | fold_moves([ins | rest])]
    end
  end

  defp fold_moves([step | rest]), do: [step | fold_moves(rest)]
  defp fold_moves([]), do: []

  defp caller_key(%{"match" => %{} = m}) do
    case Map.to_list(m) do
      [{key, "$context.caller_id"}] -> key
      _ -> nil
    end
  end

  defp caller_key(%{"match_key" => key, "match_value" => "$context.caller_id"}) when is_binary(key), do: key
  defp caller_key(_), do: nil

  # `then` may be a list of step maps, a single step map, or a bare screen name.
  defp normalize_then(steps) when is_list(steps), do: steps |> Enum.filter(&is_map/1) |> Enum.map(&fix/1)
  defp normalize_then(%{} = step), do: [fix(step)]
  defp normalize_then(screen) when is_binary(screen) and screen != "",
    do: [%{"type" => "navigate", "screen" => screen}]

  defp normalize_then(_), do: []

  # "$local.draft_text" vs target "$local.draft_text" — and the bare-target form
  # the executor also accepts ("draft_text" writing shared state).
  defp same_key?(path, target), do: String.trim(path) == String.trim(target)
end
