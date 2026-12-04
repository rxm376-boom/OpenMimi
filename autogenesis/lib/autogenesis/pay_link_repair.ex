defmodule Autogenesis.PayLinkRepair do
  @moduledoc """
  Rewrite the hand-pasted payment-link ANTI-PATTERN into a PayButton.

  WHY THIS EXISTS. The catalog used to instruct, in the PAYMENT LINKS section,
  exactly the shape `ProfilePrimitiveValidator` rejects: declare `pay_link: ""`
  in state, give the owner an EditInline to paste a URL into, wire it to an
  `owner_only` `update_state`, and gate a Button on it. That validator has NO
  repair and is folded into the hard `state_binding` slot, so every "take
  payment / sell / $5 each" prompt walked the same path — generate, reject,
  three `fix_code` passes against a prompt that kept re-teaching the bad shape,
  then the "that's a complex idea" fallback card. The doctrine is fixed, but
  two populations still emit it: models working from a cached catalog, and
  every existing build that gets evolved.

  ## What replaces it

  `PayButton` takes NO action. It resolves its own URL from `link` (defaulting
  to `$state.payment_link`), falls back to the owner's platform profile handle
  when that is empty, and renders a set-up card to the owner / nothing to
  customers when neither exists. So the Button+`open_url` pair has no residue
  worth keeping: with the Button converted, the `open_url` action has no caller
  left and would be an orphan.

  ## What this deliberately does NOT touch

  1. A BARE `payment_link` state key is not the anti-pattern — it is PayButton's
     own default target, written by the renderer's `_paySetupCard` through
     `__owner_field_update__`. `ProfilePrimitiveValidator` flags an INPUT bound
     to such a key or a WRITE action targeting it, never the declaration alone,
     and this repair triggers on exactly the same evidence. A key that only
     appears as some PayButton's `link` is protected outright.

  2. An action that merely CONTAINS a pay step among others. Deleting the whole
     action would take the `collection_insert` recording the order with it —
     losing durable customer data to fix a presentation problem. Those actions
     keep their identity and lose only the offending step; the button that
     fires them is left alone, because the rest of what it does is still
     wanted. Only a PURE pay action (a single `open_url`, or a single write to
     the link key) is removed outright, and only then is its button rewritten.

  IDEMPOTENT: keyed off evidence that disappears with the first pass.

  MUST RUN BEFORE `state_binding_repair`. Removing a state key leaves any
  surviving `$state.pay_link` reference as an unknown root, and
  `StateBindingValidator.repair/1` would helpfully put the key BACK. Hence
  `scrub_residual/2`: after the rewrite, no reference may remain.
  """

  require Logger

  # Mirror of ProfilePrimitiveValidator's @generic_pay_pattern — that module
  # names the offence, this one names the fix, and they must agree on what
  # counts. "payments" (a records list) does not match: the suffix must be
  # link/url.
  @generic_pay_pattern ~r/^(?:my_|owner_)?(?:payment|pay|payout)_?(?:link|url)$/

  @write_types ~w(update_state set_local_fields set_local)
  @input_types ~w(TextInput TextArea SearchInput EditInline)
  @gate_props ~w(show visible_when hidden_when disabled_when)

  # Slots that hold nested ACTION steps (mirrors ActionShapeValidator's
  # recursion set). A pay step hiding in one of these is pruned in place.
  @step_list_slots ~w(steps on_true on_false on_fire do)

  def repair(ast) when is_map(ast) do
    keys = trigger_keys(ast)

    if keys == [] do
      ast
    else
      actions = Map.get(ast, "actions", %{})
      pure_open = pure_action_ids(actions, keys, :open_url)
      pure_save = pure_action_ids(actions, keys, :save)

      Logger.info(
        "[ast_repair] pay_link_repair rewriting #{inspect(keys)} — " <>
          "#{length(pure_open)} pay button(s) → PayButton, " <>
          "#{length(pure_save)} save action(s) removed"
      )

      ast
      |> drop_state_keys(keys)
      |> drop_actions(pure_open ++ pure_save)
      |> prune_nested_steps(keys)
      |> map_roots(&rewrite_node(&1, keys, pure_open, pure_save))
      |> scrub_residual(keys)
    end
  rescue
    # A repair must never be the reason a build dies. Shipping the original
    # tree costs one validator error; raising costs the whole build.
    e ->
      Logger.error("[ast_repair] pay_link_repair failed: #{inspect(e)}")
      ast
  end

  def repair(other), do: other

  # ==================================================================
  # DISCOVERY — the same evidence ProfilePrimitiveValidator requires
  # ==================================================================

  # A key qualifies only when the app is COLLECTING it: an input bound to it,
  # or an action writing to it. A declaration on its own is PayButton's own
  # owner-editable slot and must survive.
  defp trigger_keys(ast) do
    collected = Enum.uniq(written_keys(Map.get(ast, "actions", %{})) ++ bound_keys(ast))

    case protected_keys(ast) do
      [] ->
        collected

      protected ->
        # A key some PayButton points at is that button's link source. Even if
        # the app also (wrongly) offers an input for it, deleting the key would
        # break a working PayButton — leave the whole cluster to fix_code,
        # which can see the intent.
        keep = collected -- protected

        if keep != collected do
          Logger.info(
            "[ast_repair] pay_link_repair skipping #{inspect(collected -- keep)} — " <>
              "referenced by a PayButton \"link\""
          )
        end

        keep
    end
  end

  # Write targets, at any depth (a save step nested in a sequence still counts
  # as evidence that the app collects the link).
  defp written_keys(%{"type" => t, "target" => target} = node)
       when t in @write_types and is_binary(target) do
    leaf = leaf_of(target)
    rest = node |> Map.values() |> Enum.flat_map(&written_keys/1)
    if pay_link_leaf?(leaf), do: [leaf | rest], else: rest
  end

  defp written_keys(node) when is_map(node),
    do: node |> Map.values() |> Enum.flat_map(&written_keys/1)

  defp written_keys(list) when is_list(list), do: Enum.flat_map(list, &written_keys/1)
  defp written_keys(_), do: []

  # Input binds, anywhere in any screen.
  defp bound_keys(ast), do: collect_nodes(ast, &bound_key/1)

  defp bound_key(%{"type" => t} = node) when t in @input_types do
    [node["bind"], node["value"]]
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&leaf_of/1)
    |> Enum.filter(&pay_link_leaf?/1)
  end

  defp bound_key(_), do: []

  # Keys any PayButton names as its link — never removable.
  defp protected_keys(ast), do: ast |> collect_nodes(&pay_button_key/1) |> Enum.uniq()

  defp pay_button_key(%{"type" => "PayButton", "link" => link}) when is_binary(link) do
    leaf = leaf_of(link)
    if pay_link_leaf?(leaf), do: [leaf], else: []
  end

  defp pay_button_key(_), do: []

  defp collect_nodes(node, fun) when is_map(node),
    do: fun.(node) ++ (node |> Map.values() |> Enum.flat_map(&collect_nodes(&1, fun)))

  defp collect_nodes(list, fun) when is_list(list),
    do: Enum.flat_map(list, &collect_nodes(&1, fun))

  defp collect_nodes(_other, _fun), do: []

  defp pay_link_leaf?(s) when is_binary(s),
    do: Regex.match?(@generic_pay_pattern, s |> leaf_of() |> String.downcase())

  defp pay_link_leaf?(_), do: false

  defp leaf_of(s) when is_binary(s), do: s |> String.split(".") |> List.last()
  defp leaf_of(other), do: other

  defp references_key?(v, keys) when is_binary(v) do
    leaf = leaf_of(v)
    Enum.any?(keys, fn k -> leaf == k or Regex.match?(key_re(k), v) end)
  end

  defp references_key?(_v, _keys), do: false

  # "$state.pay_link" must NOT match inside "$state.pay_link_history": a plain
  # String.contains?/2 is a prefix test, and the trailing-boundary assertion is
  # what stops this repair eating an unrelated key that merely starts the same
  # way.
  defp key_re(k), do: ~r/\$(?:state|local)\.#{Regex.escape(k)}(?![A-Za-z0-9_])/

  # ==================================================================
  # ACTIONS — delete only what is PURELY the anti-pattern
  # ==================================================================

  # A top-level action that IS the pay step and nothing else. Anything wrapping
  # it (a sequence that also records an order, a conditional) is pruned in
  # place instead — see prune_nested_steps/2.
  defp pure_action_ids(actions, keys, kind) when is_map(actions) do
    actions
    |> Enum.filter(fn {_id, a} -> pay_step?(a, keys, kind) end)
    |> Enum.map(fn {id, _a} -> id end)
  end

  defp pure_action_ids(_actions, _keys, _kind), do: []

  # Is THIS map (not its descendants) a pay step of the given kind?
  defp pay_step?(%{"type" => "open_url"} = a, keys, :open_url) do
    Enum.any?(["url", "action_payload", "payload", "value_source"], fn p ->
      references_key?(Map.get(a, p), keys)
    end)
  end

  defp pay_step?(%{"type" => t} = a, keys, :save) when t in @write_types,
    do: references_key?(Map.get(a, "target"), keys)

  defp pay_step?(_a, _keys, _kind), do: false

  defp pay_step_any?(a, keys), do: pay_step?(a, keys, :open_url) or pay_step?(a, keys, :save)

  # Remove pay steps that live INSIDE a surviving action, leaving every sibling
  # step — and the action's identity, and the button that fires it — intact.
  # This is the case that makes wholesale deletion unsafe: the same sequence
  # that opens the payment link usually also inserts the order.
  defp prune_nested_steps(ast, keys) do
    case Map.get(ast, "actions") do
      actions when is_map(actions) ->
        Map.put(ast, "actions", Map.new(actions, fn {id, a} -> {id, prune_steps(a, keys, id)} end))

      _ ->
        ast
    end
  end

  defp prune_steps(action, keys, id) when is_map(action) do
    Enum.reduce(@step_list_slots, action, fn slot, acc ->
      case Map.get(acc, slot) do
        steps when is_list(steps) ->
          kept = Enum.reject(steps, &pay_step_any?(&1, keys))

          if length(kept) != length(steps) do
            Logger.info(
              "[ast_repair] pay_link_repair pruned #{length(steps) - length(kept)} pay step(s) " <>
                "from action \"#{id}\" (#{slot}) — the action's other steps are kept"
            )
          end

          Map.put(acc, slot, Enum.map(kept, &prune_steps(&1, keys, id)))

        step when is_map(step) ->
          Map.put(acc, slot, prune_steps(step, keys, id))

        _ ->
          acc
      end
    end)
    |> prune_case_branches(keys, id)
  end

  defp prune_steps(other, _keys, _id), do: other

  # `dispatch` branches are a map of name => action, not a list.
  defp prune_case_branches(action, keys, id) do
    case Map.get(action, "cases") do
      cases when is_map(cases) ->
        Map.put(
          action,
          "cases",
          cases
          |> Enum.reject(fn {_k, v} -> pay_step_any?(v, keys) end)
          |> Map.new(fn {k, v} -> {k, prune_steps(v, keys, id)} end)
        )

      _ ->
        action
    end
  end

  defp drop_state_keys(ast, keys) do
    Enum.reduce(["state", "local"], ast, fn slot, acc ->
      case Map.get(acc, slot) do
        m when is_map(m) -> Map.put(acc, slot, Map.drop(m, keys))
        _ -> acc
      end
    end)
  end

  defp drop_actions(ast, ids) do
    case Map.get(ast, "actions") do
      m when is_map(m) -> Map.put(ast, "actions", Map.drop(m, ids))
      _ -> ast
    end
  end

  # ==================================================================
  # UI
  # ==================================================================

  # Per-node decision. Returns `:drop` or a rewritten node. Only nodes wired to
  # an action that was removed OUTRIGHT are rewritten — a button firing a
  # merely-pruned action still has work to do and is left alone.
  defp rewrite_node(node, keys, pure_open, pure_save) when is_map(node) do
    cond do
      # The paste-your-link input, and the owner-only save button beside it.
      node["type"] in @input_types and
          (references_key?(node["bind"], keys) or references_key?(node["value"], keys)) ->
        :drop

      is_binary(node["action_id"]) and node["action_id"] in pure_save ->
        :drop

      # The pay affordance → PayButton, which needs no action at all.
      is_binary(node["action_id"]) and node["action_id"] in pure_open ->
        pay_button(node)

      # "Pay at pickup / in person" copy, shown only while the link is EMPTY.
      # PayButton owns that state now (an owner with no handle sees a set-up
      # prompt, customers see nothing), so this is a second, contradictory
      # empty state — drop it rather than ship two.
      hidden_when_key?(node, keys) ->
        :drop

      # A node whose whole content IS the link (a bare "Pay: <url>" Text/Link).
      sole_content_is_key?(node, keys) ->
        :drop

      true ->
        # Everything else keeps its shape and loses only the dead gate. That
        # gate asked "do we have a link yet"; with the key gone the question is
        # gone too, and a gate on a removed root is a hard validator error.
        strip_dead_gates(node, keys)
    end
  end

  defp rewrite_node(node, _keys, _open, _save), do: node

  # Carry over only what PayButton means the same way. `label` is the button's
  # own copy; `note` is the payment MEMO the recipient sees in Venmo, so the
  # label must not be reused as one ("💸 Pay Rosa's" is not a memo). No `link`:
  # its absence is what routes the button to the owner's profile handle.
  defp pay_button(node) do
    %{"type" => "PayButton"}
    |> maybe_put("amount", node["amount"])
    |> maybe_put("note", node["note"])
    |> maybe_put("label", node["label"])
    |> maybe_put("full_width", node["full_width"])
    |> maybe_put("nid", node["nid"])
  end

  defp maybe_put(map, _k, nil), do: map
  defp maybe_put(map, _k, ""), do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)

  defp hidden_when_key?(node, keys) do
    references_key?(node["hidden_when"], keys) or
      (is_binary(node["visible_when"]) and String.starts_with?(node["visible_when"], "!") and
         references_key?(node["visible_when"], keys))
  end

  defp sole_content_is_key?(node, keys) do
    Enum.any?(["content", "url", "href", "src"], fn p ->
      v = node[p]

      is_binary(v) and references_key?(v, keys) and
        v |> String.trim() |> String.starts_with?("$")
    end)
  end

  defp strip_dead_gates(node, keys) do
    Enum.reduce(@gate_props, node, fn p, acc ->
      if references_key?(acc[p], keys), do: Map.delete(acc, p), else: acc
    end)
  end

  # ==================================================================
  # TRAVERSAL
  # ==================================================================

  defp map_roots(ast, fun) do
    ast =
      case Map.get(ast, "screens") do
        screens when is_map(screens) ->
          Map.put(ast, "screens", Map.new(screens, fn {k, v} -> {k, keep_root(v, walk(v, fun))} end))

        _ ->
          ast
      end

    case Map.get(ast, "ui") do
      ui when is_map(ui) -> Map.put(ast, "ui", keep_root(ui, walk(ui, fun)))
      _ -> ast
    end
  end

  # A screen ROOT is never droppable — deleting one would take the screen with
  # it and orphan every nav item pointing at it.
  defp keep_root(original, :drop), do: original
  defp keep_root(_original, walked), do: walked

  # Generic descent rather than a fixed slot list. AstWalker's registry names
  # `children` and `template` plus three extra slots (TabView tabs, SplitView
  # panes, Match cases), and a partial walk here would be worse than none.
  # Anything carrying a string "type" is treated as a node; everything else is
  # descended into untouched.
  defp walk(node, fun) when is_map(node) do
    verdict = if is_binary(node["type"]), do: fun.(node), else: node

    case verdict do
      :drop -> :drop
      kept when is_map(kept) -> Map.new(kept, fn {k, v} -> {k, walk_value(v, fun)} end)
      _ -> node
    end
  end

  defp walk(list, fun) when is_list(list),
    do: list |> Enum.map(&walk(&1, fun)) |> Enum.reject(&(&1 == :drop))

  defp walk(other, _fun), do: other

  # A dropped node in a single-value slot (SplitView `detail`, Match `default`)
  # has no list to be removed from — keep the slot's original value rather than
  # writing the atom :drop into the tree.
  defp walk_value(v, fun) do
    case walk(v, fun) do
      :drop -> v
      walked -> walked
    end
  end

  # Last line of defence. Any surviving "$state.pay_link" would be an unknown
  # root, and StateBindingValidator.repair/1 — which runs after us — would
  # re-declare the key we just removed, restoring the exact shape the validator
  # rejects. Blank the reference instead; a PayButton needs no link.
  defp scrub_residual(ast, keys) do
    Enum.reduce(keys, ast, fn k, acc -> deep_replace(acc, key_re(k), "") end)
  end

  defp deep_replace(m, re, to) when is_map(m),
    do: Map.new(m, fn {k, v} -> {k, deep_replace(v, re, to)} end)

  defp deep_replace(l, re, to) when is_list(l), do: Enum.map(l, &deep_replace(&1, re, to))
  defp deep_replace(s, re, to) when is_binary(s), do: String.replace(s, re, to)
  defp deep_replace(other, _re, _to), do: other
end
