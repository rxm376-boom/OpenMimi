defmodule Autogenesis.Zone do
  @moduledoc """
  VIRTUAL-PLAN §M2 — THE EVENT'S OWN CLOCK, and the VTIMEZONE that makes it
  mean something in somebody else's calendar.

  `Cadence`'s rule is "the platform schedules days, the page describes hours",
  and a floating `DTSTART` is the right reading of it for an in-person event:
  6pm is 6pm where you are standing. Across three timezones it is meaningless,
  and it fails in the worst way available — not by refusing, but by producing a
  confidently-wrong calendar entry that nobody has a reason to doubt.

  `builds.time_zone` is an IANA name, and NULL means floating exactly as
  before. Nothing is backfilled and nothing is inferred: an event only gets a
  zone when somebody says so.

  ## Why this builds a VTIMEZONE rather than emitting UTC

  Stamping the start in UTC is simpler and conformant, and it is wrong for the
  shape this platform actually has. `EventIcs` emits RRULEs, so a recurring
  event's later occurrences sit on the other side of a DST transition — a UTC
  stamp moves the weekly 7pm meeting to 6pm for half the year. TZID plus a real
  VTIMEZONE is what keeps a wall-clock time a wall-clock time.

  ## And why it SCANS for transitions

  The observances are found by walking the window a day at a time and noticing
  where the offset changes, then narrowing to the hour. That is a few hundred
  cheap lookups for a two-year window and it asks the time zone database for
  nothing but `DateTime.new/4` — so it works under `tz`, under `tzdata`, and
  under a stub, and it cannot drift from whatever database is actually
  configured. Reading a library's own period tables would be faster and would
  bind this file to one of them.
  """

  # How far past the event to describe transitions. A recurring event's RRULE
  # is open-ended in principle but `EventIcs.with_until/2` bounds it, and two
  # years is four transitions in every zone that has any — enough for a
  # calendar to place every occurrence it will actually be asked about.
  @window_days 730

  @doc """
  This event's zone, or nil. nil is FLOATING and is the default for every
  event that has not said.
  """
  def of(build) when is_map(build) do
    case Map.get(build, :time_zone) do
      z when is_binary(z) ->
        z = String.trim(z)
        if z != "" and valid?(z), do: z, else: nil

      _ ->
        nil
    end
  end

  def of(_), do: nil

  @doc """
  Is this a zone the configured database knows? Asked by the changeset, so a
  typo is refused at the write rather than discovered as a missing VTIMEZONE
  in somebody's calendar months later.
  """
  def valid?(name) when is_binary(name) do
    match?({:ok, _}, DateTime.new(~D[2026-01-15], ~T[12:00:00], name))
  rescue
    _ -> false
  end

  def valid?(_), do: false

  @doc """
  The zone's UTC offset in seconds at a given wall-clock time, plus whether
  that reading is daylight time and its abbreviation.

  Returns nil when the zone is unknown. AMBIGUOUS and GAP times — the hour that
  happens twice, and the hour that never happens — resolve to the FIRST
  candidate rather than failing: an event scheduled inside a DST transition is
  a real thing a host can type, and refusing to render its calendar file is a
  worse answer than picking the earlier reading and being an hour out for the
  one event in the world that does it.
  """
  def offset_at(zone, %NaiveDateTime{} = naive) when is_binary(zone) do
    case DateTime.new(NaiveDateTime.to_date(naive), NaiveDateTime.to_time(naive), zone) do
      {:ok, dt} -> describe(dt)
      {:ambiguous, first, _second} -> describe(first)
      {:gap, before_gap, _after} -> describe(before_gap)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def offset_at(_, _), do: nil

  @doc """
  UX-AUDIT-2 M2: the moment an event on `date` starts, as a UTC DateTime –
  its declared start time on its own clock. nil without a zone or a start
  time: a floating time has no single instant, and that is the in-person
  reading.
  """
  def start_instant(build, %Date{} = date) do
    with zone when is_binary(zone) <- of(build),
         [_, h, m] <- Regex.run(~r/^(\d{1,2}):(\d{2})/, to_string(Map.get(build, :start_time) || "")),
         {:ok, time} <- Time.new(String.to_integer(h), String.to_integer(m), 0) do
      case DateTime.new(date, time, zone) do
        {:ok, dt} -> DateTime.shift_zone!(dt, "Etc/UTC")
        {:ambiguous, first, _} -> DateTime.shift_zone!(first, "Etc/UTC")
        {:gap, before_gap, _} -> DateTime.shift_zone!(before_gap, "Etc/UTC")
        _ -> nil
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def start_instant(_, _), do: nil

  @doc """
  UX-AUDIT-2 M2: the zone's short name on that day ("CDT", "GMT"), or nil.
  Read at noon so a DST day still answers.
  """
  def abbr_on(build, %Date{} = date) do
    case of(build) do
      zone when is_binary(zone) ->
        case offset_at(zone, NaiveDateTime.new!(date, ~T[12:00:00])) do
          %{abbr: a} when is_binary(a) and a != "" -> a
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def abbr_on(_, _), do: nil

  defp describe(%DateTime{} = dt) do
    %{
      total: dt.utc_offset + dt.std_offset,
      utc_offset: dt.utc_offset,
      std_offset: dt.std_offset,
      abbr: dt.zone_abbr,
      dst?: dt.std_offset != 0
    }
  end

  @doc """
  The VTIMEZONE block for a zone, as a list of lines, or [] when there is no
  zone or the database cannot answer for it.

  `from` anchors the window; the observances describe it and the two years
  after. A zone with no transitions at all (UTC, Asia/Kolkata) gets a single
  STANDARD observance, which is both correct and required — a VTIMEZONE with
  no observance is invalid.
  """
  def vtimezone(nil, _from), do: []

  def vtimezone(zone, %Date{} = from) when is_binary(zone) do
    case scan(zone, from) do
      [] ->
        []

      observances ->
        ["BEGIN:VTIMEZONE", "TZID:" <> zone] ++
          Enum.flat_map(observances, &observance/1) ++
          ["END:VTIMEZONE"]
    end
  rescue
    _ -> []
  end

  def vtimezone(_, _), do: []

  # Walk the window in UTC, a day at a time; a day whose offset differs from
  # the running one contains a transition, so narrow it to the hour.
  #
  # IN UTC, and that is the whole correctness argument. Scanning the WALL clock
  # cannot find the spring-forward instant, because the hour it happens in does
  # not exist locally — 02:00 on the second Sunday in March is not a time in
  # Chicago, so a wall-clock probe reads the old offset there and reports the
  # transition an hour late. The autumn overlap fails the mirror image of that.
  # A UTC instant is unambiguous by construction and both readings fall out of
  # it.
  defp scan(zone, %Date{} = from) do
    start = DateTime.new!(from, ~T[00:00:00], "Etc/UTC")

    case at_utc(zone, start) do
      nil ->
        []

      first ->
        # The BASELINE observance: what is in force at the window's start, so a
        # client can place a time before the first transition. Its FROM equals
        # its TO, which is not a defect — it is what every VTIMEZONE for a zone
        # with no DST looks like, and it is the only observance allowed to.
        opening = %{
          at: local(start, first.total),
          from: first.total,
          to: first.total,
          dst?: first.dst?,
          abbr: first.abbr
        }

        {found, _} =
          Enum.reduce(1..@window_days, {[opening], first}, fn day, {acc, prev} ->
            probe = utc_add(start, day * 86_400)

            case at_utc(zone, probe) do
              nil ->
                {acc, prev}

              now when now.total == prev.total ->
                # Same offset, possibly a renamed abbreviation. Not a
                # transition a calendar can act on.
                {acc, now}

              now ->
                moment = narrow(zone, utc_add(probe, -86_400), prev)

                observance = %{
                  # RFC 5545 §3.6.5: an observance's DTSTART is the transition
                  # expressed in the OUTGOING offset's local time. In Chicago
                  # that is 02:00 in both directions — which is the number a
                  # human would tell you, and it only comes out right because
                  # the FROM offset is what converts it.
                  at: local(moment, prev.total),
                  from: prev.total,
                  to: now.total,
                  dst?: now.dst?,
                  abbr: now.abbr
                }

                {[observance | acc], now}
            end
          end)

        Enum.reverse(found)
    end
  end

  # Hour by hour through the one UTC day that contains the change; returns the
  # first UTC instant reading as the new offset.
  defp narrow(zone, %DateTime{} = day_start, prev) do
    Enum.reduce_while(1..24, utc_add(day_start, 86_400), fn hour, fallback ->
      probe = utc_add(day_start, hour * 3600)

      case at_utc(zone, probe) do
        nil -> {:cont, fallback}
        now when now.total == prev.total -> {:cont, fallback}
        _ -> {:halt, probe}
      end
    end)
  end

  # UTC arithmetic that asks the time zone database for NOTHING.
  #
  # `DateTime.add/3` consults the configured database even on a `~U[…]Z` value,
  # so a zone it cannot answer for would break the walk over UTC INSTANTS
  # rather than simply returning nil for that zone. Unix seconds have no such
  # dependency, and the walk is over instants by design.
  defp utc_add(%DateTime{} = dt, seconds) do
    dt |> DateTime.to_unix() |> Kernel.+(seconds) |> DateTime.from_unix!()
  end

  # The zone's reading of a UTC instant.
  defp at_utc(zone, %DateTime{} = utc) do
    case DateTime.shift_zone(utc, zone) do
      {:ok, dt} -> describe(dt)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # A UTC instant as naive local time under a given offset.
  defp local(%DateTime{} = utc, offset) do
    utc |> DateTime.to_naive() |> NaiveDateTime.add(offset, :second) |> NaiveDateTime.truncate(:second)
  end

  defp observance(%{at: at, from: from, to: to, dst?: dst?, abbr: abbr}) do
    [
      if(dst?, do: "BEGIN:DAYLIGHT", else: "BEGIN:STANDARD"),
      "DTSTART:" <> Calendar.strftime(at, "%Y%m%dT%H%M%S"),
      "TZOFFSETFROM:" <> offset(from),
      "TZOFFSETTO:" <> offset(to),
      "TZNAME:" <> abbr,
      if(dst?, do: "END:DAYLIGHT", else: "END:STANDARD")
    ]
  end

  # RFC 5545 §3.3.14 UTC offset: +HHMM / -HHMM.
  defp offset(seconds) when is_integer(seconds) do
    sign = if seconds < 0, do: "-", else: "+"
    abs = Kernel.abs(seconds)
    h = div(abs, 3600)
    m = div(rem(abs, 3600), 60)

    sign <>
      String.pad_leading(Integer.to_string(h), 2, "0") <>
      String.pad_leading(Integer.to_string(m), 2, "0")
  end
end
