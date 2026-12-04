defmodule Autogenesis.ListBooleanRepair do
  @moduledoc """
  Mechanical repair for LIST-USED-AS-BOOLEAN — the "did it happen?" bug.

  Models reach for a list key when they mean "is there anything in it":

    * `Match` on `"$state.today_log"` with case `"true"` — the resolved value
      is a stringified LIST (`"[]"`, `"[{...}]"`), never `"true"`, so the
      done-branch can NEVER render. The app looks fine until the user logs a
      workout and the card refuses to flip (shipped: build 417's shape).
    * `only_if: "... && !$state.today_log"` — the expression injector
      collapses any list to the single token `"0"` (grammar safety), so the
      term is `!0` = ALWAYS TRUE: the "haven't logged today" reminder fires
      forever, logged or not. Silent, and the exact inverse of intent.

  Both have one correct answer — route the question through a COUNT:

    * ensure `<key>_count`: {"from":"array_count","source":<key>};
    * Match with true/false case keys additionally gets a boolean derived
      `has_<key>`: {"from":"any_of","conditions":["$state.<key>_count > 0"]}
      (any_of yields a real boolean, which stringifies to "true"/"false" on
      both sides of the wire) and the Match `value` is repointed at it;
    * a condition TERM that is exactly `$state.<key>` becomes
      `$state.<key>_count > 0`, and `!$state.<key>` becomes
      `$state.<key>_count == 0` — terms only (split on the grammar's single
      `&&`/`||` level), so comparisons someone wrote deliberately are never
      touched.

  "List-typed" is decided statically: the key is seeded as a list in `state`,
  or it is a derived key whose kind produces a list. Anything not provably a
  list is left alone. Idempotent: on a second pass the derived keys exist and
  every rewrite target already reads `_count`/`has_`.

  Runs inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  # Derivation kinds that produce a LIST (kept in sync with the executor's
  # compute_derivation clauses; scalar/record producers deliberately absent).
  @list_producing ~w(array_filter array_sort array_date_filter array_top_n
                     array_paginate array_concat array_map_field
                     array_lookup_field array_compute_field
                     array_annotate_exists array_group_by array_group_agg
                     array_group_count array_histogram array_pivot
                     array_time_bucket array_cumulative recurring_dates
                     next_occurrence mine)

  def repair(ast) when is_map(ast) do
    list_keys = list_typed_keys(ast)

    if MapSet.size(list_keys) == 0 do
      ast
    else
      {ast, needed} = rewrite_matches(ast, list_keys)
      {ast, needed2} = rewrite_conditions(ast, list_keys)
      ensure_derived(ast, MapSet.union(needed, needed2))
    end
  end

  def repair(ast), do: ast

  # ------------------------------------------------------------------
  # What is provably a list?
  # ------------------------------------------------------------------

  defp list_typed_keys(ast) do
    seeded =
      (Map.get(ast, "state") || %{})
      |> Enum.filter(fn {k, v} -> is_binary(k) and is_list(v) end)
      |> Enum.map(fn {k, _} -> k end)

    derived =
      (Map.get(ast, "derived_keys") || %{})
      |> Enum.filter(fn {k, spec} ->
        is_binary(k) and is_map(spec) and spec["from"] in @list_producing
      end)
      |> Enum.map(fn {k, _} -> k end)

    MapSet.new(seeded ++ derived)
  end

  # ------------------------------------------------------------------
  # Match value: "$state.<list>" with true/false case keys → boolean derived
  # ------------------------------------------------------------------

  defp rewrite_matches(ast, list_keys) do
    collector = :erlang.make_ref()
    Process.put(collector, MapSet.new())

    ast =
      Autogenesis.AstWalker.map_ast(ast, fn
        %{"type" => "Match", "value" => "$state." <> key} = node ->
          root = key |> String.split(".") |> List.first()

          if key == root and MapSet.member?(list_keys, root) and boolish_cases?(node["cases"]) do
            Process.put(collector, MapSet.put(Process.get(collector), {:bool, root}))
            Map.put(node, "value", "$state.has_#{root}")
          else
            node
          end

        node ->
          node
      end)

    needed = Process.get(collector)
    Process.delete(collector)
    {ast, needed}
  end

  defp boolish_cases?(cases) when is_map(cases) and map_size(cases) > 0 do
    cases |> Map.keys() |> Enum.all?(&(&1 in ["true", "false"]))
  end

  defp boolish_cases?(_), do: false

  # ------------------------------------------------------------------
  # Condition strings: only_if / trigger when / conditional condition /
  # all_of|any_of|none_of conditions
  # ------------------------------------------------------------------

  defp rewrite_conditions(ast, list_keys) do
    acc0 = MapSet.new()

    {schedules, acc} =
      map_collect(List.wrap(Map.get(ast, "scheduled_actions")), acc0, fn entry, a ->
        rewrite_in_map(entry, "only_if", list_keys, a)
      end)

    {triggers, acc} =
      map_collect(List.wrap(Map.get(ast, "triggers")), acc, fn trig, a ->
        rewrite_in_map(trig, "when", list_keys, a)
      end)

    {actions, acc} =
      case Map.get(ast, "actions") do
        m when is_map(m) ->
          Enum.reduce(m, {%{}, acc}, fn {id, action}, {out, a} ->
            {action, a} = rewrite_action_conditions(action, list_keys, a)
            {Map.put(out, id, action), a}
          end)

        other ->
          {other, acc}
      end

    {derived, acc} =
      case Map.get(ast, "derived_keys") do
        m when is_map(m) ->
          Enum.reduce(m, {%{}, acc}, fn {k, spec}, {out, a} ->
            {spec, a} = rewrite_combinator_conditions(spec, list_keys, a)
            {Map.put(out, k, spec), a}
          end)

        other ->
          {other, acc}
      end

    ast =
      ast
      |> put_unless_nil("scheduled_actions", schedules, Map.get(ast, "scheduled_actions"))
      |> put_unless_nil("triggers", triggers, Map.get(ast, "triggers"))
      |> put_unless_nil("actions", actions, Map.get(ast, "actions"))
      |> put_unless_nil("derived_keys", derived, Map.get(ast, "derived_keys"))

    {ast, acc}
  end

  defp put_unless_nil(ast, _key, _new, nil), do: ast
  defp put_unless_nil(ast, key, new, _had), do: Map.put(ast, key, new)

  defp map_collect(list, acc, fun) do
    {out, a} =
      Enum.reduce(list, {[], acc}, fn el, {out, a} ->
        {el, a} = fun.(el, a)
        {[el | out], a}
      end)

    {Enum.reverse(out), a}
  end

  # Recurse through nested steps/branches rewriting every "condition".
  defp rewrite_action_conditions(%{} = action, list_keys, acc) do
    {action, acc} = rewrite_in_map(action, "condition", list_keys, acc)

    Enum.reduce(~w(steps on_true on_false on_fire do), {action, acc}, fn slot, {act, a} ->
      case Map.get(act, slot) do
        steps when is_list(steps) ->
          {steps, a} =
            map_collect(steps, a, fn
              step, a2 when is_map(step) -> rewrite_action_conditions(step, list_keys, a2)
              step, a2 -> {step, a2}
            end)

          {Map.put(act, slot, steps), a}

        _ ->
          {act, a}
      end
    end)
  end

  defp rewrite_action_conditions(other, _list_keys, acc), do: {other, acc}

  defp rewrite_combinator_conditions(%{"from" => f, "conditions" => conds} = spec, list_keys, acc)
       when f in ~w(all_of any_of none_of) and is_list(conds) do
    {conds, acc} =
      map_collect(conds, acc, fn
        c, a when is_binary(c) -> rewrite_expression(c, list_keys, a)
        c, a -> {c, a}
      end)

    {Map.put(spec, "conditions", conds), acc}
  end

  defp rewrite_combinator_conditions(spec, _list_keys, acc), do: {spec, acc}

  defp rewrite_in_map(%{} = map, field, list_keys, acc) do
    case Map.get(map, field) do
      expr when is_binary(expr) and expr != "" ->
        {expr, acc} = rewrite_expression(expr, list_keys, acc)
        {Map.put(map, field, expr), acc}

      _ ->
        {map, acc}
    end
  end

  defp rewrite_in_map(other, _field, _list_keys, acc), do: {other, acc}

  # The condition grammar allows ONE level of && or || (never mixed), so a
  # term-wise rewrite over that split is exact, and comparisons pass through
  # untouched (a term with an operator never equals the bare path).
  defp rewrite_expression(expr, list_keys, acc) do
    {sep, parts} =
      cond do
        String.contains?(expr, "&&") -> {" && ", String.split(expr, "&&")}
        String.contains?(expr, "||") -> {" || ", String.split(expr, "||")}
        true -> {nil, [expr]}
      end

    {parts, acc} =
      map_collect(parts, acc, fn part, a ->
        rewrite_term(String.trim(part), list_keys, a)
      end)

    {(if sep, do: Enum.join(parts, sep), else: hd(parts)), acc}
  end

  defp rewrite_term("!$state." <> key = term, list_keys, acc) do
    if bare_key?(key) and MapSet.member?(list_keys, key) do
      {"$state.#{key}_count == 0", MapSet.put(acc, {:count, key})}
    else
      {term, acc}
    end
  end

  defp rewrite_term("$state." <> key = term, list_keys, acc) do
    if bare_key?(key) and MapSet.member?(list_keys, key) do
      {"$state.#{key}_count > 0", MapSet.put(acc, {:count, key})}
    else
      {term, acc}
    end
  end

  defp rewrite_term(term, _list_keys, acc), do: {term, acc}

  # The whole term must be the path — no dots into fields, no trailing
  # comparison (those never reach here: a term with an operator or space
  # doesn't match "$state.<key>" exactly).
  defp bare_key?(key), do: Regex.match?(~r/^[A-Za-z_]\w*$/, key)

  # ------------------------------------------------------------------
  # Synthesize the derived keys the rewrites now reference
  # ------------------------------------------------------------------

  defp ensure_derived(ast, needed) do
    if MapSet.size(needed) == 0 do
      ast
    else
      derived = Map.get(ast, "derived_keys") || %{}

      derived =
        Enum.reduce(needed, derived, fn
          {:count, key}, d ->
            Map.put_new(d, "#{key}_count", %{"from" => "array_count", "source" => key})

          {:bool, key}, d ->
            d
            |> Map.put_new("#{key}_count", %{"from" => "array_count", "source" => key})
            |> Map.put_new("has_#{key}", %{
              "from" => "any_of",
              "conditions" => ["$state.#{key}_count > 0"]
            })
        end)

      Map.put(ast, "derived_keys", derived)
    end
  end
end
