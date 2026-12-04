defmodule Autogenesis.TernaryMatchRepair do
  @moduledoc """
  `"$order.paid ? 'Paid' : 'Unpaid'"` in a display prop becomes a `Match` node.

  THE MOST EXPENSIVE HABIT THE MODEL HAS. A ternary is not a binding — the tree
  interpolates the $path and leaves the rest literal, so the screen reads
  `true ? 'Paid' : 'Unpaid'`. `UiExpressionValidator` catches it, which is why
  this is a cost problem rather than a correctness one, and the cost is real:
  one club-fundraiser build spent its whole second fix_code pass on five of
  them at once —

      UI binding "content": "$order.paid ? 'Paid' : 'Unpaid'"
      UI binding "variant": "$state.accepting_orders ? 'secondary' : 'primary'"
      UI binding "label":   "$state.accepting_orders ? 'Pause Orders' : 'Open Orders'"
      UI binding "variant": "$o.paid ? 'ghost' : 'primary'"
      UI binding "label":   "$o.paid ? 'Paid' : 'Mark Paid'"

  — and what fix_code did with them, correctly, was mechanical: every one came
  back as a `Match` on the same boolean with a `true` and a `false` case. There
  is no intent in that conversion. So it should not cost a model round trip,
  and on the run where the fix lane blew its reasoning budget it would have
  cost the entire build.

  WHY MATCH RATHER THAN A DERIVED KEY. The validator's advice ("move it to a
  derived_key") is right for `$state`, but most of these sit inside a row
  template reading `$item.*`, which no top-level derived key can reach. `Match`
  is row-scoped, already in the vocabulary, and renders one of two subtrees —
  which also means `variant` and `label` branching on ONE condition collapse
  into ONE Match rather than two derived keys.

  SCOPE — deliberately only the shape with exactly one reading:

    * the condition is a bare boolean $path, optionally negated. A comparison
      (`$x > 3 ? …`) has no Match form, since `value` is matched by equality.
    * every branch is a quoted literal, a number, a bool, a bare word, or a
      $path — never a nested ternary or an expression.
    * ALL ternary props on the node share one condition. Two different
      conditions want nested Matches, and a nested Match is a restructuring
      decision, not a rewrite.

  Anything else falls through to the validator and fix_code, exactly as now.

  BEHAVIOUR IS PRESERVED ON NULL, which is the subtle part. A ternary treats a
  missing `$order.paid` as falsy and renders the false branch; `Match` looks up
  `cases[""]`, misses, and renders NOTHING. So the false branch is also
  installed as `default` — otherwise this repair would silently blank out every
  row whose flag was never written.

  The `nid` moves to the Match and is stripped from the branches: three copies
  of one node sharing an id would break node identity, and `node_identity_stamp`
  runs after this and mints fresh ones.
  """

  # A ternary this repair will touch. Non-greedy branches so the FIRST " : "
  # splits; a colon inside a quoted branch then fails simple_term?/1 below and
  # the node is left alone rather than mis-split.
  @ternary ~r/^\s*(!?)\s*(\$[A-Za-z_][\w.]*)\s+\?\s+(.+?)\s+:\s+(.+?)\s*$/s

  # A branch with exactly one reading: quoted string, number, bool, $path, or a
  # bare enum word ("danger", "primary" — models drop the quotes constantly).
  @simple_term ~r/^(?:'[^']*'|"[^"]*"|\$[A-Za-z_][\w.]*|-?\d+(?:\.\d+)?|true|false|[A-Za-z_][\w \-]*)$/

  def repair(ast) when is_map(ast) do
    props = Autogenesis.UiExpressionValidator.string_props()

    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(ast, "screens", Map.new(screens, fn {k, r} -> {k, walk_root(r, props)} end))

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", walk_root(ui, props))
          _ -> ast
        end
    end
  end

  def repair(ast), do: ast

  # The screen ROOT keeps its identity — wrapping a whole screen in a Match
  # would move its children under a case and change what `initial_screen`
  # points at. Its descendants are fair game.
  defp walk_root(root, props) when is_map(root) do
    root |> Map.new(fn {k, v} -> {k, walk(v, props)} end)
  end

  defp walk_root(root, _props), do: root

  defp walk(node, props) when is_map(node) do
    node
    |> Map.new(fn {k, v} -> {k, walk(v, props)} end)
    |> convert(props)
  end

  defp walk(list, props) when is_list(list), do: Enum.map(list, &walk(&1, props))
  defp walk(other, _props), do: other

  # ------------------------------------------------------------------

  defp convert(%{"type" => type} = node, props) when is_binary(type) do
    parsed =
      props
      |> Enum.map(fn key -> {key, parse(Map.get(node, key))} end)
      |> Enum.reject(fn {_key, p} -> p == nil end)

    with [{_k, %{cond_path: path, negated: neg}} | _] <- parsed,
         true <- Enum.all?(parsed, fn {_k, p} -> p.cond_path == path and p.negated == neg end) do
      build_match(node, parsed, path, neg)
    else
      _ -> node
    end
  end

  defp convert(node, _props), do: node

  defp build_match(node, parsed, path, negated) do
    branch = fn which ->
      Enum.reduce(parsed, node, fn {key, p}, acc ->
        Map.put(acc, key, Map.fetch!(p, which))
      end)
      |> Map.delete("nid")
    end

    # "!$x ? A : B" is "$x ? B : A" — normalize so `value` is always the raw
    # path and the case keys stay honest.
    {yes, no} = if negated, do: {branch.(:no), branch.(:yes)}, else: {branch.(:yes), branch.(:no)}

    %{
      "type" => "Match",
      "value" => path,
      "cases" => %{"true" => yes, "false" => no},
      # A ternary reads a missing flag as false. Match would render nothing.
      "default" => no
    }
    |> put_nid(node)
  end

  defp put_nid(match, %{"nid" => nid}) when is_binary(nid), do: Map.put(match, "nid", nid)
  defp put_nid(match, _node), do: match

  # ------------------------------------------------------------------

  # nil when this is not a ternary this repair understands.
  defp parse(value) when is_binary(value) do
    case Regex.run(@ternary, value) do
      [_, bang, path, yes, no] ->
        yes = String.trim(yes)
        no = String.trim(no)

        if simple_term?(yes) and simple_term?(no) do
          %{cond_path: path, negated: bang == "!", yes: literal(yes), no: literal(no)}
        end

      _ ->
        nil
    end
  end

  defp parse(_), do: nil

  defp simple_term?(term), do: Regex.match?(@simple_term, term)

  # Strip the quotes the ternary needed and the branch does not; keep numbers
  # and booleans typed so a `value` slot still receives a number.
  defp literal("true"), do: true
  defp literal("false"), do: false

  defp literal(t) do
    cond do
      quoted?(t, "'") -> unwrap(t, "'")
      quoted?(t, "\"") -> unwrap(t, "\"")
      Regex.match?(~r/^-?\d+$/, t) -> String.to_integer(t)
      Regex.match?(~r/^-?\d+\.\d+$/, t) -> String.to_float(t)
      true -> t
    end
  end

  defp quoted?(t, q),
    do: String.length(t) >= 2 and String.starts_with?(t, q) and String.ends_with?(t, q)

  defp unwrap(t, q),
    do: t |> String.replace_prefix(q, "") |> String.replace_suffix(q, "")
end
