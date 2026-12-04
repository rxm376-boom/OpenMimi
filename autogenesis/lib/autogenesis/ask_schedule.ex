defmodule Autogenesis.AskSchedule do
  @moduledoc """
  ASKING-PLAN §1 — WHEN MIMI ASKS THE PEOPLE WHO HAVEN'T ANSWERED.

  One schedule for every ask. It replaced two: the countdown's own "are you
  coming?" lines a week out and the day before (on by default, on every event
  with an RSVP), and "Let Mimi chase" (a week out, two days before the
  deadline, the day before) – which asked the same people the same question,
  sometimes the same morning, and fitted neither a dinner made five days out
  (nothing ever went) nor a weekly series (the week-out moment fell on the
  previous round's day and never fired).

  ## The rule (no model – the event's own dates decide)

    * START – the day guests first had the event (`AutoChase.first_had/1`):
      the first open by somebody outside the hosts, or the first invitation
      sent, whichever came first. A series round starts the day after the
      last round, and a date vote that locks restarts it on the lock-in day
      (the `since` both of those write).
    * ANSWER-BY – the RSVP deadline, else the event's (first) day. A trip
      with no deadline: a week before it leaves, when there is room for that –
      nobody decides to join a trip the day before. An open date vote: its
      decide-by date, or none (below).
    * MOMENTS – `early` a quarter of the way in (never sooner than 2 days,
      never later than 7), `halfway`, and `last` the day before answer-by.
      Working back from the last call, a moment less than two days before the
      next one is dropped, so a short runway shrinks on its own and the
      two-a-week limit stays a safety net rather than the rule. A runway of a
      day or less asks nobody: the invitation was the ask.
    * A SERIES ROUND asks the last call, plus halfway when the round is 14 days
      or longer – regulars who hear twice a week learn to mute the event.
    * AN OPEN VOTE WITH NO DECIDE-BY has no end to count back from, so it asks
      3 and 7 days after the invitations and stops: locking a date in is the
      host's call, and the desk keeps offering the nudge by hand.

  ## The host's hand

  `off` switches a moment off; `shift` moves one, stored as days BEFORE
  answer-by (or days AFTER the start on an open-ended vote), so a moved event
  carries the host's choice with it. A moment the host placed is theirs: the
  spacing rule does not drop it, only a second moment on the very same day.

  `plan/2` is PURE and is the one reading the setup sheet, Coming up and the
  send all share (`AutoChase`, `LifecycleSweeper.upcoming/3`), so what a host
  is shown is exactly what goes.
  """

  alias Autogenesis.Occurrence

  @moments ~w(early halfway last)
  @early_min 2
  @early_max 7
  @min_gap 2
  @series_halfway_from 14
  @trip_lead 7
  @open_vote_days [{"early", 3}, {"last", 7}]

  @doc "The three moments, in order."
  def moments, do: @moments

  @doc """
  The asks for one event, oldest first:
  `[%{moment:, date:, kind:, placed:}]`. `inputs` is `%{start:, answer_by:,
  kind: :rsvp | :vote | :place, series?:}` (see `inputs/3` and
  `place_inputs/3`); `setting` is the stored
  row (`"off"`, `"shift"`), or anything else for none. Pure.
  """
  def plan(inputs, setting \\ %{})

  def plan(%{start: %Date{} = start, kind: kind} = inputs, setting) do
    answer_by = Map.get(inputs, :answer_by)
    off = off_moments(setting)
    shift = shifts(setting)

    candidates =
      case answer_by do
        %Date{} = by -> bounded(start, by, Map.get(inputs, :series?) == true)
        _ -> if kind == :vote, do: open_ended(start), else: []
      end

    runway_ok? = candidates != []

    placed =
      for {moment, n} <- shift, moment in @moments, runway_ok? do
        {moment, placed_date(moment, n, start, answer_by)}
      end
      |> Enum.reject(fn {_m, d} -> is_nil(d) end)
      |> Map.new()

    candidates
    |> Enum.map(fn {moment, date} -> {moment, Map.get(placed, moment, date), Map.has_key?(placed, moment)} end)
    |> Kernel.++(for {m, d} <- placed, m not in Enum.map(candidates, &elem(&1, 0)), do: {m, d, true})
    |> Enum.reject(fn {m, _d, _p} -> m in off end)
    |> Enum.sort_by(fn {m, d, _p} -> {Date.to_gregorian_days(d), index(m)} end)
    |> dedupe_days()
    |> Enum.map(fn {m, d, p} -> %{moment: m, date: d, kind: kind, placed: p} end)
  end

  def plan(_, _), do: []

  # The day before answer-by, halfway, and a quarter of the way in – kept
  # working BACK from the last call, each at least two days before the next.
  defp bounded(start, by, series?) do
    runway = Date.diff(by, start)

    if runway <= 1 do
      []
    else
      last = Date.add(by, -1)
      halfway = Date.add(start, div(runway, 2))
      early = Date.add(start, runway |> div(4) |> max(@early_min) |> min(@early_max))

      wanted =
        if series?,
          do: [{"last", last}] ++ if(runway >= @series_halfway_from, do: [{"halfway", halfway}], else: []),
          else: [{"last", last}, {"halfway", halfway}, {"early", early}]

      wanted
      |> Enum.reduce([], fn {m, d}, kept ->
        next = List.first(kept)

        cond do
          Date.compare(d, start) != :gt -> kept
          is_nil(next) -> [{m, d}]
          Date.diff(elem(next, 1), d) >= @min_gap -> [{m, d} | kept]
          true -> kept
        end
      end)
    end
  end

  defp open_ended(start), do: Enum.map(@open_vote_days, fn {m, n} -> {m, Date.add(start, n)} end)

  # Where a host put a moment, kept inside the runway: after the start, and
  # before answer-by.
  defp placed_date(_moment, %{"before" => n}, start, %Date{} = by) when is_integer(n) do
    by |> Date.add(-n) |> clamp(Date.add(start, 1), Date.add(by, -1))
  end

  defp placed_date(_moment, %{"after" => n}, start, by) when is_integer(n) do
    d = Date.add(start, max(n, 1))
    if match?(%Date{}, by), do: clamp(d, Date.add(start, 1), Date.add(by, -1)), else: d
  end

  defp placed_date(_, _, _, _), do: nil

  defp clamp(d, lo, hi) do
    cond do
      Date.compare(hi, lo) == :lt -> nil
      Date.compare(d, lo) == :lt -> lo
      Date.compare(d, hi) == :gt -> hi
      true -> d
    end
  end

  # Two moments on one day are one message: the later moment's words win (the
  # last call says more than the early one), and a host-placed one beats a
  # computed one.
  defp dedupe_days(list) do
    list
    |> Enum.group_by(fn {_m, d, _p} -> d end)
    |> Enum.map(fn {_d, same} -> Enum.max_by(same, fn {m, _d, p} -> {if(p, do: 1, else: 0), index(m)} end) end)
    |> Enum.sort_by(fn {_m, d, _p} -> Date.to_gregorian_days(d) end)
  end

  defp index(m), do: Enum.find_index(@moments, &(&1 == m)) || 0

  @doc "The moments the host switched off, from a stored row."
  def off_moments(%{"off" => off}) when is_list(off), do: Enum.filter(off, &(&1 in @moments))
  def off_moments(_), do: []

  @doc "Where the host moved moments, from a stored row: `%{moment => %{\"before\" | \"after\" => n}}`."
  def shifts(%{"shift" => %{} = s}) do
    for {m, v} <- s, m in @moments, valid_shift?(v), into: %{}, do: {m, v}
  end

  def shifts(_), do: %{}

  defp valid_shift?(%{"before" => n}) when is_integer(n) and n >= 1 and n <= 365, do: true
  defp valid_shift?(%{"after" => n}) when is_integer(n) and n >= 1 and n <= 365, do: true
  defp valid_shift?(_), do: false

  # ── the event's facts ─────────────────────────────────────────────────────

  @doc """
  What `plan/2` needs, read from the event: `%{start:, answer_by:, kind:,
  series?:}`, or nil when this event asks nobody – no RSVP and no vote, a
  record of something past, called off, no date to count to, or nobody has
  had the invitation yet. `row` is the stored asking row (it carries the
  cached first-had day and the `since` a rollover or a lock-in wrote).

  `check_rsvp: false` skips reading the page for its RSVP – the daily sweep
  asks `asks?/1` only on a day something is actually due, so a quiet event
  never pays for decoding its page.
  """
  def inputs(build, today, row \\ nil, opts \\ []) do
    row = row || Autogenesis.AutoChase.get(Map.get(build, :id)) || %{}
    check_rsvp? = Keyword.get(opts, :check_rsvp, true)

    with false <- Autogenesis.Attendance.retro?(build),
         false <- Autogenesis.Announce.cancelled?(build),
         %Date{} = had <- Autogenesis.AutoChase.first_had(build, row) do
      start = latest(had, since(row))
      vote? = vote_open?(build)

      cond do
        vote? ->
          %{start: start, answer_by: after_start(deadline(build), start), kind: :vote, series?: false}

        check_rsvp? and not asks?(build) ->
          nil

        true ->
          case event_day(build, today) do
            %Date{} = day ->
              %{start: start, answer_by: answer_by(build, day, start), kind: :rsvp, series?: Map.get(build, :lifecycle) == "recurring"}

            _ ->
              nil
          end
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  THE PLACE VOTE'S ASKS (owner, Sep 25 2026: "make place poll designed after
  date poll"): what `plan/2` needs for them, or nil when the group is not
  picking the place. The date vote's rule, read for a place:

    * START – the day guests first had the event, or the day the platform
      put the vote on the page (`place_since`), whichever is later – and a
      restart (`since`) moves it as it moves the event's own asks;
    * ANSWER-BY – on an event with a day, the event's own answer-by (the RSVP
      deadline, a week before a trip leaves, else the day): nobody should
      still be choosing where after they had to say whether. With no day yet,
      the RSVP deadline if there is one, else none – and like an open date
      vote it then asks 3 and 7 days in and stops.

  Separate from `inputs/4` on purpose: an event asks its own question (the
  RSVP or the date) AND the place's at once, and on a day both are due the
  send joins them (`AutoChase.send_together/4`).

  `check_page: false` skips reading the page for its PlaceVote – the daily
  sweep asks only once something is due, as it does for the RSVP.
  """
  def place_inputs(build, today, row \\ nil, opts \\ []) do
    row = row || Autogenesis.AutoChase.get(Map.get(build, :id)) || %{}
    open? = if Keyword.get(opts, :check_page, true), do: Autogenesis.PlaceVote.open?(build), else: place_possible?(build)

    with true <- open?,
         false <- Autogenesis.Attendance.retro?(build),
         false <- Autogenesis.Announce.cancelled?(build),
         %Date{} = had <- Autogenesis.AutoChase.first_had(build, row) do
      start = had |> latest(since(row)) |> latest(since(%{"since" => row["place_since"]}))

      by =
        case event_day(build, today) do
          %Date{} = day -> answer_by(build, day, start)
          _ -> after_start(deadline(build), start)
        end

      %{start: start, answer_by: by, kind: :place, series?: false}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # The cheap half of `PlaceVote.open?/1`: no venue yet. Whether the page
  # carries the vote is read once something is due.
  defp place_possible?(build) do
    case Map.get(build, :location) do
      %{"name" => n} when is_binary(n) and n != "" -> false
      _ -> true
    end
  end

  @doc """
  The answer-by day for an RSVP ask. Pure over the build's own fields: the
  deadline when it falls inside this round, else a week before a trip leaves
  (when that leaves at least two days to ask in), else the day itself.
  """
  def answer_by(build, %Date{} = day, %Date{} = start) do
    deadline = deadline(build)

    cond do
      match?(%Date{}, deadline) and Date.compare(deadline, day) != :gt and Date.compare(deadline, start) == :gt ->
        deadline

      Autogenesis.Archetype.for_build(build) == "trip" and Date.diff(Date.add(day, -@trip_lead), start) >= 2 ->
        Date.add(day, -@trip_lead)

      true ->
        day
    end
  end

  defp after_start(%Date{} = d, start), do: if(Date.compare(d, start) == :gt, do: d, else: nil)
  defp after_start(_, _), do: nil

  defp latest(a, %Date{} = b), do: if(Date.compare(b, a) == :gt, do: b, else: a)
  defp latest(a, _), do: a

  defp since(%{"since" => s}) when is_binary(s), do: Occurrence.date_of(s)
  defp since(_), do: nil

  defp deadline(build) do
    case Map.get(build, :rsvp_deadline) do
      d when is_binary(d) -> Occurrence.date_of(String.slice(d, 0, 10))
      _ -> nil
    end
  end

  # The day being counted to: the event's (first) day, or this round's.
  defp event_day(build, today) do
    case Map.get(build, :lifecycle) do
      l when l in ["dated", "recurring"] -> Occurrence.next(build, today)
      _ -> nil
    end
  end

  @doc "Is a date vote the question right now (a `tbd` event with its DatePoll or grid)?"
  def vote_open?(build) do
    Map.get(build, :lifecycle) == "tbd" and match?({i, _} when not is_nil(i), Autogenesis.Scheduling.voters(build))
  end

  @doc "Does the event ask for answers – does its page carry the RSVP?"
  def asks?(build) do
    case Map.get(build, :raw_code) do
      json when is_binary(json) and json != "" ->
        case Jason.decode(json) do
          {:ok, ast} -> Autogenesis.Rsvps.event_rsvp_node(ast) != nil
          _ -> false
        end

      _ ->
        false
    end
  end

  # ── what the setup sheet shows ────────────────────────────────────────────

  @doc """
  The sheet's view of the asks: every moment with its day (or why it has
  none), whether it is on, and whether the host moved it. `%{"kind",
  "answer_by", "start", "moments" => [...]}`, or nil when this event asks
  nobody.
  """
  def sheet(build, today, row \\ nil) do
    row = row || Autogenesis.AutoChase.get(Map.get(build, :id)) || %{}

    # An event whose only question is the place (no RSVP, no date vote)
    # shows the place's asks; otherwise its own, and the place's follow the
    # same moments – a moment off is off for both.
    case inputs(build, today, row) || place_inputs(build, today, row) do
      %{} = inputs ->
        row = Autogenesis.AutoChase.effective_row(build, row, inputs.kind)
        planned = plan(inputs, row)
        open = plan(inputs, Map.delete(row, "off"))
        off = off_moments(row)
        # UX-AUDIT-12 M2: each ask's time of day, the host's or Mimi's.
        times = Autogenesis.MessageTimes.get(Map.get(build, :id))
        default_minute = Autogenesis.Workers.LifecycleSweeper.slot_minute("chase", build)

        %{
          "kind" => Atom.to_string(inputs.kind),
          # The place vote asks on these same moments beside the event's
          # own question – the sheet says so.
          "place" => inputs.kind != :place and not is_nil(place_inputs(build, today, row)),
          "start" => Date.to_iso8601(inputs.start),
          "answer_by" => inputs[:answer_by] && Date.to_iso8601(inputs.answer_by),
          "moments" =>
            for m <- @moments do
              hit = Enum.find(planned, &(&1.moment == m)) || Enum.find(open, &(&1.moment == m))

              %{
                "moment" => m,
                "date" => hit && Date.to_iso8601(hit.date),
                "on" => m not in off and not is_nil(hit),
                "minute" => Autogenesis.MessageTimes.minute(times, "ask:" <> m, default_minute),
                "placed" => (hit && hit.placed) == true or Autogenesis.MessageTimes.moved?(times, "ask:" <> m),
                "past" => match?(%{date: %Date{}}, hit) and Date.compare(hit.date, today) == :lt,
                "why_not" => if(is_nil(hit), do: why_not(m, inputs), else: nil)
              }
            end
        }

      _ ->
        nil
    end
  end

  defp why_not("early", %{series?: true}), do: "A series asks once a round, the day before."
  defp why_not("halfway", %{series?: true}), do: "Only on rounds two weeks or longer."
  defp why_not("halfway", %{kind: kind, answer_by: nil}) when kind in [:vote, :place], do: "With no decide-by date, Mimi asks twice."
  defp why_not(_, _), do: "Too close to the day to ask again."

  @doc false
  def trip_lead, do: @trip_lead
end
