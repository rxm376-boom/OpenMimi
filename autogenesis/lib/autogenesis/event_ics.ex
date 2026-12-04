defmodule Autogenesis.EventIcs do
  @moduledoc """
  GAP-PLAN E2 — calendar citizenship. Every dated / recurring event offers
  an `.ics`: the platform already knows the truth (`lifecycle_param`,
  `Autogenesis.Cadence`), so the file is a projection of the platform row —
  never of generated state. A Mimi event living inside Apple's or Google's
  calendar is distribution, not surrender: the entry carries the event's
  link, so the calendar becomes another way back in.

  Pure: `render/2` takes a build-shaped map + options and returns the
  VCALENDAR text. The controller decides who may fetch it (shareable rungs
  only) and the mailer attaches it to invites.

  Shapes:
    * dated       one all-day VEVENT (a datetime param keeps its time, UTC);
                  a declared last day (MULTIDAY-PLAN §6) makes it one entry
                  spanning first day to last
    * recurring   a VEVENT starting at the next occurrence with an RRULE
                  from the closed cadence grammar
    * goal        only when the param is a deadline date — an all-day
                  VEVENT titled "<title> deadline"
    * ongoing/tbd nil — nothing to put on a calendar yet

  HOST-PLAN §2: a declared `start_time` ("HH:MM", organizer-local) turns
  the all-day entry into a timed one (floating local time — no TZID, so
  the calendar shows "7:00 PM" wherever the guest is, exactly as the host
  typed it; `end_time` or +2h closes it), and a declared `location` becomes
  the LOCATION line. HOST-PLAN §1d: `attendee: %{name, email, status}`
  adds the guest's own ATTENDEE line with PARTSTAT from their RSVP — used
  on the .ics mailed to a participant, never on the anonymous share route.

  THE ITINERARY IS THE AGENDA (Sep 2026): `agenda: items` (from
  `Autogenesis.Agenda.items/1`) puts the page's declared schedule in the
  calendar. A schedule that spans MORE THAN ONE DAY (a trip) becomes one
  VEVENT per item after the event's own — the trip lands in the guest's
  calendar day by day. A single-day schedule (a run of show) stays ONE
  entry, with the schedule as a "Schedule:" block in its description —
  ten wedding-morning blocks as ten calendar events would be noise.
  Clocks are floating local time, like the event's own.
  """

  @doc "The .ics text for a build, or nil when it has no calendar shape."
  def render(build, opts \\ []) do
    # `full_location: true` — an admitted viewer's signed link (GuestPrivacy).
    Process.put(:ics_full_location, Keyword.get(opts, :full_location, false))

    # VIRTUAL-PLAN §1 — the join link, ALREADY RESOLVED by the caller through
    # `Autogenesis.Channel.link_for/2`. Passed in rather than read off the
    # build, because the link's gate needs a viewer and this renderer has never
    # had one: the caller knows who is asking, and the floor ("nobody who has
    # not answered") must be decided in exactly one place.
    #
    # An invite email therefore carries no link, which is correct — the
    # recipient has not answered yet, and an invitation is precisely the
    # artifact you do not want holding the door key.
    Process.put(:ics_join_url, Keyword.get(opts, :join_url))

    # VIRTUAL-PLAN §M2: the event's own clock. nil is FLOATING and is what
    # every event that has not declared a zone gets — which is every event
    # that existed before the column, and the correct reading for an in-person
    # one. Stashed rather than threaded because the timed/all-day decision is
    # four calls deep and this changes no arities.
    Process.put(:ics_time_zone, Autogenesis.Zone.of(build))

    url = Keyword.get(opts, :url) || ""
    description =
      [
        Keyword.get(opts, :description) || "",
        Autogenesis.ShareCopy.details_line(build) || "",
        # The door code belongs in the calendar entry more than anywhere —
        # it is read at the door, offline, by somebody who is already there.
        # It answers the SAME question the street answers, through the same
        # predicate: an open event puts both in every file, a gated one puts
        # both only in an admitted viewer's signed copy. (Keying this to the
        # `full_location` opt ALONE was wrong and a control caught it — on an
        # open event the street ships and the note would not have.)
        if(street_visible?(build), do: to_string(Map.get(build, :arrival_note) || ""), else: ""),
        # A HYBRID event keeps the room in LOCATION — the people travelling to
        # it are the ones who need that line — so the link rides the
        # description, which is where a calendar client shows it.
        join_line(build),
        # UX-AUDIT-7 H1: and THEIR OWN CHECK-IN CODE, for exactly the reason
        # the arrival note is here. It was drawn from the live channel payload
        # and nowhere else, so a guest at the front of a queue in a basement
        # bar was asked for a code their device would not draw. A calendar
        # entry is on the device, is already open at the door, and needs no
        # signal at all. Per-recipient by construction: only a call that names
        # the attendee passes one (`Invites.invite_ics/2`).
        check_in_line(Keyword.get(opts, :check_in_code))
      ]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n")

    now = Keyword.get(opts, :now) || DateTime.utc_now()
    today = Keyword.get(opts, :today) || DateTime.to_date(now)

    attendee = Keyword.get(opts, :attendee)
    agenda = Keyword.get(opts, :agenda) || []
    multi_day = Autogenesis.Agenda.span_days(agenda) > 1

    description =
      if agenda != [] and not multi_day do
        String.trim(description <> "\n\nSchedule:\n" <> Enum.join(Autogenesis.Agenda.text_lines(agenda, 40), "\n"))
      else
        description
      end

    uid = "mimi-#{Map.get(build, :share_token) || build.id}"

    # ANNOUNCE-PLAN §2. The UID was already stable, so every calendar client
    # had the right key to update the entry by — and nothing ever told it to.
    # A client treats an entry whose SEQUENCE has not moved as the message it
    # already holds and drops the update, so a guest who tapped "Add to
    # calendar" kept a frozen copy for the life of the event: an in-app notice
    # about a moved dinner, and a phone still pinging at the old time.
    # `revision` counts MATERIAL changes (see `Autogenesis.Announce`), so the
    # number moves the moment the event does, whether or not the host has told
    # anyone yet — the calendar is wrong either way.
    seq = max(Map.get(build, :revision) || 0, 0)
    off? = not is_nil(Map.get(build, :cancelled_at))
    # PUBLISH is a broadcast ("here is an event"). CANCEL is the one word that
    # makes a client strike the entry through instead of filing a second copy.
    method = if off?, do: "CANCEL", else: "PUBLISH"
    status = if off?, do: "STATUS:CANCELLED", else: "STATUS:CONFIRMED"

    case vevent_lines(build, url, description, today) do
      nil ->
        nil

      lines ->
        lines = lines ++ venue_lines(build) ++ attendee_lines(attendee)

        [
          "BEGIN:VCALENDAR",
          "VERSION:2.0",
          "PRODID:-//Mimi//Events//EN",
          "CALSCALE:GREGORIAN",
          "METHOD:#{method}"
        ] ++
          # RFC 5545: a TZID must reference a VTIMEZONE in the same object.
          # Emitted once for the whole file, so the agenda's per-day VEVENTs
          # share it, and [] when the event is floating — which leaves the
          # file byte-identical to what it has always been.
          Autogenesis.Zone.vtimezone(Process.get(:ics_time_zone), today) ++
          [
          "BEGIN:VEVENT",
          "UID:#{uid}@mimi.example",
          "DTSTAMP:#{stamp(now)}",
          "SEQUENCE:#{seq}",
          status
        ] ++
          lines ++
          ["END:VEVENT"] ++
          if(multi_day, do: agenda_vevents(agenda, uid, url, now, seq, status), else: []) ++
          ["END:VCALENDAR"]
        |> Enum.map(&fold/1)
        |> Enum.join("\r\n")
        |> Kernel.<>("\r\n")
    end
  end

  # One VEVENT per schedule item (multi-day schedules only). A timed item
  # runs an hour (floating local time); an all-day item is a date.
  # The schedule entries carry the event's own SEQUENCE and STATUS: a trip
  # that moves moves its days with it, and a cancelled trip cancels all of
  # them rather than leaving five orphan days in the guest's calendar.
  defp agenda_vevents(items, uid, url, now, seq, status) do
    items
    |> Enum.take(60)
    |> Enum.with_index()
    |> Enum.flat_map(fn {item, i} ->
      when_lines =
        case item.at do
          %Date{} = d ->
            all_day(d)

          %NaiveDateTime{} = n ->
            [dt_line("DTSTART", n), dt_line("DTEND", NaiveDateTime.add(n, 3600, :second))]
        end

      [
        "BEGIN:VEVENT",
        "UID:#{uid}-agenda-#{i}@mimi.example",
        "DTSTAMP:#{stamp(now)}",
        "SEQUENCE:#{seq}",
        status,
        "SUMMARY:" <> esc(item.title)
      ] ++
        when_lines ++
        if(item.detail, do: ["LOCATION:" <> esc(item.detail)], else: []) ++
        if(url != "", do: ["URL:" <> url], else: []) ++
        ["END:VEVENT"]
    end)
  end

  @doc "A stable filename for the download."
  def filename(build) do
    base =
      (Map.get(build, :title) || "event")
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")

    (if base == "", do: "event", else: String.slice(base, 0, 40)) <> ".ics"
  end

  # ── per shape ─────────────────────────────────────────────────────────────

  defp vevent_lines(build, url, description, today) do
    title = Map.get(build, :title) || "Event"
    param = Map.get(build, :lifecycle_param)

    case Map.get(build, :lifecycle) do
      "dated" ->
        # MULTIDAY-PLAN §6: a dated event with a declared last day is ONE
        # entry spanning the days – all-day DTEND is the day after the last
        # (RFC 5545's exclusive end), a timed one runs from the first day at
        # start_time to the last day at end_time. The last day comes from the
        # one reader (`Occurrence.last_day/1`), nil for one day.
        last = Autogenesis.Occurrence.last_day(build)

        with {:ok, start} <- start_of(param, Map.get(build, :start_time), Map.get(build, :end_time), last) do
          common(title, url, description) ++ start
        else
          _ -> nil
        end

      # ROUND-DAY-PLAN: a series whose day changes has no rule a calendar
      # could repeat. The file is the round's own day once it is set – one
      # entry, the same UID, so each round's day updates the one the guest
      # already holds – and nothing before then.
      "recurring" when param in ["weekly:any", "monthly:any"] ->
        case Autogenesis.Occurrence.next(build, today) do
          %Date{} = next -> common(title, url, description) ++ timed_or_all_day(next, Map.get(build, :start_time), Map.get(build, :end_time))
          _ -> nil
        end

      "recurring" ->
        with true <- is_binary(param) and Autogenesis.Cadence.valid?(param),
             %Date{} = next <- Autogenesis.Occurrence.next(build, today),
             rrule when is_binary(rrule) <- rrule(param, next) do
          common(title, url, description) ++
            timed_or_all_day(next, Map.get(build, :start_time), Map.get(build, :end_time)) ++
            ["RRULE:" <> with_until(rrule, build)] ++
            exdates(build, next)
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp check_in_line(code) when is_binary(code) and code != "",
    do: "Check-in code: " <> code

  defp check_in_line(_), do: ""

  defp common(title, url, description) do
    [
      "SUMMARY:" <> esc(title),
      "DESCRIPTION:" <> esc(String.trim(description <> "\n" <> url)),
      "URL:" <> url
    ]
    |> Enum.reject(&(&1 == "URL:"))
  end

  # HOST-PLAN §2: a declared start time makes the day a timed entry
  # (floating local time); otherwise all-day.
  #
  # `last` (MULTIDAY-PLAN §6) is the declared last day of a several-day
  # event, nil for one day. All-day spans to the day after it; timed ends ON
  # it at end_time (or start_time + 2h when no end is declared). An end clock
  # before the start clock needs no roll on a span: "Fri 4 PM to Sun 11 AM"
  # already ends after it starts.
  defp timed_or_all_day(%Date{} = d, start_time, end_time, last \\ nil) do
    last = if match?(%Date{}, last) and Date.compare(last, d) == :gt, do: last, else: nil

    case {clock(start_time), clock(end_time)} do
      {nil, _} ->
        all_day(d, last)

      {{sh, sm}, e} ->
        start = NaiveDateTime.new!(d, Time.new!(sh, sm, 0))
        end_day = last || d

        finish =
          case e do
            {eh, em} ->
              f = NaiveDateTime.new!(end_day, Time.new!(eh, em, 0))
              if NaiveDateTime.compare(f, start) == :gt, do: f, else: NaiveDateTime.add(f, 86_400, :second)

            nil ->
              NaiveDateTime.add(NaiveDateTime.new!(end_day, Time.new!(sh, sm, 0)), 2 * 3600, :second)
          end

        [dt_line("DTSTART", start), dt_line("DTEND", finish)]
    end
  end

  # A wall-clock line, carrying the event's zone when it has one. Floating
  # (no TZID) is the default and stays byte-for-byte what it was: "the page
  # describes hours" is right for an event everyone travels to, and a calendar
  # that helpfully shifted 6pm would be wrong.
  defp dt_line(name, %NaiveDateTime{} = n) do
    case Process.get(:ics_time_zone) do
      z when is_binary(z) and z != "" -> "#{name};TZID=#{z}:" <> naive_stamp(n)
      _ -> "#{name}:" <> naive_stamp(n)
    end
  end

  defp clock(hhmm) when is_binary(hhmm) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})$/, String.trim(hhmm)) do
      [_, h, m] ->
        {h, m} = {String.to_integer(h), String.to_integer(m)}
        if h in 0..23 and m in 0..59, do: {h, m}, else: nil

      _ ->
        nil
    end
  end

  defp clock(_), do: nil

  # Does the street reach THIS file? An open, revealed event puts it in every
  # copy; a gated one puts it only in the signed copy an admitted viewer
  # fetched (`full_location: true`). The arrival note reads the same answer —
  # one secret, one gate, and the .ics must not be the surface where the two
  # drift apart.
  defp street_visible?(build) do
    gated? =
      Map.get(build, :guest_privacy) not in [nil, "open"] or
        not Autogenesis.GuestPrivacy.revealed?(build)

    not gated? or Process.get(:ics_full_location) == true
  end

  # ONE LOCATION PER VEVENT — RFC 5545 §3.6.1 allows the property once, and a
  # second one is either ignored (the guest is sent to a room nobody is in) or
  # grounds for rejecting the component.
  #
  # The link wins where there is one, because that is what a calendar client
  # turns into the join affordance. A hybrid event never reaches here with a
  # link: `virtual_location_lines/1` answers only for `virtual`, and the hybrid
  # case keeps its room and puts the link in the description, which is the
  # right split for an event with both.
  defp venue_lines(build) do
    case virtual_location_lines(build) do
      [] -> location_lines(build)
      lines -> lines
    end
  end

  defp location_lines(build) do
    case Map.get(build, :location) do
      %{} = loc ->
        name = loc["name"] || loc[:name]
        # The .ics is fetched by bearer token with no viewer, so a gated
        # event (guest_privacy rsvp/approval) puts the venue NAME on the
        # calendar and keeps the street for the event itself.
        #
        # OCCASION-PLAN §2: a PENDING REVEAL gates it too, and this is where
        # that would have leaked — an `open` event whose address is not
        # supposed to exist until six o'clock read as ungated here and
        # would have posted the street to every calendar the moment the
        # invitation went out. `revealed?/1` is true for every event that
        # declares no reveal, so nothing else changes.
        address = if street_visible?(build), do: loc["address"] || loc[:address]

        text =
          [name, address]
          |> Enum.filter(&(is_binary(&1) and &1 != ""))
          |> Enum.uniq()
          |> Enum.join(", ")

        geo =
          case {loc["lat"] || loc[:lat], loc["lon"] || loc[:lon]} do
            {lat, lon} when is_number(lat) and is_number(lon) -> ["GEO:#{lat};#{lon}"]
            _ -> []
          end

        if text == "", do: [], else: ["LOCATION:" <> esc(text)] ++ geo

      _ ->
        []
    end
  end

  # A VIRTUAL EVENT'S LOCATION IS ITS LINK.
  #
  # Every calendar client turns a URL in LOCATION into the tappable join
  # affordance, which is the entire point of the file for an event nobody
  # travels to. Only when the event is virtual and only when the caller
  # resolved a link for this viewer; a hybrid event keeps its room here and
  # puts the link in the description instead.
  defp virtual_location_lines(build) do
    case Process.get(:ics_join_url) do
      url when is_binary(url) and url != "" ->
        if Autogenesis.Channel.virtual?(build), do: ["LOCATION:" <> esc(url)], else: []

      _ ->
        []
    end
  end

  # The link as a line of the description, for the hybrid case and as the
  # second copy a client that ignores LOCATION can still show.
  defp join_line(build) do
    case Process.get(:ics_join_url) do
      url when is_binary(url) and url != "" ->
        if Autogenesis.Channel.virtual?(build), do: "", else: "Joining link: " <> url

      _ ->
        ""
    end
  end

  @partstat %{"going" => "ACCEPTED", "maybe" => "TENTATIVE", "no" => "DECLINED"}

  defp attendee_lines(%{} = a) do
    email = a[:email] || a["email"]
    name = a[:name] || a["name"] || "Guest"
    status = a[:status] || a["status"]

    if is_binary(email) and email != "" do
      partstat = Map.get(@partstat, status, "NEEDS-ACTION")
      ["ATTENDEE;CN=#{esc(name)};PARTSTAT=#{partstat};RSVP=TRUE:mailto:" <> email]
    else
      []
    end
  end

  defp attendee_lines(_), do: []

  # A bare date → all-day (or timed, when the build declares a start_time);
  # a datetime param → a 2-hour timed event in UTC.
  #
  # `last` – the declared last day (MULTIDAY-PLAN §6). A datetime param on a
  # several-day event ends on the last day at the same clock + 2h.
  defp start_of(param, start_time, end_time, last) when is_binary(param) do
    trimmed = String.trim(param)

    cond do
      byte_size(trimmed) <= 10 ->
        case Date.from_iso8601(trimmed) do
          {:ok, d} -> {:ok, timed_or_all_day(d, start_time, end_time, last)}
          _ -> :error
        end

      true ->
        case DateTime.from_iso8601(trimmed) do
          {:ok, dt, _} ->
            {:ok,
             [
               "DTSTART:" <> stamp(dt),
               "DTEND:" <> stamp(DateTime.add(dt, 2 * 3600 + extra_days(dt, last) * 86_400, :second))
             ]}

          _ ->
            case NaiveDateTime.from_iso8601(trimmed) do
              {:ok, ndt} ->
                {:ok,
                 [
                   dt_line("DTSTART", ndt),
                   dt_line("DTEND", NaiveDateTime.add(ndt, 2 * 3600 + extra_days(ndt, last) * 86_400, :second))
                 ]}

              _ ->
                # Unparseable time on a parseable day → all-day.
                case Date.from_iso8601(String.slice(trimmed, 0, 10)) do
                  {:ok, d} -> {:ok, all_day(d, last)}
                  _ -> :error
                end
            end
        end
    end
  end

  defp start_of(_, _, _, _), do: :error

  # Whole days from a datetime's own day to the last day (0 without one).
  defp extra_days(dt, %Date{} = last) do
    n = Date.diff(last, to_date(dt))
    if n > 0, do: n, else: 0
  end

  defp extra_days(_, _), do: 0

  defp to_date(%DateTime{} = dt), do: DateTime.to_date(dt)
  defp to_date(%NaiveDateTime{} = n), do: NaiveDateTime.to_date(n)

  # All-day: RFC 5545's DTEND is EXCLUSIVE, so a one-day entry ends the next
  # day and a Fri–Sun span ends on Monday.
  defp all_day(%Date{} = d, last \\ nil) do
    through = if match?(%Date{}, last) and Date.compare(last, d) == :gt, do: last, else: d

    [
      "DTSTART;VALUE=DATE:" <> ymd(d),
      "DTEND;VALUE=DATE:" <> ymd(Date.add(through, 1))
    ]
  end

  @byday %{"mon" => "MO", "tue" => "TU", "wed" => "WE", "thu" => "TH", "fri" => "FR", "sat" => "SA", "sun" => "SU"}

  # SERIES-END §3, and this is the half that cannot be skipped: making
  # Occurrence.next/2 return nil past the end only stops NEW fetches. Every
  # calendar that already added the event holds an RRULE with no terminus and
  # would repeat it forever — the amendment has to travel, which is what UNTIL
  # plus the bumped SEQUENCE (builds.revision, already emitted) is for.
  #
  # RFC 5545 §3.3.10: UNTIL must match DTSTART's value type. This event is
  # all-day when no start time is declared and floating local when one is, so
  # the stamp follows the same branch `timed_or_all_day/3` takes. Getting that
  # wrong makes clients drop the whole rule.
  # ROUND-DAY-PLAN §1: the rounds the host called off, struck from the rule
  # (RFC 5545 EXDATE). Only the ones after the entry's first day – the rule
  # starts at the next one, so an earlier day is not in it to strike – and in
  # the value type DTSTART uses: a date for an all-day entry, the start
  # clock (zoned like DTSTART) for a timed one.
  defp exdates(build, %Date{} = start) do
    days =
      build
      |> Autogenesis.Occurrence.skipped()
      |> Enum.map(&Autogenesis.Occurrence.date_of/1)
      |> Enum.filter(&(match?(%Date{}, &1) and Date.compare(&1, start) == :gt))
      |> Enum.sort(Date)

    case {days, clock(Map.get(build, :start_time))} do
      {[], _} -> []
      {days, nil} -> ["EXDATE;VALUE=DATE:" <> Enum.map_join(days, ",", &String.replace(Date.to_iso8601(&1), "-", ""))]
      {days, {h, m}} -> Enum.map(days, &dt_line("EXDATE", NaiveDateTime.new!(&1, Time.new!(h, m, 0))))
    end
  end

  defp with_until(rrule, build) do
    case Autogenesis.Occurrence.last_occurrence(build) do
      %Date{} = last ->
        stamp = String.replace(Date.to_iso8601(last), "-", "")

        if clock(Map.get(build, :start_time)),
          do: rrule <> ";UNTIL=" <> until_stamp(last),
          else: rrule <> ";UNTIL=" <> stamp

      nil ->
        rrule
    end
  end

  # THE END OF THE LAST DAY, in the value type DTSTART is using.
  #
  # RFC 5545 §3.3.10 has a second half beyond matching the type: once DTSTART
  # carries a TZID, UNTIL MUST be given in UTC. A floating event keeps the
  # floating stamp it has always had, byte for byte; a zoned one converts
  # 23:59:59 IN THE EVENT'S OWN ZONE. Emitting a floating UNTIL under a zoned
  # DTSTART is the shape strict clients answer by dropping the whole rule —
  # and a dropped rule is the series that repeats for ever, which is the one
  # failure SERIES-END §3 added UNTIL to prevent.
  defp until_stamp(%Date{} = last) do
    last
    |> NaiveDateTime.new!(~T[23:59:59])
    |> zoned_until(Process.get(:ics_time_zone))
  end

  # The zone is a PARAMETER and so is the wall time, deliberately: a `rescue`
  # cannot see a variable bound in the body it is guarding, so the fallback
  # has to be reachable from the head.
  defp zoned_until(%NaiveDateTime{} = naive, z) when is_binary(z) and z != "" do
    case DateTime.from_naive(naive, z) do
      # An ambiguous or skipped local time only happens on a DST boundary, and
      # either side of it is the same second to a terminus that is already the
      # end of the last day.
      {:ok, dt} -> stamp(DateTime.shift_zone!(dt, "Etc/UTC"))
      {:ambiguous, first, _} -> stamp(DateTime.shift_zone!(first, "Etc/UTC"))
      {:gap, _, after_gap} -> stamp(DateTime.shift_zone!(after_gap, "Etc/UTC"))
      _ -> naive_stamp(naive)
    end
  rescue
    _ -> naive_stamp(naive)
  end

  defp zoned_until(%NaiveDateTime{} = naive, _zone), do: naive_stamp(naive)

  @doc "The RRULE for a cadence (public for tests). `start` anchors biweekly."
  def rrule("daily", _), do: "FREQ=DAILY"
  def rrule("weekly:" <> dow, _), do: @byday[dow] && "FREQ=WEEKLY;BYDAY=#{@byday[dow]}"

  def rrule("biweekly:" <> rest, _) do
    [dow | _] = String.split(rest, ":", parts: 2)
    @byday[dow] && "FREQ=WEEKLY;INTERVAL=2;BYDAY=#{@byday[dow]}"
  end

  def rrule("monthly:last", _), do: "FREQ=MONTHLY;BYMONTHDAY=-1"

  def rrule("monthly:" <> day, _) do
    case Integer.parse(day) do
      {n, ""} when n in 1..28 -> "FREQ=MONTHLY;BYMONTHDAY=#{n}"
      _ -> nil
    end
  end

  def rrule("yearly:" <> mmdd, _) do
    case String.split(mmdd, "-") do
      [mm, dd] -> "FREQ=YEARLY;BYMONTH=#{String.to_integer(mm)};BYMONTHDAY=#{String.to_integer(dd)}"
      _ -> nil
    end
  end

  def rrule(_, _), do: nil

  # ── formatting ────────────────────────────────────────────────────────────

  defp ymd(%Date{} = d), do: Calendar.strftime(d, "%Y%m%d")
  defp stamp(%DateTime{} = dt), do: dt |> DateTime.truncate(:second) |> Calendar.strftime("%Y%m%dT%H%M%SZ")
  defp naive_stamp(%NaiveDateTime{} = n), do: n |> NaiveDateTime.truncate(:second) |> Calendar.strftime("%Y%m%dT%H%M%S")

  # RFC 5545 text escaping.
  defp esc(s) do
    s
    |> to_string()
    |> String.replace("\\", "\\\\")
    |> String.replace(";", "\\;")
    |> String.replace(",", "\\,")
    |> String.replace("\r\n", "\n")
    |> String.replace("\n", "\\n")
  end

  # Lines longer than 75 octets fold onto a continuation line.
  defp fold(line) when byte_size(line) <= 75, do: line

  defp fold(line) do
    {head, rest} = split_octets(line, 75)
    head <> "\r\n " <> fold_rest(rest)
  end

  defp fold_rest(rest) when byte_size(rest) <= 74, do: rest

  defp fold_rest(rest) do
    {head, tail} = split_octets(rest, 74)
    head <> "\r\n " <> fold_rest(tail)
  end

  # Split at a byte budget without cutting a UTF-8 sequence.
  defp split_octets(s, budget) do
    s
    |> String.graphemes()
    |> Enum.reduce_while({"", ""}, fn g, {head, _} ->
      if byte_size(head <> g) > budget, do: {:halt, {head, String.replace_prefix(s, head, "")}}, else: {:cont, {head <> g, ""}}
    end)
    |> case do
      {head, ""} -> {head, ""}
      pair -> pair
    end
  end
end
