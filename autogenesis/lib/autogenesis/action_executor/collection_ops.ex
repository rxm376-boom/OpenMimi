defmodule Autogenesis.ActionExecutor.CollectionOps do
  @moduledoc """
  Durable-collection plumbing for actions: surface-scoped collection calls, CSV, joins, auto-refresh, per-row collection fetch, timer clamps.

  Split out of `Autogenesis.ActionExecutor` (CLEANUP-PLAN, section 7). The
  action vocabulary itself — every `do_execute/4` clause, in order — stays there.
  """


  # ITERATION BOUND for start_timer. @max_depth only bounds a single execute/3
  # run; a timer tick arrives as a NEW run at depth 0, so the recursion it
  # creates needs its own ceiling. See the start_timer clause for the chain
  # semantics. Defined here, above the clause that reads them — a module
  # attribute referenced before its definition evaluates to nil.
  @timer_min_interval_ms 250
  @timer_max_interval_ms 3_600_000
  @timer_default_ticks 600
  @timer_max_ticks 3600

  # --- collection helpers ---

  def ctx_build_id(state), do: Autogenesis.ActionExecutor.Eval.deep_get(Map.get(state, "$context", %{}), ["build_id"])

  # Row-per-record storage (Autogenesis.Collections); the read includes a
  # one-time legacy lift for blob-era collections.
  def load_collection(build_id, name) do
    coll_list(build_id, to_string(name))
  end

  # ---- start_timer bound helpers (see the start_timer clause) ----

  def clamp_timer_interval(ms) when is_integer(ms),
    do: ms |> max(@timer_min_interval_ms) |> min(@timer_max_interval_ms)

  def clamp_timer_interval(ms) when is_binary(ms) do
    case Integer.parse(ms) do
      {n, _} -> clamp_timer_interval(n)
      _ -> @timer_min_interval_ms
    end
  end

  def clamp_timer_interval(_), do: @timer_min_interval_ms

  # The AST may narrow the platform's tick cap; it may never widen it.
  def timer_budget(%{"max_ticks" => n}) when is_integer(n) and n > 0,
    do: min(n, @timer_max_ticks)

  def timer_budget(%{"max_ticks" => n}) when is_binary(n) do
    case Integer.parse(n) do
      {v, _} when v > 0 -> min(v, @timer_max_ticks)
      _ -> @timer_default_ticks
    end
  end

  def timer_budget(_), do: @timer_default_ticks

  # PER-SURFACE STATE (Phase 2): every collection op in an execute/3 run routes
  # through these thin wrappers so it targets the dispatching surface's rows, not
  # the shared pool. The surface is process-local (set at the top of execute/3);
  # defaults to "internal" for every unforked build and every automation.
  def collection_surface, do: Process.get({Autogenesis.ActionExecutor, :surface}, "internal")

  defp coll_list(build_id, name),
    do: Autogenesis.Collections.list(build_id, name, collection_surface())

  def coll_count(build_id, name),
    do: Autogenesis.Collections.count(build_id, name, collection_surface())

  def coll_insert(build_id, name, record) do
    result = Autogenesis.Collections.insert(build_id, name, record, collection_surface())

    # A row landed. If this event is over and the row is one of its photos,
    # the people who were there should hear about it — which is the only
    # reason to open an event that has already happened. The decision is the
    # worker's: this signals and nothing else, deduped per build for its
    # window, so the cost here is at most one queued job per active build per
    # ten minutes and no read at all.
    # (PUBLIC-MEMORIES-PLAN: the adder's FRIENDS hear about it from inside
    # that same debounced job – `FriendMemories.announce_build_photos/1` – so
    # a row landing costs no second queued job.)
    Autogenesis.ArchiveActivity.touched(build_id)

    # ALERTS-PLAN §2: and the same signal for the bring list, because a
    # collection-backed claim is a row landing rather than a state write, so
    # the channel's `app_state_changed` never sees it. Deduped on the same key
    # as that path, so a page whose claims are in state signals twice and
    # queues once.
    Autogenesis.Room.signal(build_id, "claims")

    result
  end

  # ---- collection_fetch bound helpers (see the collection_fetch clause) ----

  def collection_fetch_where_ok?(row, %{"field" => field} = clause, state, payload) do
    op = to_string(clause["op"] || "eq")
    value = Autogenesis.ActionExecutor.Values.resolve_action_value(clause["value"], state, payload)
    Autogenesis.ActionExecutor.Derivations.compare(Map.get(row, to_string(field)), op, value)
  end

  def collection_fetch_where_ok?(_row, _clause, _state, _payload), do: true

  # One row's fetch: resolve $row params (skip on blank), run the topic
  # through DataResolver (already fail-soft), and never raise — a row's
  # failure is that row's problem alone.
  def collection_fetch_row(topic, raw_params, row, state, payload) do
    case collection_fetch_params(raw_params, row, state, payload) do
      :skip ->
        :skip

      {:ok, params} ->
        try do
          case Autogenesis.DataResolver.fetch(topic, params) do
            {:ok, result} ->
              if Autogenesis.ActionExecutor.degrades?(result), do: {:error, :degraded}, else: {:ok, result}

            {:error, reason} ->
              {:error, reason}
          end
        rescue
          e -> {:error, Exception.message(e)}
        catch
          kind, reason -> {:error, "fetch #{kind}: #{inspect(reason)}"}
        end
    end
  end

  defp collection_fetch_params(raw_params, row, state, payload) do
    {:ok, resolve_row_value(raw_params, row, state, payload)}
  catch
    :blank_row_param -> :skip
  end

  defp resolve_row_value(%{} = m, row, state, payload),
    do: Map.new(m, fn {k, v} -> {k, resolve_row_value(v, row, state, payload)} end)

  defp resolve_row_value(l, row, state, payload) when is_list(l),
    do: Enum.map(l, &resolve_row_value(&1, row, state, payload))

  defp resolve_row_value("$row." <> path, row, _state, _payload) do
    case Autogenesis.ActionExecutor.Eval.deep_get(row, String.split(path, ".")) do
      v when v in [nil, ""] -> throw(:blank_row_param)
      v -> v
    end
  end

  defp resolve_row_value(v, row, state, payload) when is_binary(v) do
    if String.contains?(v, "$row.") do
      Regex.replace(~r/\$row\.([a-zA-Z0-9_]+(?:\.[a-zA-Z0-9_]+)*)/, v, fn _full, p ->
        Autogenesis.ActionExecutor.Derivations.scalar(Autogenesis.ActionExecutor.Eval.deep_get(row, String.split(p, ".")))
      end)
    else
      Autogenesis.ActionExecutor.Values.resolve_action_value(v, state, payload)
    end
  end

  defp resolve_row_value(v, _row, state, payload), do: Autogenesis.ActionExecutor.Values.resolve_action_value(v, state, payload)

  def collection_fetch_into_spec(into) when is_map(into) and map_size(into) > 0 do
    Map.new(into, fn {row_field, result_field} ->
      {to_string(row_field), to_string(result_field)}
    end)
  end

  def collection_fetch_into_spec(_), do: %{}

  # The record the `into` fields read from: first record of a list-shaped
  # result (web_extract rows), or the map itself (weather/markets singles).
  # nil result values are DROPPED so a partial extraction can never blank a
  # row field that held real data.
  def collection_fetch_updates(result, into) do
    record =
      case result do
        [first | _] when is_map(first) -> first
        m when is_map(m) -> m
        _ -> %{}
      end

    into
    |> Enum.flat_map(fn {row_field, result_field} ->
      case Map.get(record, result_field) do
        nil -> []
        value -> [{row_field, value}]
      end
    end)
    |> Map.new()
  end

  def coll_update(build_id, name, records),
    do: Autogenesis.Collections.update_records(build_id, name, records, collection_surface())

  # A DELETED PHOTOGRAPH TAKES ITS APPROVAL WITH IT. Every collection delete
  # in an action run lands here (collection_delete — so `memory_remove` and
  # `owner_collection_op` — collection_clear, and the delete half of
  # collection_move), and the approval row used to outlive the picture: the
  # page's undo restores the SAME row id, so a restored photograph came back
  # already approved past a host who never saw it return. It waits again now.
  #
  # Keyed on the ids actually dropped (an `own_only` refusal drops none), and
  # not narrowed to the memories source because nothing here knows the AST:
  # an approval row only ever exists for a media ref, row ids are generated
  # unique, so the extra rows this could match are none — one indexed delete,
  # on a write somebody chose to make.
  def coll_delete(build_id, name, ids) do
    result = Autogenesis.Collections.delete_by_ids(build_id, name, ids, collection_surface())
    if is_list(ids) and ids != [] do
      Autogenesis.MemoryApprovals.forget(build_id, ids)
      # …and its likes, for the same reason: a photo that is gone for good must
      # not come back with last week's hearts on it if an undo restores the id.
      Enum.each(ids, &Autogenesis.MemoryLikes.forget(build_id, to_string(&1)))
      # …and the album's count re-stamped (owner, Sep 29 2026: the memory
      # tile says how many photos and files it holds). A row leaving is
      # never news, so the sweep only re-counts.
      Autogenesis.ArchiveActivity.touched(build_id)
    end

    result
  end

  def coll_query(build_id, name, spec),
    do: Autogenesis.Collections.query(build_id, name, spec, collection_surface())

  defp coll_children(build_id, name, fk, pids),
    do: Autogenesis.Collections.fetch_children(build_id, name, fk, pids, collection_surface())

  defp coll_by_ids(build_id, name, ids),
    do: Autogenesis.Collections.fetch_by_ids(build_id, name, ids, collection_surface())

  # joins: relation specs applied to a queried page (batched, indexed).
  #   belongs_to: {"collection","local_key","as"} -> embeds ONE related record
  #               (or nil) under `as`. Bind $item.<as>.<field>.
  #   has_many:   {"collection","foreign_key","as","type":"has_many"} -> embeds
  #               a LIST of children under `as`. Iterate with a nested List.
  def apply_joins(_build_id, joins, rows) when joins in [nil, []], do: rows

  def apply_joins(build_id, joins, rows) when is_list(joins) and is_list(rows) do
    Enum.reduce(joins, rows, fn j, acc -> apply_join(build_id, j, acc) end)
  end

  def apply_joins(_build_id, _joins, rows), do: rows

  defp apply_join(
         build_id,
         %{"type" => "has_many", "collection" => coll, "foreign_key" => fk, "as" => as},
         rows
       ) do
    parent_ids = Enum.map(rows, fn r -> if is_map(r), do: Map.get(r, "id") end)
    children = coll_children(build_id, coll, fk, parent_ids)
    grouped = Enum.group_by(children, fn c -> Autogenesis.ActionExecutor.Derivations.scalar(Map.get(c, fk)) end)

    Enum.map(rows, fn r ->
      if is_map(r),
        do: Map.put(r, as, Map.get(grouped, Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, "id")), [])),
        else: r
    end)
  end

  defp apply_join(build_id, %{"collection" => coll, "local_key" => lk, "as" => as}, rows) do
    ids = Enum.map(rows, fn r -> if is_map(r), do: Map.get(r, lk) end)
    related = coll_by_ids(build_id, coll, ids)
    by_id = Map.new(related, fn rec -> {Autogenesis.ActionExecutor.Derivations.scalar(Map.get(rec, "id")), rec} end)

    Enum.map(rows, fn r ->
      if is_map(r),
        do: Map.put(r, as, Map.get(by_id, Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, lk)))),
        else: r
    end)
  end

  defp apply_join(_build_id, _bad, rows), do: rows

  # --- CSV export helpers ---

  def export_rows(state, %{"collection" => coll}) when is_binary(coll) do
    case ctx_build_id(state) do
      nil -> []
      build_id -> coll_list(build_id, coll)
    end
  end

  def export_rows(state, %{"source" => src}) when is_binary(src) do
    key = if String.starts_with?(src, "$"), do: src, else: "$state." <> src

    case Autogenesis.ActionExecutor.Values.resolve_action_value(key, state, nil) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  def export_rows(_state, _action), do: []

  # Returns [{key, header}]. Explicit columns win; otherwise infer from the rows
  # (skip the internal "id").
  def export_columns(%{"columns" => cols}, _rows) when is_list(cols) and cols != [] do
    cols
    |> Enum.map(fn
      %{"key" => k} = c -> {to_string(k), to_string(c["header"] || k)}
      k when is_binary(k) -> {k, k}
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
  end

  def export_columns(_action, rows) do
    case Enum.find(rows, &is_map/1) do
      nil -> []
      first -> first |> Map.keys() |> Enum.reject(&(&1 == "id")) |> Enum.map(&{&1, &1})
    end
  end

  def build_csv(rows, cols) do
    header = cols |> Enum.map(fn {_k, h} -> csv_field(h) end) |> Enum.join(",")

    lines =
      Enum.map(rows, fn r ->
        cols
        |> Enum.map(fn {k, _h} -> csv_field(if is_map(r), do: Map.get(r, k), else: nil) end)
        |> Enum.join(",")
      end)

    Enum.join([header | lines], "\r\n")
  end

  defp csv_field(v) do
    s = csv_stringify(v)
    # Formula-injection guard (a leading = + - @ can execute in spreadsheets).
    s = if String.match?(s, ~r/^[=+\-@]/), do: "'" <> s, else: s

    if String.contains?(s, [",", "\"", "\n", "\r"]) do
      "\"" <> String.replace(s, "\"", "\"\"") <> "\""
    else
      s
    end
  end

  defp csv_stringify(nil), do: ""
  defp csv_stringify(v) when is_binary(v), do: v
  defp csv_stringify(v) when is_boolean(v), do: to_string(v)
  defp csv_stringify(v) when is_number(v), do: to_string(v)
  defp csv_stringify(v), do: Jason.encode!(v)

  # In-app filter/sort/page for collection_query — used when Collections.query
  # returns :fallback (numeric ranges, field ordering). `spec` values are
  # already state-resolved. Same compare/sort_le semantics as everywhere else.
  def query_fallback(build_id, name, spec) do
    clauses =
      (spec["where"] || [])
      |> Enum.filter(fn c -> is_binary(c["field"]) and c["value"] not in [nil, "", "all"] end)

    filtered =
      load_collection(build_id, name)
      |> Enum.filter(fn r ->
        is_map(r) and
          Enum.all?(clauses, fn c ->
            Autogenesis.ActionExecutor.Derivations.compare(Map.get(r, c["field"]), c["op"] || "eq", c["value"])
          end)
      end)

    sorted =
      case spec["order_by"] do
        nil ->
          filtered

        key ->
          s = Enum.sort_by(filtered, fn r -> Map.get(r, key) end, &sort_le/2)
          if spec["order"] == "desc", do: Enum.reverse(s), else: s
      end

    offset = spec["offset"] || 0

    case spec["limit"] do
      nil -> Enum.drop(sorted, offset)
      lim -> Enum.slice(sorted, offset, max(lim, 0))
    end
  end

  # Clearing drafts after a write. A LIST of binds is as legitimate as one — a
  # payment form clears five fields — and the model emits it because array_push
  # and array_add have accepted lists here for as long as clear_binds/2 has
  # existed. This clause used to be single-string only, so a list fell through
  # to Map.put(state, ["$local.a", "$local.b"], ""), which cleared nothing and
  # wrote a LIST-KEYED junk entry into shared state. Same helper as the array
  # clauses now, so the shape means the same thing wherever it appears.
  def maybe_clear_bind(state, bind), do: Autogenesis.ActionExecutor.Derivations.clear_binds(state, bind)

  # Sort comparator tolerant of nil and mixed string/number values.
  defp sort_le(a, b) when is_number(a) and is_number(b), do: a <= b
  defp sort_le(nil, _), do: true
  defp sort_le(_, nil), do: false
  defp sort_le(a, b), do: Autogenesis.ActionExecutor.Derivations.scalar(a) <= Autogenesis.ActionExecutor.Derivations.scalar(b)
end
