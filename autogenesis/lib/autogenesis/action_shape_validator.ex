defmodule Autogenesis.ActionShapeValidator do
  @moduledoc """
  Validates that every action the AST declares — top-level "actions", nested
  sequence/conditional/dispatch steps, trigger "do" steps, subscribe_notification
  "on_fire", schedule_once inline "do" — both:

    (a) names a TYPE the executor implements (CapabilityRegistry.actions/0), and
    (b) carries the KEYS its do_execute clause pattern-matches on.

  WHY: the executor's unmatched-clause fallback is a logged NO-OP. A malformed
  action ("value" instead of "value_source", a typo'd type, array_sort without
  "order") ships as a valid build whose button silently does nothing — the worst
  failure mode this platform has, because no validator, no log the model sees,
  and no user-visible error ever points at it. This turns that runtime silence
  into a build-time fix_code round-trip with a precise message.

  ALSO lints TYPE FLOW: a key that is string-built (append_string /
  format_string) AND arithmetic-computed (compute) in the same AST cycles
  string→number→string through the same key — a type bug in the making
  (the hand-built-calculator failure). Flagged with a steer to split keys
  or use cast_number.

  Runs AFTER AstRepair.repair_all, which already normalizes the unambiguous
  shapes (value→value_source, array_sort defaults, conditional branch
  defaults), so anything flagged here genuinely needs model intent.
  """

  # Required keys per action type, verified against action_executor.ex clause
  # heads. CONSERVATIVE: only single-interpretation requirements are listed —
  # a miss here must mean "this action can never execute", never a false
  # positive on a shape the executor tolerates.
  #
  # KEPT HONEST BY A TEST: CapabilityParityTest derives each type's clause-head
  # keys straight from action_executor.ex and fails if this table asks for LESS
  # than the executor pattern-matches. Entries may be STRICTER than the clause
  # head — navigate/screen, void_order/lines+stock, react/post_id+emoji,
  # cooldown_gate/window+key and array_apply_field/a+b are read via
  # action["..."] inside the body and are semantically required even though the
  # head doesn't destructure them. That direction is deliberate and unasserted.
  # Only UNDER-requiring is a bug, because under-requiring is precisely what
  # ships the silent no-op this module exists to prevent.
  @required %{
    "sequence" => ~w(steps),
    "conditional" => ~w(condition),
    "dispatch" => ~w(on cases),
    "update_state" => ~w(target),
    "toggle_boolean" => ~w(target),
    "increment_number" => ~w(target),
    "decrement_number" => ~w(target),
    "spend" => ~w(target),
    "clear_state" => ~w(target),
    "set_timestamp" => ~w(target),
    "set_random" => ~w(target),
    "date_now" => ~w(target),
    "date_add" => ~w(target),
    # from_date is read via action["from_date"] in the body (with a "from"
    # alias), but a date_diff with no start date always writes 0 — semantically
    # required, same deliberate stricter-than-clause-head direction as
    # navigate/screen above.
    "date_diff" => ~w(target from_date),
    "cast_number" => ~w(target value_source),
    "append_string" => ~w(target value_source),
    "format_string" => ~w(target template),
    "compute" => ~w(target expression),
    "object_update" => ~w(target merge_payload),
    "array_push" => ~w(target value_source),
    "array_add" => ~w(target value_source),
    # THE ARRAY OPS MIRROR THE COLLECTION OPS: match_key/match_value is the
    # single-field spelling (match_key defaults to "id"), "match" the compound
    # map a per-(person, thing) row needs. So the discriminator is either-or
    # below and match_key is no longer required — requiring it would reject the
    # compound form, which is the only shape that can put the caller's half of
    # an identity out of the client's reach.
    "array_upsert" => ~w(target value_source),
    "array_remove" => ~w(target),
    "array_update" => ~w(target update_payload),
    "array_toggle_item" => ~w(target value_source),
    "array_sort" => ~w(target sort_by order),
    "array_clear" => ~w(target),
    "array_filter_to" => ~w(target source match_key match_value),
    "array_map_to" => ~w(target set_field to_value),
    "array_sum" => ~w(target source field),
    "array_sum_product" => ~w(target source),
    "array_avg" => ~w(target source field),
    "array_max" => ~w(target source field),
    "array_min" => ~w(target source field),
    "array_count" => ~w(target source),
    "array_count_where" => ~w(target source match_key match_value),
    "array_first" => ~w(target source),
    "array_last" => ~w(target source),
    "array_nth" => ~w(target source),
    "array_delta" => ~w(target source field),
    "array_toggle_field" => ~w(target match_key match_value field),
    "array_increment_field" => ~w(target match_key match_value field),
    "array_decrement_field" => ~w(target match_key match_value field),
    "array_set_field" => ~w(target match_value),
    "array_set_all_field" => ~w(target),
    "array_shuffle" => ~w(target),
    "array_move_item" => ~w(target match_value),
    "array_rotate" => ~w(target),
    "array_reorder" => ~w(target),
    "random_pick" => ~w(source target),
    "fetch_data" => ~w(target topic params),
    "fetch_bundle" => ~w(sources),
    "llm_prompt" => ~w(prompt_template target),
    "ai_extract" => ~w(source target),
    "start_timer" => ~w(action_id interval_ms),
    "stop_timer" => ~w(action_id),
    "trigger_haptic" => ~w(pattern),
    "show_toast" => ~w(message),
    "copy_to_clipboard" => ~w(value_source),
    "navigate" => ~w(screen),
    "collection_query" => ~w(collection target),
    # Per-row live data: which rows (collection), what to fetch (topic +
    # params, with $row.<field> tokens), and where results land (into:
    # row_field => result_field). All four are load-bearing — an into-less
    # fetch would fetch and discard.
    "collection_fetch" => ~w(collection topic params into),
    "collection_count" => ~w(collection target),
    "collection_insert" => ~w(collection value_source),
    # collection_update / _upsert / _delete each take EITHER "match_value" (with
    # an optional "match_key" that defaults to "id") or a compound "match" map
    # for per-(person, thing) rows. The discriminator lives in @either_or, so
    # only the non-identity keys are required unconditionally here.
    "collection_update" => ~w(collection update_payload),
    "collection_upsert" => ~w(collection value_source),
    "collection_delete" => ~w(collection),
    "collection_clear" => ~w(collection),
    "collection_increment_field" => ~w(collection match_value field),
    "collection_decrement_field" => ~w(collection match_value field),
    "collection_toggle_field" => ~w(collection match_value field),
    "checkout" => ~w(cart),
    # void_order mirrors checkout: "stock" is OPTIONAL (on/off-availability
    # menus record and void orders with no inventory at all — the executor
    # skips the restock half when it is absent). Requiring it here rejected
    # the doctrine's own no-stock shape (template sweep, Sep 2026).
    "void_order" => ~w(lines),
    "array_apply_field" => ~w(target field a b),
    "collection_move" => ~w(from to match_key match_value),
    "react" => ~w(collection post_id emoji),
    # `poll_id` is deliberately NOT required: a page with one question needs
    # no id, and the vote is then scoped to the caller alone. `collection` vs
    # `target` is an either-or, so only `choice` is required here.
    "vote" => ~w(choice),
    "cooldown_gate" => ~w(window key),
    # Collection-scoped workflow primitives. Each destructures "collection" in
    # its clause head, so a missing one falls straight through to the logged
    # no-op — the raffle button, the santa draw and the settle-up transfer all
    # render fine and do nothing.
    "collection_set_field" => ~w(collection match_value),
    "transfer" => ~w(collection field),
    "secret_assign" => ~w(collection),
    "pick_winner" => ~w(collection),
    # NOTIFICATION / SIDE-EFFECT actions. These had NO entry at all, so a
    # message-less notify or a fields-less set_local_fields validated clean and
    # then hit the executor's guard and no-opped — a button that runs, reports
    # nothing, and does nothing. That is the failure mode this table exists to
    # prevent, and it was simply missing for these types.
    #
    # Deliberately NOT added: array_set_field / collection_set_field's `field`
    # and `value`, which the doctrine explicitly resolves FROM THE PAYLOAD at
    # runtime (the dynamic-key write behind Table inline edit and custom
    # fields). Requiring a literal there would reject the documented use.
    "notify" => ~w(message),
    "notify_contact" => ~w(message),
    "subscribe_notification" => ~w(topic trigger_clauses),
    "set_local_fields" => ~w(fields)
  }

  # Either-or requirements: at least ONE key of each group must be present.
  @either_or %{
    "update_state" => [~w(value_source value)],
    "scroll_to" => [~w(anchor target)],
    # array_remove has THREE clauses — a compound {target, match}, the resolved
    # {target, match_value} and the legacy raw {target, match_key, payload}.
    # With none of the three discriminators, NO clause matches and the write is
    # a silent no-op, which is what this module exists to prevent.
    "array_remove" => [~w(match match_value payload)],
    "array_upsert" => [~w(match match_value)],
    # vote has two homes — a durable collection or a $state array — and with
    # NEITHER key no clause matches, which is the silent no-op this module
    # exists to prevent.
    "vote" => [~w(collection target)],
    "array_update" => [~w(match match_value)],
    # The three matched collection ops. "match_value" is the single-field
    # spelling (match_key defaults to "id"); "match" is the compound map that
    # per-(person, thing) rows need — one RSVP per runner per run. With NEITHER,
    # no clause matches and the write silently does nothing.
    "collection_update" => [~w(match match_value)],
    "collection_upsert" => [~w(match match_value)],
    "collection_delete" => [~w(match match_value)],
    # Each of these no-ops without SOME member of the group, and which member
    # is legitimately the author's choice.
    #
    # DELIBERATELY ABSENT — open_url. It reads `action["url"] || action["payload"]`,
    # and build_channel puts the DISPATCH payload on the action before executing
    # (`Map.put(action, "payload", params["payload"])`), so a bare
    # {"type":"open_url"} fired from a node carrying action_payload is a WORKING
    # pattern that a shipped template uses. Requiring a key here would reject it.
    # The same reasoning cleared notify (message cannot arrive by payload —
    # render_message(nil) is ""), member_ref (nil with neither key) and
    # set_local_fields (fields must be a literal map).
    #
    # Also absent — schedule_once's at|delay_minutes: delay_minutes defaults to
    # 0, so neither key means "fire immediately", which is a real intent.
    "schedule_once" => [~w(action_id do)],
    "export_data" => [~w(collection source)],
    "notify_contact" => [~w(to_token email)],
    # The mediated capability actions resolve a member id server-side and never
    # see a handle. With neither key the effect is emitted with a nil member and
    # the channel resolves an empty capability — the button renders, taps, and
    # silently offers nothing.
    # checkout RUNS without either, but it would have nothing to price the
    # order from except the cart – $local, the buyer's device. The executor
    # refuses that at runtime (Derivations.checkout_unit_prices/4); this makes
    # the page say where its prices live.
    "checkout" => [~w(stock price_list)],
    "pay_member" => [~w(member member_id)],
    "request_from_member" => [~w(member member_id)],
    "show_payment_methods" => [~w(member member_id)],
    "contact_member" => [~w(member member_id)],
    "book_member" => [~w(member member_id)],
    "share_to_member" => [~w(member member_id)]
  }

  # Why a group is required, where it is not the silent no-op.
  @either_or_why %{
    "checkout" =>
      "a cart lives on the buyer's device, so the order must be priced from the page. " <>
        "Name the $state list the items live in: \"stock\" for limited items (with " <>
        "\"stock_price_field\"), \"price_list\" for the rest (with \"price_field\")."
  }

  @doc """
  The required-key table, exposed for CapabilityParityTest so it can be diffed
  against the executor's actual clause heads.
  """
  def required_keys, do: @required

  @doc "The either-or key groups, exposed for CapabilityParityTest."
  def either_or_keys, do: @either_or

  def validate(ast) when is_map(ast) do
    known = MapSet.new(Autogenesis.CapabilityRegistry.actions())
    ui = ui_dispatched_ids(ast)

    errors =
      []
      |> collect_actions_errors(Map.get(ast, "actions", %{}), known, ui)
      |> collect_trigger_errors(Map.get(ast, "triggers", []), known)
      |> collect_type_flow_errors(Map.get(ast, "actions", %{}))
      |> collect_bracket_index_errors(Map.get(ast, "actions", %{}))
      |> collect_context_write_errors(Map.get(ast, "actions", %{}))
      |> collect_context_write_errors(Map.get(ast, "triggers", []))
      |> collect_unbound_placeholder_errors(Map.get(ast, "actions", %{}))
      |> collect_payload_derivation_errors(ast)
      |> collect_payload_contract_errors(ast)
      |> collect_timer_errors(ast)

    case errors do
      [] -> :ok
      _ -> {:error, Enum.reverse(Enum.uniq(errors))}
    end
  end

  def validate(_), do: :ok

  # ====================================================================
  # A DERIVATION SPEC USED AS A PAYLOAD VALUE
  # ====================================================================
  # {"update_payload":{"balance":{"from":"compute","expression":"..."}}}
  #
  # compute_derivation/2 runs from ONE place — recompute_derived_keys/2, over
  # top-level "derived_keys". A spec map inside a payload never reaches it:
  # resolve_action_value/3's is_map clause resolves each VALUE as a literal, so
  # the record is written %{"expression" => nil, "from" => "compute"} and the
  # column now holds a MAP where a number belongs. Every read of it downstream
  # is then comparing or rendering an object — on the real build this came from,
  # the guard "$local.bid_amount <= $state.my_balance.balance" meant nobody
  # could ever bid, with no error anywhere.
  #
  # AstRepair.Contracts.payload_derivation_repair already converts the accumulator form
  # ("<current value> ± <delta>") into collection_increment_field /
  # array_increment_field, so anything still here needs real intent.
  # ====================================================================

  @payload_keys ~w(value_source update_payload merge_payload set fields)

  defp collect_payload_derivation_errors(errors, ast) do
    kinds = MapSet.new(Autogenesis.CapabilityRegistry.derivations())

    [Map.get(ast, "actions"), Map.get(ast, "triggers")]
    |> Enum.flat_map(&payload_spec_walk(&1, kinds))
    |> Enum.uniq()
    |> Enum.reduce(errors, fn {field, from}, acc ->
      [
        "actions: payload field \"#{field}\" is set to a DERIVED-KEY SPEC " <>
          "({\"from\":\"#{from}\", ...}). Derivations are computed in ONE place — the " <>
          "top-level \"derived_keys\" map — so this one never runs: the executor " <>
          "resolves payload values as literals and writes the SPEC MAP itself into " <>
          "\"#{field}\". That column then holds an object where a value belongs, and " <>
          "every later read of it (a stat, a row, a condition) silently compares or " <>
          "renders a map. To change a number ON a record use the field action — " <>
          "{\"type\":\"collection_increment_field\",\"collection\":\"<name>\"," <>
          "\"match_key\":\"<key>\",\"match_value\":\"<value>\",\"field\":\"#{field}\"," <>
          "\"by\":\"$local.<amount>\"} (or collection_decrement_field, or the array_* " <>
          "twins) — which reads the MATCHED ROW's own value, so it cannot write one " <>
          "person's number onto another. To DISPLAY a computed value, declare it in " <>
          "derived_keys and read \"$state.<key>\"; never store it." | acc
      ]
    end)
  end

  defp payload_spec_walk(node, kinds) when is_map(node) do
    here =
      Enum.flat_map(@payload_keys, fn key ->
        case Map.get(node, key) do
          m when is_map(m) ->
            for {f, v} <- m,
                is_binary(f),
                is_map(v),
                is_binary(from = Map.get(v, "from")),
                MapSet.member?(kinds, from),
                do: {f, from}

          _ ->
            []
        end
      end)

    here ++ Enum.flat_map(Map.values(node), &payload_spec_walk(&1, kinds))
  end

  defp payload_spec_walk(list, kinds) when is_list(list),
    do: Enum.flat_map(list, &payload_spec_walk(&1, kinds))

  defp payload_spec_walk(_other, _kinds), do: []

  # ====================================================================
  # THE PAYLOAD CONTRACT BETWEEN A CONTROL AND THE ACTION IT FIRES
  # ====================================================================
  # Both halves are in the tree and nothing compared them, so both halves of the
  # same real build were wrong:
  #
  #   A ListRow row action sent a MAP —
  #     "action_payload":{"cost":"$item.high_bid","id":"$item.id","winner_id":...}
  #   and the action matched with bare "$action_payload":
  #     {"type":"collection_update","match_key":"id","match_value":"$action_payload"}
  #   comparing every row's id against the whole MAP. It matched nothing, so the
  #   auction could never be closed — the app's core verb, silently absent.
  #
  #   A Button sent NO payload at all, and its action read
  #   "$action_payload.student_name", writing nil into every record's name.
  #
  # DELIBERATELY CONSERVATIVE. It fires only when EVERY caller of the action is
  # a control whose payload is written out literally in the tree. A Form /
  # FormCard submit (whose payload is its field set), a payload built from a
  # $path, or an action with no caller at all (AstIntegrityValidator owns that)
  # all suppress the check for that action entirely.
  # ====================================================================

  defp collect_payload_contract_errors(errors, ast) do
    case Map.get(ast, "actions") do
      actions when is_map(actions) and map_size(actions) > 0 ->
        ids = actions |> Map.keys() |> Enum.filter(&is_binary/1) |> MapSet.new()

        callers =
          ast
          |> Autogenesis.AstRoots.roots()
          |> Enum.reduce(%{}, &caller_walk(&1, ids, &2))

        # An action referenced from the ACTIONS map itself (a dispatch case, a
        # nested step, a then_navigate chain) can be reached with a payload we
        # never see. Suppress those too.
        callers = Enum.reduce(Map.values(actions), callers, &caller_walk(&1, ids, &2))

        Enum.reduce(actions, errors, fn {id, action}, acc ->
          case Map.get(callers, id) do
            nil -> acc
            payloads -> payload_contract(id, action, payloads, acc)
          end
        end)

      _ ->
        errors
    end
  end

  # %{action_id => [payload, ...]} — one entry per site that fires it. :opaque
  # marks a firing site whose payload we cannot enumerate, and ONE of them
  # suppresses the whole action. Any key OTHER than "action_id" holding an
  # action name (check_action, submit, write_action, a dispatch case, whatever
  # gets added next) counts as opaque by construction — so a caller this
  # validator has never heard of can only ever cause a MISS, never a false
  # rejection.
  defp caller_walk(node, ids, acc) when is_map(node) do
    acc =
      Enum.reduce(node, acc, fn
        {"action_id", v}, a when is_binary(v) ->
          Map.update(a, v, [node_payload(node)], &[node_payload(node) | &1])

        # A TABLE'S BULK ACTIONS SEND A PAYLOAD THE TREE DOES NOT SHOW. The
        # renderer's _bulkActionButton fires {"ids": [...]} with the selection,
        # and the doctrine teaches `"match_value":"$action_payload.ids"` for
        # exactly that. But a bulk_actions entry is a TYPELESS MAP, identical in
        # shape to a row action, so node_payload read it as "this control sends
        # nothing" and the validator failed a build for following the doctrine.
        # That is the most expensive kind of wrong: the failure goes to fix_code,
        # which spends a model call teaching the builder to break working code.
        {"bulk_actions", list}, a when is_list(list) ->
          Enum.reduce(list, a, fn
            %{"action_id" => v} = entry, inner when is_binary(v) ->
              Map.update(inner, v, [bulk_payload(entry)], &[bulk_payload(entry) | &1])

            _entry, inner ->
              inner
          end)

        {_k, v}, a when is_binary(v) ->
          if MapSet.member?(ids, v),
            do: Map.update(a, v, [:opaque], &[:opaque | &1]),
            else: a

        {_k, _v}, a ->
          a
      end)

    # bulk_actions was just read with its implicit payload; walking it again
    # generically would re-add the empty one and put the false rejection back.
    node
    |> Map.drop(["bulk_actions"])
    |> Map.values()
    |> Enum.reduce(acc, &caller_walk(&1, ids, &2))
  end

  # What a bulk action actually sends: the selection, plus anything the entry
  # declares for itself. Named rather than :opaque so a bulk action reading a
  # key nobody sends is still caught — the check keeps its teeth, it just stops
  # biting the one key the platform always provides.
  defp bulk_payload(entry) do
    case Map.get(entry, "action_payload") do
      m when is_map(m) -> Map.put(m, "ids", "$selection")
      _ -> %{"ids" => "$selection"}
    end
  end

  defp caller_walk(list, ids, acc), do: caller_walk_list(list, ids, acc)

  defp caller_walk_list(list, ids, acc) when is_list(list),
    do: Enum.reduce(list, acc, &caller_walk(&1, ids, &2))

  defp caller_walk_list(_other, _ids, acc), do: acc

  # MOST CONTROLS BUILD THEIR OWN PAYLOAD IN THE RENDERER, not from the AST.
  # A Kanban sends {id, to} on drag; an EditInline sends {id, field, value}; a
  # Form sends its field set; ReactionBar sends {emoji, post_id}; CommentThread
  # sends {body, parent_id, post_id}; StatusToggle merges into whatever payload
  # it was given. None of that is written anywhere in the tree, so "the action
  # reads a key no caller sends" is simply UNKNOWABLE for them — measured
  # against the shipped corpus, assuming otherwise produced false rejections on
  # 18 of 47 templates.
  #
  # So the payload is only considered KNOWN for the controls that send exactly
  # what the AST says and nothing more: a Button, a Link, and a typeless row
  # action (the maps inside a ListRow "actions" list). Everything else is
  # opaque, which suppresses the whole action. A component added to the platform
  # later is opaque by default — the safe direction.
  @literal_payload_types ~w(Button Link)

  defp node_payload(node) do
    type = Map.get(node, "type")

    if is_binary(type) and type not in @literal_payload_types do
      :opaque
    else
      case Map.get(node, "action_payload") do
        nil -> nil
        m when is_map(m) -> m
        s when is_binary(s) -> :scalar
        n when is_number(n) or is_boolean(n) -> :scalar
        _ -> :opaque
      end
    end
  end

  defp payload_contract(id, action, payloads, errors) do
    if Enum.any?(payloads, &(&1 == :opaque)) do
      errors
    else
      maps = Enum.filter(payloads, &is_map/1)
      keys = maps |> Enum.flat_map(&Map.keys/1) |> MapSet.new()
      any_map? = maps != []
      all_map? = any_map? and length(maps) == length(payloads)

      errors
      |> bare_payload_errors(id, action, any_map?)
      |> payload_key_errors(id, action, keys, all_map?, payloads)
    end
  end

  # Bare "$action_payload" in a slot that needs a SCALAR, while a caller sends a
  # map. (value_source is exempt — "value_source":"$action_payload" is the
  # documented whole-record insert that RowFieldValidator already governs.)
  @scalar_payload_slots ~w(match_value target by value amount field screen)

  defp bare_payload_errors(errors, _id, _action, false), do: errors

  defp bare_payload_errors(errors, id, action, true) do
    action
    |> scalar_slot_hits()
    |> Enum.reduce(errors, fn slot, acc ->
      [
        "actions.#{id}: uses bare \"$action_payload\" as \"#{slot}\", but the control " <>
          "that fires it sends a MAP. \"#{slot}\" gets the whole object, so the " <>
          "comparison or write can never succeed — a row id is never equal to " <>
          "{\"id\":..., ...}, and the step silently does nothing. Name the key you " <>
          "mean: \"#{slot}\":\"$action_payload.<key>\"." | acc
      ]
    end)
  end

  defp scalar_slot_hits(node) when is_map(node) do
    here =
      Enum.filter(@scalar_payload_slots, fn slot -> Map.get(node, slot) == "$action_payload" end)

    here ++ Enum.flat_map(Map.values(node), &scalar_slot_hits/1)
  end

  defp scalar_slot_hits(list) when is_list(list), do: Enum.flat_map(list, &scalar_slot_hits/1)
  defp scalar_slot_hits(_other), do: []

  defp payload_key_errors(errors, id, action, keys, all_map?, payloads) do
    # Only decidable when every caller's payload is enumerable: all maps (so we
    # know the key set), or all absent (so the key set is empty).
    all_absent? = Enum.all?(payloads, &is_nil/1)

    if all_map? or all_absent? do
      action
      |> payload_key_reads([])
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(keys, &1))
      |> Enum.reduce(errors, fn key, acc ->
        sends =
          if all_absent?,
            do: "sends no action_payload at all",
            else: "sends only #{Enum.map_join(Enum.sort(keys), ", ", &"\"#{&1}\"")}"

        [
          "actions.#{id}: reads \"$action_payload.#{key}\", but every control that " <>
            "fires it #{sends}. That read resolves to nothing, so \"#{key}\" is written " <>
            "empty on every run and whatever displays it stays blank. Either add " <>
            "\"#{key}\" to the control's \"action_payload\", or read the value where it " <>
            "actually lives ($local.<key> for an input, $item.<key> inside a row)." | acc
        ]
      end)
    else
      errors
    end
  end

  @payload_read ~r/\$action_payload\.([a-zA-Z_]\w*)/u

  defp payload_key_reads(node, acc) when is_map(node),
    do: Enum.reduce(Map.values(node), acc, &payload_key_reads/2)

  defp payload_key_reads(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &payload_key_reads/2)

  defp payload_key_reads(s, acc) when is_binary(s) do
    @payload_read |> Regex.scan(s) |> Enum.map(fn [_, k] -> k end) |> Kernel.++(acc)
  end

  defp payload_key_reads(_other, acc), do: acc

  # ====================================================================
  # BRACKET INDEXING — "$state.active_q.options[$action_payload.index].correct"
  # is JS smuggled into a $-path: the resolver splits paths on dots only, so
  # the bracket segment resolves to nil and the write records garbage —
  # SILENTLY (the pop-quiz "everyone scores 0 forever" failure). No $-path
  # supports [] anywhere in the engine, so any occurrence inside an action's
  # values is an error with exactly one remedy to teach: per-row values ride
  # the ITERATOR into action_payload.
  # ====================================================================
  @bracket_path ~r/\$[A-Za-z_][\w.]*\[/

  defp collect_bracket_index_errors(errors, actions) when is_map(actions) do
    Enum.reduce(actions, errors, fn {id, action}, acc ->
      case Jason.encode(action) do
        {:ok, json} ->
          if Regex.match?(@bracket_path, json) do
            [
              "actions.#{id}: bracket indexing in a $-path (e.g. \"$state.list[$i].field\") " <>
                "is NOT supported anywhere — paths split on dots only, so the value resolves " <>
                "to nothing and the action records garbage silently. Per-row values must ride " <>
                "the row ITERATOR into the payload instead: on the row's template control set " <>
                "action_payload: {\"correct\": \"$item.correct\"} (or your iterator name) and read " <>
                "\"$action_payload.correct\" in the action. For positional access use array_nth."
              | acc
            ]
          else
            acc
          end

        _ ->
          acc
      end
    end)
  end

  defp collect_bracket_index_errors(errors, _actions), do: errors

  # ====================================================================
  # $context IS READ-ONLY
  # $context is server-authoritative identity/capability, injected fresh into
  # every execution and DELETED again before the state is persisted. It was the
  # one state boundary with no build-time check: ActionExecutor.put_target/3
  # routes any "$"-prefixed target to a FLAT literal key, so
  # {"target": "$context.is_owner"} cannot escalate anything — the real context
  # is re-injected next run — but it does write a junk "$context.is_owner" key
  # into durable state forever, and split_local_writes/1 only strips "$local.".
  # An author writing this believes they are changing who the viewer is; they
  # are silently doing nothing. Reads ($context.is_owner in a condition, a
  # value_source, a gate) stay perfectly legal — only WRITE SLOTS are rejected.
  # JSON-encoding the action covers nested sequence/conditional steps for free,
  # the same trick collect_bracket_index_errors/2 uses.
  # ====================================================================
  @context_write ~r/"(target|clear_bind|append_to|direction_target)"\s*:\s*"\$context\b/

  defp collect_context_write_errors(errors, actions) when is_map(actions) do
    Enum.reduce(actions, errors, fn {id, action}, acc ->
      context_write_error(acc, "actions.#{id}", action)
    end)
  end

  defp collect_context_write_errors(errors, triggers) when is_list(triggers) do
    triggers
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {trig, i}, acc ->
      context_write_error(acc, "triggers[#{i}]", trig)
    end)
  end

  defp collect_context_write_errors(errors, _other), do: errors

  defp context_write_error(errors, path, action) do
    case Jason.encode(action) do
      {:ok, json} ->
        if Regex.match?(@context_write, json) do
          [
            "#{path}: writes to $context, which is READ-ONLY server-authoritative " <>
              "identity (caller_id, is_owner, role, viewer_tier, the caller_* stamps). " <>
              "The platform re-injects it on every execution, so the write is discarded " <>
              "and only leaves a junk key in durable state — the action silently does " <>
              "nothing. To remember something about the viewer, write it to $state " <>
              "(shared) or $local (this client) under your own key; to change what a " <>
              "viewer may DO, use owner_only / host_only on the action, which the " <>
              "server enforces. Reading $context is always fine."
            | errors
          ]
        else
          errors
        end

      _ ->
        errors
    end
  end

  # ====================================================================
  # TICK-CHAIN LINTS (start_timer / stop_timer)
  # ====================================================================
  # start_timer schedules exactly ONE dispatch of the named action — the
  # executor emits one effect, the client arms one one-shot Timer. The loop
  # everyone means by "timer" exists only when the named action RE-ARMS ITSELF
  # with another start_timer (behind a conditional gate, which is also how the
  # loop stops on its own; stop_timer stops it mid-interval). Two silent
  # failures shipped on real builds before these lints:
  #
  #   1. THE DEAD CHAIN: start begins the timer, but the tick action is a bare
  #      conditional/increment with no re-arm. The stopwatch advances exactly
  #      once and freezes — the frozen-at-zero failure, one second in. Renders
  #      fine, validates fine, does nothing: the class this module exists for.
  #
  #   2. THE PHANTOM STOP: "interval_ms": 0 meant as "stop the timer" (the
  #      model reaching for a stop verb the vocabulary lacked before
  #      stop_timer). clamp_timer_interval/1 FLOORS intervals, so this arms a
  #      fast tick instead of stopping anything — the opposite of the intent.
  #
  # Kept honest against the executor: the floor below mirrors
  # @timer_min_interval_ms in action_executor.ex.
  @timer_floor_ms 250

  defp collect_timer_errors(errors, ast) do
    actions =
      case Map.get(ast, "actions") do
        m when is_map(m) -> m
        _ -> %{}
      end

    roots =
      Enum.map(actions, fn {id, a} -> {"actions.#{id}", a} end) ++
        (Map.get(ast, "triggers", [])
         |> List.wrap()
         |> Enum.with_index()
         |> Enum.map(fn {t, i} -> {"triggers[#{i}]", t} end))

    Enum.reduce(roots, errors, fn {path, root}, acc ->
      reduce_action_tree(acc, path, root, fn p, step, a ->
        case step do
          %{"type" => "start_timer"} = s ->
            a
            |> timer_interval_error(p, s)
            |> timer_dead_chain_error(p, s, actions)

          _ ->
            a
        end
      end)
    end)
  end

  # Depth-first fold over an action and every nested step slot the executor
  # recurses into: sequence steps, conditional branches, trigger/inline do,
  # subscribe_notification on_fire, and dispatch cases (whose values may be
  # step lists, single steps, or action-id STRINGS — strings are references,
  # not shapes, and are skipped here like everywhere else in this module).
  defp reduce_action_tree(acc, path, action, fun) when is_map(action) do
    acc = fun.(path, action, acc)

    nested =
      List.wrap(action["steps"]) ++
        List.wrap(action["on_true"]) ++
        List.wrap(action["on_false"]) ++
        List.wrap(action["do"]) ++
        List.wrap(action["on_fire"]) ++
        (case action["cases"] do
           m when is_map(m) -> m |> Map.values() |> Enum.flat_map(&List.wrap/1)
           _ -> []
         end)

    Enum.reduce(nested, acc, fn
      step, a when is_map(step) -> reduce_action_tree(a, path, step, fun)
      _ref_or_junk, a -> a
    end)
  end

  defp reduce_action_tree(acc, _path, _other, _fun), do: acc

  defp timer_interval_error(errors, path, %{"interval_ms" => ms})
       when is_number(ms) and ms < @timer_floor_ms do
    [
      "#{path}: \"start_timer\" with \"interval_ms\": #{inspect(ms)} — the executor FLOORS " <>
        "intervals at #{@timer_floor_ms}ms, so this does not stop or slow anything; it arms a " <>
        "#{@timer_floor_ms}ms tick. If the intent was to STOP a running timer, use " <>
        "{\"type\":\"stop_timer\",\"action_id\":\"<the tick action>\"} — it cancels the pending " <>
        "tick immediately and clears the chain's budget. If the intent was a real cadence, use " <>
        "#{@timer_floor_ms}ms or more (1000 for a stopwatch tick)." | errors
    ]
  end

  defp timer_interval_error(errors, _path, _step), do: errors

  defp timer_dead_chain_error(errors, path, %{"action_id" => tick_id} = step, actions)
       when is_binary(tick_id) do
    tick = Map.get(actions, tick_id)

    cond do
      # max_ticks 1 is the documented "run once, later" spelling — a single
      # delayed dispatch is real intent, not a broken loop.
      step["max_ticks"] == 1 ->
        errors

      # A dangling action_id is AstIntegrityValidator's reference check, not a
      # shape problem — one error per defect, from the validator that owns it.
      not is_map(tick) ->
        errors

      rearms?(tick, actions) ->
        errors

      true ->
        [
          "#{path}: \"start_timer\" schedules ONE dispatch of \"#{tick_id}\" — it is not a " <>
            "standing interval. \"#{tick_id}\" never re-arms (no start_timer anywhere in its " <>
            "steps), so the chain runs ONCE and stops: a stopwatch built this way advances one " <>
            "tick and freezes. For a repeating tick, \"#{tick_id}\" must end by re-arming itself " <>
            "({\"type\":\"start_timer\",\"action_id\":\"#{tick_id}\",\"interval_ms\":...}) inside " <>
            "a conditional gated on the state that stops it (e.g. \"$local.is_active\"), and the " <>
            "Stop/Pause action uses {\"type\":\"stop_timer\",\"action_id\":\"#{tick_id}\"}. For " <>
            "ELAPSED TIME, prefer no tick loop at all: stamp the start with date_now, show live " <>
            "elapsed with the Timer component (\"since\"), and bank the segment with date_diff " <>
            "when it ends. If a single delayed run was the intent, say so with \"max_ticks\": 1."
          | errors
        ]
    end
  end

  defp timer_dead_chain_error(errors, _path, _step, _actions), do: errors

  # Does this action's tree re-arm a timer? Direct start_timer steps count; so
  # does a REFERENCE to another top-level action whose own tree contains one
  # (dispatch cases and schedule_once/conditional slots may name actions by id
  # string — one level of indirection, checked against each referenced action's
  # own tree, keeps this lint under-flagging rather than wrong).
  defp rearms?(action, actions) do
    direct =
      reduce_action_tree(false, "", action, fn _p, step, found ->
        found or step["type"] == "start_timer"
      end)

    if direct do
      true
    else
      case Jason.encode(action) do
        {:ok, json} ->
          actions
          |> Enum.filter(fn {_id, a} ->
            is_map(a) and
              reduce_action_tree(false, "", a, fn _p, s, f ->
                f or s["type"] == "start_timer"
              end)
          end)
          |> Enum.any?(fn {id, _a} -> String.contains?(json, "\"#{id}\"") end)

        _ ->
          false
      end
    end
  end

  # ====================================================================
  # WALK
  # ====================================================================

  defp collect_actions_errors(errors, actions, known, ui) when is_map(actions) do
    Enum.reduce(actions, errors, fn {id, action}, acc ->
      check_action("actions.#{id}", action, known, acc, not MapSet.member?(ui, id))
    end)
  end

  defp collect_actions_errors(errors, _actions, _known, _ui), do: errors

  defp collect_trigger_errors(errors, triggers, known) when is_list(triggers) do
    triggers
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {trig, i}, acc ->
      steps = if is_map(trig), do: List.wrap(trig["do"] || []), else: []

      Enum.reduce(steps, acc, fn step, a ->
        # A TRIGGER IS NOT A TAP. See platform_only_position?/0's note above
        # check_action: a trigger's do-list is fired by the runtime, in the
        # automation context the executor's own gate recognises, so a
        # platform-owned action sitting in one is exactly where the executor
        # expects to find it.
        check_action("triggers[#{i}].do", step, known, a, true)
      end)
    end)
  end

  defp collect_trigger_errors(errors, _triggers, _known), do: errors

  # WHO CAN FIRE IT, not whether it appears.
  #
  # `notify_all` is @platform_only, and this used to reject it ANYWHERE in the
  # tree. That was one rule too blunt, and it was out of step with both ends of
  # the platform:
  #
  #   * The EXECUTOR already draws this line and draws it here. A direct
  #     dispatch of notify_all is allowed only for the owner; a trigger's
  #     do-list and a scheduler's run set "automation" => true and are allowed,
  #     metered by privileged_notify_budget_ok?/2 for a non-owner trip. The
  #     runtime's question is never "is this in the tree", it is "who fired it".
  #
  #   * The AUTOMATION ROUTER writes notify_all into the tree DELIBERATELY:
  #     "every Friday, tell everyone" lands as actions["auto_act_N"] named by a
  #     scheduled_actions entry, and "when X, tell everyone" lands in a
  #     trigger's do. Those are platform-authored, owner-requested and fired by
  #     a worker — and the blanket rule made the tree they produce fail its own
  #     validator.
  #
  # So the position is what decides. A platform-owned action is REJECTED where
  # a control on the page could dispatch it, and ALLOWED where only the runtime
  # can: a trigger's do-list, or an action named solely by scheduled_actions /
  # another automation. `ui_dispatched_ids/1` computes the first set.
  #
  # The doctrine stays absolute — the builder is still taught never to emit
  # notify_all — because a generated app has no business announcing to an
  # audience, and a rule the model can reason about beats one with a carve-out.
  # This is the validator agreeing with the runtime, not new vocabulary.
  defp check_action(path, %{"type" => type} = action, known, errors, platform_ok?)
       when is_binary(type) do
    errors =
      cond do
        type in Autogenesis.CapabilityRegistry.platform_only_actions() and not platform_ok? ->
          [
            "#{path}: \"#{type}\" is PLATFORM-OWNED and cannot be dispatched from the page. " <>
              "Broadcasting to the audience happens in the built-in Alerts & Notifications " <>
              "screen, never from a control — remove it. To message ONE recipient in a " <>
              "workflow use notify_contact; to alert the owner of activity use notify."
            | errors
          ]

        type in Autogenesis.CapabilityRegistry.platform_only_actions() ->
          errors

        MapSet.member?(known, type) ->
          errors

        MapSet.member?(derivation_kinds(), type) ->
          [derivation_not_action_error(path, type) | errors]

        true ->
          [
            "#{path}: unknown action type \"#{type}\" — the executor has no clause for it, " <>
              "so it would silently do NOTHING at runtime. Use one of the documented action types."
            | errors
          ]
      end

    errors = check_required(path, type, action, errors)
    errors = check_either_or(path, type, action, errors)
    errors = check_empty_container(path, type, action, errors)
    check_nested(path, action, known, errors, platform_ok?)
  end

  defp check_action(path, action, _known, errors, _platform_ok?) when is_map(action) do
    [
      "#{path}: action is missing a \"type\" — the executor cannot dispatch it and it would " <>
        "silently do nothing." | errors
    ]
  end

  # A dispatch case (or step slot) may be a STRING naming another action —
  # AstIntegrityValidator owns that reference check.
  defp check_action(_path, _other, _known, errors, _platform_ok?), do: errors

  # ------------------------------------------------------------------
  # WHICH ACTIONS A CONTROL CAN REACH
  # ------------------------------------------------------------------
  # Every action id named ANYWHERE outside the three automation containers,
  # plus everything those can reach through the actions map.
  #
  # The seed is a DROP, not a whitelist of UI keys, and that is deliberate: a
  # container this validator has never heard of counts as UI, so a new place to
  # name an action can only ever cause a false REJECTION of a platform-owned
  # action (loud, at generation time) and never a false permission. `on_mount`
  # is the reason the drop-list is short — it runs on every client join, in the
  # joiner's own context, which is precisely why the executor refuses to treat
  # it as automation.
  @automation_containers ~w(actions triggers scheduled_actions)

  defp ui_dispatched_ids(ast) do
    case Map.get(ast, "actions") do
      actions when is_map(actions) and map_size(actions) > 0 ->
        ids = actions |> Map.keys() |> Enum.filter(&is_binary/1) |> MapSet.new()

        ast
        |> Map.drop(@automation_containers)
        |> ref_walk(ids, MapSet.new())
        |> close_over_refs(actions, ids)

      _ ->
        MapSet.new()
    end
  end

  # Any string that names an action counts as a reference — the same
  # conservative reading caller_walk/3 uses, and for the same reason: the key
  # it arrives under ("action_id", "then", a dispatch case, whatever is added
  # next) is not something this validator should have to enumerate.
  #
  # THE BARE-STRING CLAUSE IS LOAD-BEARING, and its absence is what the test
  # for the dispatch → sequence → conditional chain caught: a conditional's
  # "on_true" is a LIST OF ACTION IDS, so the reference arrives as an element,
  # never as a map value. Matching only map values missed every id named that
  # way — the direction that grants permission by accident, which is the one
  # direction this walk must never fail in.
  defp ref_walk(node, ids, acc) when is_map(node),
    do: node |> Map.values() |> Enum.reduce(acc, &ref_walk(&1, ids, &2))

  defp ref_walk(list, ids, acc) when is_list(list),
    do: Enum.reduce(list, acc, &ref_walk(&1, ids, &2))

  defp ref_walk(name, ids, acc) when is_binary(name) do
    if MapSet.member?(ids, name), do: MapSet.put(acc, name), else: acc
  end

  defp ref_walk(_other, _ids, acc), do: acc

  # A control reaches an action, that action dispatches another, and so on:
  # reachability, not one hop. Fixed point on set size, so a cycle terminates.
  defp close_over_refs(frontier, actions, ids) do
    next =
      Enum.reduce(frontier, frontier, fn id, acc ->
        case Map.get(actions, id) do
          nil -> acc
          action -> ref_walk(action, ids, acc)
        end
      end)

    if MapSet.size(next) == MapSet.size(frontier),
      do: frontier,
      else: close_over_refs(next, actions, ids)
  end

  # ------------------------------------------------------------------
  # DERIVATION USED AS AN ACTION
  # ------------------------------------------------------------------
  # Actions and derivations are separate vocabularies, and the most common way
  # a model confuses them is reaching for a READ inside a step list: "look up
  # the row I need, then update it". So it writes {"type":"array_find", ...} as
  # a step. That falls through to the generic "unknown action type" message,
  # which tells the model the name is wrong — when the name is fine and the
  # LAYER is wrong. Observed on a real build (a classroom points auction used
  # array_find as a step twice), where the generic message cost a fix_code
  # round that renamed rather than relocated.
  #
  # DerivationKindValidator already catches the reverse direction (an ACTION
  # type in derived_keys.from) with an explicit "actions and derivations are
  # separate vocabularies" steer. This closes the asymmetry.
  #
  # Only fires when the type is NOT a known action — `compute` and any other
  # name living in both vocabularies short-circuits on the MapSet.member?(known)
  # clause above and never reaches here.
  defp derivation_kinds, do: MapSet.new(Autogenesis.CapabilityRegistry.derivations())

  defp derivation_not_action_error(path, type) do
    "#{path}: \"#{type}\" is a DERIVATION kind, not an action type — the executor has no " <>
      "clause for it, so this step would silently do NOTHING at runtime. Actions and " <>
      "derivations are separate vocabularies: actions MUTATE, derivations READ. Don't " <>
      "compute inside a step list — declare it once in \"derived_keys\" " <>
      "({\"<key>\": {\"from\": \"#{type}\", ...}}) and read \"$state.<key>\" wherever the " <>
      "step needed the value (including in a conditional's \"condition\" and in a following " <>
      "step's value_source). The derived key recomputes itself whenever its source changes, " <>
      "so nothing has to re-run it."
  end

  defp check_required(path, type, action, errors) do
    @required
    |> Map.get(type, [])
    |> Enum.reduce(errors, fn key, acc ->
      if Map.has_key?(action, key) do
        acc
      else
        [
          "#{path}: \"#{type}\" is missing required key \"#{key}\" — without it the executor's " <>
            "clause never matches and the action silently no-ops." | acc
        ]
      end
    end)
  end

  defp check_either_or(path, type, action, errors) do
    @either_or
    |> Map.get(type, [])
    |> Enum.reduce(errors, fn group, acc ->
      if Enum.any?(group, &Map.has_key?(action, &1)) do
        acc
      else
        [
          "#{path}: \"#{type}\" needs one of #{inspect(group)} — " <>
            Map.get(@either_or_why, type, "with neither, the action silently no-ops.") | acc
        ]
      end
    end)
  end

  # ====================================================================
  # EMPTY CONTAINERS — the PLACEHOLDER action.
  # @required is satisfied by Map.has_key?, so {"type":"sequence","steps":[]}
  # passes every check while running exactly zero steps. That is not a
  # hypothetical: the integrity validator reports an action_id with no
  # definition, and the cheapest way to silence it is to declare an empty
  # action and leave the control pointing at it. The build then ships a button
  # that looks live, validates clean, and does nothing — the precise failure
  # this module exists to prevent, arrived at THROUGH the repair loop.
  # A control that should do nothing must have no action_id at all.
  # ====================================================================
  defp check_empty_container(path, "sequence", %{"steps" => []}, errors) do
    [empty_container_error(path, "sequence", "\"steps\"") | errors]
  end

  defp check_empty_container(path, "dispatch", %{"cases" => cases}, errors)
       when cases == %{} do
    [empty_container_error(path, "dispatch", "\"cases\"") | errors]
  end

  defp check_empty_container(path, "conditional", action, errors) do
    empty? = fn branch -> action |> Map.get(branch, []) |> List.wrap() == [] end

    if empty?.("on_true") and empty?.("on_false") do
      [empty_container_error(path, "conditional", "both branches") | errors]
    else
      errors
    end
  end

  defp check_empty_container(_path, _type, _action, errors), do: errors

  defp empty_container_error(path, type, slot) do
    "#{path}: \"#{type}\" has #{slot} empty — it runs nothing, so every control " <>
      "wired to it is a dead button that still looks live. Do NOT keep a " <>
      "placeholder action to satisfy a reference: either give it the real steps, " <>
      "or delete the action AND the action_id of every control pointing at it " <>
      "(a control whose only job is writing its own bind needs no action_id)."
  end

  # Recurse into every place an inline action/step can hide.
  defp check_nested(path, action, known, errors, platform_ok?) do
    errors =
      action
      |> Map.get("steps", [])
      |> List.wrap()
      |> Enum.reduce(errors, fn step, acc ->
        check_action("#{path}.steps", step, known, acc, platform_ok?)
      end)

    errors =
      Enum.reduce(["on_true", "on_false", "on_fire", "do"], errors, fn branch, acc ->
        action
        |> Map.get(branch, [])
        |> List.wrap()
        |> Enum.filter(&is_map/1)
        |> Enum.reduce(acc, fn step, a ->
          check_action("#{path}.#{branch}", step, known, a, platform_ok?)
        end)
      end)

    # dispatch cases: a case is a named action_id (string — integrity validator's
    # job) or an inline list of steps.
    case Map.get(action, "cases") do
      cases when is_map(cases) ->
        Enum.reduce(cases, errors, fn {case_key, case_val}, acc ->
          case_val
          |> List.wrap()
          |> Enum.filter(&is_map/1)
          |> Enum.reduce(acc, fn step, a ->
            check_action("#{path}.cases.#{case_key}", step, known, a, platform_ok?)
          end)
        end)

      _ ->
        errors
    end
  end

  # ====================================================================
  # TYPE FLOW — string-shaping ops and arithmetic on the SAME key
  # ====================================================================

  @string_ops ~w(append_string format_string)

  defp collect_type_flow_errors(errors, actions) when is_map(actions) do
    all_steps = flatten_steps(Map.values(actions))

    string_targets =
      all_steps
      |> Enum.filter(fn a -> a["type"] in @string_ops end)
      |> Enum.map(& &1["target"])
      |> Enum.filter(&is_binary/1)
      |> MapSet.new()

    compute_targets =
      all_steps
      |> Enum.filter(fn a -> a["type"] == "compute" end)
      |> Enum.map(& &1["target"])
      |> Enum.filter(&is_binary/1)
      |> MapSet.new()

    string_targets
    |> MapSet.intersection(compute_targets)
    |> Enum.reduce(errors, fn key, acc ->
      [
        "type flow: state key \"#{key}\" is both string-built (append_string/format_string) AND " <>
          "arithmetic-computed (compute) — the key cycles string→number→string and will break. " <>
          "Keep the display string and the numeric value in SEPARATE keys (use cast_number to " <>
          "convert), or — if this is a calculator — use the Calculator COMPONENT instead of " <>
          "hand-building the state machine." | acc
      ]
    end)
  end

  defp collect_type_flow_errors(errors, _), do: errors

  # Flatten every inline step (sequence/conditional/dispatch/on_fire/do) into
  # one list of action maps for whole-AST scans.
  defp flatten_steps(actions) when is_list(actions) do
    Enum.flat_map(actions, &flatten_one/1)
  end

  defp flatten_one(%{} = a) do
    nested =
      List.wrap(a["steps"]) ++
        List.wrap(a["on_true"]) ++
        List.wrap(a["on_false"]) ++
        List.wrap(a["on_fire"]) ++
        List.wrap(a["do"]) ++
        case a["cases"] do
          cases when is_map(cases) -> cases |> Map.values() |> Enum.flat_map(&List.wrap/1)
          _ -> []
        end

    [a | nested |> Enum.filter(&is_map/1) |> Enum.flat_map(&flatten_one/1)]
  end

  defp flatten_one(_), do: []
  # ====================================================================
  # UNBOUND {placeholder} — a prompt_template / format_string template that
  # names {something} while the action declares no "fields" map to fill it.
  #
  # interpolate/3 substitutes {name} from "fields"; with no fields map the
  # placeholder is sent VERBATIM. For format_string that prints a literal
  # "{name}" on screen. For llm_prompt it is worse and invisible: the model
  # receives "…based on this idea: {idea}." — a prompt with the user's actual
  # input missing — and answers by asking what you meant. The action ran, the
  # target was written, no error anywhere, and the app looks like the LLM is
  # broken.
  #
  # The executor carries a scar from the near-miss ("A `fields` map used to be
  # ignored here, which sent the placeholders to the model verbatim") — that
  # fixed the case where fields EXISTS. This is the case where it is missing.
  #
  # Strict identifier-only match, so JSON braces inside a prompt (a schema
  # example like {"title": "…"}) never trip it.
  # ====================================================================
  @placeholder ~r/\{([a-zA-Z_][A-Za-z0-9_]*)\}/
  @templated_keys ~w(prompt_template template)

  defp collect_unbound_placeholder_errors(errors, actions) when is_map(actions) do
    Enum.reduce(actions, errors, fn {id, action}, acc ->
      Enum.reduce(@templated_keys, acc, fn key, inner ->
        with tmpl when is_binary(tmpl) <- get_in_action(action, key),
             names when names != [] <- placeholder_names(tmpl),
             declared <- declared_fields(action),
             [_ | _] = missing <- Enum.reject(names, &(&1 in declared)) do
          [placeholder_error(id, key, missing) | inner]
        else
          _ -> inner
        end
      end)
    end)
  end

  defp collect_unbound_placeholder_errors(errors, _actions), do: errors

  # Only the action's OWN template key — a nested step carrying its own
  # fields map is checked when the walk reaches it as its own action.
  defp get_in_action(action, key) when is_map(action), do: Map.get(action, key)
  defp get_in_action(_action, _key), do: nil

  defp placeholder_names(tmpl),
    do: @placeholder |> Regex.scan(tmpl) |> Enum.map(fn [_, n] -> n end) |> Enum.uniq()

  defp declared_fields(action) do
    case Map.get(action, "fields") do
      m when is_map(m) -> Map.keys(m)
      _ -> []
    end
  end

  defp placeholder_error(id, key, missing) do
    list = Enum.map_join(missing, ", ", &"{#{&1}}")

    "actions.#{id}: \"#{key}\" uses the placeholder(s) #{list}, but the action declares " <>
      "no matching \"fields\" entry — so the placeholder is sent through LITERALLY. On an " <>
      "llm_prompt that means the model is asked about \"{#{hd(missing)}}\" instead of the user's " <>
      "input, and it replies by asking what you meant; nothing errors. Two correct fixes: " <>
      "reference the binding INLINE in the template (\"…based on this idea: $local.my_draft\") " <>
      "— simplest and preferred — or declare it: \"fields\": {\"#{hd(missing)}\": \"$local.my_draft\"}."
  end

end
