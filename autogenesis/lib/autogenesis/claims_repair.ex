defmodule Autogenesis.ClaimsRepair do
  @moduledoc """
  SKELETON §1: infer the top-level `"claims"` pointer for a page that has a
  bring list and does not declare one.

  WHY A REPAIR AND NOT A READ-TIME GUESS. Guessing at read time is what the
  platform did for months, in three places, and it was wrong in all three:
  `EventBrief.unclaimed/1` never saw potluck (its rows carry "name", not a
  holder word) and mis-read gift-exchange (it picked "owner_name" over
  "claimed_by_name", so an unclaimed wishlist looked fully covered), and
  `Shape.has_claim_list?/1` proposed a bring list TO potluck. The same
  inference run ONCE, at build time, and written into the AST is strictly
  better: it is visible in the tree, the validator checks it, the host can
  edit it, and a wrong guess can be corrected instead of recurring on every
  read. Pages built before the pointer existed get lifted onto the contract
  by an evolve.

  Unambiguous, and idempotent (a second pass finds the pointer, no-ops).
  Two independent pieces of evidence before anything is written, the same
  discipline as `CollectionHydrationRepair`:

    * ONE-PER-ROW — a list whose rows carry a holder-shaped field AND an
      action that WRITES that field. A field nobody writes is not a claim.
    * QUOTA — a list whose rows carry a count field and an item field, AND a
      second list carrying a foreign key back to it plus a who-shaped field,
      AND an action that writes rows into that second list.

  Platform-owned lists are never inferred over: the RSVP, the vote rows, the
  expense ledger and the roster are components' own sources, and a pointer
  there would be a second reader of rows the platform already names.

  ## GOOD-CASE §0: the identity field

  A pointer that ALREADY exists is no longer left alone. It gains one thing
  it could not have had before the field existed: `holder_key` (or
  `via.who_key`), the field storing who claimed a row as an identity rather
  than a display name.

  Almost every claim action a model writes already stores both — "claimed_by"
  next to "claimed_by_name", "user_id" next to "name" — because the page
  needs the id to let somebody un-claim their own row. The platform simply
  had no way of being told which of the two was which, so it could name the
  people on a bring list and not address them.

  THE EVIDENCE IS PRECISE, and deliberately narrower than the rest of this
  module: not "some action writes caller_id somewhere on this list", but "the
  SAME action step that writes the holder / who field also writes
  `$context.caller_id` into exactly one other field". That step is the claim
  itself, so its two fields are the name and the key of one person. Anything
  ambiguous (two candidates in that step, none at all) is left undeclared,
  which costs a per-person reminder and never sends one to the wrong person.
  """

  # Fields that name who holds a row. Ordered: the most specific wins, so a
  # row carrying both "owner_name" and "claimed_by_name" reads correctly —
  # the exact bug the old heuristic's list ordering caused.
  @holder_fields ~w(claimed_by_name claimed_by taken_by run_by_name run_by assigned_to
                    holder claimer volunteer brought_by signed_up_by)

  # Fields that carry a row's label.
  @item_fields ~w(item title name label dish task job slot destination)

  # Fields that carry "how many of this do we need".
  @needed_fields ~w(needed seats spots slots qty_needed places)

  # Fields on a fill row that name the person.
  @who_fields ~w(user_name name claimed_by_name who member_name)

  # Never inferred over: platform components already name these.
  @reserved ~w(rsvps votes date_votes place_votes expenses settlements members participants
               roster messages posts comments needs)

  @row_writers ~w(collection_insert collection_upsert collection_update array_add array_push
                  array_upsert array_set_field collection_set_field)

  def repair(%{} = ast) do
    # Captured BEFORE inference: the release guard follows a DECLARATION only.
    declared? = is_map(Map.get(ast, "claims")) or match?([_ | _], Map.get(ast, "claims"))

    ast =
      case Map.get(ast, "claims") do
        # A declared pointer is authoritative and is never re-inferred — but it
        # may predate the identity field, so it is still offered one.
        %{} = pointer ->
          Map.put(ast, "claims", with_identity(pointer, ast))

        # DAYS-AND-SLOTS-PLAN §B7: several lists, each offered its identity
        # field; a list is never replaced by an inferred single pointer.
        [_ | _] = pointers ->
          Map.put(ast, "claims", Enum.map(pointers, fn
            %{} = p -> with_identity(p, ast)
            other -> other
          end))

        _ ->
          case infer(ast) do
            nil -> ast
            pointer -> Map.put(ast, "claims", with_identity(pointer, ast))
          end
      end

    # AFTER the identity field is settled: the guard needs it, and
    # with_identity may have just supplied it. DECLARED POINTERS ONLY — see
    # guard_releases/1.
    ast = if declared?, do: guard_releases(ast), else: ast

    board_identity(ast)
  end

  def repair(other), do: other

  # DAYS-AND-SLOTS-PLAN §B8 — AN APPOINTMENT BOARD SAYS WHO BOOKED IT.
  #
  # A `SlotBoard` is read as a commitment list with no pointer
  # (`Claims.board_specs/1`), and a booking can only be REMINDED when the
  # board names the field holding who took it as an identity (`who_key`).
  # Nearly every board's book action already writes `$context.caller_id`
  # somewhere on the row – the palette's writes it into "who" – so, like
  # `with_identity/2` beside it, this reads the ONE such field off the action
  # the board fires and declares it. Fill-when-absent only; a tie is not
  # evidence; nothing is ever guessed from a name.
  defp board_identity(ast) do
    actions = Map.get(ast, "actions") || %{}
    boards_named(ast, actions)
  end

  defp boards_named(%{"type" => "SlotBoard"} = node, actions) do
    node =
      with nil <- node["who_key"],
           id when is_binary(id) <- node["book_action"],
           %{} = action <- Map.get(actions, id),
           [field] <- caller_fields(action) do
        Map.put(node, "who_key", field)
      else
        _ -> node
      end

    Map.new(node, fn {k, v} -> {k, boards_named(v, actions)} end)
  end

  defp boards_named(%{} = m, actions), do: Map.new(m, fn {k, v} -> {k, boards_named(v, actions)} end)
  defp boards_named(l, actions) when is_list(l), do: Enum.map(l, &boards_named(&1, actions))
  defp boards_named(other, _actions), do: other

  # The fields an action (or its sequence's steps) writes $context.caller_id
  # into, once each.
  defp caller_fields(%{"type" => "sequence", "steps" => steps}) when is_list(steps),
    do: steps |> Enum.flat_map(&caller_fields/1) |> Enum.uniq()

  defp caller_fields(%{} = action) do
    ~w(update_payload value_source)
    |> Enum.flat_map(fn k ->
      case Map.get(action, k) do
        %{} = m -> for {f, "$context.caller_id"} <- m, do: f
        _ -> []
      end
    end)
    |> Enum.uniq()
  end

  defp caller_fields(_), do: []

  # Quota first: it is the more specific shape, and a quota page's parent list
  # often ALSO carries a holder-ish field that would match the weaker rule.
  defp infer(ast) do
    lists = lists_with_fields(ast)
    actions = Jason.encode!(Map.get(ast, "actions", %{}))

    infer_quota(lists, actions) || infer_one_per_row(lists, actions)
  end

  # ── the identity field (GOOD-CASE §0) ──────────────────────────────────────

  # Fill in `holder_key` / `via.who_key` when the page's own claim action
  # proves what it is. Never overwrites a declaration, and never guesses.
  defp with_identity(%{} = pointer, ast) do
    steps = steps_in(ast)

    cond do
      is_binary(pointer["holder"]) and not is_binary(pointer["holder_key"]) ->
        case identity_beside(steps, pointer["source"], pointer["holder"]) do
          nil -> pointer
          field -> Map.put(pointer, "holder_key", field)
        end

      is_map(pointer["via"]) and not is_binary(get_in(pointer, ["via", "who_key"])) ->
        via = pointer["via"]

        case identity_beside(steps, via["source"], via["who"]) do
          nil -> pointer
          field -> Map.put(pointer, "via", Map.put(via, "who_key", field))
        end

      true ->
        pointer
    end
  rescue
    _ -> pointer
  end

  defp with_identity(pointer, _ast), do: pointer

  # The one field, in a step that writes `name_field` into `list`, whose value
  # is $context.caller_id. Nil unless there is exactly one across every such
  # step — a tie is not evidence.
  defp identity_beside(steps, list, name_field) when is_binary(list) and is_binary(name_field) do
    steps
    |> Enum.filter(fn step ->
      (step["target"] == list or step["collection"] == list) and
        # The step must SET the holder, not create or clear the row. A page
        # seeds `"claimed_by_name": ""` on insert and blanks it again on
        # un-claim, and both of those steps sit on the same list — counting
        # them made gift-exchange ambiguous (the insert stamps the wish's
        # OWNER, the claim stamps the claimer) when the claim step alone says
        # it plainly.
        set?(Map.get(written_fields(step), name_field))
    end)
    |> Enum.flat_map(fn step ->
      for {k, v} <- written_fields(step), k != name_field, caller_id?(v), do: k
    end)
    |> Enum.uniq()
    |> case do
      [one] -> one
      _ -> nil
    end
  end

  defp identity_beside(_, _, _), do: nil

  # The row fields a step writes, as %{field => bound value}. `array_set_field`
  # writes one named field; everything else carries a map.
  defp written_fields(%{"field" => f, "value" => v}) when is_binary(f), do: %{f => v}
  defp written_fields(%{"value_source" => %{} = vs}), do: vs
  defp written_fields(%{"update_payload" => %{} = up}), do: up
  defp written_fields(_), do: %{}

  defp caller_id?("$context.caller_id"), do: true
  defp caller_id?(_), do: false

  defp set?(v) when is_binary(v), do: String.trim(v) != ""
  defp set?(_), do: false

  defp steps_in(ast) do
    (Map.get(ast, "actions") || %{})
    |> Map.values()
    |> Enum.flat_map(&steps_of/1)
    |> Enum.filter(&is_map/1)
  end

  # ── one-per-row ────────────────────────────────────────────────────────────

  defp infer_one_per_row(lists, actions) do
    Enum.find_value(lists, fn {name, fields} ->
      with holder when not is_nil(holder) <- first_of(@holder_fields, fields),
           item when not is_nil(item) <- first_of(@item_fields, fields),
           true <- writes_field?(actions, holder) do
        %{"source" => name, "item" => item, "holder" => holder}
        |> maybe_put("category", first_of(~w(room category kind course_label station type), fields -- [item]))
      else
        _ -> nil
      end
    end)
  end

  # ── quota ──────────────────────────────────────────────────────────────────

  defp infer_quota(lists, actions) do
    Enum.find_value(lists, fn {name, fields} ->
      with needed when not is_nil(needed) <- first_of(@needed_fields, fields),
           item when not is_nil(item) <- first_of(@item_fields, fields),
           {fill_name, key, who} <- fills_for(name, lists),
           true <- writes_into?(actions, fill_name) do
        %{
          "source" => name,
          "item" => item,
          "needed" => needed,
          "via" => %{"source" => fill_name, "key" => key, "who" => who}
        }
        |> maybe_put("category", first_of(~w(id kind category type), fields -- [item, needed]))
      else
        _ -> nil
      end
    end)
  end

  # A second list carrying a foreign key back at `parent` and a who-shaped
  # field. "courses" -> a list with "course_id"; "pickups" -> "pickup_id".
  # English plurals are not worth a rule here, so we try the few spellings a
  # generation actually produces and take whichever the fills list carries.
  defp fills_for(parent, lists) do
    keys = foreign_keys(parent)

    Enum.find_value(lists, fn {name, fields} ->
      if name != parent do
        with key when not is_nil(key) <- Enum.find(keys, &(&1 in fields)),
             who when not is_nil(who) <- first_of(@who_fields, fields) do
          {name, key, who}
        else
          _ -> nil
        end
      end
    end)
  end

  defp foreign_keys(name) do
    stems =
      [name]
      |> then(fn acc -> if String.ends_with?(name, "ies"), do: acc ++ [String.slice(name, 0..-4//1) <> "y"], else: acc end)
      |> then(fn acc -> if String.ends_with?(name, "es"), do: acc ++ [String.slice(name, 0..-3//1)], else: acc end)
      |> then(fn acc -> if String.ends_with?(name, "s"), do: acc ++ [String.slice(name, 0..-2//1)], else: acc end)
      |> Enum.uniq()

    Enum.map(stems, &(&1 <> "_id"))
  end

  # ── evidence in the actions ────────────────────────────────────────────────

  # A field is a claim field only if something writes it: as a "field" target
  # (array_set_field), or as a key of a value_source map.
  defp writes_field?(actions, field) do
    String.contains?(actions, ~s("field":"#{field}")) or
      String.contains?(actions, ~s("#{field}":)) or
      String.contains?(actions, ~s("field": "#{field}"))
  end

  defp writes_into?(actions, list) do
    Enum.any?(@row_writers, fn w ->
      String.contains?(actions, ~s("type":"#{w}")) or String.contains?(actions, ~s("type": "#{w}"))
    end) and
      (String.contains?(actions, ~s("collection":"#{list}")) or
         String.contains?(actions, ~s("target":"#{list}")) or
         String.contains?(actions, ~s("collection": "#{list}")) or
         String.contains?(actions, ~s("target": "#{list}")))
  end

  # ── the lists a page owns, with the field names of their rows ──────────────

  defp lists_with_fields(ast) do
    from_schemas =
      for {name, %{"fields" => %{} = f}} <- Map.get(ast, "schemas") || %{},
          name not in @reserved,
          do: {name, Map.keys(f)}

    written = fields_written_by_actions(ast)

    from_state =
      for {name, rows} <- Map.get(ast, "state") || %{},
          name not in @reserved,
          is_list(rows) do
        seeded =
          case Enum.filter(rows, &is_map/1) do
            [row | _] -> Map.keys(row)
            [] -> []
          end

        {name, Enum.uniq(seeded ++ Map.get(written, name, []))}
      end

    # Schemas first: a collection-backed list describes itself fully, while a
    # seeded row only shows the fields the seed happened to set — and a list
    # seeded [] shows none at all, which is why the actions are read too.
    (from_schemas ++ from_state)
    |> Enum.reject(fn {_name, fields} -> fields == [] end)
    |> Enum.uniq_by(fn {name, _} -> name end)
  end

  # {list name => [field names]} from every action that writes rows into it:
  # a value_source map names the row's fields, an array_set_field names one.
  defp fields_written_by_actions(ast) do
    (Map.get(ast, "actions") || %{})
    |> Map.values()
    |> Enum.flat_map(&steps_of/1)
    |> Enum.reduce(%{}, fn step, acc ->
      list = step["target"] || step["collection"]

      fields =
        case step do
          %{"value_source" => %{} = vs} -> Map.keys(vs)
          %{"field" => f} when is_binary(f) -> [f]
          _ -> []
        end

      if is_binary(list) and fields != [] and list not in @reserved,
        do: Map.update(acc, list, fields, &Enum.uniq(&1 ++ fields)),
        else: acc
    end)
  end

  # ── the release guard ──────────────────────────────────────────────────────

  # A RELEASE clears the holder field back to empty, and its precondition is
  # OWNERSHIP rather than emptiness — the claim side's compare-and-set is the
  # mirror of it. Sep 2026: eight of the eleven releases in the corpus shipped
  # with NO guard at all, so any guest could free a row they did not hold; and
  # two of the three that carried one omitted `own_field`, which RESOLVES TO
  # "created_by" — a column a row written by array_update does not have. So the
  # server refused the row's own holder and the renderer hid the control from
  # the one person allowed to press it. One rule closes both directions.
  #
  # WHY A REPAIR. The fix is deterministic — the pointer already names the
  # identity field — so a validator would spend a fix_code pass (a model call)
  # teaching the builder something the platform can simply write. Same argument
  # as EventDayRepair, and the same layer as ManagedListRepair beside it.
  #
  # FILL-WHEN-ABSENT ONLY. A declared own_field is a declaration and is never
  # overwritten; a WRONG one is the corpus guard's business (array_guard_test),
  # because correcting it needs intent this pass does not have.
  #
  # AND ONLY ON A DECLARED POINTER. This module also INFERS one for a page that
  # has a claim-shaped list and never declared it — but an inferred pointer is
  # the platform's GUESS about what a list is for, made from field names and
  # action shapes, and an authorization boundary must not move on a guess.
  # Declaring "claims" is the page saying these rows belong to somebody;
  # until it says so, there is nothing to enforce and no basis for deciding
  # whose row it is. The doctrine keeps a deliberate exception for the shape
  # that genuinely has no owners — "lists the whole group curates together
  # (a family grocery list) — omit own_only there on purpose" — and that
  # exception is a SHAPE, not any shipped template: nothing in the offerable
  # corpus is currently an example of it.
  defp guard_releases(%{"claims" => [_ | _] = pointers} = ast),
    do: pointers |> Enum.filter(&is_map/1) |> Enum.reduce(ast, &guard_one(&2, &1))

  defp guard_releases(%{"claims" => %{} = pointer} = ast), do: guard_one(ast, pointer)
  defp guard_releases(ast), do: ast

  defp guard_one(ast, pointer) do
    via = pointer["via"] || %{}
    holder = pointer["holder"] || via["who"]
    key = pointer["holder_key"] || via["who_key"]

    # NOTHING WITHOUT AN IDENTITY FIELD: stamping own_only with no own_field is
    # exactly how the bug above is manufactured.
    if is_binary(holder) and holder != "" and is_binary(key) and key != "" do
      actions = Map.get(ast, "actions", %{})
      ids = release_action_ids(actions, holder)

      ast
      |> Map.put("actions", stamp_actions(actions, ids, holder, key))
      |> Map.put("screens", stamp_controls(Map.get(ast, "screens", %{}), ids, key))
    else
      ast
    end
  end

  # Host-gated actions are left alone: a host clearing a row is looking
  # straight at it, which is showcase-day's owner_only clear_slot.
  defp release_action_ids(actions, holder) do
    for {id, a} <- actions,
        is_map(a),
        a["owner_only"] != true,
        a["host_only"] != true,
        Enum.any?(steps_of(a), &release_step?(&1, holder)),
        do: id
  end

  defp release_step?(%{"type" => t, "update_payload" => %{} = up}, holder)
       when t in ["array_update", "collection_update"],
       do: Map.has_key?(up, holder) and up[holder] in [nil, ""]

  defp release_step?(_, _), do: false

  defp stamp_actions(actions, ids, holder, key) do
    Map.new(actions, fn
      {id, a} when is_map(a) -> {id, if(id in ids, do: stamp_steps(a, holder, key), else: a)}
      other -> other
    end)
  end

  defp stamp_steps(%{"steps" => steps} = a, holder, key) when is_list(steps),
    do: Map.put(a, "steps", Enum.map(steps, &stamp_one(&1, holder, key)))

  defp stamp_steps(a, holder, key), do: stamp_one(a, holder, key)

  # Only the step that RELEASES — a sequence's other writes are not this.
  defp stamp_one(s, holder, key) do
    if release_step?(s, holder),
      do: s |> Map.put_new("own_only", true) |> Map.put_new("own_field", key),
      else: s
  end

  # Both sides, or the page offers a control the server refuses.
  defp stamp_controls(node, ids, key) when is_map(node) do
    node = if node["action_id"] in ids, do: gate(node, key), else: node

    node =
      case node["actions"] do
        l when is_list(l) ->
          Map.put(node, "actions", Enum.map(l, fn
            e when is_map(e) -> if e["action_id"] in ids, do: gate(e, key), else: e
            e -> e
          end))

        _ ->
          node
      end

    Map.new(node, fn {k, v} -> {k, stamp_controls(v, ids, key)} end)
  end

  defp stamp_controls(l, ids, key) when is_list(l), do: Enum.map(l, &stamp_controls(&1, ids, key))
  defp stamp_controls(v, _ids, _key), do: v

  defp gate(n, key), do: n |> Map.put_new("own_only", true) |> Map.put_new("own_field", key)

  defp steps_of(%{"steps" => steps} = a) when is_list(steps),
    do: [a | Enum.flat_map(steps, &steps_of/1)]

  defp steps_of(%{} = a), do: [a]
  defp steps_of(_), do: []

  defp first_of(candidates, fields), do: Enum.find(candidates, &(&1 in fields))

  defp maybe_put(map, _k, nil), do: map
  defp maybe_put(map, k, v), do: Map.put(map, k, v)
end
