defmodule Autogenesis.SeedDates do
  @moduledoc """
  Relative-date macros for BAKED state — the platform-owned answer to the
  model hand-authoring calendar values it gets subtly wrong.

  An absolute date baked at generation time rots: "upcoming" events land in
  the past by the following week, streaks read as broken, countdowns hit
  zero. The doctrine therefore has the model write MACROS for any date it
  must bake, and this module expands them mechanically when the seed state
  is first read (Builds.load_state) — so they resolve relative to when the
  app actually opens, and once state persists they're ordinary values the
  user can edit.

  Grammar (whole-string values only — never substring-interpolated):

      "$today"            → "2026-07-16"            (Date, ISO)
      "$today+3d"         → three days out
      "$today-1d"         → yesterday
      "$today@08:00"      → "2026-07-16T08:00:00"   (NAIVE datetime — see below)
      "$today+1d@15:15"   → tomorrow at 3:15 PM
      "$event_date"       → the day the EVENT itself happens
      "$event_date@19:30" → that day at 7:30 PM
      "$event_date+1d@00:45" → the small hours after it
      "$now"               → "2026-07-16T18:04:00Z"  (UTC instant, ISO-8601)
      "$now+2h"           → two hours out
      "$now-30m"          → thirty minutes ago

  CLOCK TIMES ARE NAIVE ON PURPOSE: "@HH:MM" means a wall-clock time — a
  chore due at 8:00 means 8 AM wherever the user is. Emitting a naive ISO
  string (no zone) makes the client render it in the viewer's local time,
  which is the correct UX; a "Z" would pin it to UTC and show 3 AM chores in
  California. "$now" stays a UTC INSTANT ("in two hours" is zone-free).
  Naive datetimes are already an accepted value shape platform-wide.

  $EVENT_DATE ANCHORS ON THE OCCASION, NOT ON TODAY. `$today` is right for a
  log, a streak, a tracker — anything measured from when someone opens the
  page. A dated event's RUN OF SHOW is not that: doors at 7:30 means 7:30 on
  the DAY, and with only `$today` to reach for, a builder either baked an
  absolute datetime (which rots, and is exactly what "ANY DATE YOU BAKE IS
  RELATIVE" exists to stop) or dated the schedule from whenever the page
  happened to be opened first. Both were wrong and the second was invisible.

  The anchor is `Occurrence.next/2` — the platform's ONE answer to "when does
  this happen", so a dated event uses its date, a recurring one its next
  occurrence, and a goal its deadline. An event with no date at all (ongoing,
  tbd) has no anchor, and then `$event_date` degrades to exactly `$today`:
  the same value the page would have had anyway, never a literal token left
  on screen.

  The output shapes match what the read-side tools already consume
  (relative_time / date_diff / Countdown / Calendar), and "$now" here agrees
  with the executor's runtime "$now" token. Anything that doesn't match the
  grammar passes through untouched, so this can never corrupt a value.
  """

  @today_re ~r/^\$today(?:([+-])(\d+)d)?(?:@(\d{1,2}):(\d{2}))?$/
  @now_re ~r/^\$now(?:([+-])(\d+)([hm]))?$/
  @event_re ~r/^\$event_date(?:([+-])(\d+)d)?(?:@(\d{1,2}):(\d{2}))?$/

  # ==========================================================================
  # THE GRAMMAR, WITH ITS SLOTS — one table, rendered into the prompt and
  # checked against the code that implements each column.
  # ==========================================================================
  # The forms above are only half the contract. WHERE a macro is live is the
  # other half, and it was taught three times in hand-typed prose against three
  # separate implementations — this module (seed), ActionExecutor's
  # resolve_action_value (action values and derived match/where, which go
  # through the same function), and the two renderers' path resolvers
  # (bindings). They disagreed: DATA MODELING taught that "$today" in an action
  # slot stays a literal, which stopped being true when bare "$today" graduated
  # to a runtime token, and StateBindingValidator's own error message still
  # tells the model a derived spec cannot read it while its carve-out five
  # lines up deliberately permits exactly that.
  #
  # So the slots live HERE, beside the grammar they qualify, and
  # date_macro_test drives every cell against the real thing rather than
  # trusting this list: expand/1 for SEED, a real action for ACTION, a real
  # derived key for DERIVED, and StateBindingValidator for BINDING (a build
  # carrying a dead macro in the tree is rejected, which is the platform's
  # answer even though the renderer is what would swallow it).
  @grammar [
    %{
      macro: "$today",
      seed: true,
      action: true,
      derived: true,
      binding: false,
      expands: "{TODAY} — the CALLER's calendar day, never UTC's"
    },
    %{
      macro: "$today+3d",
      seed: true,
      action: false,
      derived: false,
      binding: false,
      expands: "{TODAY+3D} — also \"$today-1d\""
    },
    %{
      macro: "$today@08:00",
      seed: true,
      action: false,
      derived: false,
      binding: false,
      expands:
        "{TODAY}T08:00:00 — a WALL-CLOCK time, shown in each viewer's own " <>
          "zone; also \"$today+1d@15:15\""
    },
    %{
      macro: "$event_date",
      seed: true,
      action: false,
      derived: false,
      binding: false,
      expands:
        "the day the EVENT happens (its date, a recurring one's next " <>
          "occurrence, a goal's deadline) — falls back to {TODAY} when it has no date"
    },
    %{
      macro: "$event_date@19:30",
      seed: true,
      action: false,
      derived: false,
      binding: false,
      expands:
        "that day at 19:30, wall-clock — also \"$event_date+1d@00:45\" for " <>
          "the small hours after it"
    },
    # MULTIDAY-PLAN §5: a run of days, for a DatePoll candidate the group
    # picks as one (a weekend). Two day macros joined by "/", each expanded.
    %{
      macro: "$today+12d/$today+14d",
      seed: true,
      action: false,
      derived: false,
      binding: false,
      expands:
        "a RANGE, first/last day – a DatePoll candidate for a run of days " <>
          "(a weekend); also \"$event_date/$event_date+2d\""
    },
    %{
      macro: "$now",
      seed: true,
      action: true,
      derived: true,
      binding: true,
      expands:
        "{NOW}Z — a UTC instant, and the ONE macro a binding may " <>
          "read (Countdown, \"| relative_time\")"
    },
    %{
      macro: "$now+2h",
      seed: true,
      action: false,
      derived: false,
      binding: false,
      expands: "two hours out — also \"$now-30m\""
    }
  ]

  @doc "The macro grammar with the slot each form is live in."
  def grammar, do: @grammar

  @doc """
  The grammar rendered for the prompt. SEED is the top-level "state"/"local"
  maps; ACTION is a value slot inside an action; DERIVED is a derived key's
  match_value / where value; BINDING is anywhere in the tree.
  """
  def grammar_block do
    header = "      MACRO             SEED  ACTION  DERIVED  BINDING   EXPANDS TO"

    rows =
      Enum.map_join(@grammar, "\n", fn r ->
        "      " <>
          String.pad_trailing(r.macro, 18) <>
          cell(r.seed, 4) <>
          cell(r.action, 6) <>
          cell(r.derived, 7) <>
          cell(r.binding, 8) <>
          "  " <> today_in(r.expands)
      end)

    header <> "\n" <> rows
  end

  # The example expansions used to be hardcoded September 2026 literals, which
  # is the one thing a table ABOUT dates going stale cannot afford: they were
  # also the only statement of today's date anywhere in the prompt, so a model
  # with no other anchor read the illustration as the day. Rendered from the
  # clock now — the table shows the date the build is actually happening on.
  defp today_in(text) do
    today = Date.utc_today()

    text
    |> String.replace("{TODAY+3D}", Date.to_iso8601(Date.add(today, 3)))
    |> String.replace("{TODAY}", Date.to_iso8601(today))
    |> String.replace("{NOW}", DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601() |> String.replace("Z", ""))
  end

  # "yes" reads as permission and "NO" as a wall; shouting only the NO keeps
  # the eye on the cells that cost a silent failure.
  defp cell(true, width), do: String.pad_trailing("  yes", width + 2)
  defp cell(false, width), do: String.pad_trailing("  NO", width + 2)

  @doc """
  Expand macros everywhere in a seed-state value (map/list/string).

  `anchor` is the day this event happens on (`Occurrence.next/2`), used only
  by the `$event_date` family; nil anchors those on today, like `$today`.
  """
  def expand(value, anchor \\ nil)

  def expand(map, anchor) when is_map(map) do
    Map.new(map, fn {k, v} -> {k, expand(v, anchor)} end)
  end

  def expand(list, anchor) when is_list(list), do: Enum.map(list, &expand(&1, anchor))

  def expand(value, anchor) when is_binary(value) do
    cond do
      not String.starts_with?(value, "$") -> value
      (m = Regex.run(@today_re, value)) != nil -> expand_today(m)
      (m = Regex.run(@event_re, value)) != nil -> expand_event(m, anchor)
      (m = Regex.run(@now_re, value)) != nil -> expand_now(m)
      range_macro?(value) -> value |> String.split("/") |> Enum.map_join("/", &expand(&1, anchor))
      true -> value
    end
  end

  def expand(value, _anchor), do: value

  # "first/last", both halves a DAY macro (no clock – a range is days).
  @day_macro_re ~r/^\$(?:today|event_date)(?:[+-]\d+d)?$/
  defp range_macro?(value) do
    case String.split(value, "/") do
      [a, b] -> Regex.match?(@day_macro_re, a) and Regex.match?(@day_macro_re, b)
      _ -> false
    end
  end

  @doc """
  Is this value a seed-date MACRO (rather than a literal)?

  Exists so callers that inspect an AST's baked state BEFORE expansion can
  recognise a date declaration for what it is: in `raw_code` macros are still
  macros (expansion happens on the first `Builds.load_state`, against the
  runtime state row), so a seed of `"$today+1d@15:15"` fails a literal-date
  sniff.

  Shares the grammar with `expand/1` above rather than restating it, so a new
  macro form can't be recognised by one and not the other.
  """
  def macro?(value) when is_binary(value) do
    Regex.match?(@today_re, value) or Regex.match?(@now_re, value) or
      Regex.match?(@event_re, value) or range_macro?(value)
  end

  def macro?(_), do: false

  # Regex.run yields captures positionally; the optional (+/-, days) and
  # (@HH, MM) groups are "" when only later groups matched.
  defp expand_today([_]), do: Date.utc_today() |> Date.to_iso8601()

  defp expand_today([_, sign, n]) do
    shifted_today(sign, n) |> Date.to_iso8601()
  end

  defp expand_today([_, sign, n, hh, mm]) do
    date = shifted_today(sign, n)
    hour = String.pad_leading(hh, 2, "0")
    # Naive local wall-clock time — deliberately no zone (see moduledoc).
    "#{Date.to_iso8601(date)}T#{hour}:#{mm}:00"
  end

  defp shifted_today("", ""), do: Date.utc_today()

  defp shifted_today(sign, n) do
    days = String.to_integer(n) * if(sign == "-", do: -1, else: 1)
    Date.add(Date.utc_today(), days)
  end

  # The $event_date family, shaped exactly like $today's so a builder who knows
  # one knows the other. The only difference is where day zero is.
  defp expand_event([_], anchor), do: anchor_day(anchor) |> Date.to_iso8601()

  defp expand_event([_, sign, n], anchor),
    do: shifted(anchor_day(anchor), sign, n) |> Date.to_iso8601()

  defp expand_event([_, sign, n, hh, mm], anchor) do
    date = shifted(anchor_day(anchor), sign, n)
    hour = String.pad_leading(hh, 2, "0")
    "#{Date.to_iso8601(date)}T#{hour}:#{mm}:00"
  end

  defp anchor_day(%Date{} = d), do: d
  defp anchor_day(_), do: Date.utc_today()

  defp shifted(%Date{} = from, "", ""), do: from

  defp shifted(%Date{} = from, sign, n) do
    Date.add(from, String.to_integer(n) * if(sign == "-", do: -1, else: 1))
  end

  defp expand_now([_]), do: DateTime.utc_now() |> DateTime.to_iso8601()

  defp expand_now([_, sign, n, unit]) do
    per = if unit == "h", do: 3600, else: 60
    shift = String.to_integer(n) * per * if(sign == "-", do: -1, else: 1)
    DateTime.utc_now() |> DateTime.add(shift, :second) |> DateTime.to_iso8601()
  end
end
