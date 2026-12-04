defmodule Autogenesis.MessageTimes do
  @moduledoc """
  WHEN MIMI'S OWN MESSAGES GO – the host's say (owner, Sep 26 2026,
  UX-AUDIT-12 M2: "we provide now the defaults and they should be able to
  edit any timing").

  The countdown and the asks run on the platform's defaults
  (`LifecycleSweeper.slot_minute/2`: the week out and the day before at
  10 AM, the day itself three hours before it starts, the day after at noon;
  `AskSchedule` for which days the asks fall on). A host can move any of
  them: a countdown line to another day and another time, an ask to another
  time (its DAY is the asking row's `shift`, which `AskSchedule` already
  owns). This module is where those choices live and the one place every
  reader asks – the sweep that sends, Coming up, the preview, the words
  sheet – so what a host is shown is what goes.

  ## Stored

  One Store row per event, `"message_times"`:

      %{"arc" => %{"d7" => %{"days" => 5, "minute" => 1080}, …},
        "ask" => %{"early" => %{"minute" => 1080}, …}}

  A countdown line's `days` is how many days BEFORE the event's first day it
  goes (the day after counts from the LAST day, so it is negative there) –
  relative, so an event that moves carries the host's choice with it, and a
  series applies it to every round. `minute` is the minute of the day on the
  event's own clock.

  ## The words follow the day

  "is a week away", "is tomorrow" and "is today" are the day's own words, so
  those three lines say `{how_soon}` (`how_soon/1`): moved to three days
  before, the week-out line says "is in 3 days". The host's own words are
  theirs and are never rewritten.
  """

  alias Autogenesis.Sandbox

  @store "message_times"

  # The countdown moments a host can move, and their defaults in days before
  # the event (the day after: after the last day).
  @countdown %{"d7" => 7, "d1" => 1, "d0" => 0, "wrap" => -1}
  # How far a line may go: up to 90 days before; the day after up to 30 days
  # after. The day itself and the lines before it never go after it starts'
  # day, and the day after never before the last day.
  @max_before 90
  @max_after 30

  def countdown_keys, do: Map.keys(@countdown)
  def default_days(key), do: Map.get(@countdown, key)

  @doc "This event's stored choices (the raw row, normalised). Never raises."
  def get(build_id) when is_integer(build_id), do: build_id |> Sandbox.Store.get_raw(@store, nil) |> from_row()
  def get(_), do: %{}

  @doc "A row as a batch read handed it over (`LifecycleSweeper`'s `pre`)."
  def from_row(%{} = row), do: %{"arc" => section(row["arc"]), "ask" => section(row["ask"])}
  def from_row(_), do: %{"arc" => %{}, "ask" => %{}}

  defp section(%{} = s), do: s
  defp section(_), do: %{}

  @doc "The store key, for batch reads."
  def store_key, do: @store

  @doc """
  The days-before a countdown line goes: the host's, else the default. Days
  count to the first day (the day after: from the last, negative).
  """
  def days(times, key) do
    case get_in(from_row(times || %{}), ["arc", key, "days"]) do
      n when is_integer(n) -> n
      _ -> default_days(key)
    end
  end

  @doc """
  The minute of the day a message goes, or `default` when the host never set
  one. `key` is a countdown key ("d7", "daily" …) or "ask:<moment>".
  """
  def minute(times, key, default) do
    times = from_row(times || %{})

    found =
      case key do
        "ask:" <> moment -> get_in(times, ["ask", moment, "minute"])
        _ -> get_in(times, ["arc", key, "minute"])
      end

    if is_integer(found) and found >= 0 and found < 24 * 60, do: found, else: default
  end

  @doc "Has the host moved this message (`key` as for `minute/3`)?"
  def moved?(times, key) do
    times = from_row(times || %{})

    case key do
      "ask:" <> moment -> Map.has_key?(times["ask"], moment)
      _ -> Map.has_key?(times["arc"], key)
    end
  end

  @doc """
  The countdown's milestones with the host's days in place of the defaults:
  `[{key, at_days, fun}]` as `LifecycleSweeper.milestones_for/1` gives them.
  A moment the event does not have (a weekly series has no week-out line)
  stays absent – moving it cannot add it.
  """
  def apply_days(milestones, times) do
    arc = from_row(times || %{})["arc"]

    Enum.map(milestones, fn {key, at, fun} ->
      case get_in(arc, [key, "days"]) do
        n when is_integer(n) -> {key, n, fun}
        _ -> {key, at, fun}
      end
    end)
  end

  @doc """
  The earliest minute any ask may go today – the sweep asks nothing before
  it. `default` is the platform's slot.
  """
  def earliest_ask(times, default) do
    Autogenesis.AskSchedule.moments()
    |> Enum.map(&minute(times, "ask:" <> &1, default))
    |> Enum.min(fn -> default end)
  end

  @doc "The custom ask minutes this event has (for the undated pass)."
  def ask_minutes(times) do
    times |> from_row() |> Map.get("ask") |> Enum.map(fn {_m, v} -> v["minute"] end) |> Enum.filter(&is_integer/1) |> Enum.uniq()
  end

  @doc """
  "a week away", "tomorrow", "today", "in 3 days" – how soon the event is,
  said the way the countdown's three lines say it.
  """
  def how_soon(0), do: "today"
  def how_soon(1), do: "tomorrow"
  def how_soon(7), do: "a week away"
  def how_soon(14), do: "two weeks away"
  def how_soon(n) when is_integer(n) and n > 1, do: "in #{n} days"
  def how_soon(_), do: "coming up"

  @doc "`how_soon/1` for one countdown line on this event."
  def how_soon_for(times, key), do: how_soon(days(times, key) || 0)

  # ── the host's hand ─────────────────────────────────────────────────────────

  @doc """
  Move one countdown line to `day` at `minute`, given the day it counts from
  (`anchor`: the first day, or the last day for the day after). Refuses in
  words what it will not do.
  """
  def move_countdown(build_id, key, %Date{} = anchor, %Date{} = day, minute) when is_integer(build_id) do
    days = Date.diff(anchor, day)

    cond do
      not Map.has_key?(@countdown, key) ->
        {:error, "That message goes at the event's own time."}

      not valid_minute?(minute) ->
        {:error, "Pick a day and a time."}

      key == "wrap" and days > 0 ->
        {:error, "That one is for after the event – pick a day from its last day on."}

      key == "wrap" and -days > @max_after ->
        {:error, "Pick a day within a month of the event."}

      key != "wrap" and days < 0 ->
        {:error, "That one goes before the event – pick a day up to its first day."}

      key != "wrap" and days > @max_before ->
        {:error, "Pick a day within three months of the event."}

      true ->
        put(build_id, ["arc", key], %{"days" => days, "minute" => minute})
    end
  end

  @doc """
  Set only the time of day a countdown message goes – the day stays. For the
  several-day event's morning line ("daily"), whose day is each day.
  """
  def move_minute(build_id, key, minute) when is_integer(build_id) do
    cond do
      key not in ["daily" | Map.keys(@countdown)] -> {:error, "That message goes at the event's own time."}
      not valid_minute?(minute) -> {:error, "Pick a time."}
      true -> put(build_id, ["arc", key], Map.put(get_in(get(build_id), ["arc", key]) || %{}, "minute", minute))
    end
  end

  @doc "Set the time of day one ask moment goes (its day is the asking row's)."
  def move_ask(build_id, moment, minute) when is_integer(build_id) do
    cond do
      moment not in Autogenesis.AskSchedule.moments() -> {:error, "That ask can't be moved."}
      not valid_minute?(minute) -> {:error, "Pick a day and a time."}
      true -> put(build_id, ["ask", moment], %{"minute" => minute})
    end
  end

  @doc "Put one message back on Mimi's own time (`key` as for `minute/3`)."
  def reset(build_id, key) when is_integer(build_id) do
    row = get(build_id)

    row =
      case key do
        "ask:" <> moment -> update_in(row, ["ask"], &Map.delete(&1, moment))
        _ -> update_in(row, ["arc"], &Map.delete(&1, key))
      end

    Sandbox.Store.put_quiet(build_id, @store, row)
    {:ok, row}
  end

  # ── one Coming-up line ──────────────────────────────────────────────────────

  @doc """
  Move the message a Coming-up line stands for (`key` as the plan names it:
  "arc:d7:<first day>" or an ask's stamp) to `day` at `minute`, both on the
  event's clock. A countdown line keeps the day and time relative to the
  event; an ask's day is written to the asking row (`AskSchedule`'s
  `shift`, as the "When Mimi asks" sheet writes it) and its time here.
  """
  def move_line(build, "arc:" <> stamped, %Date{} = day, minute) do
    with [moment, iso] <- String.split(stamped, ":", parts: 2),
         {:ok, first} <- Date.from_iso8601(iso) do
      anchor =
        if moment == "wrap" do
          case Autogenesis.Workers.LifecycleSweeper.run_anchor(build, first) do
            {_, %Date{} = last} -> last
            _ -> first
          end
        else
          first
        end

      move_countdown(build.id, moment, anchor, day, minute)
    else
      _ -> {:error, "That one goes at the event's own time."}
    end
  end

  def move_line(build, "chase:" <> _ = key, %Date{} = day, minute) do
    case Autogenesis.AutoChase.parse_stamp(key) do
      {moment, kind} -> move_ask_to(build, moment, kind, day, minute)
      _ -> {:error, "That ask can't be moved."}
    end
  end

  def move_line(_build, _key, _day, _minute), do: {:error, "That one goes at its own time."}

  # An ask to another day (the asking row's `shift`, as the sheet writes it)
  # and another time.
  defp move_ask_to(build, moment, kind, %Date{} = day, minute) do
    with true <- valid_minute?(minute) or {:error, "Pick a day and a time."},
         row = Autogenesis.AutoChase.get(build.id) || %{},
         today = Autogenesis.Occurrence.event_today(build),
         %{} = inputs <- ask_inputs(build, kind, today, row) || {:error, "That ask isn't going any more."},
         :ok <- ask_day_ok(inputs, day) do
      {:ok, _} = Autogenesis.AutoChase.set(build, %{"shift" => Map.put(Autogenesis.AskSchedule.shifts(row), moment, ask_shift(inputs, day))})
      move_ask(build.id, moment, minute)
    else
      {:error, msg} when is_binary(msg) -> {:error, msg}
      _ -> {:error, "That ask can't be moved."}
    end
  end

  defp ask_inputs(build, :place, today, row), do: Autogenesis.AskSchedule.place_inputs(build, today, row)
  defp ask_inputs(build, _kind, today, row), do: Autogenesis.AskSchedule.inputs(build, today, row)

  defp ask_shift(inputs, day) do
    case inputs[:answer_by] do
      %Date{} = by -> %{"before" => max(Date.diff(by, day), 1)}
      _ -> %{"after" => max(Date.diff(day, inputs.start), 1)}
    end
  end

  # ── one message, by its words id (Mimi's card and its tap) ──────────────────

  @doc """
  Which message a words id times: `{:countdown, key}`, `{:ask, moment, kind}`,
  `:asks` (every ask) or `:none` (a message with no time of its own).
  """
  def timed("arc." <> key) when key in ["d7", "d1", "d0", "wrap", "daily"], do: {:countdown, key}
  # DAYS-AND-SLOTS-PLAN §B9: "before your own time" goes a LEAD before each
  # person's time, so what a host moves is how long before.
  def timed("arc.soon"), do: {:lead, "soon"}
  def timed("asks"), do: :asks

  def timed("ask." <> rest) do
    {kind, moment} =
      case String.split(rest, ".") do
        ["vote", m] -> {:vote, m}
        ["place", m] -> {:place, m}
        [m] -> {:rsvp, m}
        _ -> {:rsvp, nil}
      end

    if moment in Autogenesis.AskSchedule.moments(), do: {:ask, moment, kind}, else: :none
  end

  def timed(_), do: :none

  @doc """
  Set when one message goes, by its words id. `change` is `{:at, day, minute}`
  (the event's clock), `{:time, minute}` (every time, the day stays) or
  `:reset` (Mimi's own day and time). `{:ok, row}` or `{:error, words}`.
  """
  def set_line(build, id, change) do
    case {timed(id), change} do
      {{:lead, key}, {:lead, m}} ->
        set_lead(build.id, key, m)

      {{:lead, key}, :reset} ->
        reset(build.id, key)

      {{:lead, _}, _} ->
        {:error, "This one goes a set time before each person's own time – pick how long before."}

      {{:countdown, "daily"}, {:time, m}} ->
        move_minute(build.id, "daily", m)

      {{:countdown, _}, {:at, _day, _m}} when id == "arc.daily" ->
        {:error, "Each morning's message goes on its own day – change only its time."}

      {{:countdown, key}, {:at, day, m}} ->
        move_countdown(build.id, key, anchor(build, key), day, m)

      {{:countdown, key}, {:time, m}} ->
        move_minute(build.id, key, m)

      {{:countdown, key}, :reset} ->
        reset(build.id, key)

      {{:ask, moment, kind}, {:at, day, m}} ->
        move_ask_to(build, moment, kind, day, m)

      {{:ask, moment, _kind}, {:time, m}} ->
        move_ask(build.id, moment, m)

      {{:ask, moment, _kind}, :reset} ->
        row = Autogenesis.AutoChase.get(build.id) || %{}
        {:ok, _} = Autogenesis.AutoChase.set(build, %{"shift" => Map.delete(Autogenesis.AskSchedule.shifts(row), moment)})
        reset(build.id, "ask:" <> moment)

      {:asks, {:time, m}} ->
        Enum.reduce_while(Autogenesis.AskSchedule.moments(), {:ok, %{}}, fn moment, _ ->
          case move_ask(build.id, moment, m) do
            {:ok, row} -> {:cont, {:ok, row}}
            err -> {:halt, err}
          end
        end)

      {:asks, :reset} ->
        Enum.each(Autogenesis.AskSchedule.moments(), &reset(build.id, "ask:" <> &1))
        {:ok, get(build.id)}

      _ ->
        {:error, "That message goes at its own time."}
    end
  end

  # The day a countdown line counts from, for the event's next (or current)
  # occurrence: its first day, or its last day for the day after.
  defp anchor(build, key) do
    today = Autogenesis.Occurrence.event_today(build)

    case Autogenesis.Workers.LifecycleSweeper.run_anchor(build, today) do
      {%Date{} = first, last} -> if key == "wrap", do: last || first, else: first
      _ -> today
    end
  end

  @doc """
  When one message goes, in the host's words – "a week before, 10 AM", "the
  day after, noon", "at 6 PM" (an ask: its day moves with the invitations).
  """
  def when_label(build, id) do
    times = get(Map.get(build, :id))

    case timed(id) do
      {:lead, key} ->
        lead_words(lead(times, key)) <> " their own time"

      {:countdown, "daily"} ->
        "each morning, " <> clock(minute(times, "daily", Autogenesis.Workers.LifecycleSweeper.slot_minute("d0", build)))

      {:countdown, key} ->
        day_words(days(times, key)) <> ", " <> clock(minute(times, key, Autogenesis.Workers.LifecycleSweeper.slot_minute(key, build)))

      {:ask, moment, _} ->
        "#{moment_words(moment)}, " <> clock(minute(times, "ask:" <> moment, Autogenesis.Workers.LifecycleSweeper.slot_minute("chase", build)))

      _ ->
        nil
    end
  end

  # ── a lead before somebody's own time (DAYS-AND-SLOTS-PLAN §B9) ─────────────

  @lead_default 60
  @lead_min 15
  @lead_max 720

  @doc "Minutes before each person's own time the reminder goes (default an hour)."
  def lead(times, key \\ "soon") do
    case get_in(from_row(times || %{}), ["arc", key, "lead"]) do
      n when is_integer(n) and n >= @lead_min and n <= @lead_max -> n
      _ -> @lead_default
    end
  end

  @doc "Set how long before each person's own time the reminder goes."
  def set_lead(build_id, key, minutes) when is_integer(build_id) do
    if is_integer(minutes) and minutes >= @lead_min and minutes <= @lead_max,
      do: put(build_id, ["arc", key], %{"lead" => minutes}),
      else: {:error, "Pick between 15 minutes and 12 hours before."}
  end

  @doc "\"an hour before\", \"30 minutes before\", \"2 hours before\"."
  def lead_words(60), do: "an hour before"
  def lead_words(m) when is_integer(m) and rem(m, 60) == 0, do: "#{div(m, 60)} hours before"
  def lead_words(m) when is_integer(m) and m > 60, do: "#{div(m, 60)} h #{rem(m, 60)} min before"
  def lead_words(m) when is_integer(m), do: "#{m} minutes before"

  defp day_words(0), do: "on the day"
  defp day_words(1), do: "the day before"
  defp day_words(7), do: "a week before"
  defp day_words(-1), do: "the day after"
  defp day_words(n) when is_integer(n) and n > 1, do: "#{n} days before"
  defp day_words(n) when is_integer(n) and n < -1, do: "#{-n} days after"
  defp day_words(_), do: "on its day"

  defp moment_words("early"), do: "early on"
  defp moment_words("halfway"), do: "halfway"
  defp moment_words("last"), do: "the day before the answer-by"
  defp moment_words(m), do: m

  @doc "A minute of the day as the host reads it: \"10 AM\", \"6:30 PM\", \"noon\"."
  def clock(720), do: "noon"

  def clock(minute) when is_integer(minute) do
    h = div(minute, 60)
    m = rem(minute, 60)
    hour = if rem(h, 12) == 0, do: 12, else: rem(h, 12)
    "#{hour}#{if m == 0, do: "", else: ":" <> String.pad_leading(to_string(m), 2, "0")} #{if h < 12, do: "AM", else: "PM"}"
  end

  def clock(_), do: ""

  # An ask goes between the day guests had the event and the day before its
  # answer-by – the only days asking still makes sense.
  defp ask_day_ok(%{start: start} = inputs, day) do
    cond do
      Date.compare(day, start) != :gt -> {:error, "Pick a day after the invitations went out."}
      match?(%Date{}, inputs[:answer_by]) and Date.compare(day, inputs.answer_by) != :lt -> {:error, "Pick a day before people need to answer by."}
      true -> :ok
    end
  end

  @doc "Put the message a Coming-up line stands for back on Mimi's own day and time."
  def reset_line(build, "arc:" <> stamped) do
    case String.split(stamped, ":", parts: 2) do
      [moment, _] -> reset(build.id, moment)
      _ -> {:error, "That one is on Mimi's time already."}
    end
  end

  def reset_line(build, "chase:" <> _ = key) do
    case Autogenesis.AutoChase.parse_stamp(key) do
      {moment, _kind} ->
        row = Autogenesis.AutoChase.get(build.id) || %{}
        {:ok, _} = Autogenesis.AutoChase.set(build, %{"shift" => Map.delete(Autogenesis.AskSchedule.shifts(row), moment)})
        reset(build.id, "ask:" <> moment)

      _ ->
        {:error, "That one is on Mimi's time already."}
    end
  end

  def reset_line(_build, _key), do: {:error, "That one is on Mimi's time already."}

  defp put(build_id, path, value) do
    row = build_id |> get() |> put_in(path, value)
    Sandbox.Store.put_quiet(build_id, @store, row)
    {:ok, row}
  end

  defp valid_minute?(m), do: is_integer(m) and m >= 0 and m < 24 * 60
end
