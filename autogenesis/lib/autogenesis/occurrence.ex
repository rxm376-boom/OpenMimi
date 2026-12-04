defmodule Autogenesis.Occurrence do
  @moduledoc """
  ROUNDS-PLAN §1 — the ONE answer to "which date is this event counting
  toward?".

  THE PROBLEM. Seven consumers (the serializer's `lifecycle_next`, the
  LifecycleSweeper, the EventBrief, the .ics, the share copy, the world
  readers, the sandbox's rail summaries) each projected the next occurrence
  from the cadence on their own. That was fine while the cadence was the
  only input; it stopped being fine the moment a host could MOVE one
  occurrence ("book club is on the 12th this month, not the 5th") — there
  was no single place to put the override, so the page grew its own
  `$state.meeting.date` that nothing platform-side could read.

  THE CONTRACT. `next/2` prefers the build's `next_date` (the host's
  declared next occurrence, `Sandbox.Build`) while it is set and not yet
  past, else the stored date (dated / a date-shaped goal) or the cadence's
  projection (recurring). Everything that needs the date reads it here;
  nothing else does cadence math.

  SERIES-END §1 — AND IT CAN STOP. A recurring build may declare a
  `lifecycle_end`, and `next/2` CLAMPS against it: past the end there is no
  next occurrence, so a series that has run its course stops projecting and
  the thirteen readers that go through this module follow with no change.

  Note what that costs the four readers that do NOT go through it: they read
  "no date" as "no terminus" (an ongoing page), which is the opposite of "it
  is over". `ended?/2` is here so each of them can ask the difference in one
  call rather than inventing its own test — it is the same clamp `next/2`
  applies, which is why an event whose LAST cadence day fell days before its
  declared end still reads as ended on the day after that last meeting rather
  than on the day after the end.

  ROUND-DAY-PLAN (Sep 22 2026) — TWO MORE INPUTS, SAME ONE ANSWER. A round
  the host called off (`skipped_dates`) is not the next one; the one after it
  is. And a floating cadence (`weekly:any`, `monthly:any`) has no day of its
  own: its next occurrence is the day the host set for the round, and until
  then there is none – only an OPEN ROUND (`tba_window/2`), which is what the
  rail places and the desk asks about.
  """

  alias Autogenesis.Cadence

  @doc """
  The next occurrence of a build as a Date, or nil when it has none
  (ongoing, tbd, a numeric goal, an unparseable param). `today` anchors the
  projection (the owner's day where the caller knows it).
  """
  def next(build, today \\ nil)

  def next(%{} = build, today) do
    today = today || Date.utc_today()
    lifecycle = Map.get(build, :lifecycle)
    param = Map.get(build, :lifecycle_param)

    case lifecycle do
      "dated" ->
        date_of(param)

      "recurring" when is_binary(param) and param != "" ->
        case override(build, today) do
          %Date{} = d -> within_series(build, d)
          # A floating cadence has no day of its own: until the round's day is
          # set there is no next occurrence, only an open round (`tba_window/2`).
          nil -> within_series(build, skip_off(build, param, Cadence.next_occurrence(param, today)))
        end

      _ ->
        nil
    end
  end

  def next(_, _), do: nil

  # ROUND-DAY-PLAN §1: a called-off round is not the next one – the one after
  # it is. Bounded, because a host could in principle call off a year of them.
  defp skip_off(build, param, %Date{} = day) do
    off = skipped(build)

    Enum.reduce_while(1..60, day, fn _, d ->
      cond do
        is_nil(d) -> {:halt, nil}
        MapSet.member?(off, Date.to_iso8601(d)) -> {:cont, Cadence.next_occurrence(param, Date.add(d, 1))}
        true -> {:halt, d}
      end
    end)
  end

  defp skip_off(_build, _param, _), do: nil

  @doc "The called-off rounds of a series, as a set of ISO days."
  def skipped(build) do
    case Map.get(build, :skipped_dates) do
      l when is_list(l) -> MapSet.new(l, &to_string/1)
      _ -> MapSet.new()
    end
  end

  @doc "Was this day's round called off?"
  def off?(build, %Date{} = day), do: MapSet.member?(skipped(build), Date.to_iso8601(day))
  def off?(_build, _), do: false

  @doc """
  Does this series leave each round's day open (`Cadence.floating?/1`)?
  """
  def floating?(%{} = build),
    do: Map.get(build, :lifecycle) == "recurring" and Cadence.floating?(Map.get(build, :lifecycle_param))

  def floating?(_), do: false

  @doc """
  THE OPEN ROUND OF A FLOATING SERIES WHOSE DAY IS NOT SET YET, as
  `{first, last}` – or nil when there is none: a fixed cadence, a round whose
  day is set, a series past its end.

  The round is the one `today` falls in, unless that round already HAPPENED
  (its day, kept in `next_date` after it passes, fell inside it) or was called
  off – then it is the next one. Pure over the row, so the rail, the desk and
  the page agree without a query.
  """
  def tba_window(build, today \\ nil)

  def tba_window(%{} = build, today) do
    today = today || Date.utc_today()

    with true <- floating?(build),
         nil <- next(build, today) do
      cadence = Map.get(build, :lifecycle_param)
      held = date_of(Map.get(build, :next_date))

      window =
        Enum.reduce_while(1..24, Cadence.window(cadence, today), fn _, {first, last} = w ->
          done? = (held && in_window?(held, w)) || Enum.any?(skipped(build), &in_window?(date_of(&1), w))
          if done?, do: {:cont, Cadence.window(cadence, Date.add(last, 1))}, else: {:halt, {first, last}}
        end)

      case {window, ends_on(build)} do
        {{first, _} = w, %Date{} = last} -> if Date.compare(first, last) == :gt, do: nil, else: w
        {w, _} -> w
      end
    else
      _ -> nil
    end
  end

  def tba_window(_, _), do: nil

  @months ~w(January February March April May June July August September October November December)

  @doc """
  THE OPEN ROUND'S DAY, NAMED BY ITS OWN WINDOW – "this month's day",
  "November's day", "next week's day", "the day for the week of Nov 9" – or
  nil with no open round. Walk, Journey 16: the day after October's round,
  the desk said "Set this month's day" of November's; the round is named by
  its window, not by the calendar the host happens to be reading it in.
  Projected (`round_day`) so no client works a round out.
  """
  def round_day(build, today \\ nil)

  def round_day(%{} = build, today) do
    today = today || event_today(build)

    with {first, _last} <- tba_window(build, today),
         noun when noun in ["week", "month"] <- Cadence.window_noun(Map.get(build, :lifecycle_param)) do
      cond do
        Date.compare(first, today) != :gt -> "this #{noun}'s day"
        noun == "month" -> Enum.at(@months, first.month - 1) <> "'s day"
        Date.diff(first, today) <= 7 -> "next week's day"
        true -> "the day for the week of " <> Calendar.strftime(first, "%b %-d")
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def round_day(_, _), do: nil

  defp in_window?(%Date{} = d, {first, last}),
    do: Date.compare(d, first) != :lt and Date.compare(d, last) != :gt

  defp in_window?(_, _), do: false

  @doc """
  What is still to be announced, as one word for copy and the client:
  "week" / "month" (a floating series' open round), "date" (an undecided
  one-off whose host will announce it), or nil.
  """
  def day_tba(build, today \\ nil)

  def day_tba(%{} = build, today) do
    cond do
      Map.get(build, :lifecycle) == "tbd" and Autogenesis.Sandbox.Build.host_announces?(build) -> "date"
      tba_window(build, today) != nil -> Cadence.window_noun(Map.get(build, :lifecycle_param))
      true -> nil
    end
  end

  def day_tba(_, _), do: nil

  # A day is part of the series while it is on or before the declared end.
  # No end declared: every day is, which is every recurring event today.
  defp within_series(build, %Date{} = day) do
    case ends_on(build) do
      %Date{} = last -> if Date.compare(day, last) == :gt, do: nil, else: day
      nil -> day
    end
  end

  defp within_series(_build, _), do: nil

  @doc """
  The declared last day of a recurring series as a Date, or nil. Reads the
  column only — whether the series is FINISHED is `ended?/2`, which is a
  different question: a weekly ending on a Monday has no meeting left from
  the Friday before.
  """
  def ends_on(%{} = build) do
    case Map.get(build, :lifecycle) do
      "recurring" -> date_of(Map.get(build, :lifecycle_end))
      _ -> nil
    end
  end

  def ends_on(_), do: nil

  @doc """
  Has this series run its course? True only for a recurring build that
  DECLARED an end and has no occurrence left inside it.

  THE ONE DEFINITION, deliberately: "no next occurrence" alone cannot mean
  this, because an ongoing page has no next occurrence either and is not
  over — and a date comparison against the end alone would be wrong in the
  window between the last meeting and the end date itself.
  """
  def ended?(build, today \\ nil)

  def ended?(%{} = build, today) do
    today = today || Date.utc_today()
    # A floating series with no day set has no next occurrence either, and is
    # not over while a round is still open (ROUND-DAY-PLAN).
    ends_on(build) != nil and next(build, today) == nil and tba_window(build, today) == nil
  end

  def ended?(_, _), do: false

  @doc """
  The LAST meeting of a series with a declared end — the final cadence day
  on or before it, which is what the wrap speaks about and what the calendar
  needs for its UNTIL. nil when nothing is declared or nothing lands inside.
  """
  def last_occurrence(%{lifecycle: "recurring", lifecycle_param: cadence} = build) when is_binary(cadence) do
    # A floating cadence has no days of its own to count back through: its
    # last meeting is whichever one is announced last, which no projection
    # can know ahead of time.
    #
    # THE MEETING THAT ACTUALLY HAPPENS (F59, Journey 59). A host who moves
    # the next meeting (`next_date`) moves a real day: the cadence day it
    # stands in for is not a meeting, and the moved day is. Read off the
    # cadence alone, a monthly-on-the-last club made today with its one
    # meeting moved to today found Sep 30 – before the club existed – so it
    # had no last meeting at all, stayed on its plans page past the end and
    # took a Going.
    with false <- Cadence.floating?(cadence),
         %Date{} = last <- ends_on(build) do
      moved = date_of(Map.get(build, :next_date))
      moved = if moved && Date.compare(moved, last) != :gt, do: moved
      replaced = if moved, do: replaced_day(build)

      # The last cadence day that is still a meeting: not the one the move
      # replaced, nor one the host called off (ROUND-DAY-PLAN §1).
      on_cadence =
        Enum.reduce_while(1..60, last_occurrence_on_or_before(cadence, last), fn _, day ->
          cond do
            is_nil(day) -> {:halt, nil}
            day == replaced or off?(build, day) -> {:cont, last_occurrence_on_or_before(cadence, Date.add(day, -1))}
            true -> {:halt, day}
          end
        end)

      on_cadence = if on_cadence && day_existed?(build, on_cadence), do: on_cadence

      [moved, on_cadence] |> Enum.reject(&is_nil/1) |> Enum.max(Date, fn -> nil end)
    else
      _ -> nil
    end
  end

  def last_occurrence(_), do: nil

  @doc "last_occurrence/1 as an ISO string, or nil (the next_iso/2 pattern)."
  def last_occurrence_iso(build) do
    case last_occurrence(build) do
      %Date{} = d -> Date.to_iso8601(d)
      _ -> nil
    end
  end

  @doc "next/2 as an ISO string, or nil."
  def next_iso(build, today \\ nil) do
    case next(build, today) do
      %Date{} = d -> Date.to_iso8601(d)
      _ -> nil
    end
  end

  @doc """
  The host's declared next occurrence when it is still ahead (today or
  later); nil once it has passed or when none is set.
  """
  def override(%{} = build, today \\ nil) do
    today = today || Date.utc_today()

    with "recurring" <- Map.get(build, :lifecycle),
         %Date{} = d <- date_of(Map.get(build, :next_date)),
         :lt <- Date.compare(today, Date.add(d, 1)) do
      d
    else
      _ -> nil
    end
  end

  @doc """
  Is the next occurrence a host override rather than the cadence's own day?
  Never on a series whose day varies (walk, Journey 16: "Moved from the usual
  day" under Nov 7 on a "day varies" series) – every round's day is set by
  hand there, and there is no usual day to move from.
  """
  def overridden?(build, today \\ nil), do: not floating?(build) and override(build, today) != nil

  @doc "The human cadence line (\"Weekly · Thu\"); nil except for recurring."
  def label(%{} = build) do
    case {Map.get(build, :lifecycle), Map.get(build, :lifecycle_param)} do
      {"recurring", p} when is_binary(p) -> Cadence.describe(p)
      _ -> nil
    end
  end

  def label(_), do: nil

  @doc """
  The occurrence dates of a recurring build in (today - lookback, today),
  newest first, not before `since`. A host override that has passed counts
  as an occurrence (it WAS the meeting); cadence days that fell while an
  override was pending do not (the meeting had moved away from them). Used
  by the sweeper to decide which occurrence a rollover is due for.
  """
  def past_occurrences(%{lifecycle: "recurring", lifecycle_param: cadence} = build, today, since, lookback)
      when is_binary(cadence) do
    override = date_of(Map.get(build, :next_date))
    replaced = replaced_day(build)

    cadence_days =
      for back <- 1..lookback,
          day = Date.add(today, -back),
          since == nil or Date.compare(day, since) != :lt,
          Cadence.next_occurrence(cadence, day) == day,
          # SERIES-END §1: a day past the end was never a meeting, so a
          # rollover is never due for one.
          within_series(build, day) != nil,
          # While an override is (or was) set, the cadence days up to and
          # including it are not meetings — the override replaced them —
          # and neither is the one cadence day it stands in for.
          override == nil or Date.compare(day, override) == :gt,
          day != replaced,
          # ROUND-DAY-PLAN §1: a called-off round was never a meeting.
          not off?(build, day),
          do: day

    override_days =
      if override != nil and within_series(build, override) != nil and
           Date.compare(override, today) == :lt and
           Date.diff(today, override) <= lookback and
           not off?(build, override) and
           (since == nil or Date.compare(override, since) != :lt),
         do: [override],
         else: []

    (cadence_days ++ override_days)
    |> Enum.uniq()
    |> Enum.sort({:desc, Date})
  end

  def past_occurrences(_build, _today, _since, _lookback), do: []

  @doc """
  The cadence day a host override STANDS IN FOR — the nearest cadence
  occurrence to the moved date (before or after it). nil without an
  override. The sweeper stamps it when the override rolls over so a meeting
  that never happened does not fire a second reset.
  """
  def replaced_day(%{lifecycle: "recurring", lifecycle_param: cadence} = build) when is_binary(cadence) do
    # A floating round's day stands in for no cadence day – there are none.
    case not Cadence.floating?(cadence) and date_of(Map.get(build, :next_date)) do
      %Date{} = override ->
        after_ = Cadence.next_occurrence(cadence, Date.add(override, 1))
        before = last_occurrence_on_or_before(cadence, override)

        case {before, after_} do
          {nil, a} -> a
          {b, nil} -> b
          {b, a} -> if Date.diff(override, b) <= Date.diff(a, override), do: b, else: a
        end

      _ ->
        nil
    end
  end

  def replaced_day(_), do: nil

  # A cadence day only counts as a MEETING if the event existed on it. The
  # search below walks back a year, so an annual series ending in January
  # would otherwise claim last June as its final meeting even when the event
  # was created in December — and the wrap would say goodbye to something
  # that never happened. Same reason the sweeper's rollover walk takes
  # `since` from inserted_at.
  defp day_existed?(build, %Date{} = day) do
    case Map.get(build, :inserted_at) do
      %DateTime{} = dt -> Date.compare(day, DateTime.to_date(dt)) != :lt
      %NaiveDateTime{} = dt -> Date.compare(day, NaiveDateTime.to_date(dt)) != :lt
      _ -> true
    end
  end

  # The last cadence occurrence on or before a date (searching back a year).
  defp last_occurrence_on_or_before(cadence, date) do
    Enum.find_value(0..366, fn back ->
      day = Date.add(date, -back)
      if Cadence.next_occurrence(cadence, day) == day, do: day
    end)
  end

  @doc """
  The noun for one round of a series, capitalized: the page's own
  (`epochs.label`) when it declares one, else the cadence's — a daily's
  "Day", a weekly's "Week", a monthly's "Month", a yearly's "Year", and
  "Round" for anything else (a manual-only series on an ongoing event).
  """
  def round_label(build, page_label \\ nil)

  def round_label(_build, l) when is_binary(l) and l != "", do: String.capitalize(l)

  def round_label(%{} = build, _) do
    case {Map.get(build, :lifecycle), Map.get(build, :lifecycle_param)} do
      {"recurring", "daily"} -> "Day"
      {"recurring", "weekly:" <> _} -> "Week"
      {"recurring", "biweekly:" <> _} -> "Round"
      {"recurring", "monthly:" <> _} -> "Month"
      {"recurring", "yearly:" <> _} -> "Year"
      _ -> "Round"
    end
  end

  def round_label(_, _), do: "Round"

  # ==========================================================================
  # MULTIDAY-PLAN §2 — THE SPAN. The one answer to "which days does this
  # event occupy, and which of them is today?". Every reader that used to
  # compare today against the start date alone (the countdown, the desk, the
  # watchers, the rail, the weather window, the .ics, the share copy) asks
  # here instead, so a three-day trip is "on" on all three days everywhere at
  # once. A one-day event is a span of one, so a reader never branches on
  # "is it multi-day?" to get the arithmetic right.
  # ==========================================================================

  @doc """
  The declared last day of a DATED event that runs several days, or nil
  (one day). The column's other meaning – a series' end – is `ends_on/1`;
  the two never mix because each reads its own lifecycle.
  """
  def last_day(%{} = build) do
    with "dated" <- Map.get(build, :lifecycle),
         %Date{} = first <- date_of(Map.get(build, :lifecycle_param)),
         %Date{} = last <- date_of(Map.get(build, :lifecycle_end)),
         :gt <- Date.compare(last, first) do
      last
    else
      _ -> nil
    end
  end

  def last_day(_), do: nil

  @doc "last_day/1 as an ISO string, or nil."
  def last_day_iso(build) do
    case last_day(build) do
      %Date{} = d -> Date.to_iso8601(d)
      _ -> nil
    end
  end

  @doc "Does this event run more than one day?"
  def multi_day?(build), do: last_day(build) != nil

  @doc """
  The days the event's current (or next) occurrence occupies, as
  `{first, last}` Dates, or nil when it has no day. A one-day event is
  `{d, d}`. A series' meeting is its own one day.
  """
  def span(build, today \\ nil)

  def span(%{} = build, today) do
    case next(build, today) do
      %Date{} = first -> {first, last_day(build) || first}
      _ -> nil
    end
  end

  def span(_, _), do: nil

  @doc "How many days the span covers (1 for a one-day event), or nil."
  def span_length(build, today \\ nil) do
    case span(build, today) do
      {first, last} -> Date.diff(last, first) + 1
      _ -> nil
    end
  end

  @doc "Every day of the span in order, or []."
  def span_days(build, today \\ nil) do
    case span(build, today) do
      {first, last} -> Date.range(first, last) |> Enum.to_list()
      _ -> []
    end
  end

  @doc "Is `day` one of the event's days?"
  def in_span?(build, %Date{} = day) do
    case span(build, day) do
      {first, last} -> Date.compare(day, first) != :lt and Date.compare(day, last) != :gt
      _ -> false
    end
  end

  def in_span?(_, _), do: false

  @doc """
  Which day of the event `today` is, as `{n, of}` – `{2, 3}` on the Saturday
  of a Friday-to-Sunday trip – or nil outside the span or on a one-day event
  (nobody says "day 1 of 1").
  """
  def day_of_span(build, %Date{} = today) do
    with {first, last} when first != last <- span(build, today),
         true <- in_span?(build, today) do
      {Date.diff(today, first) + 1, Date.diff(last, first) + 1}
    else
      _ -> nil
    end
  end

  def day_of_span(_, _), do: nil

  @doc """
  Days from `today` to the span's LAST day: positive before it ends, 0 on
  the last day, negative after. The "is it over?" arithmetic every
  day-after reader (the wrap, the closing concern, settle-up, the week-later
  photo ask) anchors on, where the countdown anchors on the first day.
  """
  def days_to_end(build, %Date{} = today) do
    case span(build, today) do
      {_first, last} -> Date.diff(last, today)
      _ -> nil
    end
  end

  def days_to_end(_, _), do: nil

  @doc """
  Has the event's last day passed? A dated one-day event: the day after it.
  Not the same question as `ended?/2` (a series that has run its course).
  """
  def over?(build, %Date{} = today) do
    case days_to_end(build, today) do
      n when is_integer(n) -> n < 0
      _ -> false
    end
  end

  def over?(_, _), do: false

  @doc """
  The span as words in the house's long-date form (`Announce.long_date/1`):
  "Fri, Oct 3 – Sun, Oct 5", or the one day ("Fri, Oct 3"). nil with no
  day. En dash, the house style for product copy.
  """
  def range_words(build, today \\ nil) do
    case span(build, today) do
      {d, d} -> day_words(d)
      {first, last} -> "#{day_words(first)} – #{day_words(last)}"
      _ -> nil
    end
  end

  @weekdays ~w(Mon Tue Wed Thu Fri Sat Sun)
  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  defp day_words(%Date{} = d),
    do: "#{Enum.at(@weekdays, Date.day_of_week(d) - 1)}, #{Enum.at(@months, d.month - 1)} #{d.day}"

  @doc """
  Where the end goes when the first day moves: along with it, so the event
  keeps its length ("move the trip a week later" moves Sunday too). nil when
  there is no end to carry. The one rule every date writer applies – a host
  editing Settings, Ask Mimi, the DatePoll lock-in and stale-date repair –
  so a moved start can never leave the end behind it.
  """
  def carried_end(build, new_first) when is_binary(new_first) do
    with %Date{} = old_first <- date_of(Map.get(build, :lifecycle_param)),
         %Date{} = last <- last_day(build),
         %Date{} = new <- date_of(new_first) do
      Date.to_iso8601(Date.add(new, Date.diff(last, old_first)))
    else
      _ -> nil
    end
  end

  def carried_end(_, _), do: nil

  @doc """
  Does any day of the span fall inside `today .. today + horizon`? The
  forecast window as a span reads it: a Fri–Sun trip is still worth a
  forecast on the Saturday, when its first day is already behind it. For a
  one-day event this is exactly "0 <= days to go <= horizon".
  """
  def span_overlaps?(build, %Date{} = today, horizon) when is_integer(horizon) do
    case span(build, today) do
      {first, last} -> Date.compare(last, today) != :lt and Date.diff(first, today) <= horizon
      _ -> false
    end
  end

  def span_overlaps?(_, _, _), do: false

  @doc "The date half of an ISO date/datetime as a Date; nil when unparseable."
  def date_of(p) when is_binary(p) do
    case Date.from_iso8601(String.slice(p, 0, 10)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  def date_of(_), do: nil

  @doc """
  The meeting a round closing now belongs to: today's, if today is one; else
  the latest one since the event was made (two months back at most); else
  today. All in the event's own day.

  WALK (Sep 23 2026): a closed round was dated by the day the host pressed
  "Start next …" – or the sweep ran – in UTC, so a Tuesday meeting closed the
  next morning read as Wednesday's, and a US evening press read as tomorrow.
  The same day is the rollover's once-per-meeting guard, so both doors now
  name the same meeting and the guard holds by construction.
  """
  def covered(build, today \\ nil)

  def covered(%{} = build, today) do
    today = today || event_today(build)

    since =
      case Map.get(build, :inserted_at) do
        %DateTime{} = t -> DateTime.to_date(t)
        %NaiveDateTime{} = t -> NaiveDateTime.to_date(t)
        _ -> nil
      end

    cond do
      next(build, today) == today ->
        today

      true ->
        case past_occurrences(build, today, since, 62) do
          [] -> today
          days -> Enum.max(days, Date)
        end
    end
  rescue
    _ -> today || Date.utc_today()
  end

  @doc """
  TODAY, AS THIS EVENT RECKONS IT — the event's own zone, else the organizer's
  captured offset, else UTC.

  A DAY IS A PLACE (audit review, Sep 19 2026). "Which day of the trip is it",
  "has it happened", "does the countdown say today" are all questions about
  the event, and answering them in UTC made the platform disagree with itself
  every evening west of Greenwich and every early morning east of it: the home
  rail read one day of a span, the event's own page another, and the sweeper a
  third. One rule, read by all of them, so they cannot drift.
  """
  def event_today(build) do
    case Map.get(build || %{}, :time_zone) do
      tz when is_binary(tz) and tz != "" ->
        case DateTime.shift_zone(DateTime.utc_now(), tz) do
          {:ok, local} -> DateTime.to_date(local)
          _ -> offset_today(build)
        end

      _ ->
        offset_today(build)
    end
  rescue
    _ -> Date.utc_today()
  end

  @doc """
  NOW, AS THIS EVENT RECKONS IT – the wall clock `event_today/1` reads its day
  off: the event's own zone, else the organizer's captured offset, else UTC.
  A NaiveDateTime, so it compares straight against the event's "16:00".
  """
  def event_now(build) do
    utc = DateTime.utc_now()

    case Map.get(build || %{}, :time_zone) do
      tz when is_binary(tz) and tz != "" ->
        case DateTime.shift_zone(utc, tz) do
          {:ok, local} -> DateTime.to_naive(local)
          _ -> offset_now(build, utc)
        end

      _ ->
        offset_now(build, utc)
    end
  rescue
    _ -> NaiveDateTime.utc_now()
  end

  defp offset_now(build, utc) do
    minutes =
      case Map.get(build || %{}, :id) do
        id when is_integer(id) ->
          case Autogenesis.Sandbox.Store.get_raw(id, "owner_tz", %{}) do
            %{"minutes" => m} when is_integer(m) and abs(m) <= 900 -> m
            _ -> 0
          end

        _ ->
          0
      end

    utc |> DateTime.add(minutes * 60, :second) |> DateTime.to_naive()
  end

  # The organizer's own day: the "owner_tz" Store row the sweeper anchors on.
  defp offset_today(build) do
    minutes =
      case Map.get(build || %{}, :id) do
        id when is_integer(id) ->
          case Autogenesis.Sandbox.Store.get_raw(id, "owner_tz", %{}) do
            %{"minutes" => m} when is_integer(m) and abs(m) <= 900 -> m
            _ -> 0
          end

        _ ->
          0
      end

    DateTime.utc_now() |> DateTime.add(minutes * 60, :second) |> DateTime.to_date()
  rescue
    _ -> Date.utc_today()
  end
end
