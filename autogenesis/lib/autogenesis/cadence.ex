defmodule Autogenesis.Cadence do
  @moduledoc """
  EVENTS PIVOT (time shapes): the tiny closed grammar for a RECURRING page's
  `lifecycle_param`. Deliberately not RRULE — the platform needs exactly one
  question answered ("when is the next occurrence?") for the home rail, the
  LifecycleSweeper's countdown arc, and epoch boundaries, and every consumer
  must agree on the answer. A closed grammar keeps intake honest (it can only
  emit values `valid?/1` accepts), keeps the serializer's projection cheap,
  and keeps the vocabulary describable in one doctrine paragraph. Anything a
  page needs beyond this (irregular schedules, exceptions, "first Tuesday")
  is AST content — a dates collection — not a platform cadence.

  Grammar (the whole thing):

      daily
      weekly:<dow>              weekly:thu
      biweekly:<dow>[:<anchor>] biweekly:fri:2026-09-04   (anchor = any known
                                occurrence date; without one, biweekly
                                projects like weekly — the honest fallback)
      monthly:<1-28|last>       monthly:15    (29-31 excluded on purpose:
                                a cadence that skips February is a bug
                                factory, so "last" is the vocabulary for
                                end-of-month)
      yearly:<mm-dd>            yearly:10-19
      weekly:any                a round a WEEK, its day set each time
      monthly:any               a round a MONTH, its day set each time

  THE TWO FLOATING CADENCES (ROUND-DAY-PLAN, Sep 22 2026) are the rhythm
  without the day: the restaurant's karaoke night is every week, on whichever
  night the kitchen can do. They project NO occurrence of their own
  (`next_occurrence/2` answers nil) – the round's day is the host's
  `next_date`, announced or voted each time – and `window/2` says which days
  the open round covers. Still a closed grammar: two words, not a rule
  language.

  All projection is DATE-level. Time-of-day lives in the page's content
  (state seeds, schedule blocks) — the platform schedules days, the page
  describes hours. That mirrors the dated lifecycle, whose sweeper also
  anchors on the owner's day, not a clock time.
  """

  @dows ~w(mon tue wed thu fri sat sun)
  @dow_numbers %{"mon" => 1, "tue" => 2, "wed" => 3, "thu" => 4, "fri" => 5, "sat" => 6, "sun" => 7}

  @doc "The weekday tokens the grammar accepts, in ISO order."
  def dows, do: @dows

  @doc """
  Whether a string is a well-formed cadence. The ONLY admission test — the
  Build changeset, intake's param cleaner, and the doctrine all defer here.
  """
  def valid?("daily"), do: true
  def valid?("weekly:any"), do: true
  def valid?("monthly:any"), do: true
  def valid?("weekly:" <> dow), do: dow in @dows

  def valid?("biweekly:" <> rest) do
    case String.split(rest, ":", parts: 2) do
      [dow] -> dow in @dows
      [dow, anchor] -> dow in @dows and match?({:ok, _}, Date.from_iso8601(anchor))
      _ -> false
    end
  end

  def valid?("monthly:last"), do: true

  def valid?("monthly:" <> day) do
    case Integer.parse(day) do
      {n, ""} when n in 1..28 -> true
      _ -> false
    end
  end

  def valid?("yearly:" <> mmdd) do
    case String.split(mmdd, "-") do
      [mm, dd] ->
        with {m, ""} when m in 1..12 <- Integer.parse(mm),
             {d, ""} when d in 1..31 <- Integer.parse(dd) do
          # Validate against a leap year so 02-29 is admitted (it projects to
          # the next real Feb 29; see next_occurrence/2).
          match?({:ok, _}, Date.new(2024, m, d))
        else
          _ -> false
        end

      _ ->
        false
    end
  end

  def valid?(_), do: false

  @doc """
  The next occurrence ON OR AFTER `today` (a Date) — today itself counts, so
  a weekly page shows under TODAY on its day rather than skipping a week.
  Returns a Date, or nil for an invalid cadence (never raises; callers are
  sweepers and serializers that must not crash on a bad stored param).
  """
  def next_occurrence(cadence, today \\ nil)

  # A floating cadence has no day of its own – the round's day is declared.
  def next_occurrence(c, _today) when c in ["weekly:any", "monthly:any"], do: nil

  def next_occurrence("daily", today), do: today || Date.utc_today()

  def next_occurrence("weekly:" <> dow, today) when dow in @dows do
    today = today || Date.utc_today()
    target = Map.fetch!(@dow_numbers, dow)
    Date.add(today, Integer.mod(target - Date.day_of_week(today), 7))
  end

  def next_occurrence("biweekly:" <> rest, today) do
    today = today || Date.utc_today()

    case String.split(rest, ":", parts: 2) do
      [dow] when dow in @dows ->
        # No anchor: project like weekly. Honest fallback — half the time it
        # is a week early, never late, and the owner can add the anchor.
        next_occurrence("weekly:" <> dow, today)

      [dow, anchor] when dow in @dows ->
        with {:ok, anchor_date} <- Date.from_iso8601(anchor) do
          candidate = next_occurrence("weekly:" <> dow, today)

          if Integer.mod(Date.diff(candidate, anchor_date), 14) == 0,
            do: candidate,
            else: Date.add(candidate, 7)
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def next_occurrence("monthly:last", today) do
    today = today || Date.utc_today()
    this_last = Date.end_of_month(today)

    if Date.compare(this_last, today) in [:eq, :gt],
      do: this_last,
      else: today |> Date.add(7) |> Date.end_of_month()
  end

  def next_occurrence("monthly:" <> day, today) do
    with {n, ""} when n in 1..28 <- Integer.parse(day) do
      today = today || Date.utc_today()
      {:ok, this_month} = Date.new(today.year, today.month, n)

      if Date.compare(this_month, today) in [:eq, :gt] do
        this_month
      else
        next = today |> Date.end_of_month() |> Date.add(1)
        {:ok, d} = Date.new(next.year, next.month, n)
        d
      end
    else
      _ -> nil
    end
  end

  def next_occurrence("yearly:" <> mmdd, today) do
    with [mm, dd] <- String.split(mmdd, "-"),
         {m, ""} <- Integer.parse(mm),
         {d, ""} <- Integer.parse(dd) do
      today = today || Date.utc_today()

      # Feb 29 (or any date invalid in a given year) rolls forward to the
      # next year in which it exists.
      Enum.find_value(today.year..(today.year + 8), fn year ->
        case Date.new(year, m, d) do
          {:ok, date} -> if Date.compare(date, today) in [:eq, :gt], do: date, else: nil
          _ -> nil
        end
      end)
    else
      _ -> nil
    end
  end

  def next_occurrence(_, _), do: nil

  @doc """
  Human line for platform chrome ("Weekly · Thu"). The client COULD derive
  this, but the server owning it keeps every surface (home rail, share
  cards, notifications) saying the same words.
  """
  def describe("daily"), do: "Daily"
  def describe("weekly:any"), do: "Weekly · day varies"
  def describe("monthly:any"), do: "Monthly · day varies"
  def describe("weekly:" <> dow) when dow in @dows, do: "Weekly · #{cap(dow)}"

  def describe("biweekly:" <> rest) do
    case String.split(rest, ":", parts: 2) do
      [dow | _] when dow in @dows -> "Every other #{cap(dow)}"
      _ -> nil
    end
  end

  def describe("monthly:last"), do: "Monthly · last day"
  def describe("monthly:" <> day), do: "Monthly · the #{ordinal(day)}"

  def describe("yearly:" <> mmdd) do
    with [mm, dd] <- String.split(mmdd, "-"),
         {m, ""} when m in 1..12 <- Integer.parse(mm),
         {d, ""} <- Integer.parse(dd) do
      "Yearly · #{Enum.at(~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec), m - 1)} #{d}"
    else
      _ -> nil
    end
  end

  def describe(_), do: nil

  @doc """
  Does this cadence leave each round's DAY open (announced by the host, or
  voted on by guests)? Pure over the string.
  """
  def floating?(c) when c in ["weekly:any", "monthly:any"], do: true
  def floating?(_), do: false

  @doc """
  The days a floating cadence's round covers around `day`, as
  `{first, last}`: the ISO week (Monday to Sunday) or the calendar month.
  nil for any other cadence – a fixed one has a day, not a window.
  """
  def window("weekly:any", %Date{} = day) do
    first = Date.add(day, 1 - Date.day_of_week(day))
    {first, Date.add(first, 6)}
  end

  def window("monthly:any", %Date{} = day), do: {Date.beginning_of_month(day), Date.end_of_month(day)}
  def window(_, _), do: nil

  @doc "What one round of a floating cadence is called in copy: week or month."
  def window_noun("weekly:any"), do: "week"
  def window_noun("monthly:any"), do: "month"
  def window_noun(_), do: nil

  defp cap(<<c, rest::binary>>), do: String.upcase(<<c>>) <> rest

  defp ordinal(day) do
    case Integer.parse(day) do
      {n, ""} ->
        suffix =
          cond do
            rem(n, 100) in 11..13 -> "th"
            rem(n, 10) == 1 -> "st"
            rem(n, 10) == 2 -> "nd"
            rem(n, 10) == 3 -> "rd"
            true -> "th"
          end

        "#{n}#{suffix}"

      _ ->
        day
    end
  end
end
