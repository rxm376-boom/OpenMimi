defmodule Autogenesis.RowFieldValidator do
  @moduledoc """
  Catches a derivation (or a row template) reading a field that NO writer in
  this AST ever puts on the row.

  THE FAILURE THIS EXISTS FOR. A FormCard field's row key is its explicit
  `"key"`, and only FAILING that, the last segment of its `bind`
  (ast_renderer.dart, payloadKey/draftBind). So a form written as

      {"type":"FormCard","submit":"log_run","fields":[
        {"bind":"$local.draft_distance","label":"Distance (mi)","type":"number"}]}
      "log_run": {"type":"array_add","target":"logs","value_source":"$action_payload"}

  inserts rows keyed `draft_distance`, while every consumer reads `distance`:

      "my_total_miles": {"from":"array_sum","source":"my_logs","field":"distance"}

  `parse_number(nil)` is 0, so nothing errors: the app builds, validates,
  renders, and every stat, leaderboard and chart sits at zero forever while the
  list underneath it fills up correctly. It reads as "the cards don't update".
  Not one validator fired — `TriggerFieldValidator` does exactly this job for
  `triggers`, and nothing did it for `derived_keys`.

  The same walk catches three neighbours of that bug:

    * a grouped derivation joined on the wrong key. `array_group_agg` emits
      `[{label, value}]`, so an `array_lookup_field` onto it must use
      `"lookup_key":"label"` — `"run_id"` silently matches nothing and every
      count is the `default`. (AstRepair has a repair for the common shape of
      this; this is the check for the shapes it can't reach.)
    * `"bring"` naming a field the lookup source doesn't have.
    * `$item.<field>` in a row template that the bound list never carries —
      the blank half of a "5 mi · 32 min" subtitle.

  CONSERVATIVE BY CONSTRUCTION, in the same discipline as
  `TriggerFieldValidator`: a check fires only where the produced field set is
  AUTHORITATIVE. Any one of these makes a key's shape unknowable, and every
  check touching it is skipped:

    * a writer this module doesn't model (`update_state` onto the whole array,
      `array_map_to`, a dynamic-field `array_set_field`, `fetch_data`, …)
    * `array_add`/`collection_insert` with `"value_source":"$action_payload"`
      and no Form/FormCard/CollectionForm in the AST submitting to it
    * a derivation chain that passes through a `from` this module doesn't
      classify

  So the answer to "should this fire?" is always evidence-based: we only speak
  when we can enumerate every key a row can possibly carry.
  """

  alias Autogenesis.AstWalker

  @form_types ~w(Form FormCard CollectionForm)
  @submit_keys ~w(submit submit_action action_id)

  # Writers whose produced key set is readable straight off the AST.
  @understood ~w(array_add array_push array_upsert collection_insert collection_upsert)

  # Writers that can introduce ANY key, or rows minted outside this AST. One of
  # these targeting a key retires that key from checking entirely.
  # NB: not `@opaque` — that is a reserved attribute (it declares an opaque
  # type), and using it here is a compile error, not a shadowing warning.
  # `collection_fetch` belongs here for exactly the reason `fetch_data` does —
  # it is fetch_data's per-row twin. Its `into` map lands arbitrary provider
  # fields on each row ({"price":"price","found_title":"title"}) and its `stamp`
  # adds a timestamp field, none of it derivable from the AST. Its absence made
  # price-watch report three fields it genuinely writes at runtime as "no row
  # ever carries" — the false-positive direction this module's evidence-based
  # posture exists to avoid.
  @opaque_writers ~w(update_state object_update array_map_to array_apply_field
                     array_concat fetch_data fetch_bundle collection_fetch
                     llm_prompt ai_extract checkout transfer secret_assign)

  # Row-preserving: output rows carry the source's shape unchanged.
  @passthrough ~w(array_filter array_sort array_date_filter array_paginate
                  array_top_n array_shuffle array_cumulative mine
                  array_first array_last array_find)

  # Row-enriching: the source's shape PLUS one field named by "as" (or "bring").
  @enrich ~w(array_lookup_field array_annotate_exists array_map_field
             array_compute_field)

  # Reshaping: the output shape is fixed by the derivation, NOT by the source.
  # This is the table that makes the grouped-join check possible.
  @reshaped %{
    "array_group_agg" => ~w(label value),
    "array_group_count" => ~w(label value),
    "array_time_bucket" => ~w(label value),
    "array_histogram" => ~w(label value),
    "array_pivot" => ~w(label value),
    "array_group_argmax" => ~w(label winner value),
    "score_picks" => ~w(key name score total)
  }

  # Spec keys whose value names a field on the SOURCE's rows.
  @source_field_keys ~w(field date_field sort_by key match_key group_key
                        day_field row_key col_key subkey source_key)

  # ...and on the LOOKUP source's rows.
  @lookup_field_keys ~w(lookup_key bring)

  # "key" means a group/sort field on most derivations, but nothing on these.
  @no_key_semantics ~w(array_lookup_field array_annotate_exists)

  # Server-stamped on every collection write, and by array_add "attribute".
  @stamped ~w(id created_by created_at updated_at)

  @max_chain 40

  # ====================================================================

  def validate(ast) when is_map(ast) do
    derived = as_map(ast["derived_keys"])

    if derived == %{} and no_row_templates?(ast) do
      :ok
    else
      shapes = shapes(ast, derived)

      errors =
        (derivation_errors(derived, shapes) ++ template_errors(ast, shapes))
        |> Enum.uniq()

      if errors == [], do: :ok, else: {:error, errors}
    end
  end

  def validate(_), do: :ok

  # ====================================================================
  # PRODUCED SHAPES
  # ====================================================================

  # %{key => MapSet.t() | :unknown | :scalar}
  defp shapes(ast, derived) do
    ast
    |> seed_shapes()
    |> apply_writers(ast, form_payloads(ast), query_targets(ast))
    |> with_claim_fields(ast)
    |> propagate(derived)
  end

  # THE PLATFORM'S CLAIM FIELDS (Journey 20): the renderer gives every row of
  # a declared quota list "_have", "_left", "_full", "_taken", "_fill" and
  # "_names", and every row of its fills list "_item" (`withClaimFields`,
  # ast_renderer.dart). They are read, never written, so no writer produces
  # them – the declaration does.
  @claim_item_fields ~w(_have _left _full _taken _fill _names)

  defp with_claim_fields(shapes, ast) do
    claims = ast |> Map.get("claims") |> List.wrap() |> Enum.filter(&is_map/1)

    Enum.reduce(claims, shapes, fn
      %{"source" => src, "via" => %{"source" => fills}} = c, acc when is_binary(src) and is_binary(fills) ->
        # "_off" (F91): an item on a called-off day, and the fills pointing at
        # one – only where the pointer says when its items happen.
        off = if is_binary(c["at"]) and c["at"] != "", do: ["_off"], else: []

        acc
        |> add_fields(src, @claim_item_fields ++ off)
        |> add_fields(fills, ["_item" | off])

      _, acc ->
        acc
    end)
  end

  defp add_fields(shapes, key, fields) do
    case Map.get(shapes, key) do
      # An empty set is "nothing known" here, which checks nothing: adding
      # these alone would make a list's every other field look missing.
      %MapSet{} = set -> if MapSet.size(set) > 0, do: Map.put(shapes, key, MapSet.union(set, MapSet.new(fields))), else: shapes
      _ -> shapes
    end
  end

  # collection name => the $state keys collection_query hydrates from it.
  # A write names the COLLECTION; the UI and derived_keys read the TARGET, and
  # the two are not always spelled the same — so a produced field set has to
  # land under both or the check silently stops covering the app.
  defp query_targets(ast) do
    ast
    |> map_at("actions")
    |> Enum.flat_map(fn {_id, action} -> flatten(action) end)
    |> Enum.reduce(%{}, fn
      %{"type" => "collection_query", "collection" => c, "target" => t}, acc
      when is_binary(c) and is_binary(t) ->
        Map.update(acc, c, MapSet.new([t]), &MapSet.put(&1, t))

      _, acc ->
        acc
    end)
  end

  # A seeded array's example rows are the model's own declaration of the shape.
  defp seed_shapes(ast) do
    ast
    |> map_at("state")
    |> Enum.flat_map(fn
      {k, v} when is_list(v) ->
        keys = v |> Enum.filter(&is_map/1) |> Enum.flat_map(&Map.keys/1) |> MapSet.new()
        [{k, keys}]

      _ ->
        []
    end)
    |> Map.new()
  end

  # action name => MapSet of row keys the form submitting to it produces.
  # MIRRORS ast_renderer.dart payloadKey/draftBind exactly: explicit "key",
  # else the last dot-segment of "bind". Getting this wrong in either direction
  # would make the whole module lie, so it is the one rule copied verbatim.
  defp form_payloads(ast) do
    AstWalker.reduce_nodes(ast, %{}, fn node, acc ->
      name = if Map.get(node, "type") in @form_types, do: submit_action(node)

      if is_binary(name) do
        keys =
          node
          |> Map.get("fields")
          |> List.wrap()
          |> Enum.filter(&is_map/1)
          |> Enum.flat_map(&field_key/1)
          |> MapSet.new()

        Map.update(acc, name, keys, &MapSet.union(&1, keys))
      else
        acc
      end
    end)
  end

  defp submit_action(node) do
    Enum.find_value(@submit_keys, fn k ->
      case Map.get(node, k) do
        v when is_binary(v) and v != "" -> v
        _ -> nil
      end
    end)
  end

  defp field_key(%{"key" => k}) when is_binary(k) and k != "", do: [k]

  defp field_key(%{"bind" => b}) when is_binary(b) do
    case b |> String.split(".") |> List.last() do
      seg when is_binary(seg) and seg != "" -> [seg]
      _ -> []
    end
  end

  defp field_key(_), do: []

  defp apply_writers(shapes, ast, forms, aliases) do
    ast
    |> map_at("actions")
    |> Enum.reduce(shapes, fn {name, action}, acc ->
      action
      |> flatten()
      |> Enum.reduce(acc, &apply_writer(&1, name, forms, aliases, &2))
    end)
  end

  defp apply_writer(step, action_name, forms, aliases, shapes) do
    shapes = Enum.reduce(alt_row_targets(step), shapes, &Map.put(&2, &1, :unknown))

    case write_target(step) do
      nil -> shapes
      target -> apply_at(shapes, targets_for(step, target, aliases), step, action_name, forms)
    end
  end

  # Actions that CREATE rows through a key other than "target"/"collection".
  # `checkout` composes its order row from the cart lines, the order_payload and
  # server-priced totals, so the shape is not readable off the AST — retire the
  # key rather than half-know it. (yard-sale's `claims` is written only this
  # way; without this it looked like a two-field array because the only other
  # writers were an array_update and an array_toggle_field.) A fetch_bundle
  # source target is filled from a provider, likewise unknowable.
  @alt_row_target_keys ~w(record_to record_collection)

  defp alt_row_targets(step) when is_map(step) do
    from_keys =
      @alt_row_target_keys
      |> Enum.flat_map(fn k -> step |> Map.get(k) |> List.wrap() end)

    from_bundle =
      step
      |> Map.get("sources")
      |> List.wrap()
      |> Enum.flat_map(fn
        %{"target" => t} -> [t]
        _ -> []
      end)

    (from_keys ++ from_bundle)
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.replace_prefix(&1, "$state.", ""))
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "$") or String.contains?(&1, ".")))
    |> Enum.uniq()
  end

  defp alt_row_targets(_step), do: []

  # A collection write lands under the collection name AND under every $state
  # key a collection_query hydrates from it, so writes and reads meet.
  defp targets_for(%{"collection" => c}, target, aliases) when is_binary(c) do
    [target | aliases |> Map.get(c, MapSet.new()) |> MapSet.to_list()] |> Enum.uniq()
  end

  defp targets_for(_step, target, _aliases), do: [target]

  defp apply_at(shapes, targets, step, action_name, forms) do
    Enum.reduce(targets, shapes, fn target, acc ->
      apply_one(acc, target, step, action_name, forms)
    end)
  end

  defp apply_one(shapes, target, step, action_name, forms) do
    type = step["type"]

    cond do
      type in @opaque_writers ->
        Map.put(shapes, target, :unknown)

      Map.get(shapes, target) == :unknown ->
        shapes

      type in @understood ->
        case produced_keys(step, action_name, forms) do
          :unknown -> Map.put(shapes, target, :unknown)
          keys -> union_at(shapes, target, keys)
        end

      # A literal-field mutation PROVES the field exists on the rows; a dynamic
      # one (the field name resolved from the payload at runtime) does not, and
      # retires the key.
      type in ~w(array_set_field collection_set_field array_toggle_field
                 array_increment_field array_decrement_field
                 collection_toggle_field collection_increment_field
                 collection_decrement_field array_set_all_field) ->
        case step["field"] do
          f when is_binary(f) and f != "" -> union_at(shapes, target, MapSet.new([f]))
          _ -> Map.put(shapes, target, :unknown)
        end

      type in ~w(array_update collection_update) ->
        union_at(shapes, target, payload_keys(step["update_payload"]))

      # A join grafts a field onto every hydrated row: belongs_to brings the
      # related record under "as", has_many brings the child LIST. Rows then
      # carry a field no write action mentions — project-tracker queries
      # projects with a has_many "tasks" and its cards read $project.tasks.
      type == "collection_query" ->
        keys =
          step["joins"]
          |> List.wrap()
          |> Enum.flat_map(fn
            %{"as" => as} when is_binary(as) and as != "" -> [as]
            _ -> []
          end)
          |> MapSet.new()

        if MapSet.size(keys) == 0, do: shapes, else: union_at(shapes, target, keys)

      true ->
        shapes
    end
  end

  defp union_at(shapes, target, keys),
    do: Map.update(shapes, target, keys, &MapSet.union(&1, keys))

  # A collection op names its target by "collection"; an array op by "target"
  # (which may be a "$state."-prefixed path). "$local." arrays are viewer-local
  # drafts and out of scope.
  defp write_target(%{"collection" => c}) when is_binary(c) and c != "", do: c

  defp write_target(%{"target" => t}) when is_binary(t) do
    cond do
      String.starts_with?(t, "$local.") -> nil
      String.starts_with?(t, "$state.") -> String.replace_prefix(t, "$state.", "")
      String.contains?(t, ".") -> nil
      String.starts_with?(t, "$") -> nil
      true -> t
    end
  end

  defp write_target(_), do: nil

  defp produced_keys(step, action_name, forms) do
    base =
      case step["value_source"] do
        m when is_map(m) ->
          payload_keys(m)

        "$action_payload" ->
          # The row IS the form's payload. With no form submitting to this
          # action we cannot enumerate it — say so rather than guess.
          case Map.get(forms, action_name) do
            keys when is_struct(keys, MapSet) -> if MapSet.size(keys) > 0, do: keys, else: :unknown
            _ -> :unknown
          end

        _ ->
          :unknown
      end

    case base do
      :unknown ->
        :unknown

      keys ->
        keys
        |> MapSet.union(payload_keys(step["defaults"]))
        |> MapSet.union(MapSet.new(@stamped))
        |> put_field(step["id_field"])
        |> put_field(step["match_key"])
        |> put_field(step["unique_by"])
    end
  end

  defp payload_keys(m) when is_map(m), do: MapSet.new(Map.keys(m))
  defp payload_keys(_), do: MapSet.new()

  defp put_field(set, f) when is_binary(f) and f != "", do: MapSet.put(set, f)
  defp put_field(set, _), do: set

  # Derived keys carry a shape too. Iterate to a fixed point so a chain
  # resolves regardless of map order (the engine topo-sorts; we don't need to).
  defp propagate(shapes, derived) when map_size(derived) == 0, do: shapes

  defp propagate(shapes, derived) do
    Enum.reduce(1..min(map_size(derived) + 1, @max_chain), shapes, fn _, acc ->
      Enum.reduce(derived, acc, fn {name, spec}, inner ->
        Map.put(inner, name, derived_shape(spec, inner))
      end)
    end)
  end

  defp derived_shape(spec, shapes) when is_map(spec) do
    from = spec["from"]
    src = spec["source"]

    cond do
      is_map_key(@reshaped, from) ->
        MapSet.new(Map.fetch!(@reshaped, from))

      from == "array_streak" ->
        if is_binary(spec["group_key"]), do: MapSet.new(~w(key streak)), else: :scalar

      from == "array_nth" and is_binary(spec["field"]) ->
        :scalar

      from in @passthrough ->
        source_shape(src, shapes)

      from in @enrich ->
        enriched(source_shape(src, shapes), MapSet.new([spec["as"] || spec["bring"]]))

      from == "row_compute" ->
        enriched(source_shape(src, shapes), payload_keys(spec["fields"]))

      from == "array_concat" ->
        :unknown

      true ->
        :scalar
    end
  end

  defp derived_shape(_spec, _shapes), do: :unknown

  # An enrichment adds ONE field to rows whose other fields it doesn't know. If
  # the source shape is empty — the "we cannot enumerate this" value — the
  # result must stay empty, NOT become the single added field. Without this,
  # `row_compute` over an unseeded collection reports a shape of exactly
  # {"low"} and then flags every other field the template reads. (gear-locker
  # is the live case: `state` is `{}`, `gear` is collection-backed, and
  # `gear_flagged` computes one flag over it.)
  defp enriched(set, added) when is_struct(set, MapSet) do
    if MapSet.size(set) == 0 do
      set
    else
      MapSet.union(set, added |> Enum.filter(&(is_binary(&1) and &1 != "")) |> MapSet.new())
    end
  end

  defp enriched(other, _added), do: other

  defp source_shape(src, shapes) when is_binary(src), do: Map.get(shapes, src, :unknown)
  defp source_shape(_src, _shapes), do: :unknown

  # ====================================================================
  # CHECKS
  # ====================================================================

  defp derivation_errors(derived, shapes) do
    Enum.flat_map(derived, fn
      {name, spec} when is_map(spec) ->
        src_errors(name, spec, shapes) ++ lookup_errors(name, spec, shapes)

      _ ->
        []
    end)
  end

  defp src_errors(name, spec, shapes) do
    src = spec["source"]

    case checkable(src, shapes) do
      nil ->
        []

      known ->
        spec
        |> field_refs(@source_field_keys, spec["from"])
        |> Kernel.++(where_refs(spec["where"]))
        |> Enum.reject(&MapSet.member?(known, &1))
        |> Enum.map(fn field ->
          missing_field_error("derived_keys.#{name}", field, src, known)
        end)
    end
  end

  defp lookup_errors(name, spec, shapes) do
    lsrc = spec["lookup_source"]

    case checkable(lsrc, shapes) do
      nil ->
        []

      known ->
        spec
        |> field_refs(@lookup_field_keys, spec["from"])
        |> Kernel.++(where_refs(spec["lookup_where"]))
        |> Enum.reject(&MapSet.member?(known, &1))
        |> Enum.map(fn field ->
          missing_field_error("derived_keys.#{name}", field, lsrc, known)
        end)
    end
  end

  defp template_errors(ast, shapes) do
    AstWalker.reduce_nodes(ast, [], fn node, acc ->
      with template when is_map(template) <- Map.get(node, "template"),
           source when is_binary(source) <- bound_source(node),
           known when not is_nil(known) <- checkable(source, shapes) do
        iterator = iterator_of(node)

        type = Map.get(node, "type")

        ~r/\$#{Regex.escape(iterator)}\.(\w+)/u
        |> Regex.scan(Jason.encode!(template))
        |> Enum.map(fn [_, field] -> field end)
        |> Enum.uniq()
        |> Enum.reject(&MapSet.member?(known, &1))
        |> Enum.map(fn field ->
          missing_field_error(
            "the #{type} bound to \"#{source}\" reads $#{iterator}.#{field}, which",
            field,
            source,
            known,
            :template
          )
        end)
        |> Kernel.++(acc)
      else
        _ -> acc
      end
    end)
  end

  defp bound_source(node) do
    case Map.get(node, "data_source") do
      "$state." <> key -> key
      _ -> nil
    end
  end

  defp iterator_of(node) do
    case Map.get(node, "iterator") do
      it when is_binary(it) and it != "" -> it
      _ -> "item"
    end
  end

  # A shape is checkable only when it is a NON-EMPTY known field set.
  defp checkable(src, shapes) when is_binary(src) do
    case Map.get(shapes, src) do
      set when is_struct(set, MapSet) -> if MapSet.size(set) > 0, do: set, else: nil
      _ -> nil
    end
  end

  defp checkable(_src, _shapes), do: nil

  defp field_refs(spec, keys, from) do
    keys
    |> Enum.reject(&(&1 == "key" and from in @no_key_semantics))
    |> Enum.flat_map(fn k -> spec |> Map.get(k) |> List.wrap() end)
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  defp where_refs(clauses) when is_list(clauses) do
    clauses
    |> Enum.flat_map(fn
      %{"field" => f} when is_binary(f) and f != "" -> [f]
      _ -> []
    end)
    |> Enum.uniq()
  end

  defp where_refs(_), do: []

  defp missing_field_error(where, field, source, known, kind \\ :derivation)

  defp missing_field_error(where, field, source, known, :derivation) do
    "#{where} reads field \"#{field}\" from \"#{source}\", but no writer in this app " <>
      "ever puts \"#{field}\" on those rows (they carry: #{known_list(known)}). " <>
      hint(field, known) <>
      "This is the silent-zero bug: a missing numeric field reads as 0, so every stat, " <>
      "chart and leaderboard built on it renders forever at zero without any error."
  end

  defp missing_field_error(where, field, source, known, :template) do
    "#{where} no row of \"#{source}\" ever carries (they carry: #{known_list(known)}). " <>
      hint(field, known) <>
      "The binding renders as empty text, leaving a gap in the row."
  end

  # A form field's row key is its "key", NOT its bind — so the overwhelmingly
  # common cause is a bind-derived key like "draft_distance" standing in for
  # "distance". Name the culprit when we can see it.
  defp hint(field, known) do
    case Enum.find(known, fn k ->
           k != field and (String.ends_with?(k, "_" <> field) or String.ends_with?(field, "_" <> k))
         end) do
      nil ->
        "Either write the field (add it to the action's value_source/defaults, or give the " <>
          "form field a \"key\") or read a field that exists. "

      near ->
        "\"#{near}\" looks like the same value under a draft-bind name: a form field writes its " <>
          "\"key\" if it has one and OTHERWISE the last segment of its \"bind\", so " <>
          "{\"bind\":\"$local.#{near}\"} lands as \"#{near}\". Add \"key\":\"#{field}\" to that " <>
          "field (keep the bind), or read \"#{near}\" instead. "
    end
  end

  defp known_list(fields) do
    fields |> Enum.sort() |> Enum.take(24) |> Enum.map_join(", ", &"\"#{&1}\"")
  end

  # ====================================================================

  defp no_row_templates?(ast) do
    AstWalker.reduce_nodes(ast, true, fn node, acc ->
      acc and not (is_map(Map.get(node, "template")) and is_binary(Map.get(node, "data_source")))
    end)
  end

  defp flatten(action) when is_map(action) do
    nested =
      ~w(steps on_true on_false do on_fire on_fire_actions)
      |> Enum.flat_map(fn k -> action |> Map.get(k) |> List.wrap() end)
      |> Kernel.++(case action["cases"] do
        m when is_map(m) -> Map.values(m)
        _ -> []
      end)
      |> Kernel.++(List.wrap(action["default"]))
      |> Enum.filter(&is_map/1)
      |> Enum.flat_map(&flatten/1)

    if is_binary(action["type"]), do: [action | nested], else: nested
  end

  defp flatten(_), do: []

  defp map_at(ast, key) when is_map(ast), do: as_map(Map.get(ast, key))
  defp map_at(_ast, _key), do: %{}

  defp as_map(m) when is_map(m), do: m
  defp as_map(_), do: %{}
end
