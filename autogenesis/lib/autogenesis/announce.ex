defmodule Autogenesis.Announce do
  @moduledoc """
  ANNOUNCE-PLAN §1 — the change notice.

  THE HOLE THIS FILLS. `set_event_details` and `set_when` broadcast
  `{:details_changed, build}` / `{:lifecycle_changed, build}` over PubSub,
  which repaints the page for anyone who happens to have it open. That was the
  entire notification. A host moved the venue on the Thursday, fourteen people
  had said they were coming, and not one of them was told: the milestone arc
  counted down again to the new date without ever saying the date had moved,
  and a guest who RSVP'd and closed the app found out by turning up at the old
  address. It is the one promise an event platform makes, and it is the easy
  half of what Mimi already does.

  It is also the manager's blind spot from the other side. Every watcher
  watches a CONDITION — rain, an unclaimed dish, a question nobody answered:
  things that happen TO the event. The most consequential thing in an event's
  life, the host moving it, had no watcher at all. That is not a missing verb,
  it is a missing category.

  THE WATERMARK, NOT A CHANGE LOG. What is stored is `announced`: the date,
  time and place AS THE AUDIENCE WAS LAST TOLD THEM. A log would answer "what
  changed"; the question a notice actually has to answer is "does what they
  know still match what is true", and a watermark answers that with one
  comparison. Three things follow for free:

    * a host who nudges the time three times in an afternoon sends ONE message
      about the net change, not three;
    * a host who moves an event and moves it back has nothing to tell anyone —
      the pending notice disappears by itself;
    * anything that tells the audience (the confirm on save, the desk row, the
      cancellation) clears it, so a manual blast and the desk row cannot
      double-send.

  WHEN THE WATERMARK IS SET. Not on the first announcement — on the first
  material CHANGE, and to the values as they were BEFORE it. Guests RSVP'd to
  what the page said, so the old values are what they were told, and taking
  them at the moment they stop being true is the only point where the platform
  still has them. An event with no audience yet gets no watermark: there is
  nobody who could be holding a stale fact.

  MATERIAL is the four things a guest has to ACT on — the day, the clock, the
  place, and (for a series) which occurrence is next. Capacity, cost, privacy
  and the outcome are the host's own instruments: they change what the host
  manages, not where anyone has to be at seven.

  `revision` is the same fact in calendar language (RFC 5545 SEQUENCE), and it
  counts changes rather than announcements — a guest's calendar entry is wrong
  the moment the event moves, whether or not the host has said so yet.

  NOTHING HERE SENDS BY ITSELF. The host authored the change; they did not
  author the telling, and those are different acts with different blast radii.
  The primary path is the confirm on the save that caused it (the details
  sheet), where the host's attention already is; the desk row is the backstop
  for every other door — the manager's own `set_when` / `set_event_details`
  verbs, a DatePoll lock-in, the rollover.
  """

  require Logger
  import Ecto.Query, only: [from: 2]

  alias Autogenesis.{DayMove, Occurrence, Participants, Repo, Rsvps, Sandbox, ShareCopy}
  alias Autogenesis.Sandbox.Build

  @doc """
  The material facts, as a plain map. The shape stored in `announced.snapshot`
  and the shape compared against it.
  """
  def snapshot(build) do
    loc =
      case Map.get(build, :location) do
        %{} = m -> m
        _ -> %{}
      end

    %{
      # A `tbd` param is the SHAPE the page is deciding toward, not a date —
      # so it is deliberately not in the watermark. Left in, a create-time
      # value would read as "the date has moved" (the `_` branch of
      # `moved_phrase/1` parses this key as a date), and there is nothing for
      # a guest to be told: the fact they said yes to arrives at lock-in,
      # when the lifecycle becomes dated or recurring and announces properly.
      "param" =>
        if(Map.get(build, :lifecycle) == "tbd", do: nil, else: blank(Map.get(build, :lifecycle_param))),
      "next_date" => blank(Map.get(build, :next_date)),
      # SERIES-END §3: "this now finishes on the 19th" changes what somebody
      # said yes to. A series created WITH an end announces nothing — there is
      # no before-value to have been holding — which is exactly what the
      # watermark already does for every other fact here.
      "ends_on" => blank(Map.get(build, :lifecycle_end)),
      "start_time" => blank(Map.get(build, :start_time)),
      "end_time" => blank(Map.get(build, :end_time)),
      "venue" => blank(loc["name"] || loc[:name]),
      "address" => blank(loc["address"] || loc[:address]),
      # VIRTUAL-PLAN §1, and the most damaging line in that plan's audit. A
      # join link that changes after the invite went out is a moved venue: the
      # people who said yes are holding a URL that no longer opens anything,
      # and a stale link is a cancelled event nobody heard about. It has to be
      # in the watermark or the change is silent.
      #
      # The CHANNEL is here for the same reason — flipping an event from a room
      # to a link, or back, changes what somebody said yes to more than a venue
      # rename does.
      "channel" => blank(Map.get(build, :channel)),
      "join_url" => blank(Map.get(build, :join_url))
    }
  end

  defp blank(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: String.trim(v))
  defp blank(v), do: v

  @doc """
  Record a material change. Called by the ONE write path for each column
  (`Sandbox.set_event_details/2`, `Sandbox.set_when/2`) with the row as it was
  and as it now is. Bumps `revision`; sets the watermark to the BEFORE values
  the first time, and only when somebody could be holding them.

  Returns the (possibly re-read) build, so callers can pass it straight on.
  """
  def record_change(%{} = before, %{} = now) do
    was = snapshot(before)

    if was == snapshot(now) do
      {:ok, now}
    else
      attrs = %{revision: (Map.get(now, :revision) || 0) + 1}

      attrs =
        case Map.get(now, :announced) do
          %{"snapshot" => %{}} = told -> Map.put(attrs, :announced, untold_since(told, was))
          _ -> if told_anyone?(now), do: Map.put(attrs, :announced, stamp(was, before) |> Map.put("changed_at", now_iso())), else: attrs
        end

      # UX-AUDIT-5 M2: a moved DAY marks every yes given before it "said
      # before the move" – one column on the build, measured against the
      # watermark just settled above, in this same UPDATE (`DayMove`).
      attrs = Map.merge(attrs, DayMove.on_change(before, now, Map.get(attrs, :announced) || Map.get(now, :announced)))

      # WALK (Sep 23 2026): the event's own words were written for the facts
      # as they were – remember them, so a line that still names the old day
      # can be offered to the host rewritten (`StaleWords`).
      Autogenesis.StaleWords.remember(before, now)

      now
      |> Build.announce_changeset(attrs)
      |> Repo.update()
      |> case do
        {:ok, updated} ->
          maybe_schedule_auto(updated)
          track_day_move(attrs, updated)
          {:ok, updated}

        _ ->
          {:ok, now}
      end
    end
  rescue
    e ->
      Logger.warning("Announce.record_change failed for build #{Map.get(now, :id)}: #{Exception.message(e)}")
      {:ok, now}
  end

  def record_change(_, now), do: {:ok, now}

  # WALK (Sep 23 2026): WHEN THE GAP OPENED. The desk said "9 people still have
  # the old details" of a guest who first opened the event after the move and
  # only ever saw the new date. The moment the audience's copy first went out
  # of date is kept on the watermark: set by the change that opened the gap
  # (the watermark still matched the row just before it), kept by every change
  # after, and gone when `mark_told` re-stamps. Moving it and moving it back
  # closes the gap, so the next move opens a new one.
  defp untold_since(%{"snapshot" => told} = watermark, was) do
    if told == was or not Map.has_key?(watermark, "changed_at"),
      do: Map.put(watermark, "changed_at", now_iso()),
      else: watermark
  end

  defp now_iso, do: DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  # `holder` is the build as it stood when the audience last knew these facts:
  # its day-moved mark rides the watermark, so moving the day and moving it
  # back can put the mark back too (`DayMove.on_change/4`).
  defp stamp(snapshot, holder),
    do:
      Map.merge(
        %{"snapshot" => snapshot, "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()},
        DayMove.watermark_extra(holder)
      )

  # UX-AUDIT-5 M2 telemetry: the day moved, and how many yeses and maybes it
  # left waiting for a re-answer (one count query, only on a move).
  defp track_day_move(%{day_moved_at: %DateTime{}}, updated) do
    Autogenesis.Funnel.track("day_moved", %{
      user_id: Map.get(updated, :owner_id),
      build_id: Map.get(updated, :id),
      props: %{
        "unconfirmed" => DayMove.unconfirmed_count(Map.get(updated, :id)),
        "multi_day" => Occurrence.multi_day?(updated),
        "lifecycle" => Map.get(updated, :lifecycle) || ""
      }
    })
  rescue
    _ -> :ok
  end

  defp track_day_move(_, _), do: :ok

  # ── handed to Mimi (Sep 17 2026) ───────────────────────────────────────────
  #
  # "NOTHING HERE SENDS BY ITSELF" (the moduledoc) stays the DEFAULT. A host
  # who hands the `announce` family to Mimi ("let Mimi handle it all", or its
  # own switch) has authored the telling too, and then the notice goes out by
  # itself — but not on the edit. The watermark's whole virtue is that three
  # nudges to the time in an afternoon are ONE message, so it waits for the
  # edits to settle: each material change pushes the send back to
  # `@auto_delay_s` after the latest one (`Workers.AnnounceAuto`).

  @auto_delay_s 10 * 60
  @last_change_key "announce_last_change"

  @doc "Minutes a handed-over notice waits after the last edit."
  def auto_delay_minutes, do: div(@auto_delay_s, 60)

  @doc false
  def auto_delay_s, do: @auto_delay_s

  @doc "Is the change notice handed to Mimi on this event?"
  def auto?(build) do
    Autogenesis.Manager.acts?(Autogenesis.Manager.settings_for(build), "announce")
  rescue
    _ -> false
  end

  @doc "When the last material change was recorded (the send waits for quiet)."
  def last_change_at(build_id) do
    case Sandbox.Store.get_raw(build_id, @last_change_key, nil) do
      %{"at" => at} when is_binary(at) ->
        case DateTime.from_iso8601(at) do
          {:ok, t, _} -> t
          _ -> nil
        end

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  defp maybe_schedule_auto(build) do
    if auto?(build) and not is_nil(Map.get(build, :announced)) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      Sandbox.Store.put_quiet(build.id, @last_change_key, %{"at" => DateTime.to_iso8601(now)})
      Autogenesis.Workers.AnnounceAuto.schedule(build.id, @auto_delay_s)
    end

    :ok
  rescue
    e -> Logger.warning("Announce: scheduling the auto notice failed: #{Exception.message(e)}")
  end

  @doc """
  Mark the audience as told: the watermark becomes what is true now. Called
  after anything that actually reaches them (the confirm on save, the desk
  row, a cancellation), never on a bare edit.
  """
  def mark_told(%{} = build) do
    # UX-AUDIT-6 M6: telling the audience tells them the schedule as it stands.
    Autogenesis.ScheduleNotice.mark_told(build)

    build
    |> Build.announce_changeset(%{announced: stamp(snapshot(build), build)})
    |> Repo.update()
  rescue
    e ->
      Logger.warning("Announce.mark_told failed for build #{Map.get(build, :id)}: #{Exception.message(e)}")
      {:ok, build}
  end

  @doc """
  The words a host confirms a change notice with, over the draft itself.

  ONE COPY, THREE READERS: the desk row the `announce` watcher raises, the
  follow-on offered the moment a date moves (`Manager.follow_on/2`), and any
  door added later. A host must see exactly what is about to go out in their
  name before it does, and two doors describing the same send differently is
  the drift this table exists to stop.
  """
  def confirm(draft) when is_binary(draft), do: %{"title" => "Blast everyone?", "body" => draft, "ok" => "Send it"}
  def confirm(_), do: nil

  # ── the pending notice ─────────────────────────────────────────────────────

  @doc """
  What the audience has not been told, or nil. PURE — no database — so the
  diff, the words and the concern id can all be tested without one.

      %{id: "announce:9f2c…", changes: ["date", "venue"], was: %{…},
        now: %{…}, draft: "Change of plan for Supper Club: …"}

  A cancelled event has one thing to say and it is not this one.
  """
  def diff(build) do
    now = snapshot(build)

    with nil <- cancelled_guard(build),
         %{"snapshot" => %{} = was} <- Map.get(build, :announced),
         changed when changed != [] <- changed_keys(was, now) do
      %{
        id: "announce:" <> fingerprint(was, now),
        changes: changed,
        was: was,
        now: now,
        draft: draft(build, was, changed)
      }
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp cancelled_guard(build), do: if(cancelled?(build), do: :cancelled, else: nil)

  @doc "Is the event called off?"
  def cancelled?(build), do: not is_nil(Map.get(build, :cancelled_at))

  # A change to the address alone, with the venue name unchanged, is a
  # correction to the same place ("Flat 2" added) rather than a move. It still
  # bumps the .ics revision — the calendar entry is wrong — but it does not
  # earn fourteen push notifications.
  @doc false
  # Public so a test can pin the closed list without standing up a build. The
  # icon_markup/esc precedent: a rule worth a guard is worth reaching.
  def changed_keys(was, now) do
    ~w(param next_date ends_on start_time end_time venue channel join_url)
    |> Enum.filter(&(Map.get(was, &1) != Map.get(now, &1)))
    |> Enum.map(&label_for/1)
    |> Enum.uniq()
  end

  defp label_for("param"), do: "date"
  defp label_for("ends_on"), do: "ending"
  defp label_for("next_date"), do: "date"
  defp label_for("start_time"), do: "time"
  defp label_for("end_time"), do: "time"
  defp label_for("venue"), do: "venue"
  # Both say the same thing to a guest — where to be — so a host who moves an
  # event from a room to a link gets one "the venue changed", not two notices.
  defp label_for("channel"), do: "venue"
  defp label_for("join_url"), do: "joining link"
  defp label_for(other), do: other

  defp fingerprint(was, now) do
    :crypto.hash(:sha256, inspect(was) <> "|" <> inspect(now))
    |> Base.encode16(case: :lower)
    |> String.slice(0, 12)
  end

  @doc """
  The words. Deterministic and platform-owned — a guest only ever gets
  host-approved words, and here the host approves them by tapping Send, having
  read them, with the field open to edit. No model drafts this one: the whole
  value of the notice is that it states a fact the host already committed to.
  """
  #
  # IN THE HOST'S WORDS since Sep 17 2026 ("announce.change" in
  # `Autogenesis.Words`): the phrasing is theirs to change, the facts – what
  # changed, the new address – are the slots.
  #
  # UX-AUDIT-4 H2 (owner, Sep 19 2026): NO CALENDAR SENTENCE, NO ADDRESS. The
  # same words go out as a push, an in-app row, an email and a chat line, and
  # "If it's in your calendar, this updates it: https://…" was a raw web
  # address on a lock screen that nobody tapped. "No need to do anything" was
  # false for anyone holding the old day in their calendar. The calendar is
  # now updated where calendars live: the notice's EMAIL carries the updated
  # entry as an attachment, per recipient (`with_notice_calendar/3`), and the
  # sentence says nothing about it.
  def draft(build, was, changes) do
    if first_day?(build, was), do: day_draft(build), else: change_draft(build, was, changes)
  end

  defp change_draft(build, was, changes) do
    title = Map.get(build, :title) || "the event"

    body =
      changes
      |> Enum.sort_by(&Enum.find_index(~w(date ending time venue), fn k -> k == &1 end) || 99)
      # MULTIDAY-PLAN §6: a moved first day carries the last day with it, and
      # the date clause already says the whole new range – a second "now runs
      # until" would repeat its end.
      |> Enum.reject(&(&1 == "ending" and "date" in changes and Occurrence.multi_day?(build)))
      |> Enum.map(&phrase(&1, build))
      |> Enum.filter(&is_binary/1)
      |> one_clause_for_day_and_time(build, changes)

    Autogenesis.Words.text(build, "announce.change", %{
      "title" => title,
      "changes" => if(body == [], do: "the details have changed", else: Enum.join(body, ", ")),
      "address" => Autogenesis.Words.sentence(was["venue"] && "venue" in changes && address_line(build)),
      "still_stands" => still_stands(build, was)
    })
  end

  # UX-AUDIT-5 M2: a yes to Friday is not a yes to Saturday. When the DAY
  # moved, the notice asks – "Still coming on Sat, Oct 12?", in the host's
  # words (`DayMove.question/1`) – and the email carries the three answer
  # buttons (`send_notice/3`). A new clock or place on the same day keeps the
  # old sentence: the answer does still stand.
  defp still_stands(build, was) do
    with true <- DayMove.moved_from?(build, was),
         q when is_binary(q) and q != "" <- DayMove.question(build) do
      q
    else
      _ -> "Everything else is the same, and your answer still stands."
    end
  end

  @doc "Does the pending notice move the day? (It then asks, and carries the answer buttons.)"
  def moves_day?(build) do
    case diff(build) do
      %{was: was} -> DayMove.moved_from?(build, was) or first_day?(build, was)
      _ -> false
    end
  end

  # ── the day arrives (ROUND-DAY-PLAN §2) ────────────────────────────────────

  @doc """
  Is the pending notice the DAY ARRIVING rather than moving – what the
  audience was told had no day (a date to be announced, a round whose day was
  still open) and the event now has one? Then it is an announcement ("Karaoke
  is on Wed, Sep 30"), and "change of plan" would be false: nobody was holding
  a different day. Pure.
  """
  def first_day?(build, %{} = was) do
    DayMove.day_key(DayMove.as_told(build, was)) == nil and DayMove.day_key(build) != nil
  rescue
    _ -> false
  end

  def first_day?(_, _), do: false

  @doc "first_day?/2 against the pending notice, for callers holding only the build."
  def first_day?(build) do
    case diff(build) do
      %{was: was} -> first_day?(build, was)
      _ -> false
    end
  end

  defp day_draft(build) do
    Autogenesis.Words.text(build, "announce.day", %{
      "title" => Map.get(build, :title) || "The event",
      # WALK-LOG Journey 30: the group picked the place too, and the notice
      # said only the day – the place rides with it when there is one.
      "day" => [day_with_time(build), ShareCopy.place_phrase(Map.get(build, :location))] |> Enum.filter(&(is_binary(&1) and &1 != "")) |> Enum.join(" "),
      # The people who said yes before there was a day are asked if they still
      # can (DayMove stamps them when the day arrives); everybody else is told
      # how to answer. A new round's day is NEWS to its regulars (walk,
      # Journey 16): a standing yes is never asked again (`before_move?/2`),
      # so the question only goes when somebody's one-off yes predates the
      # day, and the regulars hear "see you there".
      "still_coming" =>
        case DayMove.moved_at(build) && DayMove.unconfirmed_count(Map.get(build, :id)) > 0 && DayMove.question(build) do
          q when is_binary(q) and q != "" -> q
          _ -> regulars_line(build)
        end
    })
  end

  defp regulars_line(build) do
    if Occurrence.floating?(build) and DayMove.standing_count(Map.get(build, :id)) > 0,
      do: "If you said yes to every one, you're on the list – see you there. Everyone else, let us know if you're coming.",
      else: "Let us know if you're coming."
  end

  defp day_with_time(build) do
    day = DayMove.day_words(build) || "the day"

    case ShareCopy.zoned_time(build, Occurrence.next(build)) do
      nil -> day
      t -> "#{day} at #{t}"
    end
  end

  # ── one round off (ROUND-DAY-PLAN §1) ──────────────────────────────────────

  @doc """
  The words when ONE round of a series is off. `note` is the host's own,
  verbatim and optional – the same rule as a whole call-off: Mimi never
  invents a reason. `next` is the next round's day as the platform projects it
  once this one is gone, or that the next day will be announced.
  """
  def round_off_draft(build, %Date{} = day, note \\ nil) do
    after_off = Occurrence.next(build, Date.add(day, 1))

    # F69 (Journey 61): calling off a LATER meeting leaves the one before it
    # standing. The club called off Nov 30 while Nov 7 was still on, and the
    # notice said "The next one is Thu, Dec 31" – the meeting after the
    # cancelled one, read as the next meeting. Name the one still on first.
    still_on =
      case Occurrence.next(build, Occurrence.event_today(build)) do
        %Date{} = d -> if Date.compare(d, day) == :lt, do: d
        _ -> nil
      end

    next =
      case {still_on, after_off} do
        {%Date{} = s, %Date{} = a} -> "The next one is still #{long_date(s)}; after that, #{long_date(a)}."
        {%Date{} = s, _} -> "The next one is still #{long_date(s)}."
        {nil, %Date{} = d} -> "The next one is #{long_date(d)}."
        _ -> if Occurrence.floating?(build), do: "The next day will be announced.", else: nil
      end

    Autogenesis.Words.text(build, "announce.round_off", %{
      "title" => Map.get(build, :title) || "The event",
      "day" => long_date(day),
      "note" => sentence(note),
      "next" => next
    })
  end

  @doc "Tell everyone one round is off (the RoundOff write has already happened)."
  def send_round_off(build, %Date{} = day, text) do
    send_notice(build, text,
      subject:
        Autogenesis.Words.text(build, "announce.round_off.subject", %{
          "title" => Map.get(build, :title) || "Your event",
          "day" => long_date(day)
        }),
      kind: "round_off"
    )
  end

  @doc "The words for the pending notice on this build (nil when none)."
  def draft(build) do
    case diff(build) do
      %{draft: d} -> d
      _ -> nil
    end
  end

  defp phrase("date", build) do
    case Map.get(build, :lifecycle) do
      "recurring" ->
        cond do
          is_binary(Map.get(build, :next_date)) and Map.get(build, :next_date) != "" ->
            case Date.from_iso8601(Map.get(build, :next_date)) do
              {:ok, d} -> "the next one is #{long_date(d)}"
              _ -> "the next one has moved"
            end

          true ->
            case ShareCopy.cadence_phrase(Map.get(build, :lifecycle_param)) do
              nil -> "the rhythm has changed"
              p -> "it's now #{p}"
            end
        end

      _ ->
        case Date.from_iso8601(String.slice(to_string(Map.get(build, :lifecycle_param)), 0, 10)) do
          # MULTIDAY-PLAN §6: a several-day event moved says its new range.
          {:ok, d} -> "it's now #{Occurrence.range_words(build) || long_date(d)}"
          _ -> "the date has moved"
        end
    end
  end

  # SERIES-END §3. The snapshot has carried "ends_on" since that pass and
  # `changed_keys/2` did not list it, so setting a last day bumped the .ics
  # SEQUENCE and stamped the watermark while drafting nobody a sentence — the
  # comment beside the snapshot key claimed the opposite. A series that now
  # stops in October changes what somebody said yes to.
  #
  # MULTIDAY-PLAN §6: on a DATED event the same column is its last day, and a
  # moved last day is material in its own words – the weekend that now runs
  # until Monday, and the weekend that is now one day.
  defp phrase("ending", %{lifecycle: "dated"} = build) do
    case Occurrence.last_day(build) do
      %Date{} = last ->
        "it now runs until #{ShareCopy.day_phrase(last)}"

      _ ->
        case Occurrence.next(build) do
          %Date{} = d -> "it's now just the one day, #{long_date(d)}"
          _ -> "it's now just the one day"
        end
    end
  end

  defp phrase("ending", build) do
    case Occurrence.ends_on(build) do
      # The LAST MEETING, not the day the host typed: a weekly ending on a
      # Monday has no meeting left from the Friday before, and the date a
      # guest can act on is the one they would turn up to.
      %Date{} = d -> "the last one is on #{long_date(Occurrence.last_occurrence(build) || d)}"
      _ -> "it's carrying on with no last date"
    end
  end

  defp phrase("time", build) do
    # UX-AUDIT-2 M2: with the zone, on an online event.
    case ShareCopy.zoned_time(build, Occurrence.next(build)) do
      nil -> "there's no set time any more"
      # A start AND an end is a span – "it now starts at 7–10:30 PM" read
      # wrong (WALK-LOG Journey 39, Found broken 5).
      t -> if String.contains?(t, "–"), do: "it's now #{t}", else: "it now starts at #{t}"
    end
  end

  defp phrase("venue", build) do
    case Map.get(build, :location) do
      %{} = loc ->
        case loc["name"] || loc[:name] do
          name when is_binary(name) and name != "" -> "it's now at #{name}"
          _ -> "the place has changed"
        end

      _ ->
        "the place has changed"
    end
  end

  # THE LINK ITSELF IS NEVER IN THE MESSAGE, for the same reason the street is
  # not: a blast has no viewer, and the join link carries a floor the address
  # does not even have — never shown to somebody who has not answered. The
  # notice says the link moved and sends them to the page, which is the one
  # surface that can decide per person.
  #
  # A CLAUSE HAS TO EXIST HERE FOR EVERY LABEL `changed_keys/2` CAN PRODUCE.
  # Without one the change is detected, the watermark moves, the notice fires
  # and the body is empty — "Supper Club has changed." and nothing else, on
  # precisely the change a guest most needs the detail of.
  defp phrase("joining link", _build), do: "the joining link has changed – it's on the event page"

  defp phrase(_, _), do: nil

  # A new day and a new time are one fact (walk, Journey 14): "it's now Sun,
  # Nov 22, it now starts at 3 PM" read as two notices glued together. Said
  # once – "it's now Sun, Nov 22 at 3 PM" – on a one-day event.
  defp one_clause_for_day_and_time(clauses, build, changes) do
    day = phrase("date", build)
    time = ShareCopy.zoned_time(build, Occurrence.next(build))

    with true <- "date" in changes and "time" in changes,
         false <- Occurrence.multi_day?(build) or Map.get(build, :lifecycle) == "recurring",
         "it's now " <> _ <- day,
         t when is_binary(t) <- time do
      clauses
      |> Enum.reject(&(&1 in ["it now starts at #{t}", "it's now #{t}"]))
      |> Enum.map(&if(&1 == day, do: "#{day} at #{t}", else: &1))
    else
      _ -> clauses
    end
  end

  # The street is never pasted into a message: the audience of a blast is not
  # the audience of the address (`guest_privacy` decides that per viewer, and
  # a message has no viewer). The page is the one place that gate holds.
  defp address_line(build) do
    case Map.get(build, :location) do
      %{} = loc ->
        addr = loc["address"] || loc[:address]
        if is_binary(addr) and addr != "", do: "The address is on the event page.", else: nil

      _ ->
        nil
    end
  end

  @dow ~w(Mon Tue Wed Thu Fri Sat Sun)
  @mon ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  @doc """
  "Sat, Sep 12" – the platform's short date.

  Public because the room says dates too, and two renderings of a date is how
  one surface starts calling it Sep 12 while another calls it 12/9. The binary
  clause takes an ISO date and hands back the string unchanged if it is not
  one, so a caller can pass what it has.
  """
  def long_date(%Date{} = d),
    do: "#{Enum.at(@dow, Date.day_of_week(d) - 1)}, #{Enum.at(@mon, d.month - 1)} #{d.day}"

  def long_date(iso) when is_binary(iso) do
    case Date.from_iso8601(String.slice(iso, 0, 10)) do
      {:ok, d} -> long_date(d)
      _ -> iso
    end
  end

  def long_date(other), do: to_string(other)

  # ── the audience ───────────────────────────────────────────────────────────

  @doc """
  Everything the confirm needs: the diff, plus how many people it would reach.
  nil when there is nothing to tell. Host-gated by its callers — the pending
  notice is host business.
  """
  def pending(build) do
    case diff(build) do
      nil ->
        nil

      d ->
        counts = Rsvps.counts(Map.get(build, :id))
        everyone = audience_size(build)
        holding = holding_size(build, everyone)

        # The notice still goes to everyone (see `audience_size/1`); the
        # number is only who is HOLDING the old details – everyone, less
        # whoever joined after the change. How those split between going and
        # maybe is only known for everyone, so a smaller number says itself.
        d
        # A round's day arriving is news, not a change (walk, Journey 16): the
        # confirm said "3 people still have the old details" of a day nobody
        # had been told.
        |> Map.put(:first_day, first_day?(build, d.was))
        |> Map.put(:audience, "everyone")
        |> Map.put(:count, holding)
        |> Map.put(:everyone, everyone)
        |> Map.put(:going, Map.get(counts, :going, 0))
        |> Map.put(:maybe, Map.get(counts, :maybe, 0))
        |> Map.put(:line, if(holding == everyone, do: audience_line(everyone, counts), else: audience_line(holding, %{})))
    end
  rescue
    _ -> nil
  end

  @doc """
  The change notice's key in Mimi's queue (`Autogenesis.Intents`): one per
  NET change, from the words it would send – three edits to the time in an
  afternoon are one notice, and the key follows what it will say. Lets the
  host stop or rewrite the notice from Coming up before it goes.
  """
  def intent_key(%{draft: d}) when is_binary(d),
    do: "announce:" <> (:crypto.hash(:sha256, d) |> Base.encode16(case: :lower) |> binary_part(0, 16))

  def intent_key(_), do: nil

  @doc """
  How many people other than the host are on this event. The notice goes to
  EVERYONE invited, not only the yeses: somebody who said no because of a
  clash is exactly the person a moved date might free up, and somebody who
  never answered still has the old day in their head.
  """
  def audience_size(build) do
    id = Map.get(build, :id)
    accounts = Sandbox.audience_user_ids(id) |> length()
    participants = Participants.list_joined(id) |> length()
    max(accounts + participants - 1, 0)
  rescue
    _ -> 0
  end

  @doc """
  How many of `audience_size/1` were on the event before the change the
  audience has not been told about – the rest joined after it and only ever
  saw the new details. `everyone` when the watermark has no `changed_at` (one
  stamped before it existed).
  """
  def holding_size(build, everyone \\ nil) do
    everyone = everyone || audience_size(build)

    with %{"changed_at" => iso} <- Map.get(build, :announced),
         {:ok, since, _} <- DateTime.from_iso8601(iso) do
      id = Map.get(build, :id)
      owner = Map.get(build, :owner_id)

      accounts =
        Repo.aggregate(
          from(c in Autogenesis.Sandbox.Collaborator,
            where: c.build_id == ^id and c.user_id != ^owner and c.inserted_at > ^DateTime.to_naive(since)
          ),
          :count
        )

      participants =
        Participants.list_joined(id)
        |> Enum.count(fn p -> match?(%DateTime{}, p.inserted_at) and DateTime.compare(p.inserted_at, since) == :gt end)

      max(everyone - accounts - participants, 0)
    else
      _ -> everyone
    end
  rescue
    _ -> everyone || 0
  end

  defp told_anyone?(build), do: audience_size(build) > 0 or Rsvps.counts(Map.get(build, :id)).responded > 0

  defp audience_line(0, _counts), do: "Nobody is on this event yet"

  defp audience_line(n, %{going: going, maybe: maybe}) when going + maybe > 0 do
    "#{n} #{people(n)} – including #{going} going#{if maybe > 0, do: " and #{maybe} maybe", else: ""}"
  end

  defp audience_line(n, _), do: "#{n} #{people(n)}"

  defp people(1), do: "person"
  defp people(_), do: "people"

  # ── called off ─────────────────────────────────────────────────────────────

  @doc """
  The words for a cancellation. The reason is the host's own, verbatim and
  optional; Mimi never invents one, because "something came up" in a host's
  name when they did not say it is the platform speaking for them.
  """
  # In the host's words since Sep 17 2026 ("announce.cancel"); their reason, if
  # they gave one, is a slot and stays verbatim.
  def cancel_draft(build, reason \\ nil) do
    Autogenesis.Words.text(build, "announce.cancel", %{
      "title" => Map.get(build, :title) || "The event",
      "reason" => sentence(reason),
      "was_when" =>
        case when_phrase(build) do
          nil -> nil
          w -> "It was going to be #{w}."
        end
      # UX-AUDIT-4 H2: no calendar line – the email carries the cancelled
      # entry (METHOD:CANCEL) as an attachment instead.
    })
  end

  # The host's own words, left as they wrote them apart from the full stop
  # they will not have typed. Mimi does not tidy a host's sentence for them.
  defp sentence(reason) when is_binary(reason) do
    case String.trim(reason) do
      "" -> nil
      r -> if String.last(r) in [".", "!", "?", "…"], do: r, else: r <> "."
    end
  end

  defp sentence(_), do: nil

  # "Sun, Sep 20 at 7 PM" / "every Thursday" — enough for someone to know
  # which event this is about, and nothing that belongs behind a privacy gate.
  defp when_phrase(build) do
    # MULTIDAY-PLAN §6: a several-day event is named by its range, clocks on
    # the days they belong to ("Fri, Oct 3, 4 PM – Sun, Oct 5, 11 AM").
    if Occurrence.multi_day?(build) do
      case ShareCopy.when_phrase(build) do
        "" -> nil
        w -> w
      end
    else
      one_day_when(build)
    end
  end

  defp one_day_when(build) do
    day =
      case Map.get(build, :lifecycle) do
        "recurring" ->
          ShareCopy.cadence_phrase(Map.get(build, :lifecycle_param))

        _ ->
          case Date.from_iso8601(String.slice(to_string(Map.get(build, :lifecycle_param)), 0, 10)) do
            {:ok, d} -> long_date(d)
            _ -> nil
          end
      end

    time = ShareCopy.zoned_time(build, Occurrence.next(build))

    case {day, time} do
      {nil, nil} -> nil
      {nil, t} -> t
      {d, nil} -> d
      {d, t} -> "#{d} at #{t}"
    end
  end

  # ── sending ────────────────────────────────────────────────────────────────

  @doc """
  Tell everyone. `message` is the host's own words when they edited the draft;
  nil takes the drafted line. Marks the audience told, so the desk row and a
  second door cannot both send the same notice.

  Runs in owner context through the ordinary `notify_all` path — the same
  caps, opt-outs, participant emails and unsubscribe the Blast rides — because
  the roster is server-owned and broadcasting to it is a platform capability,
  never a generated action.
  """
  def send_notice(build, message \\ nil, opts \\ []) do
    text =
      case message do
        m when is_binary(m) -> String.trim(m)
        _ -> draft(build)
      end

    cond do
      is_nil(text) or text == "" ->
        {:error, :nothing_to_tell}

      audience_size(build) == 0 ->
        # Nobody to tell, but the host has now decided the change stands, so
        # the notice should not sit on the desk waiting for an audience.
        mark_told(build)
        {:ok, "Nobody is on this event yet – nothing to send"}

      true ->
        # UX-AUDIT-4 L3: the three subjects are in the host's words too.
        kind = Keyword.get(opts, :kind, "announce")

        subject =
          Keyword.get(opts, :subject) ||
            if(kind == "announce" and first_day?(build),
              do:
                Autogenesis.Words.text(build, "announce.day.subject", %{
                  "title" => Map.get(build, :title) || "Your event",
                  "day" => DayMove.day_words(build) || "the day"
                }),
              else: notice_subject(build, "announce.change.subject")
            )

        # UX-AUDIT-5 M2: read BEFORE mark_told, which settles the watermark.
        moved? = kind == "announce" and moves_day?(build)
        auto? = Keyword.get(opts, :auto, false)
        blast(build, text, subject, kind, auto?, moved?)

        # On the desk's Done with every other message the host sent: the
        # change-of-plan Blast was the one send missing there (WALK-LOG
        # Journey 39, Found broken 9). Mimi's own notices log themselves.
        unless auto? do
          Autogenesis.AutomationLog.record("broadcast", %{
            build_id: build.id,
            user_id: Keyword.get(opts, :by) || Map.get(build, :owner_id),
            detail: %{
              "message" => String.slice(text, 0, 500),
              "scope" => "everyone",
              "recipients" => audience_size(build),
              "channels" => ["in_app", "email", "push"],
              "written_by" => "host"
            }
          })
        end

        mark_told(build)
        {:ok, "Told everyone: “#{String.slice(text, 0, 80)}”"}
    end
  rescue
    e ->
      Logger.warning("Announce.send_notice failed for build #{Map.get(build, :id)}: #{Exception.message(e)}")
      {:error, :failed}
  end

  @doc "Tell everyone it's off (called by the cancel path, after the write)."
  def send_cancelled(build, reason \\ nil) do
    result =
      send_notice(build, cancel_draft(build, reason),
        subject: notice_subject(build, "announce.cancel.subject"),
        kind: "cancel"
      )

    # WHETHER IT REACHED THEM, kept beside the build: the called-off desk row
    # used to say "Everyone on it was told" whether the notice went or not
    # (PRODUCT-FLOW "Claims that can be false"). Every door that calls an
    # event off comes through here, so this is the one place to write it.
    record_cancel_told(build, match?({:ok, _}, result))

    # UX-AUDIT-6 M3: and the people who paid hear one more line – their money.
    Autogenesis.PaidBack.tell_called_off(build)
    result
  end

  @doc """
  UX-AUDIT-6 M3: one more line of a call-off, to some of the people on it –
  the ones who paid hear about their money. Critical like the notice it
  belongs to (a guest who muted the chatter still hears the event is off, and
  what happens to what they paid), which is why it is sent from here: this
  module is the one place a send may cut through an opt-out.
  """
  def tell_part_of_cancel(build, keys, text) when is_list(keys) and keys != [] and is_binary(text) do
    Autogenesis.ActionExecutor.execute(
      %{
        "type" => "notify_all",
        "written_by" => "mimi",
        "message" => text,
        "audience" => "everyone",
        "only_keys" => keys,
        "critical" => true
      },
      %{},
      %{
        "caller_id" => Map.get(build, :owner_id),
        "build_id" => Map.get(build, :id),
        "is_owner" => true,
        "automation" => true,
        "suppress_triggers" => true,
        "source" => "announce"
      }
    )

    :ok
  rescue
    _ -> :ok
  end

  def tell_part_of_cancel(_, _, _), do: :ok

  @doc """
  Did the notice for the current call-off go out? true | false | `:sending`
  (it is going out now) | nil (unknown).
  """
  def cancel_told(build_id) when is_integer(build_id) do
    case Autogenesis.Sandbox.Store.get_raw(build_id, "cancel_told", nil) do
      %{"told" => told} when is_boolean(told) -> told
      %{"sending" => true} -> :sending
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def cancel_told(_), do: nil

  @doc """
  SEND A CALL-OFF'S NEWS WITHOUT HOLDING THE HOST (UX-AUDIT-11 L1). The notice
  is an email and a push per person, sent one after another, and the host's
  tap used to wait for every one of them. Now the tap records that the news
  is on its way (the desk says so) and returns; the sending runs here.

  `send` is `send_cancelled/2` or `send_restored/1` bound to the build. Both
  go through ONE lock per event, so an event put back on seconds after it
  was called off cannot have the "back on" reach people before the "off".
  """
  def send_in_background(build, kind, send) when kind in [:cancel, :restore] and is_function(send, 0) do
    if kind == :cancel, do: note_cancel_sending(build)

    Task.start(fn ->
      :global.trans({{__MODULE__, :notice}, Map.get(build, :id)}, send, [node()], :infinity)
    end)

    :ok
  end

  defp note_cancel_sending(build) do
    case Map.get(build, :id) do
      id when is_integer(id) -> Autogenesis.Sandbox.Store.put_quiet(id, "cancel_told", %{"sending" => true})
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  defp record_cancel_told(build, told?) do
    case Map.get(build, :id) do
      id when is_integer(id) -> Autogenesis.Sandbox.Store.put_quiet(id, "cancel_told", %{"told" => told?})
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  @doc "Tell everyone it's back on."
  def send_restored(build) do
    send_notice(build, restore_draft(build),
      subject: notice_subject(build, "announce.restore.subject"),
      kind: "restore"
    )
  end

  # A notice's email subject, in the host's words (`Autogenesis.Words`) with
  # the event's name as its one slot.
  defp notice_subject(build, id),
    do: Autogenesis.Words.text(build, id, %{"title" => Map.get(build, :title) || "Your event"})

  # `auto?`: Mimi sent it by herself (the `announce` family), which the log
  # says so "What Mimi did" can list it.
  defp blast(build, text, subject, kind, auto?, moved?) do
    with_notice_calendar(build, kind, fn ->
      Autogenesis.ActionExecutor.execute(
        # `critical` reaches guests who muted this event's ordinary emails. It is
        # set here and nowhere else: a change of plan, a cancellation and a
        # restoration are the only three things an unsubscribe must not be able
        # to hide. A roundup, a chase or a blast stays opt-outable.
        %{
          "type" => "notify_all",
          # IN THE HOST'S NAME WHEN THE HOST SENT IT (owner, Oct 2 2026; walk
          # Journey 14). "Blast everyone? … It goes out in your name" went out
          # as "Mimi, for Jess:" with "Hi, I'm Mimi 👋" on top. The host read
          # the words, could edit them, and tapped Send: they are the host's.
          # Only a notice Mimi sends by herself (`auto`) is signed by Mimi.
          "written_by" => if(auto?, do: "mimi", else: "host"),
          "message" => text,
          "audience" => "everyone",
          "subject" => subject,
          "critical" => true,
          # The host made the change: they are not asked "Still coming?"
          # about their own event (time-travel test, Sep 30 2026).
          "exclude_caller" => true,
          # UX-AUDIT-5 M2: the day moved, so the notice asks "Still coming?"
          # and its email carries Going / Maybe / Can't, the invitation's own
          # buttons. Platform-only (notify_all is never generatable).
          "answer_buttons" => moved?
        },
        %{},
        %{
          "caller_id" => Map.get(build, :owner_id),
          "build_id" => Map.get(build, :id),
          "is_owner" => true,
          "automation" => true,
          "suppress_triggers" => true,
          "source" => "announce"
        }
      )
    end)

    # ALERTS-PLAN §2: the room gets the same sentence, because a notice is
    # "what happened to US" and the chat is where a guest who joins next week
    # can still read it. The WORDS come from here rather than from
    # `Autogenesis.Room` — this module owns the phrasing of a change, and a
    # second rendering of it there would be the duplicate derivation the room
    # refuses everywhere else.
    Autogenesis.Room.say(build, "announce", %{summary: text, marker: room_marker(build, text, kind)})

    Autogenesis.AutomationLog.record("announce", %{
      build_id: Map.get(build, :id),
      user_id: Map.get(build, :owner_id),
      detail: %{"kind" => kind, "summary" => "Told everyone: #{String.slice(text, 0, 120)}", "auto" => auto?}
    })

    Autogenesis.Funnel.track("blast_sent", %{
      user_id: Map.get(build, :owner_id),
      build_id: Map.get(build, :id),
      props: %{"audience" => "everyone", "channels" => "in_app,push,email", "announce" => kind, "lifecycle" => Map.get(build, :lifecycle) || ""}
    })

    # UX-AUDIT-5 M2: the notice that asks again, with how many it asks.
    if moved? do
      Autogenesis.Funnel.track("day_move_told", %{
        user_id: Map.get(build, :owner_id),
        build_id: Map.get(build, :id),
        props: %{"unconfirmed" => DayMove.unconfirmed_count(Map.get(build, :id)), "auto" => auto?}
      })
    end

    :ok
  rescue
    e ->
      Logger.warning("Announce: blast failed for build #{Map.get(build, :id)}: #{Exception.message(e)}")
      :error
  end

  # WHAT THE ROOM HAS ALREADY SAID. A called-off event is called off once, so
  # that marker carries nothing else; a change and a restoration are keyed on
  # the SEQUENCE plus the words, so re-sending a notice the host edited is a
  # new fact and re-sending the identical one is not.
  defp room_marker(_build, _text, "cancel"), do: "announce:cancelled"

  defp room_marker(build, text, kind) do
    "announce:#{kind}:#{Map.get(build, :revision) || 0}:#{:erlang.phash2(text)}"
  end

  @doc "The words when a called-off event is back on."
  # In the host's words since Sep 17 2026 ("announce.restore").
  def restore_draft(build) do
    Autogenesis.Words.text(build, "announce.restore", %{
      "title" => Map.get(build, :title) || "The event",
      "when" =>
        case when_phrase(build) do
          nil -> nil
          w -> "It's #{w}."
        end
      # UX-AUDIT-4 H2: no calendar line – the email carries the restored
      # entry as an attachment instead.
    })
  end

  # ── the calendar, by email (UX-AUDIT-4 H2) ─────────────────────────────────
  #
  # Owner, Sep 19 2026: "emails are a much natural place for calendar update
  # inclusions." Every invitation and confirmation already mailed the event as
  # an entry, and most guests tapped Add – so the change, call-off and back-on
  # EMAILS now carry the updated entry: the same UID, the SEQUENCE the move
  # raised (`revision`), `METHOD:CANCEL` + `STATUS:CANCELLED` on a call-off.
  # A mail client offers a one-tap update on an entry it already holds.
  #
  # PER RECIPIENT, the way the invitation's is: their own ATTENDEE line with
  # PARTSTAT from their answer, the street only when the address gate admits
  # THEM, the joining link only when `Channel.link_for/2` does. A blast has no
  # viewer, so the one sentence is the same for everyone; the file is not.
  #
  # WHY A SCOPE AND NOT AN ARGUMENT. The notice leaves through `notify_all`,
  # whose two email fan-outs (accounts via `Notifications`, guests via the
  # executor's participant path) both end in `UserNotifier`, synchronously, in
  # this process – the same process-local pattern the executor uses for its
  # surface and clock. The scope is set only around the notice's own
  # `execute/3` and restored after it, so no other email can pick it up.
  # (The explicit seam would be a `calendar` key on the notify_all action
  # threaded through the executor; that file is not this module's.)

  @notice_calendar_key {__MODULE__, :notice_calendar}

  @doc false
  # Which calendar update a notice kind carries: change | cancel | back_on.
  def calendar_kind("announce"), do: "change"
  def calendar_kind("cancel"), do: "cancel"
  def calendar_kind("restore"), do: "back_on"
  # One round off: the series' entry, now without that day (EXDATE).
  def calendar_kind("round_off"), do: "change"
  def calendar_kind(_), do: nil

  @doc """
  Run `fun` with this notice's calendar in scope, so each email it sends can
  attach the recipient's own updated entry (`notice_ics/2`).
  """
  def with_notice_calendar(build, kind, fun) when is_function(fun, 0) do
    case calendar_kind(kind) do
      nil ->
        fun.()

      k ->
        previous = Process.get(@notice_calendar_key)
        Process.put(@notice_calendar_key, {fresh(build), k})

        try do
          fun.()
        after
          if previous,
            do: Process.put(@notice_calendar_key, previous),
            else: Process.delete(@notice_calendar_key)
        end
    end
  end

  @doc """
  The updated calendar entry for ONE recipient of the notice in scope, as
  `{filename, ics}`, or nil (no notice in scope, a record rather than a plan,
  no calendar shape, a recipient the event does not know). `as` is which fan-out
  is mailing them: `:participant` (an account-less guest) or `:account`.
  Counted per attachment (`notice_calendar_attached`, by kind).
  """
  def notice_ics(email, as) when is_binary(email) and email != "" do
    case Process.get(@notice_calendar_key) do
      {%{} = build, kind} -> notice_ics(build, kind, email, as)
      _ -> nil
    end
  end

  def notice_ics(_, _), do: nil

  @doc false
  def notice_ics(build, kind, email, as) do
    with false <- Autogenesis.Attendance.retro?(build),
         {key, attendee} <- recipient(build, email, as),
         ics when is_binary(ics) <-
           Autogenesis.EventIcs.render(build,
             url: Autogenesis.Addresses.url_for(build),
             attendee: attendee,
             agenda: Autogenesis.Agenda.items(build),
             # `address_allowed?/2` answers "yes" to anything that is not a
             # loaded Build, so the street is asked only of a real row.
             full_location: match?(%Build{}, build) and Autogenesis.GuestPrivacy.address_allowed?(build, key),
             join_url: Autogenesis.Channel.link_for(build, key)
           ) do
      Autogenesis.Funnel.track("notice_calendar_attached", %{
        build_id: Map.get(build, :id),
        props: %{"kind" => kind, "subject" => to_string(as)}
      })

      {Autogenesis.EventIcs.filename(build), ics}
    else
      _ -> nil
    end
  rescue
    e ->
      Logger.warning("Announce: notice calendar failed for build #{Map.get(build, :id)}: #{Exception.message(e)}")
      nil
  end

  # {member key, ATTENDEE map} for the address the fan-out is mailing.
  defp recipient(build, email, :participant) do
    case Participants.by_email(Map.get(build, :id), email) do
      %{token: token} = p when is_binary(token) ->
        {token, %{email: email, name: p.name || "Guest", status: answer(build, token)}}

      _ ->
        nil
    end
  end

  defp recipient(build, email, :account) do
    case Autogenesis.Accounts.get_user_by_email(email) do
      %{id: uid} = user when is_integer(uid) ->
        key = to_string(uid)
        {key, %{email: email, name: Autogenesis.Accounts.User.signature_name(user), status: answer(build, key)}}

      _ ->
        nil
    end
  end

  defp recipient(_, _, _), do: nil

  defp answer(build, key) do
    case Rsvps.get(Map.get(build, :id), key) do
      %{status: st} -> st
      _ -> nil
    end
  end

  # The row as it is NOW – a call-off's revision was raised by the write that
  # preceded this send, and the entry must carry it.
  defp fresh(%{id: id} = build) when is_integer(id) do
    Sandbox.get_build(id) || build
  rescue
    _ -> build
  end

  defp fresh(build), do: build
end
