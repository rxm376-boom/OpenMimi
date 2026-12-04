defmodule Autogenesis.DerivedShapeRepair do
  @moduledoc """
  Mechanical repair for a LIST-producing derived key consumed as a single
  RECORD — the "derived shape must match the widget" violation the platform had
  no guard for.

  The shape that keeps appearing: "the other person in this two-person app" is
  written as

      "partner_profile": {"from":"array_filter","source":"profiles",
                          "match_key":"member_id","match_value":"$context.caller_id","op":"neq"}

  and then read as `$state.partner_profile.weather`. `array_filter` returns a
  LIST, and `StateResolver._deepGet` returns nil for a non-numeric key into a
  list — so every consumer silently degrades:

    * `WeatherCard` renders NOTHING (`if (w is! Map) return SizedBox.shrink()`),
      not even a placeholder;
    * an `EmptyState` gated on `empty_when` shows permanently, even once the
      other person exists.

  Nothing caught it. `ScalarStatRepair` covers only StatCard/Stat and its key
  matcher is single-segment, so it never even looks at `$state.k.field`.
  `StateBindingValidator` validates only the ROOT of a path, and the root is a
  declared derived key.

  Note `array_find` is NOT the fix: `op` is ignored there — it is equality-only
  on both engines. The correct shape is the filter chained into `array_first`,
  which is what this synthesizes:

      "partner_profile__first": {"from":"array_first","source":"partner_profile"}

  and repoints the object-path reads at it. Chaining is safe by construction:
  server derived keys are topo-sorted and the Dart engine multi-passes.

  Adds rather than renames, so nothing that legitimately reads the list breaks.
  Every guard must hold or we leave it for fix_code:

    * the key's `from` is a known list-producing kind;
    * at least one reference is object access (`$state.k.field`);
    * NO reference treats it as a list — no bare `$state.k`, and no other
      derived key sources from it (a bare-name `source`/`sources` entry).

  Idempotent (a second pass sees the reads pointing at the chained key). Runs
  inside `AstRepair.repair_all`, wrapped in `safe`.
  """

  # Derivation kinds whose result is a LIST of rows.
  @list_kinds ~w(array_filter array_sort array_concat array_date_filter array_paginate
                 array_top_n array_group_by array_map_field array_lookup_field
                 array_compute_field array_annotate_exists array_cumulative
                 array_histogram array_pivot array_time_bucket array_group_count
                 array_group_agg recurring_dates)

  def repair(ast) when is_map(ast) do
    derived = map_or_empty(ast["derived_keys"])

    candidates =
      derived
      |> Enum.filter(fn {_k, spec} -> is_map(spec) and spec["from"] in @list_kinds end)
      |> Enum.map(&elem(&1, 0))

    Enum.reduce(candidates, ast, fn key, acc -> maybe_chain(acc, key, derived) end)
  end

  def repair(ast), do: ast

  # ------------------------------------------------------------------

  defp maybe_chain(ast, key, derived) do
    json = Jason.encode!(ast)

    object_read? = Regex.match?(~r/\$state\.#{Regex.escape(key)}\.[A-Za-z_]/, json)
    bare_read? = Regex.match?(~r/\$state\.#{Regex.escape(key)}(?![.\w])/, json)

    cond do
      not object_read? -> ast
      bare_read? -> ast
      sourced_by_another_derived?(derived, key) -> ast
      true -> chain(ast, key)
    end
  end

  defp chain(ast, key) do
    chained = "#{key}__first"

    derived =
      ast
      |> map_or_empty_at("derived_keys")
      |> Map.put_new(chained, %{"from" => "array_first", "source" => key})

    ast
    |> Map.put("derived_keys", derived)
    |> rewrite_reads(key, chained)
  end

  # Repoint "$state.<key>.field" -> "$state.<chained>.field" in string VALUES
  # only. Keys are never bindings, so rewriting them could only corrupt.
  defp rewrite_reads(value, key, chained) do
    from = "$state.#{key}."
    to = "$state.#{chained}."
    do_rewrite(value, from, to)
  end

  defp do_rewrite(%{} = map, from, to) do
    Map.new(map, fn {k, v} -> {k, do_rewrite(v, from, to)} end)
  end

  defp do_rewrite(list, from, to) when is_list(list), do: Enum.map(list, &do_rewrite(&1, from, to))
  defp do_rewrite(s, from, to) when is_binary(s), do: String.replace(s, from, to)
  defp do_rewrite(other, _from, _to), do: other

  # A derived key's `source` / `sources` / `lookup_source` names the key BARE
  # (no "$state." prefix), so the bare-read regex above cannot see it.
  defp sourced_by_another_derived?(derived, key) do
    Enum.any?(derived, fn {name, spec} ->
      name != key and is_map(spec) and
        (spec["source"] == key or spec["lookup_source"] == key or
           (is_list(spec["sources"]) and key in spec["sources"]))
    end)
  end

  defp map_or_empty_at(ast, k), do: map_or_empty(Map.get(ast, k))
  defp map_or_empty(m) when is_map(m), do: m
  defp map_or_empty(_), do: %{}
end
