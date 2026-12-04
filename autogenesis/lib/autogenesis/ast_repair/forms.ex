defmodule Autogenesis.AstRepair.Forms do
  @moduledoc """
  Form and control repairs: option-key aliases, form draft and clear binds, enriched data sources, refresh pruning, duplicate FABs, hand-built scoreboards, own-only and owner-only propagation, scheduled LLM hygiene.

  Split out of `Autogenesis.AstRepair` (CLEANUP-PLAN, section 7): the passes
  are listed and ordered in `Autogenesis.AstRepair.steps/0`.
  """

  import Autogenesis.AstRepair.Walk

  # ====================================================================
  # OPTION-KEY ALIASES — pick controls and select-type composite fields the
  # model emitted with "choices"/"items" instead of "options". The renderer's
  # static-options path reads "options"; the synonyms used to be silently
  # dropped, rendering a dropdown with a chevron and ZERO choices — a dead
  # end the user could not complete. One unambiguous rename, idempotent
  # (after the promote the synonym key is gone).
  # ====================================================================

  @option_components ~w(Select RadioGroup MultiSelect SegmentedControl SpinWheel)
  # Lowercase field "type" values inside Form/FormCard/CollectionForm/
  # CustomFields fields arrays that render as pick controls.
  @option_field_types ~w(select multiselect multi_select reference radio)

  # ====================================================================
  # FORM DRAFT BINDS — a Form/FormCard/CollectionForm/ContactCapture/
  # CustomFields field whose "bind" targets "$state.X". Form drafts belong in
  # $local (instant, per-client); a $state bind round-trips the server on
  # every keystroke, is refused for external viewers (the field reads as
  # DEAD), and leaks half-typed drafts to every other viewer. When $state.X
  # appears nowhere else in the document, the bind bought nothing — rewrite
  # it to $local.X (exactly one correct fix; idempotent — after the rewrite
  # there is no $state.X bind left to match). Any other reference (a display,
  # an action read, a derived source) means intent we can't infer: leave it
  # for RequiredPropsValidator to flag into fix_code.
  # ====================================================================

  @form_composites ~w(Form FormCard CollectionForm ContactCapture CustomFields)

  # ====================================================================
  # FORM CLEAR-BIND — a create-submit must empty the drafts its own form owns.
  #
  # A form composite declares its fields, each bound to a $local draft key. The
  # create action ("clear_bind" accepts a string OR a list) is what empties them
  # after a successful submit; without it the next entry silently inherits the
  # last one's values, which reads to the owner like the form corrupted itself.
  #
  # ONLY for the composites that do NOT clear themselves. FormCard and
  # CollectionForm already loop their fields on submit and emit an empty
  # __input_update__ for each (ast_renderer.dart, `if (resetOnSubmit)`, which
  # defaults to TRUE) — for those, a backfilled clear_bind is pure noise, and
  # worse, it would override an author who deliberately set
  # "reset_on_submit": false to keep a draft sticky. Form, ContactCapture and
  # CustomFields have no such reset: there, clear_bind is the ONLY mechanism,
  # and its absence is a real defect.
  #
  # Fully decidable: the form node LISTS its field binds, so the correct
  # clear_bind is exactly that set. Additive and idempotent — an existing
  # clear_bind is unioned with the field binds, never replaced, and a second
  # run finds nothing to add.
  #
  # Scoped to CREATE semantics only (array_push / array_add / collection_insert
  # — the three create types whose executor clauses actually READ clear_bind).
  # Deliberately NOT array_upsert / collection_upsert: those back edit-in-place
  # flows where the form is staged FROM a row and clearing on save would fight
  # the author. $state binds are never cleared, only $local drafts.
  #
  # NOT inferred from the action's value_source instead, which would also cover
  # hand-rolled input+button forms: a create action legitimately reads $local
  # keys it must NOT clear (a payment-method Select with a default, a sticky
  # category). The form's own field list is the only precise statement of "these
  # drafts belong to this submit".
  # ====================================================================

  @clear_bind_actions ~w(array_push array_add collection_insert)

  # @form_composites minus the two that reset themselves in the renderer.
  @clearable_forms ~w(Form ContactCapture CustomFields)

  # ====================================================================
  # DUPLICATE FAB — one screen, two ALWAYS-VISIBLE controls firing the same
  # action_id (or opening the same modal). Observed shape:
  #
  #   PageHeader actions: [{"action_id":"go_log","icon":"add","label":"Log Run"}]
  #   Fab:                {"action_id":"go_log","icon":"add","label":"Log Run"}
  #
  # Nothing rejects it — both nodes are individually valid and both resolve —
  # so it ships as two identical buttons stacked on one screen. The Fab is the
  # one that goes: the header/body control sits with the content it acts on and
  # scrolls in context, while the Fab floats over the list and covers its last
  # row. One job, one control.
  #
  # Narrow on purpose, three ways:
  #
  #   * TEMPLATE subtrees are skipped entirely. A repeated action_id inside a
  #     row template is the whole point of a row template.
  #   * MODAL subtrees are skipped. A button behind a modal is not persistent —
  #     it is the destination the Fab opens, not a peer of it.
  #   * The surviving peer must be UNGATED (no visible_when / show / own_only /
  #     owner_only / requires on it or any ancestor). A conditionally-visible
  #     header action cannot stand in for an always-present Fab, so in that
  #     case both stay and the duplication is left for review.
  #
  # Second pass sees one control and no-ops.
  # ====================================================================

  @fab_gates ~w(visible_when show own_only owner_only host_only requires)

  # ====================================================================
  # OWNER-ONLY VISIBILITY — the sibling of own-only propagation above. An
  # action gated `owner_only: true` (top-level or in any nested step or
  # conditional branch) can only ever succeed for the OWNER, so a pure
  # control firing it renders as a dead button for every other viewer.
  # `host_only: true` gets the same treatment against "$context.is_host", so
  # the stamped gate always matches the guard rather than being wider than it
  # ("New Spark" showing for friends who can never use it). Stamp
  # `show: "$context.is_owner"` — the renderer's existing declarative
  # gate — on such controls. Deliberately NARROW:
  #   * Button/Fab ONLY. Content-bearing nodes that fire owner writes
  #     (EditInline's save, Currently, StatusToggle) must keep RENDERING
  #     for viewers — hiding them would hide the owner's content, not a
  #     dead affordance.
  #   * an existing show/visible_when/hidden_when/visible_roles wins —
  #     the author already chose a gate;
  #   * opens_modal controls are left alone (the modal may carry viewer
  #     content even when the tap action is owner-gated).
  # put_new + skip-if-gated = idempotent.
  # ====================================================================
  @owner_gate_controls ~w(Button Fab)

  def alias_option_keys(ast), do: deep_alias_options(ast)

  defp deep_alias_options(%{} = m) do
    m =
      if option_bearing?(m) and not (is_list(m["options"]) and m["options"] != []) do
        cond do
          is_list(m["choices"]) and m["choices"] != [] ->
            m |> Map.put("options", m["choices"]) |> Map.delete("choices")

          is_list(m["items"]) and m["items"] != [] ->
            m |> Map.put("options", m["items"]) |> Map.delete("items")

          true ->
            m
        end
      else
        m
      end

    Map.new(m, fn {k, v} -> {k, deep_alias_options(v)} end)
  end

  defp deep_alias_options(l) when is_list(l), do: Enum.map(l, &deep_alias_options/1)
  defp deep_alias_options(v), do: v

  defp option_bearing?(%{"type" => t}) when is_binary(t) do
    t in @option_components or String.downcase(t) in @option_field_types
  end

  defp option_bearing?(_), do: false

  def normalize_form_draft_binds(ast) do
    json = Jason.encode!(ast)
    deep_fix_form_binds(ast, json)
  rescue
    # Encoding can only fail on a non-JSON-safe interim value; skip quietly —
    # the validator still catches the underlying field problem.
    _ -> ast
  end

  defp deep_fix_form_binds(%{"type" => t, "fields" => fields} = m, json)
       when t in @form_composites and is_list(fields) do
    fixed =
      Enum.map(fields, fn
        %{"bind" => "$state." <> key = bind} = f when is_binary(key) ->
          if sole_state_ref?(json, key, bind),
            do: Map.put(f, "bind", "$local." <> key),
            else: f

        f ->
          f
      end)

    m
    |> Map.put("fields", fixed)
    |> Map.new(fn {k, v} -> {k, if(k == "fields", do: v, else: deep_fix_form_binds(v, json))} end)
  end

  defp deep_fix_form_binds(%{} = m, json),
    do: Map.new(m, fn {k, v} -> {k, deep_fix_form_binds(v, json)} end)

  defp deep_fix_form_binds(l, json) when is_list(l),
    do: Enum.map(l, &deep_fix_form_binds(&1, json))

  defp deep_fix_form_binds(v, _json), do: v

  # True when the ONLY "$state.<key>" occurrence in the whole document is the
  # field bind itself (path-boundary guarded so "score" doesn't match
  # "score_total").
  defp sole_state_ref?(json, key, _bind) do
    ~r/\$state\.#{Regex.escape(key)}(?!\w)/
    |> Regex.scan(json)
    |> length() == 1
  end

  def form_clear_bind_repair(ast) when is_map(ast) do
    actions = Map.get(ast, "actions")

    if is_map(actions) do
      case collect_form_clears(ast, %{}) do
        wanted when map_size(wanted) == 0 ->
          ast

        wanted ->
          patched =
            Map.new(actions, fn {id, a} -> {id, apply_clear_bind(a, Map.get(wanted, id))} end)

          Map.put(ast, "actions", patched)
      end
    else
      ast
    end
  end

  def form_clear_bind_repair(ast), do: ast

  # action_id => the $local draft keys that action's form owns.
  defp collect_form_clears(node, acc) when is_map(node) do
    acc =
      with t when t in @clearable_forms <- Map.get(node, "type"),
           fields when is_list(fields) <- Map.get(node, "fields"),
           aid when is_binary(aid) and aid != "" <- form_submit_id(node) do
        binds =
          fields
          |> Enum.filter(&is_map/1)
          |> Enum.map(&Map.get(&1, "bind"))
          |> Enum.filter(&is_binary/1)
          |> Enum.map(&normalize_local_bind/1)
          |> Enum.filter(&String.starts_with?(&1, "$local."))
          |> Enum.uniq()

        if binds == [], do: acc, else: Map.update(acc, aid, binds, &Enum.uniq(&1 ++ binds))
      else
        _ -> acc
      end

    node |> Map.values() |> Enum.reduce(acc, &collect_form_clears/2)
  end

  defp collect_form_clears(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_form_clears/2)

  defp collect_form_clears(_other, acc), do: acc

  # The registry spells the submit slot differently per composite: Form uses
  # action_id, CollectionForm submit_action, FormCard any of the three.
  defp form_submit_id(node),
    do: Map.get(node, "submit") || Map.get(node, "submit_action") || Map.get(node, "action_id")

  # A bare bind means $local (the resolver's normalizeBind default).
  defp normalize_local_bind("$" <> _ = bind), do: bind
  defp normalize_local_bind(bind) when is_binary(bind), do: "$local." <> bind

  defp apply_clear_bind(action, nil), do: action

  defp apply_clear_bind(%{"type" => "sequence", "steps" => steps} = action, binds)
       when is_list(steps) do
    # Only the FIRST create step clears — a sequence that pushes twice should
    # not empty the drafts before the second push reads them.
    {steps, _done} =
      Enum.map_reduce(steps, false, fn step, done ->
        if not done and is_map(step) and Map.get(step, "type") in @clear_bind_actions do
          {merge_clear_bind(step, binds), true}
        else
          {step, done}
        end
      end)

    Map.put(action, "steps", steps)
  end

  defp apply_clear_bind(%{"type" => t} = action, binds) when t in @clear_bind_actions,
    do: merge_clear_bind(action, binds)

  defp apply_clear_bind(action, _binds), do: action

  # ====================================================================
  # CLEARS THAT RUN BEFORE A LATER STEP READS THEM — a sequence whose create
  # step empties a draft ("clear_bind") and whose later step still reads it:
  # Taco Night's "I'm bringing it" cleared $local.what_draft, then told the
  # host "$context.caller_name is bringing $local.what_draft" – read empty,
  # and it arrived as "Bo is bringing 0" (WALK-LOG journey 4). The fix is
  # mechanical: those binds leave the early step and are emptied by a
  # `clear_state` step at the END of the sequence, after every reader. A
  # bind nothing later reads keeps its clear where it was. Idempotent: after
  # the move, no step after a clear reads what it cleared.
  # ====================================================================

  def defer_clears_read_later(ast) when is_map(ast) do
    case Map.get(ast, "actions") do
      actions when is_map(actions) ->
        Map.put(ast, "actions", Map.new(actions, fn {id, a} -> {id, defer_in(a)} end))

      _ ->
        ast
    end
  end

  def defer_clears_read_later(ast), do: ast

  defp defer_in(%{"type" => "sequence", "steps" => steps} = action) when is_list(steps) do
    steps = Enum.map(steps, &defer_in/1)

    {kept, deferred} =
      steps
      |> Enum.with_index()
      |> Enum.map_reduce([], fn {step, i}, acc ->
        binds = if is_map(step), do: step |> Map.get("clear_bind") |> List.wrap() |> Enum.filter(&is_binary/1), else: []

        case binds do
          [] ->
            {step, acc}

          _ ->
            later = steps |> Enum.drop(i + 1) |> Jason.encode!()
            {read, unread} = Enum.split_with(binds, &reads_bind?(later, &1))

            step =
              case {read, unread} do
                {[], _} -> step
                {_, []} -> Map.delete(step, "clear_bind")
                {_, [one]} -> Map.put(step, "clear_bind", one)
                {_, many} -> Map.put(step, "clear_bind", many)
              end

            {step, acc ++ read}
        end
      end)

    case Enum.uniq(deferred) do
      [] -> Map.put(action, "steps", kept)
      binds -> Map.put(action, "steps", kept ++ Enum.map(binds, &%{"type" => "clear_state", "target" => &1}))
    end
  end

  defp defer_in(action), do: action

  defp reads_bind?(json, bind), do: Regex.match?(~r/#{Regex.escape(bind)}(?![A-Za-z0-9_])/, json)

  defp merge_clear_bind(action, binds) do
    existing = action |> Map.get("clear_bind") |> List.wrap() |> Enum.filter(&is_binary/1)
    merged = Enum.uniq(existing ++ binds)

    cond do
      merged == existing -> action
      length(merged) == 1 -> Map.put(action, "clear_bind", hd(merged))
      true -> Map.put(action, "clear_bind", merged)
    end
  end

  # ====================================================================
  # ENRICHED DATA-SOURCE REBINDING — the four row-ENRICHING derivations
  # (array_map_field / array_annotate_exists / array_compute_field /
  # array_lookup_field) each return their source's rows unchanged plus ONE
  # added field, so a chain of them is row-identical end to end. The model
  # regularly binds a list to an INTERMEDIATE link while the row template
  # reads a field only a LATER link adds ($item.status_tone on a list bound
  # to "roster" when "roster_tone" enriches roster): rows render, the field
  # silently resolves empty. Rebinding data_source to the chain's end is
  # mechanical and semantics-preserving (same rows, superset of fields).
  # Only fires when the node really references a downstream-added field, and
  # only follows UNAMBIGUOUS links (exactly one enrichment per source) —
  # fan-out would need intent, so it stays with fix_code.
  # ====================================================================

  def rebind_enriched_data_sources(ast) when is_map(ast) do
    derived = Map.get(ast, "derived_keys")

    if is_map(derived) and map_size(derived) > 0 do
      by_src =
        derived
        |> Enum.flat_map(fn {k, spec} ->
          with true <- is_map(spec),
               true <-
                 Map.get(spec, "from") in
                   ~w(array_map_field array_annotate_exists array_compute_field array_lookup_field),
               src when is_binary(src) <- Map.get(spec, "source"),
               add when is_binary(add) and add != "" <- enrichment_field(spec) do
            [{src, {k, add}}]
          else
            _ -> []
          end
        end)
        |> Enum.group_by(fn {src, _} -> src end, fn {_, kv} -> kv end)

      Autogenesis.AstWalker.map_ast(ast, fn node ->
        with ds when is_binary(ds) <- Map.get(node, "data_source"),
             "$state." <> key <- ds,
             {final, gained} when final != key <-
               follow_enrichment(key, by_src, MapSet.new([key]), []),
             node_json = Jason.encode!(Map.delete(node, "data_source")),
             true <- Enum.any?(gained, &String.contains?(node_json, "$item." <> &1)) do
          Map.put(node, "data_source", "$state." <> final)
        else
          _ -> node
        end
      end)
    else
      ast
    end
  end

  def rebind_enriched_data_sources(ast), do: ast

  defp enrichment_field(%{"from" => "array_compute_field"} = s), do: Map.get(s, "target_field")
  defp enrichment_field(s), do: Map.get(s, "as") || Map.get(s, "bring")

  # Follow single-successor enrichment links to the chain's end, collecting
  # the fields gained along the way. A cycle or fan-out stops the walk.
  defp follow_enrichment(key, by_src, seen, gained) do
    case Map.get(by_src, key) do
      [{next, add}] ->
        if MapSet.member?(seen, next),
          do: {key, gained},
          else: follow_enrichment(next, by_src, MapSet.put(seen, next), [add | gained])

      _ ->
        {key, gained}
    end
  end

  # ====================================================================
  # REDUNDANT REFRESH PRUNING — topic data is LIVE (the platform polls and
  # pushes updates), so a manual "Refresh" Button/Fab firing a fetch_data
  # that (a) already runs in on_mount and (b) has NO $local/$action_payload
  # params (nothing user-driven to re-resolve) is pure noise. Param-driven
  # fetch buttons (search a city, pick a symbol) are kept.
  # ====================================================================

  def prune_redundant_refresh(ast) when is_map(ast) do
    actions =
      case Map.get(ast, "actions") do
        a when is_map(a) -> a
        _ -> %{}
      end

    # Every (topic, target) already loaded at mount — anything refetching one
    # of these with static params is re-requesting data the platform keeps
    # live on its own.
    mounted =
      ast
      |> Map.get("on_mount")
      |> List.wrap()
      |> Enum.map(&Map.get(actions, &1))
      |> Enum.filter(&match?(%{"type" => "fetch_data"}, &1))
      |> MapSet.new(fn a -> {a["topic"], a["target"]} end)

    # Redundant = a static-params fetch of a mounted (topic, target) — or a
    # SEQUENCE made entirely of such fetches (the model's favorite way to
    # rebuild a "Refresh All" button once the direct form is pruned).
    redundant =
      for {id, a} <- actions,
          redundant_refresh_action?(a, mounted),
          into: MapSet.new(),
          do: id

    if MapSet.size(redundant) == 0 do
      ast
    else
      prune_ui_nodes(ast, fn node ->
        Map.get(node, "type") in ["Button", "Fab"] and
          is_binary(node["action_id"]) and
          MapSet.member?(redundant, node["action_id"]) and
          not is_binary(node["opens_modal"])
      end)
    end
  end

  def prune_redundant_refresh(ast), do: ast

  def drop_duplicate_fab(ast) when is_map(ast) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(ast, "screens", Map.new(screens, fn {k, root} -> {k, dedupe_fab(root)} end))

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", dedupe_fab(ui))
          _ -> ast
        end
    end
  end

  def drop_duplicate_fab(ast), do: ast

  defp dedupe_fab(root) when is_map(root) do
    peers = persistent_action_keys(root, false, MapSet.new())
    {tree, _seen} = drop_fabs(root, peers, MapSet.new())
    tree
  end

  defp dedupe_fab(root), do: root

  # Every action key reachable without opening a modal or entering a row
  # template, from a node no ancestor has gated. Fabs are excluded — they are
  # the candidates, not the peers.
  defp persistent_action_keys(%{"type" => "Fab"}, _gated, acc), do: acc
  defp persistent_action_keys(%{"type" => "Modal"}, _gated, acc), do: acc

  # A Match renders exactly ONE branch, so nothing inside it is unconditionally
  # present — it is a gate wearing different clothes. It also holds the same
  # subtree more than once by design (TernaryMatchRepair installs the false case
  # as `default` so a null flag still renders), and counting those repeats as
  # duplicate controls would delete a branch the author needs.
  defp persistent_action_keys(%{"type" => "Match"}, _gated, acc), do: acc

  defp persistent_action_keys(%{} = node, gated, acc) do
    gated? = gated or Enum.any?(@fab_gates, &Map.has_key?(node, &1))

    acc = if gated?, do: acc, else: MapSet.union(acc, action_keys(node))

    node
    |> Map.drop(["template", "row_template", "item_template"])
    |> Enum.reduce(acc, fn {_k, v}, a -> persistent_action_keys(v, gated?, a) end)
  end

  defp persistent_action_keys(list, gated, acc) when is_list(list),
    do: Enum.reduce(list, acc, &persistent_action_keys(&1, gated, &2))

  defp persistent_action_keys(_other, _gated, acc), do: acc

  # A control is identified by what it DOES, not what it is: firing go_log and
  # opening #add_modal are different keys, so a Fab only ever displaces a peer
  # that does the same thing.
  defp action_keys(%{} = node) do
    [{:action, node["action_id"]}, {:modal, node["opens_modal"]}]
    |> Enum.filter(fn {_kind, v} -> is_binary(v) and v != "" end)
    |> MapSet.new()
  end

  # Drops a Fab whose key a persistent peer already covers, and any LATER Fab
  # repeating a key an earlier surviving Fab already has (two Fabs on one
  # screen are the same defect without a header involved). `seen` threads left
  # to right so the first one always wins.
  # Mutually-exclusive branches: the `seen` set must not thread across them, or
  # the false case would "already have" whatever the true case declared.
  defp drop_fabs(%{"type" => "Match"} = node, _peers, seen), do: {node, seen}

  defp drop_fabs(%{} = node, peers, seen) do
    {pairs, seen} =
      Enum.reduce(node, {[], seen}, fn {k, v}, {acc, s} ->
        # A Fab held as a bare map value (some roots carry "fab": {…}) drops by
        # removing the key; a Fab in a list drops in the list clause below.
        case fab_verdict(v, peers, s) do
          {:drop, s2} ->
            {acc, s2}

          {:keep, s2} ->
            {v2, s3} = drop_fabs(v, peers, s2)
            {[{k, v2} | acc], s3}
        end
      end)

    {Map.new(pairs), seen}
  end

  defp drop_fabs(list, peers, seen) when is_list(list) do
    {kept, seen} =
      Enum.reduce(list, {[], seen}, fn item, {acc, s} ->
        case fab_verdict(item, peers, s) do
          {:drop, s2} ->
            {acc, s2}

          {:keep, s2} ->
            {item2, s3} = drop_fabs(item, peers, s2)
            {[item2 | acc], s3}
        end
      end)

    {Enum.reverse(kept), seen}
  end

  defp drop_fabs(other, _peers, seen), do: {other, seen}

  defp fab_verdict(%{"type" => "Fab"} = fab, peers, seen) do
    keys = action_keys(fab)

    cond do
      MapSet.size(keys) == 0 -> {:keep, seen}
      not MapSet.disjoint?(keys, peers) -> {:drop, seen}
      not MapSet.disjoint?(keys, seen) -> {:drop, seen}
      true -> {:keep, MapSet.union(seen, keys)}
    end
  end

  defp fab_verdict(_node, _peers, seen), do: {:keep, seen}

  defp redundant_refresh_action?(%{"type" => "fetch_data"} = a, mounted) do
    not dynamic_params?(a["params"]) and
      MapSet.member?(mounted, {a["topic"], a["target"]})
  end

  defp redundant_refresh_action?(%{"type" => "sequence", "steps" => steps}, mounted)
       when is_list(steps) and steps != [] do
    Enum.all?(steps, &redundant_refresh_action?(&1, mounted))
  end

  defp redundant_refresh_action?(_a, _mounted), do: false

  defp dynamic_params?(params) do
    case Jason.encode(params || %{}) do
      {:ok, json} -> String.contains?(json, "$local") or String.contains?(json, "$action_payload")
      _ -> true
    end
  end

  # ====================================================================
  # HAND-BUILT SCORE ROWS → Scoreboard. A List whose row template binds BOTH
  # home_team and away_team is reinventing the Scoreboard component (crammed
  # "A @ 98 - B @ 102" strings instead of logos/scores/live status). The
  # sports game shape is closed, so the swap is unambiguous: same
  # data_source, same empty state, row tap preserved.
  # ====================================================================

  def swap_handbuilt_scoreboards(ast) when is_map(ast) do
    repair_ui_roots(ast, fn
      %{"type" => "List", "template" => template, "data_source" => ds} = node
      when is_map(template) ->
        case Jason.encode(template) do
          {:ok, json} ->
            if String.contains?(json, ".home_team") and String.contains?(json, ".away_team") do
              %{"type" => "Scoreboard", "data_source" => ds}
              |> maybe_put("empty", node["empty"])
              |> maybe_put("action_id", template["action_id"] || node["action_id"])
              |> maybe_put("nid", node["nid"])
            else
              node
            end

          _ ->
            node
        end

      node ->
        node
    end)
  end

  def swap_handbuilt_scoreboards(ast), do: ast

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # Drop matching nodes from any children list under the UI roots.
  defp prune_ui_nodes(ast, pred) do
    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Map.put(ast, "screens", drop_matching(screens, pred))

      _ ->
        case Map.get(ast, "ui") do
          ui when is_map(ui) -> Map.put(ast, "ui", drop_matching(ui, pred))
          _ -> ast
        end
    end
  end

  defp drop_matching(v, pred) when is_list(v) do
    v
    |> Enum.reject(fn item -> is_map(item) and pred.(item) end)
    |> Enum.map(&drop_matching(&1, pred))
  end

  defp drop_matching(v, pred) when is_map(v),
    do: Map.new(v, fn {k, val} -> {k, drop_matching(val, pred)} end)

  defp drop_matching(v, _pred), do: v

  # ====================================================================
  # OWN-ONLY PROPAGATION — a server-guarded write (own_only: true on a
  # collection_delete/update/set_field or an array_remove/array_update,
  # directly or inside a sequence) implies the CONTROL that fires it should
  # hide for non-authors too. The model reliably guards the action but often
  # forgets the button; this makes the pair mechanical. put_new: an explicit
  # own_only on the control wins.
  #
  # own_field TRAVELS WITH IT. The renderer decides whose row this is by
  # reading one field, and with no declaration it reads "created_by" — right
  # for a collection row, wrong for a $state array whose author sits in
  # "member" / "logged_by" / "user_id". Propagating the guard without the field
  # it names would hide the control from the very person allowed to use it,
  # which is worse than not propagating at all: the server would permit an act
  # no button offers. One field name, carried to both readers.
  # ====================================================================

  def propagate_own_only(ast) when is_map(ast) do
    guarded =
      case Map.get(ast, "actions") do
        actions when is_map(actions) ->
          for {id, a} <- actions, g = own_only_field(a, open_to_everyone?(a)), into: %{}, do: {id, g}

        _ ->
          %{}
      end

    if map_size(guarded) == 0 do
      ast
    else
      repair_ui_roots(ast, fn node ->
        with id when is_binary(id) <- node["action_id"],
             {field, why} <- Map.get(guarded, id),
             true <- why == :authored or row_control?(node) do
          node
          |> Map.put_new("own_only", true)
          |> then(fn n ->
            if field == "created_by", do: n, else: Map.put_new(n, "own_field", field)
          end)
        else
          _ -> node
        end
      end)
    end
  end

  def propagate_own_only(ast), do: ast

  defp open_to_everyone?(%{"open_to" => "everyone"}), do: true
  defp open_to_everyone?(_), do: false

  # A control fired FOR one row of a list: its payload is the row's own id
  # ("$p.id"). The renderer can only tell whose row it is from the row it
  # stands in, so the guest default is carried only there – a "Remove" on a
  # detail screen keeps showing, and the executor still holds it to the
  # guest's own row.
  defp row_control?(%{"action_payload" => p}) when is_binary(p) do
    case Regex.run(~r/^\$([a-z_][a-z0-9_]*)\.id$/, p) do
      [_, scope] -> scope not in ~w(local state context action_payload event)
      _ -> false
    end
  end

  defp row_control?(_), do: false

  # `{owner_field, why}` for a guarded action, nil when the action is not
  # guarded at all. The field is a STRING so the caller can carry it to the
  # control; "created_by" is the default the renderer already assumes.
  # A WRITE THAT ALREADY NAMES THE CALLER (MANUAL-LIFECYCLE-AUDIT F100,
  # Journey 75). A kit line's "Never mind" deletes the restock pledge
  # matched on {item_id, user_id: $context.caller_id}: it can only ever touch
  # the caller's own row, whoever owns the kit line it stands in. Gating the
  # control on that line's author hid the release from the person who made
  # the pledge. Such a write needs no control gate; the server's guard stays.
  defp own_only_field(%{"own_only" => true} = action, _open?) when is_map(action) do
    if caller_pinned?(action), do: nil, else: own_only_field_of(action)
  end

  # THE GUEST DEFAULT, read the same way the executor reads it
  # (`ActionExecutor.Dates.own_guard/2`): a row op any guest may fire
  # (`open_to: everyone`, on the action or the sequence around it), matching
  # ONE row, is held to the guest's own rows whether or not it says own_only.
  # Its control has to say so too. Walk, Journey 34 (Oct 3 2026): every line
  # of a trip's packing list showed Remove to every friend, and the one who
  # tapped a host's line was refused only after the confirm.
  defp own_only_field(%{"type" => type} = action, true) when is_binary(type) and type != "sequence" do
    cond do
      type not in Autogenesis.ActionExecutor.Dates.guest_row_ops() -> nil
      match?(%{"match" => m} when is_map(m) and map_size(m) > 1, action) -> nil
      true -> {"created_by", :guest_default}
    end
  end

  defp own_only_field(%{"steps" => steps}, open?) when is_list(steps),
    do: Enum.find_value(steps, &own_only_field(&1, open?))

  defp own_only_field(_, _), do: nil

  # The row AND the caller: {item_id: the row's id, user_id: the caller}. A
  # match on the caller alone stays gated – shown on every row it would act
  # on the caller's own row from somebody else's line.
  defp caller_pinned?(%{"match" => %{} = m}),
    do: map_size(m) > 1 and "$context.caller_id" in Map.values(m)

  defp caller_pinned?(_), do: false

  defp own_only_field_of(action) do
    case Map.get(action, "own_field") do
      f when is_binary(f) and f != "" -> {f, :authored}
      _ -> {"created_by", :authored}
    end
  end


  # ====================================================================
  # SCHEDULED LLM HYGIENE — "automatic daily X" pages. Two mechanical fixes
  # with exactly one correct answer each:
  #
  #   1. PLACEHOLDER OVERWRITE: inside any action, a literal update_state
  #      onto key K that PRECEDES an llm_prompt targeting K ("Generating…")
  #      is dropped — the runtime's automatic "$state.<K>_pending" flag owns
  #      loading UI, and the placeholder wipes the last SAVED result every
  #      time the action re-runs (the "page always says Generating fuel…"
  #      bug).
  #   2. MOUNT/SCHEDULE DEDUPE: an llm_prompt-bearing action that is in
  #      scheduled_actions is removed from on_mount. The schedule fires
  #      within minutes of publish (nil last_run_at is immediately due) and
  #      on its cadence after; the durable saved result should greet every
  #      open instead of being regenerated (tokens) and blanked (UX) per
  #      visit.
  # ====================================================================
  def modernize_llm_schedules(ast) when is_map(ast) do
    actions =
      case Map.get(ast, "actions") do
        m when is_map(m) -> m
        _ -> %{}
      end

    if actions == %{} do
      ast
    else
      cleaned = Map.new(actions, fn {id, a} -> {id, drop_llm_placeholders(a)} end)

      scheduled_ids =
        ast
        |> Map.get("scheduled_actions")
        |> List.wrap()
        |> Enum.map(fn
          %{"action_id" => id} when is_binary(id) -> id
          _ -> nil
        end)
        |> Enum.reject(&is_nil/1)
        |> MapSet.new()

      mount = ast |> Map.get("on_mount") |> List.wrap()

      new_mount =
        Enum.reject(mount, fn id ->
          is_binary(id) and MapSet.member?(scheduled_ids, id) and
            llm_action?(Map.get(cleaned, id))
        end)

      ast
      |> Map.put("actions", cleaned)
      |> then(fn a ->
        if mount == new_mount, do: a, else: Map.put(a, "on_mount", new_mount)
      end)
    end
  end

  def modernize_llm_schedules(ast), do: ast

  # Drop literal placeholder update_state steps that precede an llm_prompt
  # onto the same target, recursing through sequence/conditional shapes.
  defp drop_llm_placeholders(%{"type" => "sequence", "steps" => steps} = a)
       when is_list(steps) do
    llm_targets =
      for %{"type" => "llm_prompt", "target" => t} <- steps, is_binary(t), into: MapSet.new(), do: t

    steps =
      if MapSet.size(llm_targets) == 0 do
        steps
      else
        Enum.reject(steps, fn
          %{"type" => "update_state", "target" => t} = step ->
            MapSet.member?(llm_targets, t) and literal_value?(step)

          _ ->
            false
        end)
      end

    Map.put(a, "steps", Enum.map(steps, &drop_llm_placeholders/1))
  end

  defp drop_llm_placeholders(%{"type" => "conditional"} = a) do
    a
    |> update_present("on_true", fn v -> v |> List.wrap() |> Enum.map(&drop_llm_placeholders/1) end)
    |> update_present("on_false", fn v -> v |> List.wrap() |> Enum.map(&drop_llm_placeholders/1) end)
  end

  defp drop_llm_placeholders(a), do: a

  # A literal write: value/value_source with NO runtime reference — pure
  # placeholder copy, safe to drop in favor of the _pending flag.
  defp literal_value?(step) do
    v = Map.get(step, "value_source", Map.get(step, "value"))

    case Jason.encode(v) do
      {:ok, json} -> not String.contains?(json, "$")
      _ -> false
    end
  end

  defp llm_action?(%{"type" => "llm_prompt"}), do: true

  defp llm_action?(%{} = a) do
    (List.wrap(a["steps"]) ++ List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]))
    |> Enum.any?(&llm_action?/1)
  end

  defp llm_action?(_), do: false

  def propagate_owner_only_visibility(ast) when is_map(ast) do
    {owner_gated, host_gated} =
      case Map.get(ast, "actions") do
        actions when is_map(actions) ->
          {for({id, a} <- actions, owner_only_action?(a), into: MapSet.new(), do: id),
           for({id, a} <- actions, host_only_action?(a), into: MapSet.new(), do: id)}

        _ ->
          {MapSet.new(), MapSet.new()}
      end

    if MapSet.size(owner_gated) + MapSet.size(host_gated) == 0 do
      ast
    else
      repair_ui_roots(ast, fn node ->
        with type when type in @owner_gate_controls <- node["type"],
             id when is_binary(id) <- node["action_id"],
             gate when is_binary(gate) <- gate_for(id, owner_gated, host_gated),
             false <- visibility_gated_already?(node) do
          Map.put(node, "show", gate)
        else
          _ -> node
        end
      end)
    end
  end

  # owner wins when an action somehow carries both: the gate must never be
  # wider than the guard.
  defp gate_for(id, owner_gated, host_gated) do
    cond do
      MapSet.member?(owner_gated, id) -> "$context.is_owner"
      MapSet.member?(host_gated, id) -> "$context.is_host"
      true -> nil
    end
  end

  def propagate_owner_only_visibility(ast), do: ast

  defp visibility_gated_already?(node) do
    Map.has_key?(node, "show") or Map.has_key?(node, "visible_when") or
      Map.has_key?(node, "hidden_when") or Map.has_key?(node, "visible_roles") or
      is_binary(node["opens_modal"])
  end

  defp owner_only_action?(%{"owner_only" => true}), do: true

  defp owner_only_action?(%{} = a) do
    (List.wrap(a["steps"]) ++ List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]))
    |> Enum.any?(&owner_only_action?/1)
  end

  defp owner_only_action?(_), do: false

  # Its host sibling, kept SEPARATE rather than folded into the predicate
  # above: this drives which gate gets stamped on the control, and stamping
  # "$context.is_owner" on a host_only action would hide the button from the
  # co-hosts the guard exists to admit — the same view/enforcement split, one
  # step further in.
  defp host_only_action?(%{"host_only" => true}), do: true

  defp host_only_action?(%{} = a) do
    (List.wrap(a["steps"]) ++ List.wrap(a["on_true"]) ++ List.wrap(a["on_false"]))
    |> Enum.any?(&host_only_action?/1)
  end

  defp host_only_action?(_), do: false

  # READS ARE NOT GATED ACTIONS: `owner_only` on a collection_query/fetch_data
  # is always wrong. It goes unnoticed at first (on_mount runs server-initiated,
  # skipping authorization) — but a VISITOR's pull-to-refresh re-dispatches
  # on_mount through the authorized path, the read gets rejected, and their
  # lists silently stop refreshing. Exactly one correct fix: strip the flag.
  def strip_owner_only_reads(ast) do
    case Map.get(ast, "actions") do
      actions when is_map(actions) ->
        Map.put(
          ast,
          "actions",
          Map.new(actions, fn
            {id, %{"type" => t} = a} when t in ["collection_query", "fetch_data"] ->
              {id, Map.drop(a, ["owner_only", "host_only"])}

            other ->
              other
          end)
        )

      _ ->
        ast
    end
  end
end
