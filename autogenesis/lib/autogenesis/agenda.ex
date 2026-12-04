defmodule Autogenesis.Agenda do
  @moduledoc """
  EVENTS PIVOT (the itinerary is the Agenda, Sep 2026): the declared
  schedule pointer, and the platform's read of it.

  THE PROBLEM. A page's schedule — the run of show, the trip's stops — lives
  in generated state under a schema one generation wrote (`blocks` with
  `at`/`title`/`place`, `stops` with `date`/`name`/`address`). The platform
  could not read it, so the d0 push said "is today" and nothing more, the
  manager's brief had no idea what the day held, and the `.ics` carried the
  event but not its days. The `pulse` pattern solved this exact shape for
  one number; this is the same pattern for one list.

  THE CONTRACT. A page may declare ONE top-level `"agenda"` pointer:

      "agenda": {"source": "blocks", "at": "at", "title": "title", "detail": "place"}

    * `source`  a bare state key (a seeded list, a derived key) or a
                collection name — never a `$state.` binding;
    * `at`      the row field holding the datetime (ISO datetime, an ISO
                date for an all-day item, or a UTC instant the DatePicker
                wrote) — default "at";
    * `title`   the row field for the headline — default "title";
    * `detail`  optional second line (place, address, category);
    * `day_starts_at`
                the hour a DAY begins for this schedule, 0-12, default 0.
                A bar crawl running 19:30 to 01:00 is ONE night and two
                calendar dates, and every reader of this pointer counted the
                dates: the page printed a second day header for the last stop,
                the .ics split one evening into a VEVENT per item, and the
                corpus quietly compressed a real crawl into six stops before
                midnight so it would not fracture. With `"day_starts_at": 4`
                everything before 04:00 belongs to the night before. It moves
                nothing and re-times nothing — an item's clock is untouched,
                only the DAY it is filed under changes.

  `AgendaValidator` checks the shape at build time. The platform never
  writes to the pointer; it only READS through it, here:

    * `items/1`       the parsed, sorted schedule (organizer-local clocks);
    * `first_up/2`    the first item of a day — the d0 push's "first up";
    * `today_line/2`  the brief's line ("4 on today's schedule · first: …");
    * `EventIcs`      day items as VEVENTs (multi-day) or a Schedule block
                      in the description (single day).

  Everything here is pure except `items/1`'s two reads (the synced state
  blob, and the collection when the state key is empty) — and `shift/2`, the
  one write, which exists because of the gap those reads made obvious.

  ## THE SCHEDULE FOLLOWS THE EVENT — `plan_shift/2` and `shift/2`

  Seed macros expand ONCE, at first open. So a host who moved their party from
  the 14th to the 21st kept a run of show dated the 14th: two answers to "when
  is this" on one page, in the .ics, and in the day-before push. `$event_date`
  fixes where a schedule STARTS; this is what keeps it right afterwards.

  IT IS NOT A PLATFORM WRITE, and the distinction is the whole design. Every
  other platform write into page state lands in a key the page DECLARED for the
  platform (`headcount_target`, `goal_target`, `date_target`, `sessions_target`).
  The agenda `source` is the page's OWN list, and writing through a pointer the
  platform only ever reads would have crossed a line the doctrine draws. So the
  HOST taps: `plan_shift/2` computes the offer at the moment the date changes,
  the details sheet asks — the same shape ANNOUNCE uses for "Tell everyone?",
  which is her own decision about where a consequence belongs — and `shift/2`
  applies exactly what they were shown. Same arrangement as `poll_lock`: a host
  tap is what turns a platform read into a write.

  The shift preserves everything but the day. Each row's stored string keeps
  its own shape — naive, all-day, a trailing Z — because only the leading
  `YYYY-MM-DD` is rewritten; clocks, ordering and the night-of boundary are
  untouched. A schedule whose rows live in a COLLECTION (a trip's stops) is
  read from those rows and moved in them, and the page's synced copy with them
  – moving only the copy would be undone by the next load.
  """

  alias Autogenesis.{Collections, Sandbox, ShareCopy}

  @type item :: %{
          at: NaiveDateTime.t() | Date.t(),
          all_day: boolean,
          title: String.t(),
          detail: String.t() | nil,
          day: Date.t()
        }

  @doc "The normalized pointer from an AST, or nil when none is declared."
  def spec(%{"agenda" => %{"source" => source} = a}) when is_binary(source) and source != "" do
    %{
      source: source,
      at: field(a["at"], "at"),
      title: field(a["title"], "title"),
      detail: if(is_binary(a["detail"]) and a["detail"] != "", do: a["detail"], else: nil),
      day_starts_at: boundary(a["day_starts_at"])
    }
  end

  def spec(_), do: nil

  defp field(v, _default) when is_binary(v) and v != "", do: v
  defp field(_, default), do: default

  # Clamped to 0..12: past noon it is not "the night before" any more, it is a
  # different schedule. Anything else degrades to 0, the calendar day, which is
  # what every page that does not declare it already gets.
  defp boundary(h) when is_integer(h) and h >= 0 and h <= 12, do: h

  defp boundary(h) when is_binary(h) do
    case Integer.parse(String.trim(h)) do
      {n, ""} -> boundary(n)
      _ -> 0
    end
  end

  defp boundary(_), do: 0

  @doc """
  The schedule for a build: parsed, sorted, clocks in the organizer's day.
  `[]` when the page declares no agenda or it is empty.
  """
  def items(%Sandbox.Build{} = build) do
    ast = decode(build.raw_code)

    case spec(ast) do
      nil ->
        []

      spec ->
        state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})
        rows = rows_for(build.id, ast, state, spec.source)
        parse_items(rows, spec, owner_offset_minutes(build.id))
    end
  rescue
    _ -> []
  end

  def items(build_id) when is_integer(build_id), do: items(Sandbox.get_build!(build_id))
  def items(_), do: []

  # The synced state blob first (a collection-backed key is hydrated there by
  # on_mount collection_query); the collection itself when the key is empty
  # — a fresh server restart, or a page whose on_mount hasn't run yet.
  defp rows_for(build_id, ast, state, source) do
    case Map.get(state, source) do
      [_ | _] = rows ->
        rows

      _ ->
        if collection?(ast, source), do: Collections.list(build_id, source), else: []
    end
  end

  defp collection?(ast, name) do
    Map.has_key?(Map.get(ast, "collections") || %{}, name) or
      Map.has_key?(Map.get(ast, "schemas") || %{}, name)
  end

  @doc """
  Pure: rows → items. `offset_minutes` is the organizer's UTC offset, used
  ONLY for instants (a trailing Z / offset — what the DatePicker writes);
  naive strings and dates are wall-clock already and pass through.
  """
  def parse_items(rows, spec, offset_minutes \\ 0) when is_list(rows) do
    rows
    |> Enum.filter(&is_map/1)
    |> Enum.flat_map(fn row ->
      case parse_at(Map.get(row, spec.at), offset_minutes) do
        nil ->
          []

        {at, all_day} ->
          title = to_text(Map.get(row, spec.title))

          if title == "" do
            []
          else
            [
              %{
                at: at,
                all_day: all_day,
                title: title,
                detail: spec.detail && blank_to_nil(to_text(Map.get(row, spec.detail))),
                # THE DAY THIS ITEM IS FILED UNDER, decided once, here. Every
                # reader — on_day, first_up, span_days, the brief, the .ics —
                # goes through day_of/1, so stamping it at parse time is what
                # makes one declaration reach all of them without threading an
                # hour through five public signatures.
                day: filed_under(at, Map.get(spec, :day_starts_at) || 0)
              }
            ]
          end
      end
    end)
    |> Enum.sort_by(&sort_key/1)
  end

  defp sort_key(%{at: %Date{} = d}), do: {Date.to_iso8601(d), "00:00:00"}
  defp sort_key(%{at: %NaiveDateTime{} = n}), do: {Date.to_iso8601(NaiveDateTime.to_date(n)), Time.to_iso8601(NaiveDateTime.to_time(n))}

  @doc """
  The schedule's reading of one "when" value – `{NaiveDateTime | Date,
  all_day?}` on the organizer's clock, or nil. Public so every pointer that
  carries a time reads it the one way (DAYS-AND-SLOTS-PLAN §B6: the claims
  pointer's `at`).
  """
  def parse_when(value, offset_minutes \\ 0), do: parse_at(value, offset_minutes)

  @doc "The organizer's UTC offset in minutes, as the schedule reads it (0 when unknown)."
  def owner_offset(build_id) when is_integer(build_id), do: owner_offset_minutes(build_id)
  def owner_offset(_), do: 0

  defp parse_at(%DateTime{} = dt, offset), do: {dt |> DateTime.add(offset * 60, :second) |> DateTime.to_naive(), false}
  defp parse_at(%NaiveDateTime{} = n, _), do: {n, false}
  defp parse_at(%Date{} = d, _), do: {d, true}

  defp parse_at(s, offset) when is_binary(s) do
    s = String.trim(s)

    cond do
      s == "" ->
        nil

      Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, s) ->
        case Date.from_iso8601(s) do
          {:ok, d} -> {d, true}
          _ -> nil
        end

      # "2026-10-04T14:00" – a time with no seconds, as a host or a page
      # writes one (DAYS-AND-SLOTS-PLAN §B6). Read as that minute.
      Regex.match?(~r/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}$/, s) ->
        parse_at(s <> ":00", offset)

      true ->
        case DateTime.from_iso8601(s) do
          # An instant (Z / offset): the DatePicker's UTC — shift to the owner's clock.
          {:ok, dt, _} ->
            parse_at(dt, offset)

          _ ->
            case NaiveDateTime.from_iso8601(s) do
              {:ok, n} -> {n, false}
              _ -> nil
            end
        end
    end
  end

  defp parse_at(_, _), do: nil

  @doc "The items falling on `date`."
  def on_day(items, %Date{} = date), do: Enum.filter(items, &(day_of(&1) == date))

  @doc "The first item of `date`, or nil."
  def first_up(items, %Date{} = date), do: items |> on_day(date) |> List.first()

  @doc "The number of distinct days the schedule spans."
  def span_days(items), do: items |> Enum.map(&day_of/1) |> Enum.uniq() |> length()

  # The stamp wins when it is there; the two fallbacks keep every item map
  # built outside parse_items/3 (fixtures, EventIcs' own shapes) working
  # exactly as before.
  defp day_of(%{day: %Date{} = d}), do: d
  defp day_of(%{at: %Date{} = d}), do: d
  defp day_of(%{at: %NaiveDateTime{} = n}), do: NaiveDateTime.to_date(n)

  # An all-day item names a date and has no clock to be early in — it is filed
  # on the date it names, whatever the boundary.
  defp filed_under(%Date{} = d, _hour), do: d
  defp filed_under(%NaiveDateTime{} = n, 0), do: NaiveDateTime.to_date(n)

  defp filed_under(%NaiveDateTime{} = n, hour) when is_integer(hour) do
    if n.hour < hour do
      n |> NaiveDateTime.to_date() |> Date.add(-1)
    else
      NaiveDateTime.to_date(n)
    end
  end

  defp filed_under(at, _hour), do: at

  @doc ~s(The clock phrase for an item — "11 AM", "2:30 PM"; nil for an all-day item.)
  def clock(%{all_day: true}), do: nil

  def clock(%{at: %NaiveDateTime{} = n}) do
    ShareCopy.time_phrase(Calendar.strftime(n, "%H:%M"), nil)
  end

  @doc ~s(One item as a phrase: "Judging at 11 AM" / "Check in".)
  def phrase(item) do
    case clock(item) do
      nil -> item.title
      c -> "#{item.title} at #{c}"
    end
  end

  @doc ~s(The d0 push's suffix: " – first up: Judging at 11 AM"; "" when nothing is on that day.)
  def first_up_suffix(items, %Date{} = date) do
    case first_up(items, date) do
      nil -> ""
      item -> " – first up: " <> phrase(item)
    end
  end

  @doc ~s(The brief's line for `date`: "4 on today's schedule · first: Judging at 11 AM"; nil when empty.)
  def today_line(items, %Date{} = date) do
    case on_day(items, date) do
      [] ->
        nil

      [only] ->
        "On today's schedule: " <> phrase(only)

      [first | _] = day ->
        "#{length(day)} on today's schedule · first: " <> phrase(first)
    end
  end

  @doc "The schedule as lines for the assistant / the .ics description, grouped by day when it spans more than one."
  def text_lines(items, limit \\ 12) do
    multi = span_days(items) > 1

    items
    |> Enum.take(limit)
    |> Enum.map(fn item ->
      day = if multi, do: Calendar.strftime(day_of(item), "%a %b %-d") <> " · ", else: ""
      time = case clock(item), do: (nil -> ""; c -> c <> " ")
      detail = if item.detail, do: " (" <> item.detail <> ")", else: ""
      day <> time <> item.title <> detail
    end)
  end

  @doc """
  The offer: what a date change would do to the declared schedule, or nil when
  there is nothing to offer.

  Returns `%{count, days, from, to, line}` — `days` is what the host taps to
  apply, and `line` is the sentence they read before they do.

  `before` and `after` are the build either side of the write, which is where
  both dates exist at once. Only a `dated` or `goal` event is ever offered: those
  have ONE day, so "the schedule moved with it" has a single meaning. A
  RECURRING event's next occurrence also moves when its cadence changes, and
  dragging a per-round schedule wholesale onto the new next date would be a
  guess about a page the platform cannot read that far into. When the event had NO date before (a `tbd` event
  the DatePoll just settled, or a gallery event given its date in Make it
  yours), the day it was made stands in for it – the day its seeds were filled
  against – so locking in a date drags a plan seeded on the wrong day onto the right one,
  which is the case that would otherwise never be caught.
  """
  def plan_shift(before, after_build) do
    ast = decode(Map.get(after_build, :raw_code))

    with true <- Map.get(after_build, :lifecycle) == "dated",
         spec when not is_nil(spec) <- spec(ast),
         rows when rows != [] <- state_rows(after_build, ast, spec) do
      dates = row_dates(rows, spec)
      id = Map.get(after_build, :id)
      anchor = held_anchor(id, dates) || Autogenesis.Occurrence.next(before) || seeded_on(before)
      hold_anchor(id, anchor, dates)
      plan_shift_for(rows, spec, anchor, Autogenesis.Occurrence.next(after_build))
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # WHERE THE PLAN SITS (MANUAL-LIFECYCLE-AUDIT F87, Journey 67). The offer
  # measured from the event's previous date. A host who moved the event and
  # tapped Leave it kept the schedule where it was, so moving the event BACK
  # offered to push the plan away from the day it already matched – Oct
  # 23–25 offered "+2 days" against Oct 21. The day the plan is aligned to is
  # kept beside its dates: set the first time an offer is made, moved with the
  # plan by `shift/2`, and carried along when the host moves the whole plan
  # by hand (every row by the same days). Edited unevenly, the plan keeps the
  # day it had.
  @anchor_key "agenda:anchor"

  defp held_anchor(nil, _dates), do: nil

  defp held_anchor(id, dates) do
    with %{"date" => d, "dates" => snap} when is_binary(d) and is_list(snap) <- Sandbox.Store.get_raw(id, @anchor_key, nil),
         {:ok, anchor} <- Date.from_iso8601(d) do
      now = dates |> Enum.filter(&match?(%Date{}, &1)) |> Enum.sort(Date)
      was = snap |> Enum.map(&Date.from_iso8601/1) |> Enum.flat_map(fn {:ok, x} -> [x]; _ -> [] end) |> Enum.sort(Date)

      case {now, was} do
        {[n | _], [w | _]} when length(now) == length(was) ->
          delta = Date.diff(n, w)
          if Enum.zip(now, was) |> Enum.all?(fn {a, b} -> Date.diff(a, b) == delta end),
            do: Date.add(anchor, delta),
            else: anchor

        _ ->
          anchor
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp hold_anchor(nil, _anchor, _dates), do: :ok

  defp hold_anchor(id, %Date{} = anchor, dates) do
    iso = for %Date{} = d <- dates, do: Date.to_iso8601(d)
    Sandbox.Store.put_quiet(id, @anchor_key, %{"date" => Date.to_iso8601(anchor), "dates" => iso})
    :ok
  rescue
    _ -> :ok
  end

  defp hold_anchor(_id, _anchor, _dates), do: :ok

  # The day an undated event's `$event_date` seeds were filled against: with no
  # anchor they expand as today (SeedDates), and that is the event's first
  # mount – the day it was made. The schedule's first row is NOT that day when
  # the plan runs up to the event: The Send-Off's jobs start 18 days before,
  # so anchoring on the first job moved every job 18 days late, "Book the back
  # room" onto the party itself (WALK-LOG Journey 39, Found broken 1).
  defp seeded_on(%{inserted_at: %NaiveDateTime{} = at}), do: NaiveDateTime.to_date(at)
  defp seeded_on(%{inserted_at: %DateTime{} = at}), do: DateTime.to_date(at)
  defp seeded_on(_), do: nil

  @doc """
  The pure half of `plan_shift/2` — rows and dates in, the offer out — so the
  rule can be driven directly instead of through two DB reads. `from` may be
  nil (an event that had no date), in which case the schedule's own first day
  stands in for it.
  """
  def plan_shift_for(rows, spec, from, to)

  def plan_shift_for(rows, spec, from, %Date{} = to) when is_list(rows) do
    with dates when dates != [] <- row_dates(rows, spec),
         %Date{} = anchor <- from || (dates |> Enum.sort(Date) |> List.first()),
         days when days != 0 <- Date.diff(to, anchor) do
      %{
        "count" => length(dates),
        "days" => days,
        "from" => Date.to_iso8601(anchor),
        "to" => Date.to_iso8601(to),
        "line" => shift_line(length(dates), days)
      }
    else
      _ -> nil
    end
  end

  def plan_shift_for(_rows, _spec, _from, _to), do: nil

  @doc """
  Apply the shift the host tapped: move every dated row of the declared
  schedule by `days`, and nothing else.

  Re-derived server-side from the build's own declaration — the client names a
  number of days and never a row, a field or a value. Returns `{:ok, count}`,
  or `:noop` when the page has no schedule in state to move.
  """
  def shift(build, days) when is_integer(days) and days != 0 do
    ast = decode(Map.get(build, :raw_code))

    with spec when not is_nil(spec) <- spec(ast),
         rows when rows != [] <- state_rows(build, ast, spec),
         moved when moved != [] <- shift_rows(rows, spec, days) do
      if collection?(ast, spec.source),
        do: Collections.update_records(Map.get(build, :id), spec.source, moved)

      # The plan now sits `days` from where it sat (F87).
      id = Map.get(build, :id)

      at =
        case held_anchor(id, row_dates(rows, spec)) do
          %Date{} = held -> Date.add(held, days)
          nil -> Autogenesis.Occurrence.next(build)
        end

      hold_anchor(id, at, row_dates(moved, spec))

      write_rows(build, ast, spec.source, moved)
    else
      _ -> :noop
    end
  rescue
    _ -> :noop
  end

  def shift(_build, _days), do: :noop

  # The rows as the page holds them. A collection-backed schedule is its
  # database rows – the synced copy in state can lag them (F87, Journey 67:
  # a trip's stops were offered a move that would have changed only the copy).
  defp state_rows(build, ast, spec) do
    if collection?(ast, spec.source),
      do: Collections.list(Map.get(build, :id), spec.source) |> Enum.filter(&is_map/1),
      else: synced_rows(build, ast, spec)
  end

  defp synced_rows(build, ast, spec) do
    state = Sandbox.Store.get_raw(Map.get(build, :id), "app_state", nil) || Map.get(ast, "state", %{})

    case Map.get(state, spec.source) do
      [_ | _] = rows -> Enum.filter(rows, &is_map/1)
      _ -> []
    end
  end

  # The calendar day of every row that carries a parseable one. Boundary-aware,
  # so a nightcap at 00:45 counts as the night before exactly as it renders.
  defp row_dates(rows, spec) do
    for row <- rows,
        {at, _all_day} <- [parse_at(Map.get(row, spec.at), 0)],
        at != nil,
        do: filed_under(at, Map.get(spec, :day_starts_at) || 0)
  end

  defp shift_line(count, days) do
    subject = if count == 1, do: "1 item moves", else: "#{count} items move"
    n = abs(days)
    unit = if n == 1, do: "a day", else: "#{n} days"
    if days > 0, do: "#{subject} #{unit} later", else: "#{subject} #{unit} earlier"
  end

  @doc """
  Move every dated row by `days`. Pure, and public so the rule is testable
  without a build.

  ONLY the leading `YYYY-MM-DD` of the date field is rewritten, so the stored
  value keeps its own shape — a naive datetime stays naive, an all-day date
  stays a date, a trailing Z survives. A row without a parseable date is left
  exactly as it is rather than guessed at.
  """
  def shift_rows(rows, spec, days) when is_list(rows) and is_integer(days) do
    Enum.map(rows, fn row ->
      case Map.get(row, spec.at) do
        v when is_binary(v) ->
          case Date.from_iso8601(String.slice(v, 0, 10)) do
            {:ok, d} ->
              Map.put(row, spec.at, Date.to_iso8601(Date.add(d, days)) <> String.slice(v, 10..-1//1))

            _ ->
              row
          end

        _ ->
          row
      end
    end)
  end

  # Through the same door Rsvps.mirror_headcount uses — inside the per-build
  # writer, so a concurrent edit serializes instead of clobbering — but writing
  # the rows DIRECTLY rather than through an update_state action: the executor
  # re-resolves every value it passes, so a row field holding "$now" would be
  # rewritten on the way past, and nothing about moving a date wants that.
  # recompute_derived keeps anything derived over the schedule in step.
  defp write_rows(build, ast, source, rows) do
    build_id = Map.get(build, :id)

    result =
      Autogenesis.Builds.StateServer.update_on(build_id, "internal", fn stored ->
        current = if map_size(stored) > 0, do: stored, else: Map.get(ast, "state", %{})

        ns =
          current
          |> Map.put(source, rows)
          |> Autogenesis.ActionExecutor.recompute_derived(ast)

        {ns, ns}
      end)

    case result do
      {:ok, new_state} ->
        Phoenix.PubSub.broadcast(
          Autogenesis.PubSub,
          "build_#{build_id}",
          {:app_state_changed, "internal", new_state}
        )

        {:ok, length(rows)}

      _ ->
        :noop
    end
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp owner_offset_minutes(build_id) do
    case Sandbox.Store.get_raw(build_id, "owner_tz", %{}) do
      %{"minutes" => m} when is_integer(m) and abs(m) <= 900 -> m
      _ -> 0
    end
  rescue
    _ -> 0
  end

  defp decode(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp to_text(nil), do: ""
  defp to_text(s) when is_binary(s), do: String.trim(s)
  defp to_text(other), do: to_string(other)

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(s), do: s
end
