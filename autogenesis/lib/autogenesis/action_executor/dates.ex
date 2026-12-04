defmodule Autogenesis.ActionExecutor.Dates do
  @moduledoc """
  Caller-local date anchoring (the viewer's UTC offset for one run) and date helpers.

  Split out of `Autogenesis.ActionExecutor` (CLEANUP-PLAN, section 7). The
  action vocabulary itself — every `do_execute/4` clause, in order — stays there.
  """


  # ====================================================================
  # CALLER-LOCAL DATE ANCHORING
  #
  # Rows stamp instants via "$now" (UTC ISO-8601). The server used to truncate
  # those instants — and anchor every "today" window — in UTC, while the Dart
  # client's derived engine used the device wall clock. A Chicago user logging
  # a workout at 8pm got it credited to TOMORROW server-side (01:00 UTC),
  # today client-side: gates disagreed across the wire and streaks shifted by
  # a day for any evening user west of UTC. The fix is one convention: every
  # "which calendar day is this?" question is answered in the CALLER's zone.
  #
  # The offset is client-reported minutes (join → user_context → $context.
  # caller_tz_offset), pinned process-locally per run by put_tz_offset/1 —
  # the same serial-StateServer pattern :surface uses. No tz database needed;
  # DST is handled because the client re-reports its live offset each connect.
  # Date-ONLY strings ("2026-07-28") pass through untouched: the author named
  # a calendar day, there is nothing to convert. Automation runs (schedules,
  # sweepers) that carry no caller default to 0 = the previous UTC behavior,
  # unless the schedule entry supplies its own tz_offset.
  # ====================================================================

  @tz_offset_key {Autogenesis.ActionExecutor, :tz_offset}

  # CRUD-PLAN §4A — AN ACTION OPENED TO GUESTS CHANGES ONLY THE CALLER'S ROWS.
  #
  # `VisitorGateRepair` opens collection-only actions to link guests so a Join
  # or Add button works for them, and it never added `own_only` when the
  # action UPDATED or DELETED rows. So on a shipped carpool page any guest
  # could remove anybody's pickup by sending its id. The rule belongs HERE, at
  # the write, not in the repair, because the repair already ran on every
  # event that is live today and a direct dispatch skips any button the page
  # hides.
  #
  # Scope, deliberately narrow:
  #   * only when the dispatch came through an action with
  #     "open_to": "everyone" (`$context.guest_open`, set by dispatch_action) —
  #     members-only actions are untouched;
  #   * only update / delete / move / set_field / an upsert that hits an
  #     existing row — counters and toggles stay communal (a shared tally, a
  #     "done" tick). set_field joined Sep 16 2026: it overwrites any field
  #     with any value, which is an edit, not a tick – a guest could rename
  #     somebody's entry or mark somebody's order paid;
  #   * only rows addressed by a SINGLE client-supplied value. A compound
  #     `match` is the doctrine's compare-and-set (claim-if-free) or an
  #     identity match on the caller, which already carries its own guard.
  # The hosting team bypasses, exactly as with an authored own_only.
  @guest_row_ops ~w(collection_update collection_delete collection_move collection_upsert collection_set_field)

  def put_tz_offset(context) when is_map(context) do
    Process.put(@tz_offset_key, normalize_tz_offset(Map.get(context, "caller_tz_offset")))
  end

  def put_tz_offset(_), do: Process.put(@tz_offset_key, 0)

  # Save/restore for derive_for_viewer/3, which runs OUTSIDE a serialized
  # action run (in the channel process, once per viewer per egress) and must
  # not leave that viewer's offset behind for whatever the process does next.
  def peek_tz_offset, do: Process.get(@tz_offset_key)
  def restore_tz_offset(v), do: Process.put(@tz_offset_key, v)

  # Clamped to real-world offsets (UTC-14..UTC+14) so a hostile client can't
  # skew date math by years. Anything unparseable degrades to 0 (UTC).
  defp normalize_tz_offset(n) when is_integer(n) and n >= -840 and n <= 840, do: n

  defp normalize_tz_offset(n) when is_binary(n) do
    case Integer.parse(n) do
      {i, _} -> normalize_tz_offset(i)
      _ -> 0
    end
  end

  defp normalize_tz_offset(n) when is_float(n), do: normalize_tz_offset(trunc(n))
  defp normalize_tz_offset(_), do: 0

  defp tz_offset_min do
    case Process.get(@tz_offset_key) do
      n when is_integer(n) -> n
      _ -> 0
    end
  end

  # A forecast evaluates the same date expressions as execution at each scheduled time.
  def now, do: Process.get({__MODULE__, :forecast_at}) || DateTime.utc_now()

  def at(instant, fun) do
    key = {__MODULE__, :forecast_at}
    previous = Process.put(key, instant)
    offset = peek_tz_offset()
    try do
      fun.()
    after
      if previous, do: Process.put(key, previous), else: Process.delete(key)
      restore_tz_offset(offset)
    end
  end

  # "Today" on the caller's wall clock.
  def local_today do
    now() |> DateTime.add(tz_offset_min() * 60, :second) |> DateTime.to_date()
  end

  # Shift an instant into the caller's zone (for day-truncation / bucketing).
  def shift_local(%DateTime{} = dt), do: DateTime.add(dt, tz_offset_min() * 60, :second)
  def shift_local(other), do: other

  # to_date/1's caller-local twin: an INSTANT maps to the caller's calendar
  # day; a date-only string is already a calendar day and passes through.
  def to_local_date(%Date{} = d), do: d
  def to_local_date(%DateTime{} = dt), do: dt |> shift_local() |> DateTime.to_date()

  def to_local_date(v) when is_binary(v) and v != "" do
    case DateTime.from_iso8601(v) do
      {:ok, dt, _} ->
        dt |> shift_local() |> DateTime.to_date()

      _ ->
        case Date.from_iso8601(String.slice(v, 0, 10)) do
          {:ok, d} -> d
          _ -> nil
        end
    end
  end

  def to_local_date(_), do: nil

  # Parse an ISO date/datetime string to a Date (date part only), or nil.
  def to_date(%Date{} = d), do: d

  def to_date(v) when is_binary(v) and v != "" do
    case DateTime.from_iso8601(v) do
      {:ok, dt, _} ->
        DateTime.to_date(dt)

      _ ->
        case Date.from_iso8601(String.slice(v, 0, 10)) do
          {:ok, d} -> d
          _ -> nil
        end
    end
  end

  def to_date(_), do: nil

  # Is `date` inside the relative window anchored at `today`? See array_date_filter.
  def date_in_window?(nil, _today, _window), do: false

  def date_in_window?(date, today, window) do
    case window do
      "today" ->
        Date.compare(date, today) == :eq

      "past" ->
        Date.compare(date, today) == :lt

      "next_7_days" ->
        Date.compare(date, today) != :lt and Date.diff(date, today) <= 7

      # CALENDAR-PERIOD windows — "this month's payments", "this week's
      # workouts", "spend this year". Date-only like the rest; week starts
      # Monday (Elixir's default).
      "this_week" ->
        Date.compare(date, Date.beginning_of_week(today)) != :lt and
          Date.compare(date, Date.end_of_week(today)) != :gt

      "this_month" ->
        date.year == today.year and date.month == today.month

      "this_year" ->
        date.year == today.year

      # Trailing window: today and the 29 days before it.
      "last_30_days" ->
        Date.compare(date, today) != :gt and Date.diff(today, date) < 30

      # "upcoming" and any unknown window default to today-or-later.
      _ ->
        Date.compare(date, today) != :lt
    end
  end

  # Coerce to an integer (for n/bins params). Tolerant of float/string input.
  def to_int(n) when is_integer(n), do: n
  def to_int(n) when is_float(n), do: trunc(n)

  def to_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {i, _} -> i
      _ -> 0
    end
  end

  def to_int(_), do: 0

  # Linear-interpolation percentile over a SORTED numeric list. p in 0..100.
  def percentile_of([], _p), do: 0
  def percentile_of([v], _p), do: v

  def percentile_of(sorted, p) do
    p = max(0.0, min(100.0, p * 1.0))
    n = length(sorted)
    rank = p / 100 * (n - 1)
    lo = trunc(rank)
    frac = rank - lo
    a = Enum.at(sorted, lo)
    b = Enum.at(sorted, min(lo + 1, n - 1))
    a + (b - a) * frac
  end

  # Tidy number for histogram bucket labels: drop ".0" on whole numbers.
  def round_num(n) when is_number(n) do
    if n == trunc(n), do: trunc(n), else: Float.round(n * 1.0, 1)
  end

  def round_num(n), do: n

  # Match a record's field value against a resolved match value. Scalar equality
  # normally; MEMBERSHIP when the match is a LIST — that's what makes bulk
  # selection work (collection_delete/update with match_value
  # "$action_payload.ids", a list of selected row ids).
  # OWN-ONLY collection ops: with "own_only": true, an op only touches rows
  # the CALLER created (created_by — server-stamped, unforgeable). The app
  # OWNER bypasses (they administer everything). This is the ENFORCEMENT
  # point: hiding the button in the UI is convenience, this is security.
  # "own_field" names the field holding the row's author when it is not the
  # stamped "created_by" — a $state array written by array_push/array_upsert
  # carries whatever its value_source named ("member", "logged_by", "who").
  # Such a field is just as unforgeable AS LONG AS ITS VALUE CAME FROM $context,
  # which only this module can resolve; naming a field the client fills is a
  # declaration that buys nothing, which is why the doctrine teaches the two
  # together. Collection rows keep the default: their created_by is stamped in
  # the insert path and cannot be supplied.
  def own_guard(%{"own_only" => true} = action, state) do
    ctx = Map.get(state, "$context", %{})

    field =
      case Map.get(action, "own_field") do
        f when is_binary(f) and f != "" -> f
        _ -> "created_by"
      end

    # THE SUPERUSER IS THE HOSTING TEAM, not one person. own_only means "your
    # own row" with an override for whoever is running the event, and running
    # it is exactly what a co-host is for — every platform host surface (the
    # desk, a blast, rsvp_close, the date and slot locks) already gates on
    # host?/2. Owner-only here was the reason a co-host could be SHOWN a tidy
    # -up control and then refused by it, which is the view/enforcement split
    # the doctrine warns about, one layer further in.
    if Map.get(ctx, "is_owner") == true or Map.get(ctx, "is_host") == true do
      fn _r -> true end
    else
      caller = Autogenesis.ActionExecutor.Derivations.scalar(Map.get(ctx, "caller_id"))
      # is_map/1 FIRST: a $state array may hold bare scalars, and Map.get/2 on a
      # binary raises. A scalar row records no author, so it can never be the
      # caller's — refusing is both the fail-closed answer and the honest one.
      fn r -> is_map(r) and caller != "" and Autogenesis.ActionExecutor.Derivations.scalar(Map.get(r, field)) == caller end
    end
  end

  def own_guard(%{"type" => type} = action, state) when type in @guest_row_ops do
    if guest_row_guard?(action, state),
      do: own_guard(Map.put(action, "own_only", true), state),
      else: fn _r -> true end
  end

  def own_guard(_action, _state), do: fn _r -> true end

  @doc "The row ops held to a guest's own rows by default (read by AstRepair.Forms)."
  def guest_row_ops, do: @guest_row_ops

  defp guest_row_guard?(action, state) do
    ctx = Map.get(state, "$context", %{})
    ctx["guest_open"] == true and not compound_match?(action) and not own_only?(action)
  end

  defp own_only?(%{"own_only" => true}), do: true
  defp own_only?(_), do: false

  # The toast an own-guard refusal carries, for an authored own_only AND for
  # the guest default above.
  def guarded_action(action, state) do
    if guest_row_guard?(action, state), do: Map.put(action, "own_only", true), else: action
  end

  # Honest feedback when an own_only op matched rows but the guard blocked
  # them all — silence would read as a broken button.
  # CLAIM-IF-FREE ON A ROW THAT ALREADY EXISTS. A COMPOUND `match` is a
  # compare-and-set — {"id": "$action_payload.id", "claimed_by": ""} writes the
  # row only while it is still free — and under the per-build single writer that
  # is atomic. A SINGLE-field match cannot express a precondition, so a miss
  # there is an ordinary no-op (a deleted row, a stale id) and stays silent as
  # it always has; a COMPOUND miss is the precondition failing, which on a claim
  # list means somebody got there first.
  #
  # Until this, the loser was told nothing AND the rest of their sequence ran,
  # so they were shown "You've got it!" while the page quietly disagreed. Same
  # contract as unique_by on the insert side, which halts and toasts for exactly
  # this reason — and `conflict_message` overrides the words in both places.
  # Zero shipped templates use a compound match on an update, so this can only
  # fire on the shape it was written for.
  def cas_miss?(action, rows, matches) do
    compound_match?(action) and not Enum.any?(rows, matches)
  end

  defp compound_match?(%{"match" => m}) when is_map(m), do: map_size(m) > 1
  defp compound_match?(_), do: false

  def own_blocked_effects(%{"own_only" => true}, effects, true),
    do: [{:toast, "You can only change your own entries.", "warning"} | effects]

  def own_blocked_effects(_action, effects, _blocked), do: effects

  def match_value?(field_val, resolved_match) when is_list(resolved_match) do
    fv = Autogenesis.ActionExecutor.Derivations.scalar(field_val)
    Enum.any?(resolved_match, fn m -> Autogenesis.ActionExecutor.Derivations.scalar(m) == fv end)
  end

  def match_value?(field_val, resolved_match),
    do: Autogenesis.ActionExecutor.Derivations.scalar(field_val) == Autogenesis.ActionExecutor.Derivations.scalar(resolved_match)
end
