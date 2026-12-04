defmodule Autogenesis.Availability do
  @moduledoc """
  WHAT THIS PERSON ALREADY HAS ON, for the scheduling instruments of their
  OTHER events.

  THE GAP. Both instruments the platform draws for "when shall we do this"
  ask the group and know nothing about the group. Somebody marks Thursday on
  a book club's grid having already said yes to a party that Thursday, and
  nothing anywhere notices — the one thing a person's own calendar is FOR is
  the one thing the calendar could not tell them.

  ## Read at the person, not at the event

  Every row here belongs to the VIEWER. It is assembled from their own "going"
  answers and their own events, it is mounted per socket, and it never enters
  shared state — the same discipline `mine` derivations follow, for the same
  reason. Telling Priya that Thursday is busy is helpful; telling the room
  that PRIYA is busy on Thursday is a diary nobody handed over.

  So this is deliberately NOT a fact on the event and NOT part of the marks:
  the marks stay what everybody agreed, and this is a note in one person's
  margin.

  ## A note, never a wall

  The renderer greys a busy column and SAYS WHY. It does not remove it and it
  does not stop the tap. People double-book on purpose — a school concert and
  a book club on the same Thursday is a choice somebody is allowed to make,
  and an instrument that refused the mark would be asserting something about
  their evening that it cannot know.

  ## What counts as busy, and what deliberately does not

    * a DATED event, on its day – on each of its days when it runs several;
    * a WEEKLY or BIWEEKLY event, on its weekday, with no date — because a
      weekly grid is choosing a repeating slot and the thing that collides
      with "Thursdays" is another Thursdays, not one Thursday in March;
    * a MONTHLY or YEARLY event, on its next occurrence only;
    * DAILY, never. A daily habit is not something you turn down an invitation
      for, and greying every column of every grid on account of one would make
      the whole signal worthless.

  Events with no day at all — goal, ongoing, tbd — contribute nothing, which
  is what having no day means. A cancelled event is not a commitment.
  """

  import Ecto.Query

  alias Autogenesis.{Cadence, Occurrence, Repo}
  alias Autogenesis.Sandbox.{Build, Rsvp}

  # Far enough that a grid picking a slot two months out still knows, short
  # enough that the list stays a note rather than a calendar export.
  @horizon_days 180
  @max_entries 60

  @doc """
  This viewer's commitments, soonest first.

      [%{"date" => "2026-11-26", "dow" => "thu", "title" => "Priya's birthday",
         "repeats" => false}]

  `date` is nil on a repeating commitment: what it holds is the WEEKDAY, every
  week, and inventing a single date for it would be the platform pretending to
  know which one mattered.

  Options: `:except` (a build id to leave out — you are not busy with the very
  event you are looking at), `:today`.
  """
  def commitments(member_key, opts \\ [])

  def commitments(member_key, opts) when is_binary(member_key) or is_integer(member_key) do
    key = to_string(member_key)

    if key == "" do
      []
    else
      today = Keyword.get(opts, :today) || Date.utc_today()
      horizon = Date.add(today, @horizon_days)

      key
      |> committed_builds(Keyword.get(opts, :except))
      |> Enum.flat_map(&entries_for(&1, today, horizon))
      |> Enum.sort_by(&sort_key/1)
      |> Enum.take(@max_entries)
    end
  rescue
    # A margin note is never worth an exception on somebody's page.
    _ -> []
  end

  def commitments(_member_key, _opts), do: []

  # Everything this person is on that has a day: what they said yes to, plus
  # what they are running themselves. A host does not RSVP to their own party
  # and is certainly not free during it.
  defp committed_builds(key, except) do
    going =
      from(r in Rsvp,
        where: r.member_key == ^key and r.status == "going",
        select: r.build_id
      )
      |> Repo.all()

    owner_id =
      case Integer.parse(key) do
        {n, ""} -> n
        _ -> nil
      end

    query =
      from(b in Build,
        where: is_nil(b.cancelled_at) and b.lifecycle in ["dated", "recurring"]
      )

    query =
      if owner_id do
        from(b in query, where: b.id in ^going or b.owner_id == ^owner_id)
      else
        from(b in query, where: b.id in ^going)
      end

    query = if is_integer(except), do: from(b in query, where: b.id != ^except), else: query

    Repo.all(query)
  end

  @doc false
  # PUBLIC so the tests run THIS function rather than a re-typed copy of it.
  # The decisions worth pinning — which lifecycle yields a day, which yields a
  # weekday, which is deliberately silent — all live here, and a stub kinder
  # than the real one would prove nothing.
  def entries_for(build, today, horizon)

  # THROUGH `Occurrence`, NEVER OFF THE COLUMN. `lifecycle_param` is the date
  # the event was created with; `next_date` is where the host MOVED it, and a
  # margin note that greys the day the book club used to be on is worse than
  # no note at all. Same reason the other twelve readers go through there.
  #
  # MULTIDAY-PLAN §2: EVERY day of an event that runs several days – a
  # Fri–Sun trip is busy on Saturday and Sunday too, not only on the day it
  # leaves. The days already behind today drop off like a past one-day event.
  def entries_for(%Build{lifecycle: "dated"} = build, today, horizon) do
    build
    |> Occurrence.span_days(today)
    |> Enum.filter(&(Date.compare(&1, today) != :lt and Date.compare(&1, horizon) != :gt))
    |> Enum.map(&entry(&1, dow_of(&1), build, false))
  end

  # A WEEKLY commitment is a weekday, not a date. `next_occurrence` could hand
  # back one, and it would be the wrong shape: a grid choosing "which night do
  # we meet" collides with the whole series, every week, not with one evening
  # of it.
  def entries_for(%Build{lifecycle: "recurring", lifecycle_param: cadence} = build, today, horizon)
       when is_binary(cadence) do
    # A SERIES THAT HAS RUN ITS COURSE IS NOT A COMMITMENT, and this is the
    # clause that needed telling: the weekly and biweekly branches below hold
    # a WEEKDAY with no date, so nothing else in them can notice that the last
    # meeting has been and gone. Left out, a book club that ended in June
    # greyed Thursday on every grid that person opened for the rest of their
    # life — and named the event while doing it.
    #
    # `Occurrence.ended?/2` is the ONE definition (declared an end, and no
    # occurrence left inside it), deliberately not a date comparison against
    # `lifecycle_end`: those differ for every weekly whose last meeting falls
    # before the end date itself.
    if Occurrence.ended?(build, today) do
      []
    else
      recurring_entries(cadence, build, today, horizon)
    end
  end

  def entries_for(_build, _today, _horizon), do: []

  defp recurring_entries(cadence, build, today, horizon) do
    case cadence do
      # ROUND-DAY-PLAN: a week whose day changes holds no weekday – only the
      # round's day, once it is set, like a dated event.
      "weekly:any" ->
        occurrence_entry(build, today, horizon)

      "weekly:" <> dow when byte_size(dow) == 3 ->
        [entry(nil, dow, build, true)]

      "biweekly:" <> rest ->
        case String.split(rest, ":") do
          [dow | _] -> [entry(nil, dow, build, true)]
          _ -> []
        end

      # Monthly and yearly land on ONE day each cycle, so they behave like a
      # dated event: the next one, if it is inside the horizon.
      "monthly:" <> _ ->
        occurrence_entry(build, today, horizon)

      "yearly:" <> _ ->
        occurrence_entry(build, today, horizon)

      _ ->
        []
    end
  end

  # `Occurrence.next/2` rather than `Cadence.next_occurrence/2`: the host's
  # moved date wins over the cadence, and a series past its declared end has
  # no next occurrence at all. Doing the cadence maths here made this the
  # eighth consumer of it, which is the exact thing `Occurrence` was written
  # to end.
  defp occurrence_entry(build, today, horizon) do
    case Occurrence.next(build, today) do
      %Date{} = d ->
        if Date.compare(d, horizon) != :gt,
          do: [entry(d, dow_of(d), build, true)],
          else: []

      _ ->
        []
    end
  end

  defp entry(date, dow, build, repeats?) do
    %{
      "date" => date && Date.to_iso8601(date),
      "dow" => dow,
      "title" => title_of(build),
      "repeats" => repeats?
    }
  end

  # THEIR OWN EVENT'S NAME, shown back to them and to nobody else. A reason is
  # the whole difference between "you can't have Thursday" and "you're at
  # Priya's birthday" — the first is an instruction, the second is something a
  # person can weigh.
  defp title_of(%Build{title: t}) when is_binary(t) do
    case String.trim(t) do
      "" -> "another event"
      trimmed -> trimmed
    end
  end

  defp title_of(_build), do: "another event"

  defp dow_of(%Date{} = d), do: Enum.at(Cadence.dows(), Date.day_of_week(d) - 1)

  # Dated commitments first, in order; the repeating ones after, since they
  # answer a different question and have no day to sort by.
  defp sort_key(%{"date" => nil, "dow" => dow}), do: {1, dow}
  defp sort_key(%{"date" => date}), do: {0, date}
end
