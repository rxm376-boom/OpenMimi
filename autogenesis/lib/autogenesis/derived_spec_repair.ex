defmodule Autogenesis.DerivedSpecRepair do
  @moduledoc """
  Mechanical repairs for `derived_keys` specs — shapes with exactly one sensible
  interpretation that would otherwise fail SILENTLY (no validator inspects
  derivation specs, and the executor degrades gracefully rather than erroring):

  1. WINDOW SYNONYMS — array_date_filter's "window" (and the "in" of
     array_annotate_exists's window) is a closed set; a near miss ("month",
     "current_week", "last_30") falls back to "upcoming" at runtime, which
     quietly turns "spent this month" into "upcoming rows". Normalize the
     common near-misses; leave genuinely unknown values alone.

  2. STRING WINDOW on array_annotate_exists — the contract is
     {"field":"paid_at","in":"this_month"}, but a bare "this_month" string is
     the natural mistake. A string window is ignored at runtime, so
     "paid this month?" silently becomes "paid ever?". When the lookup
     source's record shape is discoverable — baked rows in "state", or the
     value_source of an insert-style action that writes it (resolving a
     collection_query target to its collection) — and it carries a
     recognizable date-ish key, promote the string to the full map.
     Otherwise leave it (exists-ever beats a wrong guess).

  3. NODE AGGREGATION PROPS written into a DERIVATION — `"sum":"points"` where
     the spec wants `"field":"points","op":"sum"`, and `"group_by"` where it
     wants `"key"`. The two spellings sit a few lines apart in the doctrine and
     mean the same thing in different places. Crossed, they do not error: a
     missing "field" makes every row count as 1, so a sum silently becomes a
     COUNT (a points-per-house donut renders as students-per-house), and a
     missing "key" returns []. Both rewrites have exactly one reading.

  Conservative and idempotent. Runs inside `AstRepair.repair_all`, wrapped in
  `safe`.
  """

  @window_synonyms %{
    "month" => "this_month",
    "current_month" => "this_month",
    "this month" => "this_month",
    "week" => "this_week",
    "current_week" => "this_week",
    "this week" => "this_week",
    "year" => "this_year",
    "current_year" => "this_year",
    "this year" => "this_year",
    "last_30" => "last_30_days",
    "30_days" => "last_30_days",
    "past_30_days" => "last_30_days",
    "trailing_30_days" => "last_30_days",
    "overdue" => "past",
    "before_today" => "past",
    "future" => "upcoming",
    "after_today" => "upcoming",
    "next_week" => "next_7_days",
    "7_days" => "next_7_days",
    "next_7days" => "next_7_days"
  }

  # Record keys that conventionally hold the row's event date, in priority
  # order. created_at LAST: it's auto-stamped on collection rows, so it's the
  # honest fallback when nothing more specific exists.
  @date_keys ~w(paid_at date at completed_at logged_at occurred_at recorded_at
                done_at happened_at when timestamp created_at)

  def repair(ast) when is_map(ast) do
    case Map.get(ast, "derived_keys") do
      dk when is_map(dk) and map_size(dk) > 0 ->
        Map.put(ast, "derived_keys", Map.new(dk, fn {k, spec} -> {k, fix_spec(spec, ast)} end))

      _ ->
        ast
    end
  end

  def repair(ast), do: ast

  # --------------------------------------------------------------------------

  defp fix_spec(%{"from" => "array_date_filter"} = spec, _ast) do
    case spec["window"] do
      w when is_binary(w) -> Map.put(spec, "window", normalize_window(w))
      _ -> spec
    end
  end

  defp fix_spec(%{"from" => "array_annotate_exists"} = spec, ast) do
    case spec["window"] do
      # Bare string window → promote to the full map when the lookup source's
      # date key is discoverable.
      w when is_binary(w) and w != "" ->
        case infer_date_key(ast, spec["lookup_source"]) do
          nil -> spec
          field -> Map.put(spec, "window", %{"field" => field, "in" => normalize_window(w)})
        end

      # Proper window map → just normalize the "in" value.
      %{} = w ->
        case w["in"] || w["window"] do
          v when is_binary(v) ->
            Map.put(spec, "window", w |> Map.delete("window") |> Map.put("in", normalize_window(v)))

          _ ->
            spec
        end

      _ ->
        spec
    end
  end

  # AGGREGATION PROPS CROSSED IN FROM THE NODE VOCABULARY.
  #
  # The same rollup is spelled two ways depending on where it lives, and the
  # doctrine shows them within a few lines of each other:
  #
  #   on a NODE:       {"type":"Leaderboard","group_by":"region","sum":"amount"}
  #   in a DERIVATION: {"from":"array_group_agg","key":"region",
  #                     "field":"amount","op":"sum"}
  #
  # Writing the node spelling inside a derivation is the natural slip, and it
  # fails in the worst possible way — silently, with a plausible number. The
  # engine reads `spec['field']`, finds nothing, and
  # `field == null ? 1 : _num(it[field])` makes every row contribute 1; `op`
  # defaults to "sum", so summing ones yields a COUNT. A shipped build asked for
  # points-per-house and rendered a donut of students-per-house: right shape,
  # right labels, wrong quantity, no error anywhere.
  #
  # The rewrite has exactly one reading — `"sum":"points"` can only mean
  # `"field":"points","op":"sum"` — so it belongs here rather than in a fix_code
  # round-trip. Idempotent: once "field" exists the clause stops matching.
  @agg_ops ~w(sum avg min max)

  # Kinds that genuinely take field/op.
  @agg_kinds ~w(array_group_agg array_time_bucket array_group_argmax)

  defp fix_spec(%{"from" => kind} = spec, _ast) when kind in @agg_kinds do
    spec |> lift_agg_prop() |> lift_group_key()
  end

  # array_group_count takes NO field/op — it counts by definition. Carrying an
  # aggregation prop therefore says the author wanted the aggregating kind, so
  # promote `from` as well. Still one reading: a count that was asked to sum a
  # field is an array_group_agg.
  defp fix_spec(%{"from" => "array_group_count"} = spec, _ast) do
    if Enum.any?(@agg_ops, &field_name?(spec[&1])) do
      spec |> Map.put("from", "array_group_agg") |> lift_agg_prop() |> lift_group_key()
    else
      lift_group_key(spec)
    end
  end

  defp fix_spec(spec, _ast), do: spec

  # "sum"/"avg"/"min"/"max" naming a FIELD → field + op. Only when no explicit
  # "field" is present (an author who wrote both meant the explicit one), and
  # only for a non-empty string value — `"sum": true` is not a field name.
  defp lift_agg_prop(%{"field" => f} = spec) when is_binary(f) and f != "", do: spec

  defp lift_agg_prop(spec) do
    case Enum.find(@agg_ops, fn op -> field_name?(spec[op]) end) do
      nil ->
        spec

      op ->
        spec
        |> Map.put("field", spec[op])
        |> Map.put("op", op)
        |> Map.delete(op)
    end
  end

  # The node spells the grouping column "group_by"; a derivation spells it
  # "key". Same crossover, same silence — a derivation with no "key" returns [].
  defp lift_group_key(%{"key" => k} = spec) when is_binary(k) and k != "", do: spec

  defp lift_group_key(spec) do
    case spec["group_by"] do
      g when is_binary(g) and g != "" ->
        spec |> Map.put("key", g) |> Map.delete("group_by")

      _ ->
        spec
    end
  end

  defp field_name?(v), do: is_binary(v) and v != ""

  defp normalize_window(w) do
    canon = w |> String.downcase() |> String.trim()
    Map.get(@window_synonyms, canon, canon)
  end

  # --------------------------------------------------------------------------
  # Record-shape discovery for the lookup source.

  defp infer_date_key(ast, source) when is_binary(source) and source != "" do
    fields = MapSet.union(baked_fields(ast, source), insert_fields(ast, source))
    Enum.find(@date_keys, &MapSet.member?(fields, &1))
  end

  defp infer_date_key(_ast, _source), do: nil

  # Keys of any baked example rows sitting in "state" under the source key.
  defp baked_fields(ast, source) do
    case get_in(ast, ["state", source]) do
      rows when is_list(rows) ->
        rows |> Enum.filter(&is_map/1) |> Enum.flat_map(&Map.keys/1) |> MapSet.new()

      _ ->
        MapSet.new()
    end
  end

  # Keys of the value_source of any insert-style action that writes this
  # source — matching the source state key directly, or the collection it's
  # loaded from (via a collection_query whose target is the source).
  defp insert_fields(ast, source) do
    targets =
      case collection_for(ast, source) do
        nil -> [source]
        coll -> [source, coll]
      end

    (Map.get(ast, "actions") || %{})
    |> Map.values()
    |> Enum.flat_map(&collect_inserts/1)
    |> Enum.filter(fn {target, _vs} -> target in targets end)
    |> Enum.flat_map(fn {_t, vs} -> if is_map(vs), do: Map.keys(vs), else: [] end)
    |> MapSet.new()
  end

  defp collection_for(ast, source) do
    (Map.get(ast, "actions") || %{})
    |> Map.values()
    |> Enum.find_value(fn
      %{"type" => "collection_query", "target" => ^source, "collection" => c} -> c
      _ -> nil
    end)
  end

  # Insert-style writes (including those nested in sequences/conditionals):
  # collection_insert/upsert name a "collection"; array_push/upsert a "target".
  defp collect_inserts(%{"type" => t} = a) when t in ~w(collection_insert collection_upsert),
    do: [{a["collection"], a["value_source"]}]

  defp collect_inserts(%{"type" => t} = a) when t in ~w(array_push array_upsert),
    do: [{a["target"], a["value_source"]}]

  defp collect_inserts(%{"steps" => steps}) when is_list(steps),
    do: Enum.flat_map(steps, &collect_inserts/1)

  defp collect_inserts(%{"on_true" => t, "on_false" => f}),
    do: Enum.flat_map(List.wrap(t) ++ List.wrap(f), &collect_inserts/1)

  defp collect_inserts(_), do: []
end
