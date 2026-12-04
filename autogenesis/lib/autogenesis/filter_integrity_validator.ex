defmodule Autogenesis.FilterIntegrityValidator do
  @moduledoc """
  Build-time cross-check between filter CONTROLS (Select / RadioGroup /
  SegmentedControl), derived `array_filter` specs, and the data baked into
  "state".

  This catches the dead-on-arrival build where the app renders but every list
  is empty ("No launches match") because the LLM invented filter option values
  that can never equal the data's actual field values, or hardcoded a literal
  match_value that exists in no record.

  Checks — only enforced when the baked source array is non-empty AND the
  source key is not populated at runtime (fetch_data / collection_query
  targets are skipped, since their baked contents are placeholders):

    1. A derived array_filter with a LITERAL match_value (no `$`) must match
       at least one baked item (case-insensitive).

    2. Every option value of a filter control whose bound `$local` key drives
       a derived array_filter must be present among the baked items' values
       for that match_key (all-like values — "all"/"any"/"" — are exempt).

    3. Such a filter control must include an all-like option; without one, the
       user can never return to the unfiltered view after their first pick.

  EXEMPTION — VALUES THE APP WRITES AT RUNTIME. "No baked item has this value"
  is only evidence of a dead filter when the value can never EXIST. A status
  that starts life absent and is written by an action ("close_auction" sets
  status:"closed" on every item; nothing ships pre-closed) is the normal shape
  of a workflow app, not a bug. Left unexempted this validator demanded the
  impossible, and the fix_code round that answered it did the only thing it
  could: fabricate a placeholder row ("Closed Sample Item") into the seed data
  so the literal would match. Observed on a real build. So any (field, value)
  pair an action WRITES — array_set_field/collection_set_field's field+value,
  or a literal entry in an update_payload / value_source / merge_payload — is
  treated as a reachable value, in the literal check, the option-value check,
  and the option-regenerating repair alike.
  """

  @filter_controls ~w(Select RadioGroup SegmentedControl)
  @all_like ["", "all", "any"]

  # Action keys whose value is a RECORD being written — every literal entry in
  # one is a field value that will exist at runtime.
  @payload_keys ~w(update_payload value_source merge_payload set payload)

  def validate(ast) when is_map(ast) do
    derived =
      case Map.get(ast, "derived_keys") do
        m when is_map(m) -> m
        _ -> %{}
      end

    state =
      case Map.get(ast, "state") do
        m when is_map(m) -> m
        _ -> %{}
      end
    runtime_targets = runtime_populated_targets(Map.get(ast, "actions", %{}))
    controls = collect_filter_controls(ast)
    written = written_value_set(ast)

    errors =
      derived
      |> Enum.filter(fn {_name, spec} ->
        is_map(spec) and spec["from"] == "array_filter" and is_binary(spec["match_key"])
      end)
      |> Enum.flat_map(fn {name, spec} ->
        check_filter(name, spec, state, runtime_targets, controls, written)
      end)
      |> Kernel.++(node_where_errors(ast, state, runtime_targets, controls, written))

    case errors do
      [] -> :ok
      errs -> {:error, Enum.uniq(errs)}
    end
  end

  def validate(_), do: :ok

  # NODE-LEVEL `where` — the same check, one more place to look.
  #
  # A List/Table/Kanban/… now filters its own rows with a `where` clause list
  # instead of a derived array_filter, and that is the preferred spelling. Left
  # alone, it would have moved this whole failure class out of view: a picker
  # whose option values can never equal the data's values still ships an app
  # where every choice yields "no matches", and nothing would say so. Each
  # clause is normalized into the {source, match_key, match_value} shape the
  # derived path already checks, so both spellings produce the same message.
  #
  # Only plain `eq` clauses are checked. A date `window` has no value to
  # compare, and contains/gt/in compare loosely by design — asserting against
  # baked values there would reject correct filters.
  defp node_where_errors(ast, state, runtime_targets, controls, written) do
    ast
    |> Autogenesis.AstRoots.roots()
    |> Enum.flat_map(&collect_node_wheres/1)
    |> Enum.flat_map(fn {type, source, clause} ->
      spec = %{
        "source" => source,
        "match_key" => clause["field"],
        "match_value" => clause["value"]
      }

      check_filter("<#{type}> where", spec, state, runtime_targets, controls, written)
    end)
  end

  defp collect_node_wheres(node) when is_map(node) do
    ds = node["data_source"]
    where = node["where"]

    here =
      if is_binary(ds) and String.starts_with?(ds, "$state.") and is_list(where) do
        source = String.replace_prefix(ds, "$state.", "")

        if String.contains?(source, ".") do
          []
        else
          for c <- where,
              is_map(c),
              is_binary(c["field"]),
              is_nil(c["window"]),
              (c["op"] || "eq") == "eq",
              do: {node["type"], source, c}
        end
      else
        []
      end

    here ++
      (node
       |> Autogenesis.AstWalker.child_nodes()
       |> Enum.flat_map(&collect_node_wheres/1))
  end

  defp collect_node_wheres(_node), do: []

  # --------------------------------------------------------------------------

  defp check_filter(name, spec, state, runtime_targets, controls, written) do
    source = spec["source"]
    match_key = spec["match_key"]
    match_value = spec["match_value"]

    baked = if is_binary(source), do: Map.get(state, source), else: nil

    cond do
      # Runtime-populated or unknown/empty baked data — nothing to check against.
      source in runtime_targets or not is_list(baked) or baked == [] ->
        []

      true ->
        data_values = distinct_values(baked, match_key)
        # Values an action writes into this field are reachable even though no
        # SEEDED row carries them yet. Checked against the union everywhere.
        written_values = written_values(written, match_key)
        reachable = Enum.uniq(data_values ++ written_values)

        cond do
          reachable == [] ->
            # match_key exists in no baked item, and nothing writes it — the
            # filter can never match.
            [
              "derived key '#{name}': array_filter on '#{source}' uses match_key " <>
                "'#{match_key}', but no baked item in state.#{source} has that field " <>
                "and no action ever writes it. Use a field that exists on the items."
            ]

          data_values == [] ->
            # The field is absent from the seed data but an action creates it.
            # That's a legitimate workflow shape (a status that only exists once
            # something happens) — nothing to assert.
            []

          is_binary(match_value) and String.starts_with?(match_value, "$") ->
            check_bound_control(name, match_value, source, match_key, reachable, controls)

          true ->
            check_literal(name, match_value, source, match_key, reachable)
        end
    end
  end

  defp check_literal(name, match_value, source, match_key, reachable) do
    norm = normalize(match_value)

    if norm in @all_like or norm in reachable do
      []
    else
      [
        "derived key '#{name}': literal match_value '#{match_value}' matches no baked " <>
          "item in state.#{source} (actual #{match_key} values: #{inspect_values(reachable)}), " <>
          "and no action writes that value either. Use one of the actual values, or " <>
          "\"all\" to show everything. Do NOT invent a placeholder record just to make " <>
          "this match — if the value is one an action produces, write it in that action."
      ]
    end
  end

  defp check_bound_control(name, match_value, source, match_key, reachable, controls) do
    local_key = strip_local(match_value)

    case Map.get(controls, local_key) do
      nil ->
        # No Select/RadioGroup/SegmentedControl drives this $local key — it may
        # be set by actions; we can't statically check those values.
        []

      option_values ->
        bad =
          option_values
          |> Enum.reject(fn v -> normalize(v) in @all_like or normalize(v) in reachable end)

        has_all? = Enum.any?(option_values, fn v -> normalize(v) in @all_like end)

        bad_errors =
          Enum.map(bad, fn v ->
            "filter control bound to $local.#{local_key} (drives derived key '#{name}'): " <>
              "option value '#{v}' matches no baked item in state.#{source} and no value " <>
              "any action writes (reachable #{match_key} values: #{inspect_values(reachable)}). " <>
              "Option values must EXACTLY match the data's field values — copy them from state.#{source}."
          end)

        all_errors =
          if has_all? do
            []
          else
            [
              "filter control bound to $local.#{local_key} (drives derived key '#{name}') has no " <>
                "{\"value\":\"all\",\"label\":\"All\"} option. Without it, after the first pick the user can " <>
                "never see the unfiltered list again. Add an \"all\" option as the FIRST choice."
            ]
          end

        bad_errors ++ all_errors
    end
  end

  # --------------------------------------------------------------------------
  # Collection helpers
  # --------------------------------------------------------------------------

  # %{local_key => [option values]} for every filter control in every screen.
  defp collect_filter_controls(ast) do
    Autogenesis.AstRoots.roots(ast)
    |> Enum.reduce(%{}, fn root, acc -> walk(root, acc) end)
  end

  defp walk(node, acc) when is_map(node) do
    acc =
      if node["type"] in @filter_controls and is_binary(node["bind"]) do
        values =
          (node["options"] || [])
          |> Enum.map(fn
            %{"value" => v} -> v
            v when is_binary(v) -> v
            _ -> nil
          end)
          |> Enum.reject(&is_nil/1)

        # `all_option` (a label string or true) prepends a synthetic "all" entry
        # at render time, so it satisfies the "must have an all option" check and
        # must not be mistaken for a missing/invalid value. A data-sourced control
        # (options_source, no static options) thus registers with just ["all"] —
        # enough to pass, while its real values are runtime data we can't verify.
        values =
          if node["all_option"] not in [nil, false],
            do: ["all" | values],
            else: values

        if values == [] do
          acc
        else
          Map.put(acc, strip_local(node["bind"]), values)
        end
      else
        acc
      end

    node
    |> Map.values()
    |> Enum.reduce(acc, fn
      v, a when is_map(v) -> walk(v, a)
      v, a when is_list(v) -> Enum.reduce(v, a, fn item, aa -> walk(item, aa) end)
      _, a -> a
    end)
  end

  defp walk(_node, acc), do: acc

  # --------------------------------------------------------------------------
  # VALUES ACTIONS WRITE
  # --------------------------------------------------------------------------
  # [{field, raw_value}] for every LITERAL field value any action writes into a
  # record. Two shapes carry them:
  #
  #   • array_set_field / collection_set_field — {"field":"status","value":"closed"}
  #   • a record payload — {"update_payload":{"status":"closed"}} and the
  #     value_source / merge_payload / set / payload spellings of the same thing.
  #
  # Interpolated values ("$local.x") are skipped: their runtime value is exactly
  # what we can't know. Structural, so it needs no per-type table — a nested
  # sequence/conditional/dispatch is covered by the recursion.
  defp action_written_pairs(ast) when is_map(ast) do
    [Map.get(ast, "actions"), Map.get(ast, "triggers")]
    |> Enum.flat_map(&write_walk/1)
    |> Enum.uniq()
  end

  defp action_written_pairs(_), do: []

  defp write_walk(node) when is_map(node) do
    here =
      field_value_pair(node) ++
        Enum.flat_map(@payload_keys, fn k ->
          case Map.get(node, k) do
            m when is_map(m) ->
              for {f, v} <- m, is_binary(f), literal_scalar?(v), do: {f, v}

            _ ->
              []
          end
        end)

    here ++ Enum.flat_map(Map.values(node), &write_walk/1)
  end

  defp write_walk(list) when is_list(list), do: Enum.flat_map(list, &write_walk/1)
  defp write_walk(_other), do: []

  defp field_value_pair(%{"field" => f, "value" => v}) when is_binary(f) do
    if literal_scalar?(v), do: [{f, v}], else: []
  end

  defp field_value_pair(_), do: []

  defp literal_scalar?(v) when is_binary(v), do: not String.starts_with?(v, "$")
  defp literal_scalar?(v), do: is_number(v) or is_boolean(v)

  # Normalized {field, value} set for the validation path.
  defp written_value_set(ast) do
    ast
    |> action_written_pairs()
    |> MapSet.new(fn {f, v} -> {normalize(f), normalize(v)} end)
  end

  defp written_values(written, field) do
    nf = normalize(field)

    written
    |> Enum.filter(fn {f, _v} -> f == nf end)
    |> Enum.map(fn {_f, v} -> v end)
  end

  # Raw (un-normalized) written values for `field`, for the repair path — it
  # regenerates option LABELS, so it needs the original casing.
  defp written_raw_values(pairs, field) do
    nf = normalize(field)

    pairs
    |> Enum.filter(fn {f, _v} -> normalize(f) == nf end)
    |> Enum.map(fn {_f, v} -> v end)
  end

  # State keys written at runtime — their baked contents are placeholders.
  defp runtime_populated_targets(actions) when is_map(actions) do
    actions
    |> Map.values()
    |> Enum.flat_map(&action_targets/1)
    |> MapSet.new()
  end

  defp runtime_populated_targets(_), do: MapSet.new()

  defp action_targets(%{"type" => t, "target" => target}) when is_binary(target) and t in ["fetch_data", "collection_query", "llm_prompt"],
    do: [target]

  defp action_targets(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: Enum.flat_map(steps, &action_targets/1)

  defp action_targets(%{"type" => "conditional"} = a),
    do: Enum.flat_map(List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]), &action_targets/1)

  defp action_targets(_), do: []

  defp distinct_values(items, key) do
    items
    |> Enum.filter(&is_map/1)
    |> Enum.map(&Map.get(&1, key))
    |> Enum.filter(&scalar?/1)
    |> Enum.map(&normalize/1)
    |> Enum.uniq()
  end

  # to_string/1 raises on maps/lists; only scalars participate in matching.
  defp scalar?(v), do: is_binary(v) or is_number(v) or is_boolean(v) or is_atom(v)

  defp normalize(v) do
    if scalar?(v) and not is_nil(v), do: v |> to_string() |> String.downcase(), else: ""
  end

  defp strip_local(key) do
    key
    |> String.replace_prefix("$local.", "")
    |> String.replace_prefix("$state.", "")
  end

  defp inspect_values(values) do
    values |> Enum.take(12) |> Enum.map(&"\"#{&1}\"") |> Enum.join(", ")
  end

  # ==========================================================================
  # REPAIR — rescue the "dead filtered app" mechanically:
  #   • a filter control driving an array_filter but missing an all-like option
  #     gets {"value":"all","label":"All"} prepended (so the user can clear the
  #     filter), and
  #   • a static-options control whose values don't match the baked data gets
  #     its options regenerated from the data's actual distinct values (only when
  #     that's a small, categorical set — ≤ 12 — so we never explode a free-text
  #     column into hundreds of options; larger mismatches still go to fix_code).
  # Only static-options controls are touched; options_source (runtime) controls
  # are left alone. Unambiguous, idempotent.
  # ==========================================================================
  def repair(ast) when is_map(ast) do
    state = if is_map(ast["state"]), do: ast["state"], else: %{}
    derived = if is_map(ast["derived_keys"]), do: ast["derived_keys"], else: %{}
    runtime_targets = runtime_populated_targets(Map.get(ast, "actions", %{}))
    written_pairs = action_written_pairs(ast)

    # local_key => raw distinct values of the field the filter matches on.
    # Values an ACTION writes into that field belong in this set too — without
    # them the regeneration below would DELETE a working option (the "Closed"
    # choice of a status filter whose seed rows are all open), which is a worse
    # failure than the one this repair exists to fix.
    specs =
      derived
      |> Enum.filter(fn {_n, s} ->
        is_map(s) and s["from"] == "array_filter" and is_binary(s["match_key"])
      end)
      |> Enum.flat_map(fn {_n, s} ->
        source = s["source"]
        mv = s["match_value"]
        baked = if is_binary(source), do: Map.get(state, source), else: nil

        cond do
          source in runtime_targets or not is_list(baked) or baked == [] ->
            []

          not (is_binary(mv) and String.starts_with?(mv, "$")) ->
            []

          true ->
            values =
              (distinct_raw(baked, s["match_key"]) ++
                 written_raw_values(written_pairs, s["match_key"]))
              |> Enum.uniq_by(&normalize/1)

            [{strip_local(mv), values}]
        end
      end)
      |> Map.new()

    if map_size(specs) == 0 do
      ast
    else
      case Map.get(ast, "screens") do
        screens when is_map(screens) and map_size(screens) > 0 ->
          Map.put(ast, "screens", Map.new(screens, fn {k, root} -> {k, walk_repair(root, specs)} end))

        _ ->
          Map.put(ast, "ui", walk_repair(Map.get(ast, "ui", %{}), specs))
      end
    end
  end

  def repair(ast), do: ast

  defp walk_repair(node, specs) when is_map(node) do
    node =
      if node["type"] in @filter_controls and is_binary(node["bind"]) and
           Map.has_key?(specs, strip_local(node["bind"])) do
        fix_options(node, Map.get(specs, strip_local(node["bind"])))
      else
        node
      end

    Map.new(node, fn {k, v} -> {k, walk_repair(v, specs)} end)
  end

  defp walk_repair(list, specs) when is_list(list), do: Enum.map(list, &walk_repair(&1, specs))
  defp walk_repair(other, _specs), do: other

  defp fix_options(node, raw_values) do
    # Never touch a data-sourced control — its values are runtime.
    if is_binary(node["options_source"]) do
      node
    else
      current = if is_list(node["options"]), do: node["options"], else: []
      data_norm = raw_values |> Enum.map(&normalize/1) |> MapSet.new()

      has_all? =
        node["all_option"] not in [nil, false] or
          Enum.any?(current, fn o -> normalize(option_value(o)) in @all_like end)

      bad? =
        Enum.any?(current, fn o ->
          v = normalize(option_value(o))
          v not in @all_like and not MapSet.member?(data_norm, v)
        end)

      cond do
        # Mismatched, small categorical set → regenerate from the data.
        bad? and current != [] and length(raw_values) <= 12 ->
          opts =
            [%{"value" => "all", "label" => "All"}] ++
              Enum.map(raw_values, fn v -> %{"value" => to_string(v), "label" => humanize(v)} end)

          Map.put(node, "options", opts)

        # Options are fine but there's no way back to the unfiltered view.
        not has_all? and current != [] ->
          Map.put(node, "options", [%{"value" => "all", "label" => "All"} | current])

        true ->
          node
      end
    end
  end

  defp option_value(%{"value" => v}), do: v
  defp option_value(v) when is_binary(v), do: v
  defp option_value(_), do: nil

  defp distinct_raw(items, key) do
    items
    |> Enum.filter(&is_map/1)
    |> Enum.map(&Map.get(&1, key))
    |> Enum.filter(&scalar?/1)
    |> Enum.uniq_by(&normalize/1)
  end

  defp humanize(v) do
    case to_string(v) do
      "" -> ""
      s -> String.upcase(String.slice(s, 0, 1)) <> String.slice(s, 1..-1//1)
    end
  end
end
