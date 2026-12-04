defmodule Autogenesis.ExpressionRepair do
  @moduledoc """
  Mechanical repairs for recurring model tics in expression strings — the
  purely syntactic slips that would otherwise cost a fix_code round-trip.

  TWO REWRITES, both single-correct-answer:

  1. QUOTES. String literals written with SINGLE quotes
     (`$local.scope == 'mine'`). The expression tokenizer only accepts
     DOUBLE-quoted strings. Conservative: only rewrites an expression that
     contains single quotes AND NO double quotes — i.e. the model quoted
     uniformly with `'`. A mixed expression (or an apostrophe inside a real
     double-quoted string) is left untouched, so we never corrupt a valid
     expression.

  2. NULL/EMPTY COMPARISONS. `$state.x != null` (and `nil`, and `""`). This
     one is a VOCABULARY INCONSISTENCY the model walks into honestly: the
     renderer's UI-gate grammar accepts a `null` literal, so the model has
     been taught the token is legal — one namespace over, the server-side
     condition grammar has no `null` and dies at the first character
     ("unexpected character: n", observed killing build 423). The correct
     spelling is the one ExpressionValidator's own empty-string guidance
     names: empty/nil values resolve to "0" before evaluation, so presence
     is `$path != 0` and emptiness is `$path == 0`. The rewrite:

         X != null | X != nil | X != ""   ->  X != 0
         X == null | X == nil | X == ""   ->  X == 0

     (either operand order). Word-bounded, so `$state.nullable` and a quoted
     `"null"` string literal are untouched. UI gates are deliberately NOT
     walked — `null` is legal there and the Dart resolver owns that grammar.

  Applied everywhere the ExpressionValidator reads an expression:
  `compute.expression`, `conditional.condition`, a derived key's
  `from:"compute"` expression, all_of/any_of/none_of `conditions` lists, a
  trigger's `when`, and a scheduled action's `only_if`. Idempotent. Runs
  inside `AstRepair.repair_all`.
  """

  def repair(ast) when is_map(ast), do: walk(ast)
  def repair(ast), do: ast

  # Nodes that carry an expression field — fix it, then recurse (a conditional's
  # branches are nested action lists; a trigger's `do` is nested actions).
  defp walk(%{"type" => "compute"} = node), do: node |> fix("expression") |> walk_children()
  defp walk(%{"type" => "conditional"} = node), do: node |> fix("condition") |> walk_children()
  defp walk(%{"from" => "compute"} = node), do: node |> fix("expression") |> walk_children()

  defp walk(%{"from" => combinator, "conditions" => conds} = node)
       when combinator in ["all_of", "any_of", "none_of"] and is_list(conds) do
    node
    |> Map.put("conditions", Enum.map(conds, &fix_expr/1))
    |> walk_children()
  end

  defp walk(%{"when" => w} = node) when is_binary(w),
    do: node |> fix("when") |> walk_children()

  defp walk(%{"only_if" => o} = node) when is_binary(o),
    do: node |> fix("only_if") |> walk_children()

  defp walk(node) when is_map(node), do: walk_children(node)
  defp walk(list) when is_list(list), do: Enum.map(list, &walk/1)
  defp walk(other), do: other

  defp walk_children(node) when is_map(node),
    do: Map.new(node, fn {k, v} -> {k, walk(v)} end)

  defp fix(node, key) do
    case Map.get(node, key) do
      e when is_binary(e) -> Map.put(node, key, fix_expr(e))
      _ -> node
    end
  end

  defp fix_expr(e) when is_binary(e), do: e |> requote() |> denull()
  defp fix_expr(e), do: e

  defp requote(expr) do
    if String.contains?(expr, "'") and not String.contains?(expr, "\""),
      do: String.replace(expr, "'", "\""),
      else: expr
  end

  # `<op> null` / `<op> nil` / `<op> ""` on the right, and the mirrored
  # left-hand forms. Only == and != — an ordering comparison against null has
  # no single correct rewrite, so it falls through to validation as before.
  @null_rhs ~r/(==|!=)\s*(?:null|nil)\b/
  @null_lhs ~r/\b(?:null|nil)\s*(==|!=)/
  @empty_rhs ~r/(==|!=)\s*""/
  @empty_lhs ~r/""\s*(==|!=)/

  defp denull(expr) do
    expr
    |> then(&Regex.replace(@null_rhs, &1, "\\1 0"))
    |> then(&Regex.replace(@null_lhs, &1, "0 \\1"))
    |> then(&Regex.replace(@empty_rhs, &1, "\\1 0"))
    |> then(&Regex.replace(@empty_lhs, &1, "0 \\1"))
  end
end
