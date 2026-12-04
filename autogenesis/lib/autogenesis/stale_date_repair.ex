defmodule Autogenesis.StaleDateRepair do
  @moduledoc """
  Mechanical repair for the STALE-YEAR seed date. When someone says "october
  19" with no year, the model reliably invents a year from its training era —
  build 485 seeded `event_date: "2024-10-19"` in September 2026 — and every
  Countdown anchored to it opens at zero, which reads as "the app is broken",
  not as "the model guessed a year".

  DELIBERATELY NARROW: only seed-state keys that a `Countdown` node's `to`
  actually points at ("$state.<key>", bare path). A countdown target is
  future-anchored BY DEFINITION, so a past value there is almost certainly
  this bug — while a general "roll every past date forward" would corrupt
  legitimately-past seeds (streak starts, anniversaries, "tracking since").
  SeedDates macros ("$today+7d") pass through untouched — they can't be
  stale. The repair preserves any time-of-day suffix and rolls the DATE to
  its next future occurrence: same month/day, year bumped until it lands
  today or later (a >1-day-old value counts as stale; "yesterday" is left
  alone as plausibly intentional).

  Idempotent (future dates are untouched). Runs inside
  `AstRepair.repair_all`, wrapped in `safe`. The intake pass applies the
  same roll-forward to `lifecycle_param`, so the platform lifecycle and the
  page's own seed agree.
  """

  alias Autogenesis.AstWalker

  def repair(%{"state" => state} = ast) when is_map(state) and map_size(state) > 0 do
    keys = countdown_state_keys(ast)

    if MapSet.size(keys) == 0 do
      ast
    else
      today = Date.utc_today()

      new_state =
        Map.new(state, fn {k, v} ->
          if MapSet.member?(keys, k), do: {k, roll_forward(v, today)}, else: {k, v}
        end)

      Map.put(ast, "state", new_state)
    end
  end

  def repair(ast), do: ast

  # Every seed-state key some Countdown's `to` reads as a bare "$state.<key>".
  defp countdown_state_keys(ast) do
    AstWalker.reduce_nodes(ast, MapSet.new(), fn node, acc ->
      with %{"type" => "Countdown", "to" => "$state." <> key} <- node,
           false <- String.contains?(key, " ") do
        MapSet.put(acc, key)
      else
        _ -> acc
      end
    end)
  end

  @doc """
  Roll an ISO date (or the date half of an ISO datetime) that lies more than
  a day in the past forward to its next occurrence on or after `today`,
  preserving any suffix after the date. Non-date and macro values pass
  through untouched. Public so the intake pass reuses the identical rule for
  `lifecycle_param`.
  """
  def roll_forward(value, today \\ Date.utc_today())

  def roll_forward("$" <> _ = macro, _today), do: macro

  def roll_forward(value, today) when is_binary(value) do
    with <<date_part::binary-size(10), rest::binary>> <- pad10(value),
         {:ok, d} <- Date.from_iso8601(date_part),
         true <- Date.diff(today, d) > 1 do
      next = next_occurrence(d, today)
      Date.to_iso8601(next) <> rest
    else
      _ -> value
    end
  end

  def roll_forward(value, _today), do: value

  @doc """
  MULTIDAY-PLAN §1 — roll an event's FIRST and LAST day forward TOGETHER.
  Returns `{first, last}`.

  Rolling each end on its own splits a span that crosses New Year: a stale
  "Dec 30 – Jan 2" read on Dec 31 rolls Dec 30 a whole year further than
  Jan 2, and the event ends before it starts. So the first day rolls by
  `roll_forward/2`'s rule, and the last day is its own month and day on the
  first date on or after the (rolled) first day – which keeps a coherent
  span's length, and also mends the model writing the first day's year on a
  last day that is really next January. A last day that is nil, "", a macro
  or not a date passes through untouched, and so does a span whose first
  day does not parse. Idempotent: a span already ahead is unchanged.
  """
  def roll_span_forward(first, last, today \\ Date.utc_today())

  def roll_span_forward(first, last, today) when is_binary(first) and is_binary(last) do
    rolled = roll_forward(first, today)

    with false <- String.starts_with?(last, "$"),
         <<first_part::binary-size(10), _::binary>> <- pad10(rolled),
         {:ok, f} <- Date.from_iso8601(first_part),
         <<last_part::binary-size(10), rest::binary>> <- pad10(last),
         {:ok, l} <- Date.from_iso8601(last_part) do
      {rolled, Date.to_iso8601(on_or_after(l, f)) <> rest}
    else
      _ -> {rolled, last}
    end
  end

  def roll_span_forward(first, last, today), do: {roll_forward(first, today), last}

  # `d`'s month and day on the first date on or after `from`.
  defp on_or_after(%Date{} = d, %Date{} = from) do
    candidate = safe_new_date(from.year, d.month, d.day)

    if Date.compare(candidate, from) == :lt,
      do: safe_new_date(from.year + 1, d.month, d.day),
      else: candidate
  end

  defp pad10(v) when byte_size(v) >= 10, do: v
  defp pad10(_), do: :short

  defp next_occurrence(%Date{} = d, today) do
    candidate = safe_new_date(today.year, d.month, d.day)

    if Date.compare(candidate, today) == :lt,
      do: safe_new_date(today.year + 1, d.month, d.day),
      else: candidate
  end

  # Feb 29 in a non-leap target year lands on Feb 28 rather than crashing.
  defp safe_new_date(year, month, day) do
    case Date.new(year, month, day) do
      {:ok, date} -> date
      _ -> Date.new!(year, month, day - 1)
    end
  end
end
