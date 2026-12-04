defmodule Autogenesis.ScalarRowValidator do
  @moduledoc """
  A FIELD-MATCHING op pointed at an array of SCALARS.

  The platform's sanctioned list shape is rows-of-maps ({id, name, ...}), and
  the field-addressed vocabulary assumes it: array_increment_field reads
  item["field"], array_lookup_field joins on item[lookup_key], group_by
  buckets on item[key]. But nothing stopped an AST from building the array
  out of bare scalars — a roster of member IDS — and then aiming row ops at
  it. Every one of those ops is a silent miss on a scalar item: Map.get on a
  string is meaningless, so the increment increments nobody, the join falls
  to its default, and the group buckets everything under nil.

  Shipped, build 434 (dinner rotation): "roster" was pushed as bare
  $context.caller_id strings; array_lookup_field(lookup_source: roster,
  bring: "name") could never produce a name, so every history row read
  "Unknown cooked dinner" — and array_remove(match_key: "id") removed nobody
  (the executor now handles the scalar-remove case, but the join class has no
  runtime rescue: the NAME simply does not exist on a scalar).

  UNDER-FLAG DISCIPLINE. An array is treated as scalar-bearing only on
  POSITIVE evidence with NO map evidence anywhere:
    * map evidence (any → skip the root entirely): a map in the state seed, a
      push/add whose value_source is a map literal, or an array_upsert
      writer (upsert semantics imply rows).
    * scalar evidence (at least one required): a non-empty all-scalar seed, or
      a push/add whose value_source is DEFINITIVELY scalar — a bare literal,
      or one of the known-scalar bindings ($context.caller_id / caller_name /
      caller_email, bare $action_payload). A "$local.x" / "$state.x" push is
      UNKNOWN, not scalar — it contributes nothing either way.
  A root with unknown-only writers is never flagged.
  """

  @known_scalar_bindings ~w(
    $context.caller_id $context.caller_name $context.caller_email $action_payload
  )

  # Actions whose semantics require map rows on their "target".
  @row_actions ~w(
    array_update array_upsert array_set_field array_set_all_field
    array_toggle_field array_increment_field array_decrement_field
    array_apply_field
  )

  # Derivations whose named source must hold map rows to produce anything.
  # {kind, source_prop} — array_lookup_field joins through lookup_source; the
  # rest read a field/group key off each row of "source".
  @row_derivations %{
    "array_lookup_field" => "lookup_source",
    "array_group_by" => "source",
    "array_group_count" => "source",
    "array_group_agg" => "source",
    "array_map_field" => "source",
    "array_compute_field" => "source"
  }

  def validate(ast) when is_map(ast) do
    scalar_roots = scalar_only_roots(ast)

    scalar_errors =
      if map_size(scalar_roots) == 0,
        do: [],
        else: action_errors(ast, scalar_roots) ++ derivation_errors(ast, scalar_roots)

    errors = scalar_errors ++ row_into_scalar_errors(ast)

    case errors do
      [] -> :ok
      list -> {:error, Enum.uniq(list)}
    end
  end

  def validate(_), do: :ok

  # ------------------------------------------------------------------
  # THE OTHER DIRECTION — a whole ROW written into a slot consumed as an ID.
  # ------------------------------------------------------------------
  # array_nth / array_first / array_last / random_pick over a rows-of-maps
  # source return the WHOLE ROW unless "field" is given. The model routinely
  # writes the picked value into an id-shaped key ("current_cook_id") and
  # then consumes it as a member id — notify "to", $member.<ref>.<facet>, an
  # array_find match_value. Every consumer no-ops on a map: the reminder
  # delivers to nobody, the facet resolves nothing, the find never matches —
  # one missing "field": "id", three failures, zero errors (shipped: build
  # 436, where tonight's-chef showed the empty-state default forever AND the
  # 4:30 reminder was addressed to a map).
  #
  # Flagged only when BOTH sides are known: the picker's source has map-row
  # evidence, no "field" is given, AND the target (or a key one update_state
  # copy-hop away) is consumed somewhere as an id. Everything else passes.

  @row_pickers ~w(array_nth array_first array_last random_pick)

  defp row_into_scalar_errors(ast) do
    rows = rows_roots(ast)
    steps = all_steps(ast)
    json = Jason.encode!(ast)

    # One copy-hop of alias propagation: update_state target K from "$state.T"
    # makes K carry whatever T holds.
    aliases = fn t ->
      copies =
        for %{"type" => "update_state", "target" => k, "value_source" => v} <- steps,
            is_binary(k),
            v == "$state.#{t}" or v == "$local.#{t}",
            do: strip_prefixes(k)

      Enum.uniq([t | copies])
    end

    steps
    |> Enum.flat_map(fn
      %{"type" => t, "source" => src, "target" => target} = step
      when is_binary(src) and is_binary(target) ->
        with true <- t in @row_pickers,
             false <- is_binary(step["field"]) and step["field"] != "",
             src_root = strip_prefixes(src),
             true <- MapSet.member?(rows, src_root),
             tgt = strip_prefixes(target),
             consumer when is_binary(consumer) <-
               Enum.find_value(aliases.(tgt), &id_consumer(json, &1)) do
          [
            "\"#{t}\" over \"#{src_root}\" (rows of maps) with no \"field\" writes the WHOLE ROW " <>
              "into \"#{tgt}\" — but that key is consumed as an ID (#{consumer}), and every id " <>
              "consumer silently no-ops on a map: the notify delivers to nobody, the $member " <>
              "facet resolves nothing, the find never matches. Add \"field\": \"id\" (or the key " <>
              "you mean) to the #{t} so it picks the SCALAR."
          ]
        else
          _ -> []
        end

      _ ->
        []
    end)
    |> Enum.uniq()
  end

  # Map-row evidence: the mirror of scalar_only_roots — a map in the seed or a
  # map push. (array_upsert also implies rows.)
  defp rows_roots(ast) do
    state = Map.get(ast, "state") || %{}

    seeded =
      for {k, v} <- state, is_binary(k), is_list(v), Enum.any?(v, &is_map/1), do: k

    pushed =
      for %{"type" => t, "target" => root} = s <- all_steps(ast),
          t in ["array_push", "array_add", "array_upsert"],
          is_binary(root),
          t == "array_upsert" or is_map(s["value_source"]),
          do: root

    MapSet.new(seeded ++ pushed)
  end

  # Is this key consumed anywhere as an id? Returns a short description of the
  # consumer for the message, nil when none found. String-level checks against
  # the encoded AST — each pattern can only appear as a real consumption site.
  defp id_consumer(json, key) do
    cond do
      String.contains?(json, "\"$member.$state.#{key}") or
          String.contains?(json, "\"$member.$local.#{key}") or
          String.contains?(json, "$member.$state.#{key}.") or
          String.contains?(json, "$member.$local.#{key}.") ->
        "a $member.<ref> facet"

      String.contains?(json, "\"to\":\"$state.#{key}\"") or
          String.contains?(json, "\"to\":\"$local.#{key}\"") ->
        "a notify \"to\""

      String.contains?(json, "\"match_value\":\"$state.#{key}\"") or
          String.contains?(json, "\"match_value\":\"$local.#{key}\"") ->
        "a match_value"

      true ->
        nil
    end
  end

  defp strip_prefixes(s) when is_binary(s) do
    s
    |> String.trim()
    |> String.trim_leading("$state.")
    |> String.trim_leading("$local.")
  end

  # ------------------------------------------------------------------
  # Evidence: which $state array roots hold scalars?
  # ------------------------------------------------------------------

  defp scalar_only_roots(ast) do
    state = Map.get(ast, "state") || %{}

    seeded_arrays =
      for {k, v} <- state, is_binary(k), is_list(v), into: %{} do
        {k, seed_evidence(v)}
      end

    ast
    |> all_steps()
    |> Enum.reduce(seeded_arrays, &writer_evidence/2)
    |> Enum.filter(fn {_root, ev} -> ev == :scalar end)
    |> Map.new()
  end

  defp seed_evidence([]), do: :unknown

  defp seed_evidence(items) do
    cond do
      Enum.any?(items, &is_map/1) -> :rows
      true -> :scalar
    end
  end

  defp writer_evidence(%{"type" => t, "target" => root} = step, acc)
       when t in ["array_push", "array_add"] and is_binary(root) do
    case Map.get(acc, root) do
      # :rows is sticky — one map writer clears the root for good.
      nil -> acc
      :rows -> acc
      current -> Map.put(acc, root, merge_evidence(current, push_evidence(step["value_source"])))
    end
  end

  defp writer_evidence(%{"type" => "array_upsert", "target" => root}, acc)
       when is_binary(root) do
    if Map.has_key?(acc, root), do: Map.put(acc, root, :rows), else: acc
  end

  defp writer_evidence(_step, acc), do: acc

  defp push_evidence(v) when is_map(v), do: :rows
  defp push_evidence(v) when is_binary(v) do
    cond do
      v in @known_scalar_bindings -> :scalar
      String.starts_with?(v, "$") -> :unknown
      true -> :scalar
    end
  end

  defp push_evidence(v) when is_number(v) or is_boolean(v), do: :scalar
  defp push_evidence(_), do: :unknown

  defp merge_evidence(:rows, _), do: :rows
  defp merge_evidence(_, :rows), do: :rows
  defp merge_evidence(:scalar, _), do: :scalar
  defp merge_evidence(_, :scalar), do: :scalar
  defp merge_evidence(_, _), do: :unknown

  # ------------------------------------------------------------------
  # Sites: row ops / row derivations aimed at a scalar root.
  # ------------------------------------------------------------------

  defp action_errors(ast, scalar_roots) do
    ast
    |> all_steps()
    |> Enum.flat_map(fn
      %{"type" => t, "target" => root} when is_binary(root) ->
        if t in @row_actions and Map.has_key?(scalar_roots, root) do
          [
            "\"#{t}\" targets \"#{root}\", but that array holds bare SCALARS (its seed/writers " <>
              "push plain values like $context.caller_id), so the field #{inspect(field_hint(t))} " <>
              "does not exist on any item and the action silently touches NOTHING. Store rows " <>
              "instead: push {\"id\": \"$context.caller_id\", \"name\": \"$context.caller_name\", " <>
              "...} and match on \"id\". A plain scalar membership list pairs with " <>
              "array_toggle_item — never with field ops."
          ]
        else
          []
        end

      _ ->
        []
    end)
  end

  defp field_hint(t), do: if(t == "array_update", do: "update_payload keys", else: "\"field\"")

  defp derivation_errors(ast, scalar_roots) do
    (Map.get(ast, "derived_keys") || %{})
    |> Enum.flat_map(fn
      {key, %{"from" => kind} = spec} when is_map_key(@row_derivations, kind) ->
        src_prop = Map.fetch!(@row_derivations, kind)
        src = strip_state(spec[src_prop])

        if is_binary(src) and Map.has_key?(scalar_roots, src) do
          [
            "derived key \"#{key}\" (#{kind}) reads rows from \"#{src}\", but that array holds " <>
              "bare SCALARS, so no item carries the field it needs — the derivation yields its " <>
              "default (or nothing) forever, with no error anywhere. Store rows in \"#{src}\" " <>
              "({\"id\": ..., \"name\": ..., ...}) so the lookup/grouping has fields to read."
          ]
        else
          []
        end

      _ ->
        []
    end)
  end

  defp strip_state(s) when is_binary(s) do
    s |> String.trim() |> String.trim_leading("$state.")
  end

  defp strip_state(_), do: nil

  # Every action step in the AST — top-level actions, nested branches,
  # triggers, on_fire — via the slot-aware walk.
  defp all_steps(ast) do
    roots =
      Map.values(Map.get(ast, "actions") || %{}) ++
        List.wrap(Map.get(ast, "triggers") || [])

    Enum.flat_map(roots, &flatten_steps/1)
  end

  defp flatten_steps(%{} = action) do
    nested =
      ~w(steps on_true on_false do on_fire)
      |> Enum.flat_map(fn k -> List.wrap(action[k]) end)
      |> Kernel.++(
        case action["cases"] do
          m when is_map(m) -> m |> Map.values() |> Enum.flat_map(&List.wrap/1)
          _ -> []
        end
      )
      |> Enum.filter(&is_map/1)
      |> Enum.flat_map(&flatten_steps/1)

    [action | nested]
  end

  defp flatten_steps(_), do: []
end
