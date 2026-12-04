defmodule Autogenesis.ActionExecutor.Derivations do
  @moduledoc """
  Derived keys: every compute_derivation/2 clause (dashboard deep-dives, series, aggregates) and their number helpers.

  Split out of `Autogenesis.ActionExecutor` (CLEANUP-PLAN, section 7). The
  action vocabulary itself — every `do_execute/4` clause, in order — stays there.
  """


  # array_filter WITH an operator. Same shape as basic array_filter but adds
  # `op` (eq | neq | contains | gt | gte | lt | lte | in | between) against
  # `match_value` (resolved). This is what gives apps real search (contains) and
  # range filters without any expression language.
  def compute_derivation(%{"from" => "array_filter", "source" => src, "op" => op} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    field = spec["match_key"]
    raw = Autogenesis.ActionExecutor.Values.resolve_action_value(spec["match_value"], state, nil)

    cond do
      is_nil(field) or (not blank_literal?(spec) and Autogenesis.ActionExecutor.Eval.normalize_filter_value(raw) == :all) ->
        {:ok, list}

      true ->
        {:ok,
         Enum.filter(list, fn item ->
           is_map(item) and any_field_match?(item, field, &compare(&1, op, raw))
         end)}
    end
  end

  # array_filter: same shape as the array_filter_to action.
  def compute_derivation(%{"from" => "array_filter", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    match_key = spec["match_key"]
    match_value = Autogenesis.ActionExecutor.Values.resolve_action_value(spec["match_value"], state, nil)

    cond do
      is_nil(match_key) ->
        {:ok, list}

      not blank_literal?(spec) and
          Autogenesis.ActionExecutor.Eval.normalize_filter_value(match_value) == :all ->
        {:ok, list}

      true ->
        filtered =
          Enum.filter(list, fn item ->
            is_map(item) and
              any_field_match?(item, match_key, &Autogenesis.ActionExecutor.Eval.filter_eq?(&1, match_value))
          end)

        {:ok, filtered}
    end
  end

  # array_filter's match_key may be a LIST of fields — the row matches when
  # ANY of them does. The either-side pattern ("Miami plays" = home_team OR
  # away_team contains Miami) as ONE derived key instead of two lists + tabs.
  defp any_field_match?(item, keys, fun) when is_list(keys),
    do: Enum.any?(keys, fn k -> fun.(Map.get(item, k)) end)

  defp any_field_match?(item, key, fun), do: fun.(Map.get(item, key))

  # mine: the current caller's OWN rows — "Mine is a filter on the viewer" as a
  # one-liner instead of a hand-wired array_filter on created_by == caller_id (the
  # multi-user rule models most often get wrong). Filters `source` to records the
  # caller created (auto-stamped `created_by` vs $context.caller_id). Optional
  # `match_key`/`match_value` narrows further, and a `where` clause still applies —
  # so "my open tasks" is one derived key. Returns the LIST; wrap with array_count/
  # array_sum (or a Match/Stat) for per-person stats.
  #
  # `field` names a DIFFERENT ownership column ("user_id", "voter_id",
  # "customer_token", "owner_id"). It exists because the hand-rolled alternative
  # is actively unsafe, not merely verbose: array_filter treats an empty
  # match_value as "match everything" (normalize_filter_value/1), so
  # {match_key: "user_id", match_value: "$context.caller_id"} returns EVERY row
  # to a viewer whose caller_id is blank — a preview socket, a guest before
  # claim. "My submissions" quietly becomes everyone's. This clause compares
  # strictly, so no caller means no rows: it fails CLOSED, which is the only
  # acceptable direction for an identity filter.
  #
  # `invert: true` is the other half — "everyone BUT me" (a partner list, other
  # people's wishes), which had the same fail-open hazard through op:"neq".
  #
  # TRUST NOTE: the default `created_by` is server-stamped and unforgeable.
  # A custom `field` is only as trustworthy as the action that wrote it — it
  # scopes the VIEW honestly, but it is not an authorization boundary. Guard
  # writes with own_only / host_only as usual.
  def compute_derivation(%{"from" => "mine", "source" => src} = spec, state) do
    caller = get_in(state, ["$context", "caller_id"])
    owner_field = if is_binary(spec["field"]), do: spec["field"], else: "created_by"
    invert? = spec["invert"] == true

    list =
      Map.get(state, src, [])
      |> List.wrap()
      |> Enum.filter(fn item ->
        is_map(item) and
          (scalar(Map.get(item, owner_field)) == scalar(caller)) != invert?
      end)
      |> apply_where(spec, state)

    list =
      case spec["match_key"] do
        k when is_binary(k) ->
          mv = Autogenesis.ActionExecutor.Values.resolve_action_value(spec["match_value"], state, nil)
          Enum.filter(list, fn item -> is_map(item) and Autogenesis.ActionExecutor.Eval.filter_eq?(Map.get(item, k), mv) end)

        _ ->
          list
      end

    {:ok, list}
  end

  def compute_derivation(%{"from" => "array_count", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    {:ok, length(list)}
  end

  # array_sort: a sorted copy of a source array (the derivation twin of the
  # array_sort action). Accepts `key` or `sort_by`; order asc|desc. A missing key
  # leaves order untouched. Erlang term ordering handles mixed/nil safely.
  def compute_derivation(%{"from" => "array_sort", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap()
    key = spec["key"] || spec["sort_by"]
    order = spec["order"] || "asc"

    sorted =
      if is_binary(key) do
        Enum.sort_by(list, fn item -> if is_map(item), do: Map.get(item, key), else: item end)
      else
        list
      end

    {:ok, if(order == "desc", do: Enum.reverse(sorted), else: sorted)}
  end

  # array_date_filter: keep rows whose `field` (an ISO date/datetime) falls in a
  # relative window vs today — the "what's coming up / due today / overdue" view.
  #   window: "today" | "upcoming" (>= today) | "past" (< today) | "next_7_days".
  # Comparison is date-only (time ignored), so a 3pm pickup still counts as today.
  # Rows with a missing/unparseable date are dropped.
  def compute_derivation(%{"from" => "array_date_filter", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    field = spec["field"] || "at"
    window = spec["window"] || "upcoming"
    today = Autogenesis.ActionExecutor.Dates.local_today()

    filtered =
      Enum.filter(list, fn item ->
        is_map(item) and Autogenesis.ActionExecutor.Dates.date_in_window?(Autogenesis.ActionExecutor.Dates.to_local_date(Map.get(item, field)), today, window)
      end)

    {:ok, filtered}
  end

  # array_find: the FIRST item whose match_key equals match_value (or nil).
  # Used for detail screens — e.g. selected_post = find posts where id == the
  # navigated param. match_value resolves $local/$state/etc.
  # array_find — the matching ROW, or with "field" ONE VALUE off it, with
  # "default" covering both no-match and a missing field. The field/default
  # pair was model-invented (build 425 wrote it twice, correctly — a
  # current-speaker name and a per-person total) against an engine that
  # silently returned the whole row: a Heading printed "{id: me, name: ...}"
  # and a | duration over a Map rendered "0s", with no error anywhere —
  # derivation KINDS are validated, per-kind params are not. The invented
  # spelling has exactly one sensible meaning, so the engines learned it
  # rather than a validator banning it. Without "field" the behavior is
  # byte-identical to before (row or nil→default), so every existing
  # editing_<x> prefill keeps working.
  def compute_derivation(%{"from" => "array_find", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap()
    match_key = spec["match_key"]
    match_value = Autogenesis.ActionExecutor.Values.resolve_action_value(spec["match_value"], state, nil)

    found =
      if is_nil(match_key) or match_value in [nil, ""] do
        nil
      else
        Enum.find(list, fn item ->
          is_map(item) and scalar(Map.get(item, match_key)) == scalar(match_value)
        end)
      end

    value =
      case {found, spec["field"]} do
        {nil, _} -> Map.get(spec, "default")
        {row, f} when is_binary(f) and f != "" -> Map.get(row, f, Map.get(spec, "default"))
        {row, _} -> row
      end

    {:ok, value}
  end

  def compute_derivation(%{"from" => "array_count_where", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    match_key = spec["match_key"]
    match_value = Autogenesis.ActionExecutor.Values.resolve_action_value(spec["match_value"], state, nil)

    count =
      Enum.count(list, fn item ->
        is_map(item) and scalar(Map.get(item, match_key)) == scalar(match_value)
      end)

    {:ok, count}
  end

  def compute_derivation(
         %{"from" => "array_sum", "source" => src, "field" => field} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)

    sum =
      Enum.reduce(list, 0, fn item, acc ->
        val = if is_map(item), do: Map.get(item, field), else: nil
        acc + parse_number(val)
      end)

    {:ok, sum}
  end

  def compute_derivation(
         %{"from" => "array_avg", "source" => src, "field" => field} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)

    case list do
      [] ->
        {:ok, 0}

      _ ->
        total =
          Enum.reduce(list, 0, fn item, acc ->
            val = if is_map(item), do: Map.get(item, field), else: nil
            acc + parse_number(val)
          end)

        {:ok, total / length(list)}
    end
  end

  def compute_derivation(%{"from" => "array_max", "source" => src, "field" => field}, state) do
    list = Map.get(state, src, []) |> List.wrap()

    values =
      list
      |> Enum.map(fn item -> if is_map(item), do: parse_number(Map.get(item, field)), else: 0 end)

    case values do
      [] -> {:ok, 0}
      _ -> {:ok, Enum.max(values)}
    end
  end

  def compute_derivation(%{"from" => "array_min", "source" => src, "field" => field}, state) do
    list = Map.get(state, src, []) |> List.wrap()

    values =
      list
      |> Enum.map(fn item -> if is_map(item), do: parse_number(Map.get(item, field)), else: 0 end)

    case values do
      [] -> {:ok, 0}
      _ -> {:ok, Enum.min(values)}
    end
  end

  # date_diff: whole-unit distance between two dates. `from`/`to` resolve paths
  # (or literals); `to` defaults to now. Positive when `to` is after `from`.
  # unit: days (default) | hours | minutes | seconds | weeks. This is the
  # primitive behind countdowns, "due in N days", streaks — bounded date math,
  # not an interpreter. NOT a clock: derivations recompute per dispatch, so a
  # `to`-defaulting-to-now spec is frozen between dispatches. A live elapsed
  # display is the Timer component's `since` mode (renderer-owned ticking);
  # durable "how long did it take" is the date_diff ACTION at end time.
  def compute_derivation(%{"from" => "date_diff"} = spec, state) do
    a = parse_datetime(Autogenesis.ActionExecutor.Values.resolve_action_value(spec["from_date"] || spec["start"], state, nil))

    b =
      case spec["to"] do
        nil -> Autogenesis.ActionExecutor.Dates.now()
        to -> parse_datetime(Autogenesis.ActionExecutor.Values.resolve_action_value(to, state, nil))
      end

    cond do
      is_nil(a) or is_nil(b) ->
        {:ok, 0}

      true ->
        secs = DateTime.diff(b, a, :second)

        value =
          case spec["unit"] do
            "seconds" -> secs
            "hours" -> div(secs, 3600)
            "minutes" -> div(secs, 60)
            "weeks" -> div(secs, 604_800)
            _ -> div(secs, 86_400)
          end

        {:ok, value}
    end
  end

  # array_group_by: returns [%{"key" => k, "items" => [...]}], so a UI can render
  # grouped sections (a List over the groups, each with a nested List of items).
  def compute_derivation(%{"from" => "array_group_by", "source" => src, "key" => key}, state) do
    list = Map.get(state, src, []) |> List.wrap()

    groups =
      list
      |> Enum.group_by(fn item -> if is_map(item), do: Map.get(item, key), else: nil end)
      |> Enum.map(fn {k, items} -> %{"key" => k, "items" => items} end)

    {:ok, groups}
  end

  # array_paginate: a page-sized slice. `page` (1-based) and `per_page` resolve
  # paths/literals — bind a SegmentedControl/Stepper to $local.page for paging.
  def compute_derivation(%{"from" => "array_paginate", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap()
    per = max(Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(spec["per_page"] || 10, state, nil)) |> trunc(), 1)
    page = max(Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(spec["page"] || 1, state, nil)) |> trunc(), 1)
    {:ok, Enum.slice(list, (page - 1) * per, per)}
  end

  # array_group_count: count rows per distinct value of `key`, returning
  # [%{"label" => v, "value" => n}] — exactly the shape Chart wants. This is the
  # declarative answer to "tasks by status" / "deals by stage" category charts,
  # so the LLM never has to assemble chart series by hand. Optional "labels"
  # fixes the order/spelling of buckets (so empty buckets still show as 0).
  def compute_derivation(
         %{"from" => "array_group_count", "source" => src, "key" => key} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)

    counts =
      Enum.reduce(list, %{}, fn item, acc ->
        k = if is_map(item), do: scalar(Map.get(item, key, "")), else: ""
        Map.update(acc, k, 1, &(&1 + 1))
      end)

    series =
      case spec["labels"] do
        labels when is_list(labels) ->
          Enum.map(labels, fn l ->
            %{"label" => to_string(l), "value" => Map.get(counts, to_string(l), 0)}
          end)

        _ ->
          counts |> Enum.map(fn {k, n} -> %{"label" => k, "value" => n} end)
      end

    {:ok, series}
  end

  # array_group_agg: group rows by `key`, then aggregate `field` per group with
  # `op` (sum | avg | min | max | count) → [{label, value}]. The dashboard
  # workhorse: revenue by region, hours by project, points by assignee. Omit
  # `field` to count. Optional "labels" fixes bucket order/spelling.
  def compute_derivation(
         %{"from" => "array_group_agg", "source" => src, "key" => key} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    field = spec["field"]
    op = spec["op"] || "sum"

    groups =
      Enum.reduce(list, %{}, fn item, acc ->
        if is_map(item) do
          k = scalar(Map.get(item, key, ""))
          v = if field, do: parse_number(Map.get(item, field)), else: 1
          Map.update(acc, k, [v], &[v | &1])
        else
          acc
        end
      end)

    series = Enum.map(groups, fn {k, vs} -> %{"label" => k, "value" => Autogenesis.ActionExecutor.Eval.aggregate(op, vs)} end)

    series =
      case spec["labels"] do
        labels when is_list(labels) ->
          Enum.map(labels, fn l ->
            Enum.find(
              series,
              %{"label" => to_string(l), "value" => 0},
              &(&1["label"] == to_string(l))
            )
          end)

        _ ->
          series
      end

    {:ok, series}
  end

  # array_group_argmax: group rows by `key`, then within each group aggregate
  # `field` per `subkey` with `op` (sum|avg|min|max|count, default sum) and return
  # the SUBKEY with the highest aggregate — the per-group WINNER. Output
  # [%{"label" => <key>, "winner" => <subkey>, "value" => <agg>}], one row per
  # outer group in first-seen order. Ties resolve to the first subkey seen. Omit
  # `field` to argmax by COUNT. The declarative "who won each round / top rep per
  # region / best-selling item per category" — what array_group_agg can't do
  # (it yields one value per group, never WHICH row won it). "where" pre-filters
  # like the other aggregates. Mirrors the Dart engine.
  def compute_derivation(
         %{"from" => "array_group_argmax", "source" => src, "key" => key, "subkey" => subkey} =
           spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    field = spec["field"]
    op = spec["op"] || "sum"

    # outer key -> {inner-subkey-order, %{subkey => [values]}}, preserving
    # first-seen order of both so the tie-break (first subkey seen) is stable.
    {order, groups} =
      Enum.reduce(list, {[], %{}}, fn item, {ord, acc} ->
        if is_map(item) do
          k = scalar(Map.get(item, key, ""))
          sk = scalar(Map.get(item, subkey, ""))
          v = if field, do: parse_number(Map.get(item, field)), else: 1
          ord = if k in ord, do: ord, else: ord ++ [k]
          {sorder, smap} = Map.get(acc, k, {[], %{}})
          sorder = if sk in sorder, do: sorder, else: sorder ++ [sk]
          smap = Map.update(smap, sk, [v], &[v | &1])
          {ord, Map.put(acc, k, {sorder, smap})}
        else
          {ord, acc}
        end
      end)

    rows =
      Enum.map(order, fn k ->
        {sorder, smap} = Map.get(groups, k)

        {winner, value} =
          Enum.reduce(sorder, {nil, nil}, fn sk, {bw, bv} ->
            av = Autogenesis.ActionExecutor.Eval.aggregate(op, Map.get(smap, sk, []))
            if is_nil(bv) or av > bv, do: {sk, av}, else: {bw, bv}
          end)

        %{"label" => k, "winner" => winner, "value" => value}
      end)

    {:ok, rows}
  end

  # array_compute_field: map each row, adding target_field = a (op) b, where b
  # is another field name or a literal number. op: mul (default) | add | sub |
  # div. Powers computed table columns (subtotal = qty*price, days_left, etc.)
  # without an expression interpreter.
  def compute_derivation(
         %{"from" => "array_compute_field", "source" => src, "target_field" => tf} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap()
    op = spec["op"] || "mul"
    a = spec["a"]
    b = spec["b"]
    compare_op? = op in ~w(eq neq gt gte lt lte contains)

    rows =
      Enum.map(list, fn item ->
        if is_map(item) do
          val =
            if compare_op? do
              # comparison op -> a 1/0 flag column (e.g. is_correct = choice eq answer_key)
              if compare(Map.get(item, a), op, compute_operand(b, item, state)), do: 1, else: 0
            else
              Autogenesis.ActionExecutor.Eval.row_op(op, parse_number(Map.get(item, a)), Autogenesis.ActionExecutor.Eval.field_or_num(b, item, state))
            end

          Map.put(item, tf, val)
        else
          item
        end
      end)

    {:ok, rows}
  end

  # array_lookup_field — a LEFT JOIN that enriches each source row with a field
  # pulled from a matching row in another array. The keystone for relational
  # patterns: pick'em picks + their question's answer key, orders + product
  # names, comments + author info. Spec: source, lookup_source, source_key
  # (defaults "id"), lookup_key, bring (field to copy), as (alias, defaults bring).
  def compute_derivation(
         %{
           "from" => "array_lookup_field",
           "source" => src,
           "lookup_source" => lsrc,
           "lookup_key" => lkey,
           "bring" => bring
         } = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap()
    lookup = Map.get(state, lsrc, []) |> List.wrap()
    source_key = spec["source_key"] || "id"
    as = spec["as"] || bring
    # Optional "default" fills a MISS (no matching lookup row, or a null brought
    # value) so callers stop appending a no-op array_compute_field op:add b:0 just
    # to coerce null -> 0. Absent → nil, exactly as before (backward compatible).
    default = Map.get(spec, "default")

    index =
      Enum.reduce(lookup, %{}, fn r, acc ->
        if is_map(r), do: Map.put(acc, scalar(Map.get(r, lkey)), Map.get(r, bring)), else: acc
      end)

    rows =
      Enum.map(list, fn item ->
        if is_map(item) do
          v = Map.get(index, scalar(Map.get(item, source_key)))
          Map.put(item, as, if(is_nil(v), do: default, else: v))
        else
          item
        end
      end)

    {:ok, rows}
  end

  # score_picks — THE pick'em / prediction scoreboard in ONE derivation, collapsing
  # the fragile 3-link join (lookup answer key -> compute is_hit -> group_agg) that
  # prediction-pool hand-built. Given picks (each a {group_key, question ref, choice})
  # and an answer source (each question row carrying the correct answer), it grades
  # every pick against the answer key, groups by player, and returns per-player
  # standings sorted best-first: [{"key","name","score","total"}]. Keys on the
  # player ID (group_key) with the name denormalized — never on the display name.
  # "total" is the picks that were GRADED: those on a question with an answer.
  #   {"from":"score_picks","source":"picks","answer_source":"categories",
  #    "pick_question_key":"category_id","question_id_key":"id",
  #    "pick_choice_key":"choice","answer_field":"answer",
  #    "group_key":"player_id","name_key":"player_name"}
  def compute_derivation(
         %{"from" => "score_picks", "source" => src, "answer_source" => asrc} = spec,
         state
       ) do
    picks =
      Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state) |> Enum.filter(&is_map/1)

    answers = Map.get(state, asrc, []) |> List.wrap()
    q_id_key = spec["question_id_key"] || "id"
    answer_field = spec["answer_field"] || spec["answer_key"] || "answer"
    pick_q_key = spec["pick_question_key"] || "question_id"
    pick_choice_key = spec["pick_choice_key"] || "choice"
    group_key = spec["group_key"] || "player_id"
    name_key = spec["name_key"] || "player_name"

    # Only a question with a real answer grades anything. A blank answer is
    # "no result yet", and a pick on a question with no answer – or on one
    # that is gone – is not counted at all, in the score or the total
    # (MANUAL-LIFECYCLE-AUDIT F54, Oct 12 2026: a blank pick against a blank
    # answer scored a point before any result existed, and a removed fixture
    # kept its picks in the total). Mirrored in the app's engine.
    answer_index =
      Enum.reduce(answers, %{}, fn q, acc ->
        with true <- is_map(q),
             ans when ans != "" <- scalar(Map.get(q, answer_field)) do
          Map.put(acc, scalar(Map.get(q, q_id_key)), ans)
        else
          _ -> acc
        end
      end)

    rows =
      picks
      |> Enum.filter(&Map.has_key?(answer_index, scalar(Map.get(&1, pick_q_key))))
      |> Enum.group_by(fn p -> scalar(Map.get(p, group_key)) end)
      |> Enum.map(fn {gid, ps} ->
        hits =
          Enum.count(ps, fn p ->
            choice = scalar(Map.get(p, pick_choice_key))
            choice != "" and choice == Map.get(answer_index, scalar(Map.get(p, pick_q_key)))
          end)

        name =
          ps
          |> Enum.map(fn p -> Map.get(p, name_key) end)
          |> Enum.find(fn v -> is_binary(v) and v != "" end)

        %{"key" => gid, "name" => name || to_string(gid), "score" => hits, "total" => length(ps)}
      end)
      |> Enum.sort_by(& &1["score"], :desc)

    {:ok, rows}
  end

  # For array_compute_field comparison ops, `b` is EITHER a $-binding resolved
  # against live state ("$state.current_question.correct_answer" — the natural
  # way to grade rows against a shared answer key), a field on the row, or a
  # literal value (kept RAW so string equality works, e.g. choice == answer_key).
  # $-bindings resolve FIRST: "$state.x" can never be a row field name, and
  # comparing against the unresolved binding string silently zeroes the column.
  defp compute_operand("$" <> _ = b, _item, state),
    do: Autogenesis.ActionExecutor.Values.resolve_action_value(b, state, nil)

  defp compute_operand(b, item, _state) when is_binary(b) and is_map(item),
    do: if(Map.has_key?(item, b), do: Map.get(item, b), else: b)

  defp compute_operand(b, _item, _state), do: b

  # array_time_bucket: bucket rows by a date field into day/week/month, then
  # aggregate (default count) → chronologically-sorted [{label, value}]. The
  # trend-line shape: signups per day, revenue per month.
  def compute_derivation(
         %{"from" => "array_time_bucket", "source" => src, "date_field" => df} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap()
    unit = spec["unit"] || "day"
    field = spec["field"]
    op = spec["op"] || "count"

    buckets =
      Enum.reduce(list, %{}, fn item, acc ->
        raw = if is_map(item), do: Map.get(item, df), else: nil

        case Autogenesis.ActionExecutor.Eval.bucket_key(Autogenesis.ActionExecutor.Dates.shift_local(parse_datetime(raw)), unit) do
          nil ->
            acc

          bk ->
            v = if field, do: parse_number(Map.get(item, field)), else: 1
            Map.update(acc, bk, [v], &[v | &1])
        end
      end)

    series =
      buckets
      |> Enum.map(fn {bk, vs} -> %{"label" => bk, "value" => Autogenesis.ActionExecutor.Eval.aggregate(op, vs)} end)
      |> Enum.sort_by(& &1["label"])

    {:ok, series}
  end

  # array_concat: UNION of two or more arrays, in declared order — the one
  # previously-missing way to merge lists declaratively ("me + the roster",
  # a combined activity feed, staples + this week's list). Each entry in
  # "sources" is a bare state/derived key; non-list values are skipped rather
  # than wrapped, so a half-loaded source degrades to the lists that exist.
  #   "everyone": {"from":"array_concat","sources":["members","buddies"]}
  def compute_derivation(%{"from" => "array_concat", "sources" => sources}, state)
       when is_list(sources) do
    merged =
      sources
      |> Enum.filter(&is_binary/1)
      |> Enum.flat_map(fn key ->
        case Map.get(state, key) do
          l when is_list(l) -> l
          _ -> []
        end
      end)

    {:ok, merged}
  end

  # map_lookup: map a value through a fixed dictionary (with optional default).
  # The declarative answer to "status -> label/tone" without logic in the tree.
  def compute_derivation(%{"from" => "map_lookup", "cases" => cases} = spec, state) do
    key = Autogenesis.ActionExecutor.Values.resolve_action_value(spec["value"] || spec["source"], state, nil) |> scalar()
    {:ok, Map.get(cases, key, spec["default"])}
  end

  # ====================================================================
  # DEEP-DIVE DERIVATIONS (dashboards) — pure over an in-state array.
  # ====================================================================

  # array_cumulative: running total of `field` (default "value") over the list,
  # in order → [{label, value: running}]. For cumulative line/area charts.
  def compute_derivation(%{"from" => "array_cumulative", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    field = spec["field"] || "value"
    label_field = spec["label_field"] || "label"

    {series, _} =
      Enum.map_reduce(list, 0, fn item, acc ->
        v = if is_map(item), do: parse_number(Map.get(item, field)), else: 0
        running = acc + v
        label = if is_map(item), do: Map.get(item, label_field, ""), else: ""
        {%{"label" => label, "value" => running}, running}
      end)

    {:ok, series}
  end

  # array_top_n: sort rows by `field` (order: desc default | asc), keep first `n`
  # (default 5). Returns the ORIGINAL rows (feed a List/Table/Chart).
  def compute_derivation(
         %{"from" => "array_top_n", "source" => src, "field" => field} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    n = Autogenesis.ActionExecutor.Dates.to_int(spec["n"] || spec["limit"] || 5)
    valuer = fn item -> if is_map(item), do: parse_number(Map.get(item, field)), else: 0 end

    sorted =
      if spec["order"] == "asc",
        do: Enum.sort_by(list, valuer, &<=/2),
        else: Enum.sort_by(list, valuer, &>=/2)

    {:ok, Enum.take(sorted, max(n, 0))}
  end

  # array_distinct_count: number of distinct values of `key`. KPI ("12 clients").
  def compute_derivation(
         %{"from" => "array_distinct_count", "source" => src, "key" => key} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)

    count =
      list
      |> Enum.map(fn item -> if is_map(item), do: scalar(Map.get(item, key)), else: "" end)
      |> Enum.uniq()
      |> length()

    {:ok, count}
  end

  # array_median: median (or `percentile`, 0-100) of `field`. Robust vs outliers.
  def compute_derivation(
         %{"from" => "array_median", "source" => src, "field" => field} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)

    vals =
      list
      |> Enum.map(fn i -> if is_map(i), do: parse_number(Map.get(i, field)), else: 0 end)
      |> Enum.sort()

    {:ok, Autogenesis.ActionExecutor.Dates.percentile_of(vals, parse_number(spec["percentile"] || 50))}
  end

  # array_histogram: bucket numeric `field` into `bins` (default 8) equal-width
  # buckets → [{label: "lo–hi", value: count}]. Distribution at a glance.
  def compute_derivation(
         %{"from" => "array_histogram", "source" => src, "field" => field} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)

    vals =
      list |> Enum.map(fn i -> if is_map(i), do: parse_number(Map.get(i, field)), else: 0 end)

    case vals do
      [] ->
        {:ok, []}

      _ ->
        bins = max(Autogenesis.ActionExecutor.Dates.to_int(spec["bins"] || 8), 1)
        lo = Enum.min(vals)
        hi = Enum.max(vals)
        width = if hi > lo, do: (hi - lo) / bins, else: 1.0

        series =
          for b <- 0..(bins - 1) do
            b_lo = lo + b * width
            b_hi = b_lo + width
            last? = b == bins - 1

            count =
              Enum.count(vals, fn v -> v >= b_lo and if last?, do: v <= b_hi, else: v < b_hi end)

            %{"label" => "#{Autogenesis.ActionExecutor.Dates.round_num(b_lo)}–#{Autogenesis.ActionExecutor.Dates.round_num(b_hi)}", "value" => count}
          end

        {:ok, series}
    end
  end

  # array_pivot: 2-D group. Rows by `row_key`, columns by `col_key`, each cell =
  # `op` (sum default | avg | min | max | count) of `field` (omit `field` to
  # count). Returns a WIDE table: [{label: <row>, <col>: v, ...}] — feed a Table.
  def compute_derivation(
         %{"from" => "array_pivot", "source" => src, "row_key" => rk, "col_key" => ck} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    field = spec["field"]
    op = spec["op"] || "sum"

    # Track row/col order by first appearance so the engines agree (Elixir map
    # key order is otherwise arbitrary; the Dart engine preserves insertion).
    {groups, rows, cols} =
      Enum.reduce(list, {%{}, [], []}, fn item, {g, rs, cs} ->
        if is_map(item) do
          r = scalar(Map.get(item, rk, ""))
          c = scalar(Map.get(item, ck, ""))
          v = if field, do: parse_number(Map.get(item, field)), else: 1
          g = Map.update(g, {r, c}, [v], &[v | &1])
          rs = if r in rs, do: rs, else: rs ++ [r]
          cs = if c in cs, do: cs, else: cs ++ [c]
          {g, rs, cs}
        else
          {g, rs, cs}
        end
      end)

    series =
      Enum.map(rows, fn r ->
        Enum.reduce(cols, %{"label" => r}, fn c, row ->
          vs = Map.get(groups, {r, c}, [])
          Map.put(row, to_string(c), if(vs == [], do: 0, else: Autogenesis.ActionExecutor.Eval.aggregate(op, vs)))
        end)
      end)

    {:ok, series}
  end

  # array_annotate_exists — the relational EXISTS: flag each source row with a
  # boolean `as` field that is true when ANOTHER array holds a matching row
  # (source_key <-> lookup_key), optionally narrowed by a date "window" on the
  # lookup rows ({"field":"paid_at","in":"this_month"}) and/or "lookup_where"
  # clauses. THE one-key answer to "has this tenant paid this month?", "did I
  # RSVP?", "was this order reviewed?" — patterns that otherwise need a 3-key
  # chain (date_filter → lookup_field → compute_field) no generator reliably
  # builds. ("where" still pre-filters the SOURCE rows, like every derivation.)
  def compute_derivation(
         %{
           "from" => "array_annotate_exists",
           "source" => src,
           "lookup_source" => lsrc,
           "lookup_key" => lkey
         } = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    source_key = spec["source_key"] || "id"
    as = spec["as"] || "has_match"

    lookup =
      Map.get(state, lsrc, [])
      |> List.wrap()
      |> Enum.filter(&is_map/1)
      |> then(fn rows ->
        case spec["lookup_where"] do
          nil -> rows
          lw -> apply_where(rows, %{"where" => lw}, state)
        end
      end)
      |> filter_date_window(spec["window"])

    keys = MapSet.new(lookup, fn r -> scalar(Map.get(r, lkey)) end)

    rows =
      Enum.map(list, fn item ->
        if is_map(item),
          do: Map.put(item, as, MapSet.member?(keys, scalar(Map.get(item, source_key)))),
          else: item
      end)

    {:ok, rows}
  end

  # next_occurrence — RECURRENCE: add an ISO next-due DATE to each row from a
  # day-of-month field ("due_day": 5 → the next 5th, today included) or from the
  # day of an existing date field ("date_field": subscription start). Emits
  # "YYYY-MM-DD" so date_diff, Countdown, array_date_filter, array_sort and the
  # `due` trigger all compose with it directly. Days beyond a month's end clamp
  # (31 → Feb 28). Missing/invalid day → `as` is nil (bindings render empty).
  def compute_derivation(%{"from" => "next_occurrence", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap()
    as = spec["as"] || "next_date"
    today = Autogenesis.ActionExecutor.Dates.local_today()

    rows =
      Enum.map(list, fn item ->
        if is_map(item) do
          Map.put(item, as, next_occurrence_value(item, spec, today))
        else
          item
        end
      end)

    {:ok, rows}
  end

  # recurring_dates -- EXPAND each row into `count` future monthly occurrences
  # (one row per month, `as` = that month's ISO date), starting at the next
  # occurrence today-or-later. Unlike next_occurrence (a single date per row),
  # this FANS OUT so a Calendar shows a due date recurring across months. day 31
  # clamps to each short month; `count` (aka `months`) defaults to 12, cap 60.
  def compute_derivation(%{"from" => "recurring_dates", "source" => src} = spec, state) do
    list = Map.get(state, src, []) |> List.wrap()
    as = spec["as"] || "occurrence_date"

    count =
      (spec["count"] || spec["months"] || 12)
      |> parse_number()
      |> trunc()
      |> max(1)
      |> min(60)

    today = Autogenesis.ActionExecutor.Dates.local_today()

    rows =
      Enum.flat_map(list, fn item ->
        with true <- is_map(item),
             day when not is_nil(day) <- occurrence_day(item, spec) do
          first = next_monthly_date(day, today)

          for k <- 0..(count - 1) do
            total = first.month - 1 + k
            y = first.year + div(total, 12)
            m = rem(total, 12) + 1
            Map.put(item, as, Date.to_iso8601(clamp_to_month(y, m, day)))
          end
        else
          _ -> [item]
        end
      end)

    {:ok, rows}
  end

  # array_map_field — per-row BUCKETIZE: add `as` = `field` mapped through a
  # "cases" dict (status → tone/label; booleans match as "true"/"false") or
  # numeric "thresholds" (first hit wins — order them). The row-level twin of
  # map_lookup, and what a status/tone column binds to:
  #   {"from":"array_map_field","source":"tenants","field":"status",
  #    "cases":{"overdue":"danger","due_soon":"warning","paid":"success"},
  #    "default":"neutral","as":"tone"}
  #   {"from":"array_map_field","source":"students","field":"score",
  #    "thresholds":[{"gte":90,"value":"A"},{"gte":80,"value":"B"}],
  #    "default":"F","as":"grade"}
  def compute_derivation(
         %{"from" => "array_map_field", "source" => src, "field" => field} = spec,
         state
       ) do
    list = Map.get(state, src, []) |> List.wrap()
    as = spec["as"] || "#{field}_mapped"

    rows =
      Enum.map(list, fn item ->
        if is_map(item),
          do: Map.put(item, as, map_field_value(Map.get(item, field), spec, state)),
          else: item
      end)

    {:ok, rows}
  end

  # array_first / array_last / array_nth as DERIVATIONS — the one-element
  # reads of their action twins, but auto-fresh (recomputed after every
  # action). "field" narrows to one field of the picked element; "default"
  # covers empty/out-of-range. GRACEFUL SCALAR PASSTHROUGH: a non-list source
  # passes through unchanged — array_last of a scalar IS the scalar — so a
  # chain that ends in a scalar derivation tolerates a redundant pick.
  def compute_derivation(%{"from" => "array_first", "source" => src} = spec, state),
    do: {:ok, derived_pick(state, src, spec, 0)}

  def compute_derivation(%{"from" => "array_last", "source" => src} = spec, state),
    do: {:ok, derived_pick(state, src, spec, -1)}

  def compute_derivation(%{"from" => "array_nth", "source" => src} = spec, state) do
    idx = trunc(Autogenesis.ActionExecutor.Eval.numeric(Autogenesis.ActionExecutor.Values.resolve_action_value(spec["index"] || 0, state, nil)))
    {:ok, derived_pick(state, src, spec, idx)}
  end

  # array_streak — THE streak primitive: a consecutive-calendar-day run
  # computed FROM the log history, never a mutable counter. Same-day
  # duplicates collapse; the run counts back from today OR yesterday (an
  # unlogged today doesn't zero it prematurely; a truly missed day decays it
  # to 0 on its own). "mode":"longest" → best-ever run. "group_key" → one
  # shared log, per-key streaks: [{"key" => k, "streak" => n}] (join back
  # onto the habit rows with array_lookup_field). Honors "where".
  def compute_derivation(%{"from" => "array_streak", "source" => src} = spec, state) do
    field = spec["date_field"] || "date"
    rows = Map.get(state, src, []) |> List.wrap() |> apply_where(spec, state)
    run = fn g -> streak_run(g, field, spec, state) end

    case spec["group_key"] do
      gk when is_binary(gk) and gk != "" ->
        groups =
          rows
          |> Enum.filter(&is_map/1)
          |> Enum.group_by(fn r -> scalar(Map.get(r, gk)) end)

        {:ok,
         Enum.map(groups, fn {k, g} ->
           %{"key" => k, "streak" => run.(g)}
         end)}

      _ ->
        {:ok, run.(rows)}
    end
  end

  # TWO KINDS OF RUN, ONE PRIMITIVE. "day" (the default, and unchanged) is the
  # HABIT streak: dedup by day, count back from today or yesterday, self-decay
  # to 0 on a missed day. "row" is the RESULT streak — consecutive ROWS at the
  # end of the list whose match_field holds match_value, i.e. "three wins in a
  # row". The day form structurally cannot express that and quietly answers a
  # different question: two wins tonight collapse into one, a day holding a win
  # AND a loss still counts as a streak day, and a day with no game at all
  # zeroes it. A route-test agent building a darts ladder hit exactly that and
  # hand-rolled the mutable counter the habit recipe forbids, which is the
  # signal that the gap was real rather than stylistic.
  defp streak_run(rows, field, %{"by" => "row"} = spec, state),
    do: row_streak(rows, field, spec, state)

  defp streak_run(rows, field, spec, _state), do: streak_of(rows, field, spec["mode"])

  defp row_streak(rows, field, spec, state) do
    match_field = spec["match_field"]

    match_value =
      case Map.get(spec, "match_value", true) do
        v when is_binary(v) -> Autogenesis.ActionExecutor.Values.resolve_action_value(v, state, nil)
        v -> v
      end

    ordered =
      rows
      |> Enum.filter(&is_map/1)
      |> order_for_run(field, spec)

    hits =
      Enum.map(ordered, fn r ->
        is_binary(match_field) and match_field != "" and
          scalar(Map.get(r, match_field)) == scalar(match_value)
      end)

    case spec["mode"] do
      "longest" -> longest_true_run(hits)
      _ -> hits |> Enum.reverse() |> Enum.take_while(& &1) |> length()
    end
  end

  # ORDER MATTERS HERE and it is the one trap in the row form: the run is
  # counted from the END of the list. A DECLARED date_field sorts oldest-first
  # so the answer cannot depend on how a collection_query happened to be
  # ordered; with none declared the list's own order stands, which is what an
  # append-only log already gives. Never sorted by the DEFAULT "date" — a page
  # whose rows have no such field would be silently reordered into one bucket.
  defp order_for_run(list, field, %{"date_field" => df}) when is_binary(df) and df != "" do
    Enum.sort_by(list, fn r -> Autogenesis.ActionExecutor.Dates.to_local_date(Map.get(r, field)) end, fn a, b ->
      cond do
        is_nil(a) -> true
        is_nil(b) -> false
        true -> Date.compare(a, b) != :gt
      end
    end)
  end

  defp order_for_run(list, _field, _spec), do: list

  defp longest_true_run(hits) do
    {best, _run} =
      Enum.reduce(hits, {0, 0}, fn hit, {best, run} ->
        run = if hit, do: run + 1, else: 0
        {max(best, run), run}
      end)

    best
  end

  # all_of / any_of / none_of -- BOOLEAN COMBINATORS. Fold a list of simple
  # condition expressions (each the same grammar as a conditional's `condition`)
  # with AND / OR / NOR into a single boolean. The composable, no-precedence
  # alternative to infix &&/|| -- name the result and reference it anywhere a
  # boolean is read (a conditional's `condition`, a trigger, a `visible_when`).
  # Nests freely; each condition runs the SAME inject+evaluate path as every
  # other server condition, so client and server stay in parity. all_of over []
  # is false (nothing satisfied), never vacuously true.
  # ROW-SCOPED COMPUTE. Copies `source` and adds each named field to every row,
  # evaluating its expression with $item bound to that row.
  #
  # COMPUTED ON BOTH ENGINES, deliberately. It was very nearly client-only (to
  # mirror `compute`, whose expressions the server does not evaluate for derived
  # keys) — but array_compute_field, the arithmetic-only primitive this
  # generalises, has always been server-computed, and 10 of its 14 uses in the
  # template corpus CHAIN into another derivation. A client-only link inside a
  # server-computed chain means the server's array_sum runs over rows that never
  # got the field, so the stored total is wrong while the client's is right —
  # the exact split-brain the capability parity test exists to catch.
  #
  # Each field goes through the SAME inject + evaluate path as every other
  # server-side condition, so the two engines agree by construction.
  def compute_derivation(%{"from" => "row_compute", "source" => src} = spec, state) do
    list = state |> Map.get(src, []) |> List.wrap()

    case Map.get(spec, "fields") do
      fields when is_map(fields) and map_size(fields) > 0 ->
        {:ok, Enum.map(list, &enrich_row(&1, fields, state))}

      _ ->
        {:ok, list}
    end
  end

  defp enrich_row(row, fields, state) when is_map(row) do
    scoped = Map.put(state, "$item", row)

    Enum.reduce(fields, row, fn {name, expr}, acc ->
      case eval_row_field(expr, scoped) do
        # An unevaluable field stays ABSENT rather than becoming nil: absent
        # reads falsy in a gate (the same answer), and it can't blank a real
        # column of the same name. Mirrors the Dart engine.
        nil -> acc
        value -> Map.put(acc, name, value)
      end
    end)
  end

  defp enrich_row(row, _fields, _state), do: row

  # A comparison yields a BOOLEAN; anything else is arithmetic and yields a
  # NUMBER. evaluate_condition/1 already handles ==/!= directly and hands the
  # rest (including < > <= >=) to Abacus, so the comparison branch covers every
  # operator the expression grammar allows.
  defp eval_row_field(expr, state) when is_binary(expr) do
    injected = Autogenesis.ActionExecutor.Eval.inject_for_expression(expr, state, nil)

    if Regex.match?(~r/(==|!=|<=|>=|<|>)/, injected) do
      Autogenesis.ActionExecutor.Eval.evaluate_condition(injected)
    else
      case Autogenesis.ActionExecutor.Eval.eval_arithmetic(injected) do
        {:ok, v} when is_number(v) -> Autogenesis.ActionExecutor.sanitize_compute_number(v)
        _ -> nil
      end
    end
  rescue
    _ -> nil
  end

  defp eval_row_field(_expr, _state), do: nil

  # TOP-LEVEL COMPUTE — SERVER-SIDE (events pivot fix; was client-only).
  #
  # The asymmetry this closes: `compute` derived keys were evaluated ONLY by
  # the Dart engine, while conditionals / all_of / triggers / this module's
  # own action gating evaluate SERVER-side — so any server decision reading a
  # compute key read its stale seed. Build 487 was the textbook case: the
  # model gated `sign_up` on "$state.spots_left_positive" (compute:
  # "$state.spots_left > 0", itself chained on compute "total - claimed");
  # the client showed a live Sign Up button (its engine computed true) and
  # the server refused with "all turkeys claimed" (it saw the seed `false`)
  # — 150 spots, zero signups. Guests, whose every act is a server decision,
  # hit this hardest.
  #
  # Same evaluator as row_compute's fields (comparison → boolean, otherwise
  # arithmetic → number; unevaluable → :error, which recompute_derived_keys
  # treats as "leave the existing value alone"), so the two engines agree by
  # construction. Chain ordering is already handled by ordered_derivations'
  # topo-sort. CapabilityRegistry's @client_only_derivations drops "compute"
  # in the same commit — its own comment asks for exactly that.
  def compute_derivation(%{"from" => "compute", "expression" => expr}, state)
       when is_binary(expr) do
    case eval_row_field(expr, state) do
      nil -> :error
      value -> {:ok, value}
    end
  end

  def compute_derivation(%{"from" => "all_of"} = spec, state) do
    conds = combinator_conditions(spec)
    {:ok, conds != [] and Enum.all?(conds, &eval_combinator(&1, state))}
  end

  def compute_derivation(%{"from" => "any_of"} = spec, state) do
    {:ok, Enum.any?(combinator_conditions(spec), &eval_combinator(&1, state))}
  end

  def compute_derivation(%{"from" => "none_of"} = spec, state) do
    {:ok, not Enum.any?(combinator_conditions(spec), &eval_combinator(&1, state))}
  end

  defp combinator_conditions(spec) do
    spec |> Map.get("conditions", []) |> List.wrap() |> Enum.filter(&is_binary/1)
  end

  defp eval_combinator(expr, state) when is_binary(expr) do
    expr |> Autogenesis.ActionExecutor.Eval.inject_for_expression(state, nil) |> Autogenesis.ActionExecutor.Eval.evaluate_condition()
  end

  defp eval_combinator(_expr, _state), do: false

  def compute_derivation(_unknown, _state), do: :error

  defp derived_pick(state, src, spec, idx) do
    case Map.get(state, src) do
      nil ->
        spec["default"]

      list when is_list(list) ->
        case Enum.at(list, idx) do
          nil ->
            spec["default"]

          item when is_map(item) ->
            case spec["field"] do
              f when is_binary(f) and f != "" -> Map.get(item, f, spec["default"])
              _ -> item
            end

          item ->
            item
        end

      scalar ->
        scalar
    end
  end

  defp streak_of(rows, field, mode) do
    days =
      rows
      |> Enum.map(fn r -> if is_map(r), do: Autogenesis.ActionExecutor.Dates.to_local_date(Map.get(r, field)) end)
      |> Enum.filter(& &1)
      |> Enum.uniq()
      |> Enum.sort({:desc, Date})

    case {days, mode} do
      {[], _} -> 0
      {days, "longest"} -> longest_run(days)
      {[head | _] = days, _} ->
        if Date.diff(Autogenesis.ActionExecutor.Dates.local_today(), head) > 1, do: 0, else: current_run(days)
    end
  end

  defp current_run([_last]), do: 1

  defp current_run([a, b | rest]) do
    if Date.diff(a, b) == 1, do: 1 + current_run([b | rest]), else: 1
  end

  defp longest_run(days_desc) do
    {best, _run, _prev} =
      Enum.reduce(days_desc, {0, 0, nil}, fn d, {best, run, prev} ->
        run = if prev != nil and Date.diff(prev, d) == 1, do: run + 1, else: 1
        {max(best, run), run, d}
      end)

    best
  end

  # Narrow rows to those whose window["field"] date falls in window["in"]
  # (any array_date_filter window). No/invalid window spec → untouched.
  defp filter_date_window(list, %{"field" => f} = w) when is_binary(f) do
    window = w["in"] || w["window"] || "this_month"
    today = Autogenesis.ActionExecutor.Dates.local_today()

    Enum.filter(list, fn item ->
      is_map(item) and Autogenesis.ActionExecutor.Dates.date_in_window?(Autogenesis.ActionExecutor.Dates.to_local_date(Map.get(item, f)), today, window)
    end)
  end

  defp filter_date_window(list, _), do: list

  # Two recurrence modes:
  #   MONTHLY  — "day_field" (1-31) or the day of "date_field": rent, bills.
  #   INTERVAL — "every_days_field" (per-row cadence) + "date_field" (the
  #     anchor, e.g. last_given): meds every N days, plant watering, filter
  #     changes. next = anchor + N, rolled forward past today — so a
  #     "Mark done/given" that stamps the anchor with $now makes the due date
  #     roll itself forever.
  defp next_occurrence_value(item, spec, today) do
    if is_binary(spec["every_days_field"]) do
      every = item |> Map.get(spec["every_days_field"]) |> parse_number() |> trunc()
      anchor = Autogenesis.ActionExecutor.Dates.to_date(Map.get(item, spec["date_field"] || "last_done"))

      if every > 0 and anchor != nil,
        do: anchor |> roll_interval(every, today) |> Date.to_iso8601(),
        else: nil
    else
      case occurrence_day(item, spec) do
        nil -> nil
        day -> day |> next_monthly_date(today) |> Date.to_iso8601()
      end
    end
  end

  # First anchor + k*every that is today-or-later (k >= 1: the NEXT occurrence
  # after the anchor, never the anchor itself).
  defp roll_interval(anchor, every, today) do
    next = Date.add(anchor, every)

    if Date.compare(next, today) == :lt do
      behind = Date.diff(today, next)
      steps = div(behind + every - 1, every)
      Date.add(next, steps * every)
    else
      next
    end
  end

  # The recurrence day (1-31) for next_occurrence: a numeric day_field, or the
  # day component of a date_field. Anything else → nil.
  defp occurrence_day(item, %{"day_field" => df}) when is_binary(df) do
    case trunc(parse_number(Map.get(item, df))) do
      d when d >= 1 and d <= 31 -> d
      _ -> nil
    end
  end

  defp occurrence_day(item, %{"date_field" => df}) when is_binary(df) do
    case Autogenesis.ActionExecutor.Dates.to_date(Map.get(item, df)) do
      %Date{day: d} -> d
      _ -> nil
    end
  end

  defp occurrence_day(_item, _spec), do: nil

  # The next date (today or later) whose day-of-month is `day`, clamping to
  # short months (31 → Feb 28/29).
  defp next_monthly_date(day, today) do
    this_month = clamp_to_month(today.year, today.month, day)

    if Date.compare(this_month, today) == :lt do
      {y, m} = if today.month == 12, do: {today.year + 1, 1}, else: {today.year, today.month + 1}
      clamp_to_month(y, m, day)
    else
      this_month
    end
  end

  defp clamp_to_month(year, month, day) do
    Date.new!(year, month, min(day, Date.days_in_month(Date.new!(year, month, 1))))
  end

  # Map one field value for array_map_field. Cases match on the scalar string
  # (so true/1/"1" style ids behave like everywhere else); thresholds compare
  # numerically, first hit wins. Fallback: resolved "default", else nil.
  defp map_field_value(v, %{"cases" => cases} = spec, state) when is_map(cases) do
    Map.get(cases, scalar(v), Autogenesis.ActionExecutor.Values.resolve_action_value(spec["default"], state, nil))
  end

  defp map_field_value(v, %{"thresholds" => ths} = spec, state) when is_list(ths) do
    n = parse_number(v)

    case Enum.find(ths, fn t -> is_map(t) and threshold_hit?(n, t) end) do
      %{"value" => val} -> val
      _ -> Autogenesis.ActionExecutor.Values.resolve_action_value(spec["default"], state, nil)
    end
  end

  defp map_field_value(_v, spec, state), do: Autogenesis.ActionExecutor.Values.resolve_action_value(spec["default"], state, nil)

  defp threshold_hit?(n, t) do
    cond do
      is_number(t["gte"]) -> n >= t["gte"]
      is_number(t["gt"]) -> n > t["gt"]
      is_number(t["lte"]) -> n <= t["lte"]
      is_number(t["lt"]) -> n < t["lt"]
      true -> false
    end
  end

  # Compare a field value against `rhs` under a named operator. Closed set; used
  # by the operator-aware array_filter. Numeric ops coerce both sides to numbers.
  # Optional "where" pre-filter for aggregate derivations: keep only rows matching
  # ALL clauses {field, op, value} before grouping/summing/counting. Lets a single
  # derived key aggregate a FILTERED subset (e.g. points by member among DONE chores)
  # without chaining a derived source (which the client can't read).
  defp apply_where(list, %{"where" => where}, state) do
    clauses = if is_list(where), do: where, else: [where]

    Enum.filter(list, fn item ->
      is_map(item) and Enum.all?(clauses, &where_clause_match(item, &1, state))
    end)
  end

  defp apply_where(list, _spec, _state), do: list

  # A DATE-WINDOW clause: {"field": "due_at", "window": "past"}. The same window
  # vocabulary array_date_filter uses, usable anywhere `where` is.
  #
  # Without it, "how many are overdue" could not be said in one derivation —
  # `where` has no notion of "before today", so every date-scoped count/sum
  # needed a two-key chain: an array_date_filter nobody renders, feeding an
  # array_count. That intermediate list is invisible, single-reader, and exactly
  # the stringly-typed link that blanks the number when it drifts. There were
  # ten of those chains in the shipped corpus.
  defp where_clause_match(item, %{"field" => field, "window" => window}, _state)
       when is_binary(window) do
    Autogenesis.ActionExecutor.Dates.date_in_window?(Autogenesis.ActionExecutor.Dates.to_local_date(Map.get(item, field)), Autogenesis.ActionExecutor.Dates.local_today(), window)
  end

  defp where_clause_match(item, %{"field" => field} = c, state) do
    op = c["op"] || "eq"
    raw = Autogenesis.ActionExecutor.Values.resolve_action_value(c["value"], state, nil)
    compare(Map.get(item, field), op, raw)
  end

  defp where_clause_match(_item, _c, _state), do: true

  # An empty match_value means "show everything" – right for a picker whose
  # binding is unset, and why the bypass exists. A LITERAL "" written into the
  # spec is never a picker: it is "the rows where this field is blank" ("still
  # needs someone" = claimed_by ""), and reading it as everything filled The
  # Send-Off's unclaimed list with every job, taken or not (WALK-LOG Journey 39).
  # Mirrored in the app's engine.
  defp blank_literal?(spec), do: Map.get(spec, "match_value") == ""

  # Truthiness of a whole "where" spec (nil | clause | [clauses]) for one item —
  # used by array_set_all_field to decide which rows to write.
  def where_match?(_item, nil, _state), do: true

  def where_match?(item, where, state) do
    clauses = if is_list(where), do: where, else: [where]
    Enum.all?(clauses, &where_clause_match(item, &1, state))
  end

  def compare(lhs, "eq", rhs), do: scalar(lhs) == scalar(rhs)
  def compare(lhs, "neq", rhs), do: scalar(lhs) != scalar(rhs)

  def compare(lhs, "contains", rhs),
    do: String.contains?(String.downcase(scalar(lhs)), String.downcase(scalar(rhs)))

  def compare(lhs, "gt", rhs), do: parse_number(lhs) > parse_number(rhs)
  def compare(lhs, "gte", rhs), do: parse_number(lhs) >= parse_number(rhs)
  def compare(lhs, "lt", rhs), do: parse_number(lhs) < parse_number(rhs)
  def compare(lhs, "lte", rhs), do: parse_number(lhs) <= parse_number(rhs)

  def compare(lhs, "in", rhs) when is_list(rhs),
    do: Enum.any?(rhs, fn r -> scalar(r) == scalar(lhs) end)

  def compare(lhs, "between", [lo, hi]),
    do: parse_number(lhs) >= parse_number(lo) and parse_number(lhs) <= parse_number(hi)

  def compare(_lhs, _op, _rhs), do: false

  # Parse a date from ISO-8601, a date-only string, or epoch ms. Returns nil on
  # failure so callers can degrade gracefully (date_diff -> 0).
  def parse_datetime(%DateTime{} = dt), do: dt
  def parse_datetime(v) when is_integer(v), do: DateTime.from_unix(v, :millisecond) |> elem(1)

  def parse_datetime(v) when is_binary(v) and v != "" do
    case DateTime.from_iso8601(v) do
      {:ok, dt, _} ->
        dt

      _ ->
        case Date.from_iso8601(v) do
          {:ok, d} -> DateTime.new!(d, ~T[00:00:00], "Etc/UTC")
          _ -> nil
        end
    end
  end

  def parse_datetime(_), do: nil

  def parse_number(n) when is_number(n), do: n

  def parse_number(s) when is_binary(s) do
    case Float.parse(s) do
      {f, _} -> f
      :error -> 0
    end
  end

  def parse_number(_), do: 0

  # Safely coerce a value to a scalar string for "==" matching. A whole record
  # (map) matches by its "id", so passing $action_payload (the record) instead
  # of $action_payload.id Just Works — and, crucially, this NEVER calls
  # to_string on a Map/List, which would crash the StateServer.
  def scalar(%{} = m), do: to_string(Map.get(m, "id") || Map.get(m, :id) || "")
  def scalar(v) when is_list(v), do: ""
  def scalar(nil), do: ""
  def scalar(v), do: to_string(v)

  # Parse a cooldown window ("45s" | "30m" | "12h" | "1d" | "2w", or a bare
  # number of SECONDS) into seconds. 0 (unparseable) means "don't enforce".
  def cooldown_seconds(v) when is_integer(v) and v > 0, do: v

  def cooldown_seconds(v) when is_binary(v) do
    case Regex.run(~r/^\s*(\d+)\s*([smhdw]?)\s*$/i, v) do
      [_, num, unit] ->
        mult =
          case String.downcase(unit) do
            "m" -> 60
            "h" -> 3600
            "d" -> 86_400
            "w" -> 604_800
            _ -> 1
          end

        String.to_integer(num) * mult

      _ ->
        0
    end
  end

  def cooldown_seconds(_), do: 0

  # ---- form/array helpers --------------------------------------------------

  # Clear one or many $local draft binds after a submit. Accepts a single bind
  # string or a list; anything else is a no-op. This is the multi-field
  # generalization of clear_bind — templates hand-rolled update_state chains to
  # clear each field, and forgot fields constantly (shift-board's latent bug).
  def clear_binds(state, nil), do: state
  def clear_binds(state, bind) when is_binary(bind), do: Autogenesis.ActionExecutor.put_target(state, bind, "")

  def clear_binds(state, binds) when is_list(binds) do
    Enum.reduce(binds, state, fn
      b, acc when is_binary(b) -> Autogenesis.ActionExecutor.put_target(acc, b, "")
      _, acc -> acc
    end)
  end

  def clear_binds(state, _), do: state

  # Append an optional success toast effect, interpolating $state/$payload.
  def add_toast_effect(effects, msg, state, payload) when is_binary(msg) and msg != "",
    do: [{:toast, Autogenesis.ActionExecutor.inject_text(msg, state, payload), "success"} | effects]

  def add_toast_effect(effects, _msg, _state, _payload), do: effects

  # Append an optional navigate effect (the action's "then" screen).
  def add_navigate_effect(effects, screen) when is_binary(screen) and screen != "",
    do: [{:navigate, screen, %{}} | effects]

  def add_navigate_effect(effects, _screen), do: effects

  # ---- checkout helpers ----------------------------------------------------

  # Resolve a checkout toast: interpolate an author-supplied message, else fall
  # back to the platform default.
  def checkout_msg(msg, _default, state, payload) when is_binary(msg) and msg != "",
    do: Autogenesis.ActionExecutor.inject_state_into_string(msg, state, payload)

  def checkout_msg(_msg, default, _state, _payload), do: default

  # THE PRICE IS THE PAGE'S, NEVER THE DEVICE'S. A cart lives in `$local`, so
  # every field on a line – its price included – is whatever the buyer's device
  # sent. The unit price comes from the item row the page itself holds:
  #
  #   1. `stock` (limited items) – the stock row, at `stock_price_field`;
  #   2. `price_list` (on/off items, a food truck's menu) – that $state list, at
  #      `price_field`, matched on `price_match_key`;
  #   3. neither declared (a page generated before `price_list` existed) – the
  #      one $state list every line's id is found in.
  #
  # The row's price field defaults to the line's own name for it, which is how
  # an add-to-cart copies it. Returns `{:ok, [unit, …], source}` in line order,
  # where source is "stock" | "price_list" | "inferred" (for telemetry), or
  # `{:unpriced, source}` when any line has no row ("none" when there was no
  # list at all) – the caller halts rather than fall back to the line's price,
  # which is what the device's price used to be.
  #
  # A row marked `"available": false` – a dish the cook 86'd – is not for sale,
  # whatever price it still carries (walk Oct 10 2026, F17: a ramen in the cart
  # before the 86 checked out after it). Those lines come back as
  # `{:unavailable, [line, …]}`, before any pricing, so the caller can take
  # them out of the cart and keep the rest.
  def checkout_unit_prices(lines, action, state, stock_list) do
    case unavailable_lines(lines, action, state, stock_list) do
      [] -> priced(lines, action, state, stock_list)
      gone -> {:unavailable, gone}
    end
  end

  defp unavailable_lines(lines, action, state, stock_list) do
    id_field = to_string(action["line_match_field"] || "id")

    case price_source(lines, action, state, stock_list) do
      {_kind, rows, key, _field} ->
        Enum.filter(lines, fn line ->
          lid = scalar(Map.get(line, id_field))
          match?(%{"available" => false}, Enum.find(rows, fn r -> is_map(r) and lid != "" and scalar(Map.get(r, key)) == lid end))
        end)

      _ ->
        []
    end
  end

  defp price_source(lines, action, state, stock_list) do
    id_field = to_string(action["line_match_field"] || "id")
    line_price_field = to_string(action["line_price_field"] || "price")

    cond do
      is_list(stock_list) ->
        {"stock", stock_list, to_string(action["stock_match_key"] || "id"), present(action["stock_price_field"]) || line_price_field}

      is_binary(present(action["price_list"])) ->
        rows = state |> Map.get(action["price_list"]) |> List.wrap()
        {"price_list", rows, to_string(action["price_match_key"] || "id"), present(action["price_field"]) || line_price_field}

      true ->
        infer_price_list(lines, id_field, state, line_price_field)
    end
  end

  defp priced(lines, action, state, stock_list) do
    id_field = to_string(action["line_match_field"] || "id")

    with {kind, rows, key, field} <- price_source(lines, action, state, stock_list) do
      Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, acc} ->
        lid = scalar(Map.get(line, id_field))

        case Enum.find(rows, fn r -> is_map(r) and scalar(Map.get(r, key)) == lid end) do
          row when is_map(row) and lid != "" -> {:cont, {:ok, [price_num(Map.get(row, field)) | acc]}}
          _ -> {:halt, :unpriced}
        end
      end)
      |> case do
        {:ok, units} -> {:ok, Enum.reverse(units), kind}
        _ -> {:unpriced, kind}
      end
    else
      _ -> {:unpriced, "none"}
    end
  end

  # The first top-level $state list that holds a row for EVERY line, matched on
  # "id" – deterministic (sorted keys), and nil when no list does.
  defp infer_price_list(lines, id_field, state, line_price_field) do
    ids = Enum.map(lines, &scalar(Map.get(&1, id_field)))

    state
    |> Enum.filter(fn {k, v} -> is_binary(k) and not String.starts_with?(k, "$") and is_list(v) end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.find_value(fn {_k, rows} ->
      row_ids = for r <- rows, is_map(r), into: MapSet.new(), do: scalar(Map.get(r, "id"))

      if ids != [] and Enum.all?(ids, &(&1 != "" and MapSet.member?(row_ids, &1))),
        do: {"inferred", rows, "id", line_price_field}
    end)
  end

  @doc "A price as a number, parsed the way checkout parses one."
  def price_value(v), do: price_num(v)

  defp present(v) when is_binary(v) and v != "", do: v
  defp present(_), do: nil

  # Parse a price that may be a number OR a symbol-prefixed string ("$3.50",
  # "€9") — mirrors the renderer's Cart parsePrice so the server total matches
  # what the buyer saw. numeric/1 alone returns 0 on a leading currency symbol.
  defp price_num(v) when is_number(v), do: v
  defp price_num(v) when is_binary(v), do: Autogenesis.ActionExecutor.Eval.numeric(String.replace(v, ~r/[^0-9.\-]/, ""))
  defp price_num(_), do: 0
end
