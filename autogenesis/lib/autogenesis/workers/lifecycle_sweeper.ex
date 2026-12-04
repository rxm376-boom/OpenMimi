defmodule Autogenesis.Workers.LifecycleSweeper do
  @moduledoc """
  EVENTS PIVOT (Phase 4): the deadline supplies the engagement — with nobody
  in the app. For every build the platform classified as `lifecycle: "dated"`
  (with a `lifecycle_param` date), this worker fires the platform-default
  countdown arc as member+participant notifications:

      d7    a week out      "📅 {title} is a week away"
      d1    the day before  "⏰ {title} is tomorrow"
      d0    the day itself  "🎉 {title} is today"
      wrap  the day after   the recap/settle-up nudge — the page's goodbye,
                            and the seam Phase 4's conversion loop hangs off

  MULTIDAY-PLAN §2 — AN EVENT THAT RUNS SEVERAL DAYS. The countdown (d7, d1,
  d0) counts to the FIRST day; the wrap waits for the day after the LAST
  (`Occurrence.last_day/1`), or "That's a wrap – add the photos" reached a
  weekend's guests on its Saturday morning. Between the two, each morning
  after day one gets the DAILY LINE ("Day 2 of Lake Weekend – Hike at 9 AM"),
  and only when the schedule has something on that day. A one-day event is a
  span of one: its last day is its first, and none of this changes it.

  UX-AUDIT-4 M1 — TO EACH PERSON WHERE THEY STAND (`Attendance.standing/1`).
  The lines above, the street in them, the daily line and the wrap go to the
  people coming (and checked in). The waitlist hears its place in line, the
  people waiting on the host hear that, and a maybe or nobody-answered is
  asked a week out and the day before – never with the street. The morning
  after the last day, anybody still waiting hears that no spot opened.

  WHY A PLATFORM WORKER, not generated AST: the lifecycle is a PLATFORM field
  (the page orbits it; generated logic never owns it — doctrine), and this arc
  must exist for every dated page whether or not the build model thought to
  wire subscribe_notification. A page whose AST declares richer schedules/
  triggers keeps them — this is the floor, not the ceiling.

  Delivery reuses the executor's `notify_all` (owner-context automation run):
  collaborators get in-app+push, account-less participants get their email
  path, exclude/opt-out/caps all apply. No state is written — notify_all is
  effect-only — so no StateServer round-trip is needed.

  DAY MATH is anchored to the OWNER's day (the "owner_tz" Store key persisted
  at join, same fallback chain the ScheduleRunner uses; UTC when absent), so
  "tomorrow" flips at the organizer's midnight, not the server's. Dedup
  persists per build in the Store ("lifecycle_fired"); a build whose date is
  EDITED to a new day clears fired keys ahead of the new date naturally —
  keys are stamped with the date they fired for, so a moved event counts
  down again (a moved party deserves a fresh "is tomorrow").

  RECURRING pages (time shapes) get a cadence-aware slice of the same arc,
  projected against `Autogenesis.Cadence.next_occurrence/2`:

      daily             nothing — a daily "is today" is spam by definition
      weekly/biweekly   d1 + d0 (the game-night nudge), no d7, no wrap
      monthly           d1 + d0
      yearly            d7 + d1 + d0 (an annual occasion earns the week-out)

  No wrap for recurring — the next occurrence IS the wrap. The stamped-key
  dedup works unchanged because keys carry the occurrence date they fired
  for, so every occurrence counts down afresh by construction.

  Ongoing pages have no terminus, tbd pages have no date yet, and goal pages
  wrap on their own threshold (a state the platform cannot read generically)
  — all are skipped here; goal wrap rides the AST's own triggers. A goal
  param that happens to be an ISO deadline date is still skipped: the
  deadline is page content there, not a platform arc.
  """

  use Oban.Worker, queue: :default, unique: [period: 600]

  import Ecto.Query
  require Logger

  alias Autogenesis.{ActionExecutor, Repo, Sandbox}

  # {key, days_until_event, message_fn}
  @milestones [
    {"d7", 7, &__MODULE__.msg_week/1},
    {"d1", 1, &__MODULE__.msg_tomorrow/1},
    {"d0", 0, &__MODULE__.msg_today/1},
    {"wrap", -1, &__MODULE__.msg_wrap/1}
  ]

  # WORDS-PLAN: the sentences themselves live in `Autogenesis.Words`, where a
  # host can read and change them per event. These keep their old names for
  # the pure tests and read Mimi's DEFAULT; the sweep reads each event's own
  # words through `milestone_line/2`.
  @doc false
  def msg_week(title), do: Autogenesis.Words.text(nil, "arc.d7", %{"title" => title, "how_soon" => "a week away"})
  @doc false
  def msg_tomorrow(title), do: Autogenesis.Words.text(nil, "arc.d1", %{"title" => title, "how_soon" => "tomorrow"})
  @doc false
  def msg_today(title), do: Autogenesis.Words.text(nil, "arc.d0", %{"title" => title, "how_soon" => "today"})
  @doc false
  # ARCHIVE-PLAN §3: it already said something close to the right thing, and
  # the change is what it ASKS for. "Settle up" is the host's concern wearing
  # everyone's push; the photos are the one thing only the people who were
  # there can supply, and the after page is where they go.
  # The ASK moved out of this line and into `after_suffix/2`, keyed on the
  # occasion's archetype — a study group being chased for pictures nobody
  # took is the defect. Same shape as `time_suffix/2` and `agenda_suffix/3`
  # already beside it: the milestone says what happened, the suffixes say
  # what it means for this event.
  def msg_wrap(title), do: Autogenesis.Words.text(nil, "arc.wrap", %{"title" => title})

  @doc false
  # SERIES-END §3. A recurring event has never had a wrap, deliberately: "the
  # next occurrence IS the wrap". A series that DECLARED an end is the first
  # one with a last occurrence to say goodbye to, and the count is the reason
  # anybody set an end — twelve weeks of something is a thing that happened.
  def msg_series_wrap(title, rounds, label, build \\ nil)

  def msg_series_wrap(title, rounds, label, build) when is_integer(rounds) and rounds > 1,
    do:
      Autogenesis.Words.text(build, "arc.series_wrap.rounds", %{
        "title" => title,
        "rounds" => rounds,
        "rounds_label" => String.downcase(label) <> "s"
      })

  def msg_series_wrap(title, _rounds, _label, build),
    do: Autogenesis.Words.text(build, "arc.series_wrap.last", %{"title" => title})

  # One milestone's sentence in this event's words ("d7" → "arc.d7").
  defp milestone_line(build, stamped) do
    key = stamped |> String.split(":", parts: 2) |> hd()
    # UX-AUDIT-12 M2: "is a week away" / "is in 5 days" – true for the day the
    # host put this line on (`MessageTimes`).
    how_soon = Autogenesis.MessageTimes.how_soon_for(Autogenesis.MessageTimes.get(Map.get(build, :id)), key)
    Autogenesis.Words.text(build, "arc." <> key, %{"title" => build.title || "Your event", "how_soon" => how_soon})
  end

  @doc """
  WORDS-PLAN: what the platform appends to a milestone, for the host's preview
  — the same suffixes the sweep adds, computed against the event as it is now.
  """
  # The host sees the ADMITTED reading — the street and the arrival note — as
  # the people who answered will get it (UX-AUDIT M3).
  def tail_for(build, :time), do: time_suffix(build, "d1") <> place_suffix(build, "d1", true)

  def tail_for(build, :time_agenda) do
    case arc_anchor(build, Date.utc_today()) do
      %Date{} = d -> time_suffix(build, "d0") <> agenda_suffix(build, "d0:#{d}", d) <> place_suffix(build, "d0", true)
      _ -> time_suffix(build, "d0") <> place_suffix(build, "d0", true)
    end
  end

  # The STAMPED shape the sweep passes, so the preview and its test exercise
  # the clause the real send goes through.
  def tail_for(build, :after), do: after_suffix(build, "wrap:#{Date.utc_today()}")
  def tail_for(build, :place), do: place_suffix(build, "d0", true)
  def tail_for(_build, _), do: ""

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now()
    steward_id = Autogenesis.Accounts.steward_id()

    # ANNOUNCE-PLAN §3: a called-off event drops out of all three passes. The
    # countdown is the loudest thing Mimi does, and "🎉 X is today" on the
    # morning of an event the host called off last week is the worst message
    # the platform is capable of sending.
    from(b in Sandbox.Build,
      where:
        b.lifecycle in ["dated", "recurring"] and not is_nil(b.lifecycle_param) and
          is_nil(b.cancelled_at),
      select: b
    )
    |> unhosted_out(steward_id)
    |> Repo.all()
    |> sweep_dated(now)

    # HOST-PLAN §2: the RSVP deadline is a platform milestone of its own —
    # "RSVPs close tomorrow" to the owner the day before, and the close
    # itself (rsvp_closed = true) once the owner's day passes it.
    from(b in Sandbox.Build,
      where: not is_nil(b.rsvp_deadline) and b.rsvp_closed == false and is_nil(b.cancelled_at),
      select: b
    )
    |> unhosted_out(steward_id)
    |> Repo.all()
    |> sweep_rsvp(now)

    # SKELETON §3: an UNDATED event never reached the Care sweep at all. The
    # milestone query above needs a date, and `refresh_conditions/3` — the
    # only caller of `Care.sweep/2` — sits inside `Conditions.in_window?`,
    # which is false forever without one. So a fundraiser mid-push and a date
    # poll nobody has voted on got no watcher digest, no autonomous acting,
    # nothing: the manager simply did not run for them. These two shapes have
    # watchable state without a date, so they get their own pass. No
    # conditions refresh — there is no day to forecast.
    # ARC: this used to be `archetype in ["decision", "drive"]`, on the
    # reasoning that those are the two shapes with watchable state and no
    # date. True of the CONDITION watchers, and false of the first word: a
    # tbd dinner or an ongoing page is exactly where a host most needs to
    # hear that the manager is there, and it was the one kind of event that
    # could never hear it. `EventBrief.visible_concerns/4` keeps the noise
    # out — "always_on" still suppresses everything but the hello and shape
    # proposals — so widening the query widens who gets a manager, not what
    # they get told.
    #
    # The 90-day bound is the honest one: a page nobody has touched
    # since spring does not need a daily pass, and without it this query
    # grows forever.
    #
    # IDS FIRST, not rows. This pass used to load every such event whole —
    # page tree included — and then ask each one "swept today?" on its own,
    # when the answer is yes for every event on 95 of the day's 96 runs.
    # `is_nil(lifecycle)` is spelled out because SQL's `not in` drops NULLs,
    # and an event with no lifecycle at all is exactly what this pass is for.
    from(b in Sandbox.Build,
      where:
        b.updated_at > ago(90, "day") and is_nil(b.cancelled_at) and
          (is_nil(b.lifecycle) or b.lifecycle not in ["dated", "recurring"]),
      select: b.id
    )
    |> unhosted_out(steward_id)
    |> Repo.all()
    |> sweep_undated(now)

    # LIVE-DATA-PLAN §3: a past event's alerts about the world stop, with a
    # sentence where the host's alerts are listed; move the date and they come
    # back. Its own reads stop at the executor and the live bridge.
    Autogenesis.DataWindow.sweep_rules(DateTime.to_date(now))

    # PUBLIC-MEMORIES-PLAN: the moment an event becomes a memory, its custom
    # address goes back to everybody and a public memory is news to the
    # friends of the people who hold it. Its own reads, so none of the passes
    # above changes shape for it.
    Autogenesis.PublicMemories.sweep_ended(now)

    # ASSISTANT-BLUEPRINT §4.2: any queued act whose own job was lost (a
    # deploy, a failed enqueue) runs here, at most a quarter hour late.
    Autogenesis.Workers.IntentRunner.sweep(now)

    :ok
  end

  # NOBODY HOSTS A KEPT MEMORY (Sep 2026, `Accounts.Removal`). An event the
  # steward account holds had a host who left and nobody to take it on: there
  # is no desk to brief, no countdown to send, and Care must not run verbs or
  # blasts on it. Every pass here works for a host, so all three skip it —
  # the delivery chokepoint would drop the words, but not the acting.
  @doc false
  def unhosted_out(query, nil), do: query
  def unhosted_out(query, steward_id), do: where(query, [b], b.owner_id != ^steward_id)

  # How many events are read per round trip. The rows carry the page tree, so
  # the batch bounds memory as much as it saves queries (ReminderSweeper's
  # number, for the same reason).
  @batch 100

  # THE SETTINGS ARE READ PER BATCH, NOT PER EVENT. Each of these is one small
  # Store row, and every sweep used to read each of them once per event — two
  # or three times for `lifecycle_fired` — every 15 minutes, whether or not
  # anybody was online. They are read here into plain maps and handed down,
  # rather than primed into an `Autogenesis.ReadScope`: the code below them
  # ACTS (closes RSVPs, rolls rounds over through the StateServer, lets Care
  # run manager verbs and page changes), and a scope would quietly serve every
  # other read in there from a snapshot it cannot see those writes land in.
  #
  # `lifecycle_fired` is written by nothing but this worker, so one read per
  # pass stays true for the whole pass as long as each write hands its new
  # set on — which `sweep_build/3` does.
  defp settings(ids, keys) do
    Map.new(keys, fn key -> {key, Sandbox.Store.get_raw_many(ids, key)} end)
  end

  defp setting(pre, key, build_id), do: pre |> Map.get(key, %{}) |> Map.get(build_id)

  @doc false
  def sweep_dated(builds, now) do
    builds
    |> Enum.chunk_every(@batch)
    |> Enum.each(fn batch ->
      pre =
        settings(
          Enum.map(batch, & &1.id),
          [Autogenesis.Running.arc_key(), "owner_tz", "lifecycle_fired", "care_swept", "auto_chase", Autogenesis.OpenDecisions.cache_key(),
           Autogenesis.MessageTimes.store_key()]
        )

      # RUNNING-PLAN §1: the countdown's off switch is honoured INSIDE
      # `sweep_build/3`, around the countdown's own sends. It used to filter
      # the batch here, and this pass is also the only door to the daily Care
      # sweep, auto-rollover and the host's approved auto-chase for a dated
      # event — so turning the countdown off silently stopped Mimi managing
      # the event at all, while the row said only that guests would not hear
      # the countdown.
      Enum.each(batch, fn build -> sweep_build(build, now, pre) end)
    end)
  end

  @doc false
  def sweep_rsvp(builds, now) do
    builds
    |> Enum.chunk_every(@batch)
    |> Enum.each(fn batch ->
      pre = settings(Enum.map(batch, & &1.id), ["owner_tz", "lifecycle_fired"])
      Enum.each(batch, fn build -> sweep_rsvp_deadline(build, now, pre) end)
    end)
  end

  # Two reads per batch decide which events are due; only THOSE rows are then
  # loaded whole, because Care hands the build to page changes and verbs that
  # need all of it.
  @doc false
  def sweep_undated(ids, now) do
    ids
    |> Enum.chunk_every(@batch)
    |> Enum.each(fn batch ->
      pre = settings(batch, ["owner_tz", "care_swept", Autogenesis.MessageTimes.store_key()])

      # The fired set is read only for events whose host set an ask time – a
      # quiet batch stays at three reads (UX-AUDIT-12 M2).
      timed = Enum.filter(batch, &(pre |> setting(Autogenesis.MessageTimes.store_key(), &1) |> Autogenesis.MessageTimes.from_row() |> Autogenesis.MessageTimes.ask_minutes() != []))
      pre = if timed == [], do: pre, else: Map.merge(pre, settings(timed, ["lifecycle_fired"]))

      due =
        for id <- batch,
            today = owner_day(setting(pre, "owner_tz", id), now),
            clock = offset_clock(setting(pre, "owner_tz", id), now),
            # UX-AUDIT-2 M1: Mimi's day starts in the morning, not at midnight.
            # UX-AUDIT-12 M2: or a date vote's asks are due at a time the host
            # chose, which this morning pass would otherwise never come back for.
            (in_slot?("care", nil, clock) and not Autogenesis.Care.swept_on?(setting(pre, "care_swept", id), today)) or
              ask_minute_due?(pre, id, today, clock),
            into: %{},
            do: {id, today}

      if due != %{} do
        keys = Map.keys(due)

        from(b in Sandbox.Build, where: b.id in ^keys and is_nil(b.cancelled_at), select: b)
        |> Repo.all()
        |> Enum.each(fn build -> sweep_undated_build(build, Map.fetch!(due, build.id), now) end)
      end
    end)
  end

  # Has one of the host's own ask times come today, and this pass not yet run
  # for it? Read off the batch, so a quiet event costs nothing.
  defp ask_minute_due?(pre, id, today, %NaiveDateTime{} = clock) do
    case setting(pre, Autogenesis.MessageTimes.store_key(), id) |> Autogenesis.MessageTimes.from_row() |> Autogenesis.MessageTimes.ask_minutes() do
      [] ->
        false

      minutes ->
        fired = fired_from(setting(pre, "lifecycle_fired", id))
        now_minute = clock.hour * 60 + clock.minute
        Enum.any?(minutes, &(&1 <= now_minute and not MapSet.member?(fired, "ask_time:#{today}:#{&1}")))
    end
  end

  # The Care sweep for an event with no date. Idempotent per owner-day by
  # Care's own stamp, and wrapped like every other sweep so one bad build
  # cannot take the worker down.
  defp sweep_undated_build(build, today, now) do
    # The pass's own clock, never the wall's: the batch above judged "due"
    # by `now`, and reading the real time here made the morning slot depend
    # on when it ran (a test sweeping at noon failed every evening).
    local = Autogenesis.OwnerClock.now_local(build, now)
    # A pass brought forward by one of the host's ask times still leaves the
    # Care sweep to its morning (UX-AUDIT-12 M2).
    if in_slot?("care", nil, local), do: Autogenesis.Care.sweep(build, today)

    # ASKING-PLAN: a date the group is voting on has asks too – for the vote.
    # Its stamps live in the same fired set the dated pass keeps.
    if build.lifecycle == "tbd" do
      fired = fired_set(build.id)
      times = Autogenesis.MessageTimes.get(build.id)
      now_minute = local.hour * 60 + local.minute
      # A moment the host did not time goes with this morning pass, as it
      # always did; a timed one waits for its minute.
      asked = maybe_ask(build, today, fired, :unread, {now_minute, times, 0})
      # The host's times that have come today are stamped, so this pass runs
      # once for each and not every sweep after it (`ask_minute_due?/4`).
      asked = times |> Autogenesis.MessageTimes.ask_minutes() |> Enum.filter(&(&1 <= now_minute)) |> Enum.reduce(asked, &MapSet.put(&2, "ask_time:#{today}:#{&1}"))
      if asked != fired, do: Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(asked)})
    end

    :ok
  rescue
    e ->
      Logger.warning("LifecycleSweeper: undated sweep failed for build #{build.id}: #{Exception.message(e)}")
      :ok
  end

  defp sweep_rsvp_deadline(build, now, pre) do
    local = owner_clock(build, setting(pre, "owner_tz", build.id), now)
    today = NaiveDateTime.to_date(local)

    # SERIES-END: "RSVPs close tomorrow" about a series that already finished
    # is the same class of message as the countdown on a cancelled event, and
    # the query above cannot express it — "ended" is cadence arithmetic, not
    # SQL. Checked here for the same reason `sweep_build/3` checks it here.
    with false <- Autogenesis.Occurrence.ended?(build, today),
         {:ok, deadline} <- Date.from_iso8601(String.slice(build.rsvp_deadline, 0, 10)) do
      # Read once for the batch; only this worker writes it, and the dated pass
      # before this one had finished before the batch was read.
      stored = fired_from(setting(pre, "lifecycle_fired", build.id))
      fired = stored
      days = Date.diff(deadline, today)

      fired =
        cond do
          days == 1 and in_slot?("rsvp_d1", build, local) and not MapSet.member?(fired, "rsvp_d1:#{deadline}") ->
            chase = Autogenesis.EventBrief.build(build.id, today: today)
            # `not_responded` now IS everybody a chase reaches, unopened
            # invitations included (audit review, Sep 19 2026) – adding the two
            # counted those people twice, and the host was told a number no
            # list of theirs adds up to.
            n = Map.get(chase, :not_responded, 0)

            # ASKING-PLAN §3: while Mimi is asking, her last call is today's
            # message to these people – the push says so, instead of handing
            # the host a composer for a second one.
            if n > 0 and Autogenesis.AutoChase.on?(build.id) do
              notify_owner(build, "RSVPs for #{build.title} close tomorrow – #{n} haven't answered. Mimi is asking them for you.", %{
                "kind" => "manager_brief",
                "milestone" => "rsvp_d1",
                "open" => "desk",
                "question" => "Who still hasn't answered?"
              })
            else
              headline =
                if n > 0,
                  do: "RSVPs for #{build.title} close tomorrow – #{n} haven't answered. Nudge them?",
                  else: "RSVPs for #{build.title} close tomorrow."

              notify_owner(build, headline, %{
                "kind" => "blast_suggested",
                "milestone" => "rsvp_d1",
                "audience" => if(n > 0, do: "not_responded", else: "everyone"),
                "prefill" => "Last call – RSVPs for #{build.title} close tomorrow! "
              })
            end

            # ALERTS-PLAN §2: the owner gets a desk-shaped nudge with a number
            # on it; the room gets the fact itself. The count stays out of the
            # room deliberately — "#{n} haven't answered" is a sentence about
            # named people to everybody who can see the roster.
            Autogenesis.Room.say(build, "rsvp", %{deadline: Date.to_iso8601(deadline)})

            MapSet.put(fired, "rsvp_d1:#{deadline}")

          days < 0 and in_slot?("rsvp_close", build, local) and not MapSet.member?(fired, "rsvp_close:#{deadline}") ->
            case Autogenesis.Rsvps.set_closed(build.id, true) do
              {:ok, updated} ->
                Phoenix.PubSub.broadcast(
                  Autogenesis.PubSub,
                  "build_#{build.id}",
                  {:details_changed, updated}
                )

                notify_owner(build, "RSVPs for #{build.title} are now closed.", %{
                  "kind" => "rsvp_closed",
                  "milestone" => "rsvp_close"
                })

                Autogenesis.Room.say(updated, "rsvp", %{closed: Date.to_iso8601(deadline)})

              _ ->
                :ok
            end

            MapSet.put(fired, "rsvp_close:#{deadline}")

          true ->
            fired
        end

      if fired != stored do
        Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(fired)})
      end
    else
      _ -> :skip
    end
  rescue
    e ->
      Logger.error("LifecycleSweeper: rsvp deadline sweep for build #{build.id} failed: #{Exception.message(e)}")
  end

  defp sweep_build(build, now, pre) do
    local = owner_clock(build, setting(pre, "owner_tz", build.id), now)
    today = NaiveDateTime.to_date(local)
    # CARE-PLAN §2: the world readers run once a day inside the 7-day window
    # (one provider call per event per day); the desk/assistant read the cache.
    if in_slot?("care", build, local),
      do: refresh_conditions(build, today, setting(pre, "care_swept", build.id), setting(pre, Autogenesis.OpenDecisions.cache_key(), build.id))

    # RUNNING-PLAN §1: the countdown is the loudest thing Mimi does. Its
    # switch covers what its row promises guests — the milestones (with their
    # host nudges), the series goodbye and the photo asks afterwards — and
    # nothing else: Care above, and rollover and auto-chase below, run either
    # way. Default on; this only honours a host who said no.
    arc? = Autogenesis.Running.arc_setting_on?(setting(pre, Autogenesis.Running.arc_key(), build.id))

    # `stored` is what the Store holds for this event at every point below:
    # the batch read, or the set a step just wrote. The two goodbyes stamp
    # and write straight away (a raise further down must not make them send
    # twice), and hand their new set on instead of it being read back.
    stored = fired_from(setting(pre, "lifecycle_fired", build.id))

    # SERIES-END §3: the goodbye. It runs BEFORE the countdown below and not
    # inside it, because a finished series has no next occurrence — the `with`
    # fails and everything after it is skipped, which is right for the arc and
    # would have silently swallowed the one thing left to say.
    stored = forget_series_wrap(build, today, stored)
    stored = if arc?, do: maybe_series_wrap(build, today, stored), else: stored
    # UX-AUDIT-8 H2: and the day after every round that is NOT the last one.
    # Beside the goodbye for its reason - a recurring build's `with` below
    # counts toward the next occurrence and cannot see the one that closed.
    stored = if arc?, do: maybe_round_wrap(build, today, stored), else: stored
    stored = maybe_reveal(build, now, stored, arc?)
    stored = maybe_list_reveal(build, now, stored)

    # UX-AUDIT-4 M1: the waitlist no longer ends in silence. Here and not in
    # the countdown below for the goodbye's reason: a finished series has no
    # next occurrence, and its last round's line is still owed.
    stored = if arc?, do: maybe_waitlist_closed(build, today, local, stored), else: stored

    # The week-later photo ask (ARCHIVE-PLAN §3) was REMOVED Sep 16 2026 by
    # the owner: nothing the platform schedules reaches anybody later than the
    # day after the event. The wrap's photo ask is the last word; anything
    # later is the host's own, scheduled by hand.

    # ROUND-DAY-PLAN: a series whose day changes has, most of the time, NO
    # next occurrence – the day after its round there is nothing to count
    # toward until the next day is set – so the countdown's `with` below
    # would never reach its rounds. They are closed here instead: the round
    # that happened rolls over, and a round that ended with no day set closes
    # quietly as one that did not happen.
    stored =
      if Autogenesis.Occurrence.floating?(build) do
        fired = stored |> then(&maybe_auto_rollover(build, today, &1)) |> then(&maybe_lapse(build, today, &1))
        if fired != stored, do: Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(fired)})
        fired
      else
        stored
      end

    # UX-AUDIT-12 M2: the host's own days and times for Mimi's messages.
    times = Autogenesis.MessageTimes.from_row(setting(pre, Autogenesis.MessageTimes.store_key(), build.id))

    with %Date{} = event_date <- arc_anchor(build, today) do
      fired = stored

      fired =
        case arc? &&
               event_date
               |> due_milestones(today, fired, Autogenesis.MessageTimes.apply_days(milestones_for(build), times), arc_last_day(build))
               |> Enum.filter(fn {stamped, _} -> in_slot?(stamped |> String.split(":", parts: 2) |> hd(), build, local, times) end) do
          falsy when falsy in [false, []] ->
            fired

          due ->
            # Every milestone below ALSO pushes the hosts their own version
            # (`suggest_blast` → HostNotify.hosts: the same opening line, plus
            # the brief). So the audience send leaves them out, or a host got
            # "That's a wrap on X" credited to themselves and, a beat later,
            # "That's a wrap on X – 2 photos". What went out stays visible in
            # "Runs by itself" through the `lifecycle_fire` log entry.
            # UX-AUDIT-2 H4: and nobody who said they are not coming. "📅 is a
            # week away", "⏰ is tomorrow" and "add the photos you took" are
            # all sentences to a guest, and a "no" is the clearest thing a
            # guest can tell the platform. A change of plan still reaches them
            # (Announce sends `critical`); the countdown does not.
            # UX-AUDIT-4 M1: and everybody else hears it where they stand –
            # the lines below go to the people coming, `deliver_standing/5`
            # tells the rest their own (`Attendance.standing/1`).
            stand = Autogenesis.Attendance.standing(build)
            hosts = host_keys(build) ++ MapSet.to_list(stand.out)

            Enum.each(due, fn {stamped, _msg_fn} ->
              # ASSISTANT-BLUEPRINT §4.2: the host may have stopped this one
              # line, or rewritten it, from Coming up before its moment. The
              # rewrite replaces the OPENING only – the time, the place and the
              # photo ask are facts the platform appends, as they always were.
              gate = Autogenesis.Intents.gate(build, "arc:" <> stamped)

              opening =
                case gate do
                  {:go, words} -> words
                  _ -> milestone_line(build, stamped)
                end

              # HOST-PLAN §2: a declared start time makes the day-of line
              # concrete ("is today at 7 PM"). UX-AUDIT M3: and the place
              # finishes it, in the version each reader may see — `full?`
              # carries the street and how to get in.
              line_for = fn full? ->
                opening <>
                  time_suffix(build, stamped) <> agenda_suffix(build, stamped, event_date) <>
                  after_suffix(build, stamped) <> place_suffix(build, stamped, full?)
              end

              key = stamped |> String.split(":", parts: 2) |> hd()

              # ONE MESSAGE OFF (Sep 17 2026): the host switched this
              # milestone off by itself. Still STAMPED below, so it does not
              # go out late if they switch it back on; the host's own brief
              # (suggest_blast) is theirs and still comes. A line stopped "this
              # once" is the same, for one moment.
              # ASKING-PLAN §3: the plan for tomorrow went out today and
              # carried "is tomorrow" to the people coming – they hear
              # nothing twice. The waitlist, the people waiting to be let in
              # and each person's own reminder still get their lines.
              carried? = key == "d1" and Autogenesis.Care.carried_eve?(build.id, event_date)

              if carried? do
                Autogenesis.Funnel.track("message_merged", %{
                  user_id: build.owner_id,
                  build_id: build.id,
                  props: %{"kind" => "plan_carried_day_before"}
                })
              end

              if gate != :stop and Autogenesis.Words.on?(build, "arc." <> key) do
                # MULTIDAY-PLAN §4: "is today" is the first day's line, so it
                # goes only to people coming that day ("Which days?").
                out = if key == "d0", do: absent_keys(build, event_date), else: []
                deliver_arc(build, key, line_for, today, hosts ++ out, stand, carried?)
                deliver_standing(build, key, stand, hosts, today)

                Autogenesis.Intents.record_sent(build, "arc:" <> stamped, %{
                  job: "arc",
                  title: opening,
                  words: line_for.(false),
                  audience: if(key == "wrap", do: "everyone who was part of it", else: "everyone coming")
                })
              end

              suggest_blast(build, stamped, today)
            end)

            Enum.reduce(due, fired, fn {stamped, _}, acc -> MapSet.put(acc, stamped) end)
        end

      # MULTIDAY-PLAN: each morning of a several-day event after the first,
      # the day's opener – when the schedule has one. Under the countdown's
      # switch like every line it sends.
      fired = if arc?, do: maybe_daily_line(build, today, local, fired, times), else: fired

      # DAYS-AND-SLOTS-PLAN §B9: each person, shortly before their OWN time –
      # the shift, the slot, the seating – when the list says when. Under the
      # countdown's switch like every line it sends.
      fired = if arc?, do: maybe_soon(build, local, fired, times), else: fired

      # EVENTS PIVOT v2 (the follow-up PIVOT-PLAN deferred): a recurring page
      # that declares `epochs` rolls over BY ITSELF the day after each
      # occurrence — the owner's "Start next round" is no longer the only
      # way a round ends. Stamped like the milestones ("rollover:<date>"),
      # so it fires once per occurrence and survives a moved cadence.
      fired = if Autogenesis.Occurrence.floating?(build), do: fired, else: maybe_auto_rollover(build, today, fired)

      # ASKING-PLAN: Mimi asks whoever hasn't answered, at the moments that
      # fit this event (`AskSchedule`), in its own words. Platform-only send,
      # no model. The schedule reads the event's own dates.
      # Each ask at its own time (UX-AUDIT-12 M2); nothing is read before the
      # earliest of them.
      now_minute = local.hour * 60 + local.minute

      fired =
        if now_minute >= Autogenesis.MessageTimes.earliest_ask(times, slot_minute("chase", build)),
          do: maybe_ask(build, today, fired, setting(pre, "auto_chase", build.id), {now_minute, times, slot_minute("chase", build)}),
          else: fired

      if fired != stored do
        Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(fired)})
      end

      :ok
    else
      _ -> :skip
    end
  rescue
    e ->
      Logger.error("LifecycleSweeper: build #{build.id} failed: #{Exception.message(e)}")
  end

  @doc """
  The milestones due right now, as `{stamped_key, message_fn}` — pure, so the
  countdown math is testable without a DB. Keys carry the date they fired FOR
  ("d1:2026-10-31"), so an event MOVED to a new day counts down afresh while
  the old keys stay inert, and a fired key never re-fires — and a RECURRING
  page counts down before every occurrence for free, since each occurrence
  stamps its own date.

  MULTIDAY-PLAN §2: `last_day` is the event's LAST day when it runs several
  (nil for one day). The wrap counts from it – the day after the last day –
  while d7, d1 and d0 count to the first. Still stamped with the first day, so
  a wrap that already went out for this event never goes out twice.
  """
  def due_milestones(event_date, today, fired, milestones \\ @milestones, last_day \\ nil) do
    days = Date.diff(event_date, today)
    ends = Date.diff(last_day || event_date, today)

    for {key, at_days, msg_fn} <- milestones,
        if(key == "wrap", do: ends, else: days) == at_days,
        stamped = "#{key}:#{event_date}",
        not MapSet.member?(fired, stamped) do
      {stamped, msg_fn}
    end
  end

  @doc """
  WHAT THE COUNTDOWN AND THE CHASE WILL SEND, day by day, for the next `days`
  – the same pure pieces the sweep uses (`due_milestones/5`,
  `AutoChase.due/5`), run against each coming day, so Coming up can never
  promise a line the sweep would not send or miss one it will.

  `[%{key:, job:, date:, minute:, title:, moment:}]`, oldest first. `key` is
  the queue key the sender asks at its moment (`Intents.gate/2`). Lines
  already sent, the countdown switched off, or a line switched off are left
  out – the same three reasons the sweep would not send them.
  """
  def upcoming(build, today, days \\ 14) do
    fired = fired_set(build.id)
    arc? = Autogenesis.Running.arc_on?(build.id)
    times = Autogenesis.MessageTimes.get(build.id)

    Enum.flat_map(0..days, fn offset ->
      day = Date.add(today, offset)

      case arc_anchor(build, day) do
        %Date{} = event_date ->
          arc =
            if arc? and not Autogenesis.Announce.cancelled?(build) do
              event_date
              |> due_milestones(day, fired, Autogenesis.MessageTimes.apply_days(milestones_for(build), times), arc_last_day(build))
              |> Enum.map(fn {stamped, _} ->
                key = stamped |> String.split(":", parts: 2) |> hd()

                %{
                  key: "arc:" <> stamped,
                  job: "arc",
                  moment: key,
                  date: day,
                  minute: Autogenesis.MessageTimes.minute(times, key, slot_minute(key, build)),
                  moved: Autogenesis.MessageTimes.moved?(times, key),
                  title: milestone_line(build, stamped)
                }
              end)
              |> Enum.filter(&Autogenesis.Words.on?(build, "arc." <> &1.moment))
            else
              []
            end

          arc

        _ ->
          []
      end
    end)
    |> Kernel.++(upcoming_asks(build, today, days, fired, times))
    |> Enum.uniq_by(& &1.key)
  rescue
    e ->
      Logger.warning("LifecycleSweeper.upcoming failed for build #{Map.get(build, :id)}: #{Exception.message(e)}")
      []
  end

  @doc """
  PLAY-IT-THROUGH-PLAN §3.2 — the day this build's arc counts toward, seen from
  `today`, and its last day (nil for one day). The same `arc_anchor/2` and
  `arc_last_day/1` the sweep reads, published so the replay cannot place the
  event on a different day from the one the countdown counts to.
  """
  def run_anchor(build, today), do: {arc_anchor(build, today), arc_last_day(build)}

  @doc """
  PLAY-IT-THROUGH-PLAN §3.3 — a milestone's WHOLE line as one reader gets it:
  the opening (the host's rewrite when there is one) plus the time, the plan,
  the photo ask and the place the sweep appends – the exact `line_for` the
  sweep builds in `sweep_build`, so the replay shows the sentence that goes
  out and not only its first half. `full?` is the admitted reading (the
  street and how to get in).
  """
  def preview_line(build, stamped, event_date, opening, full? \\ true) do
    opening = if is_binary(opening) and opening != "", do: opening, else: milestone_line(build, stamped)

    opening <>
      time_suffix(build, stamped) <> agenda_suffix(build, stamped, event_date) <>
      after_suffix(build, stamped) <> place_suffix(build, stamped, full?)
  rescue
    _ -> opening || milestone_line(build, stamped)
  end

  # The arc slice a build earns. Dated pages get the full arc; recurring
  # pages get a cadence-proportional slice (see the moduledoc's table) so a
  # weekly rhythm never turns the platform floor into weekly spam.
  @doc false
  # PAST-PLAN §5: A RECORD NEVER COUNTS DOWN. First clause on purpose — the
  # `dated` one below would otherwise match and hand a retro event the full
  # arc, and since `due_milestones/4` fires on `Date.diff == at_days`, a
  # brunch added the same afternoon would have pushed "🎉 X is today" to
  # everyone on it. Measured from `arc_anchor/2`, so what survives here is the
  # wrap — the day-after ask for the photographs, which is the reason the
  # record exists at all.
  def milestones_for(%{retro: true}),
    do: Enum.filter(@milestones, fn {key, _, _} -> key == "wrap" end)

  def milestones_for(%{lifecycle: "dated"}), do: @milestones

  def milestones_for(%{lifecycle: "recurring", lifecycle_param: param}) when is_binary(param) do
    keep =
      case param do
        "daily" -> []
        "weekly:" <> _ -> ~w(d1 d0)
        "biweekly:" <> _ -> ~w(d1 d0)
        "monthly:" <> _ -> ~w(d1 d0)
        "yearly:" <> _ -> ~w(d7 d1 d0)
        _ -> []
      end

    Enum.filter(@milestones, fn {key, _, _} -> key in keep end)
  end

  def milestones_for(_), do: []

  # The date this build is counting toward: the stored date for dated, the
  # projected next occurrence for recurring. nil (→ skip) on anything
  # unparseable — never a crash.
  defp resolve_event_date(%{lifecycle: "dated", lifecycle_param: param}, _today),
    do: event_date(param)

  # ROUNDS-PLAN §1: the host's moved next occurrence beats the cadence.
  defp resolve_event_date(%{lifecycle: "recurring", lifecycle_param: param} = build, today)
       when is_binary(param),
       do: Autogenesis.Occurrence.next(build, today)

  defp resolve_event_date(_, _), do: nil

  # THE DAY THE ARC COUNTS FROM (PAST-PLAN §5).
  #
  # An ordinary event counts toward its own day. A RETRO event is not counting
  # toward anything — it already happened — so its arc runs from the day the
  # record was OPENED, which is the day its guests were actually invited. The
  # wrap's photo ask is the whole arc it gets (see `milestones_for/1`), and
  # without this it is unreachable: `msg_wrap` is d-1, measured off a date that
  # was already in the past when the event was created. An event added ten
  # days late never got the ask — the one nudge a record most wants was the
  # one it could never receive.
  #
  # Named separately rather than as another `resolve_event_date` clause,
  # because that function means "the date this build is counting toward" and a
  # record is not counting toward anything.
  defp arc_anchor(build, today) do
    if Autogenesis.Attendance.retro?(build),
      do: record_day(build),
      else: resolve_event_date(build, today)
  end

  # The day the record was opened, in UTC. Day granularity is all either ask
  # needs and the fired-key stamp makes it fire once regardless, so this does
  # not go through `owner_day/2` — a few hours at a day boundary cannot
  # produce a second send.
  defp record_day(%{inserted_at: %NaiveDateTime{} = at}), do: NaiveDateTime.to_date(at)
  defp record_day(%{inserted_at: %DateTime{} = at}), do: DateTime.to_date(at)
  defp record_day(_), do: nil

  # The last day the wrap waits for (MULTIDAY-PLAN §2), or nil for one day. A
  # RECORD has none: its arc runs from the day it was opened, and a past
  # weekend's photo ask is due the day after that, not after its Sunday.
  defp arc_last_day(build) do
    if Autogenesis.Attendance.retro?(build), do: nil, else: Autogenesis.Occurrence.last_day(build)
  end

  # ── the daily line (MULTIDAY-PLAN, Sep 19 2026) ──────────────────────────
  #
  # "Day 2 of Lake Weekend – Hike at 9 AM", on each morning of a several-day
  # event after the first (day one has "is today"), and ONLY when the page's
  # schedule has something that day – a line with nothing to say is the one
  # that teaches people to mute the next. The words are the host's
  # (`arc.daily`, switchable on its own); the day, the count and the first
  # item are the platform's facts, as slots.
  #
  # The same people the day-of line reaches: not the hosts, not a "no", and
  # not a guest who said they are not coming THAT day (`RsvpDays`); the
  # street only for whoever the address gate admits.
  #
  # Stamped "daily:<day>" once the day is decided – sent, switched off, or
  # nothing on the schedule – so the schedule is read once a morning rather
  # than every fifteen minutes. A record never gets one (it is not happening).
  defp maybe_daily_line(build, today, local, fired, times) do
    stamp = "daily:#{today}"

    with false <- MapSet.member?(fired, stamp),
         false <- Autogenesis.Attendance.retro?(build),
         {n, of} when n > 1 <- Autogenesis.Occurrence.day_of_span(build, today),
         # No slot is earlier than 6 AM; before it, nothing is read at all.
         true <- local.hour >= 6 do
      case build |> Autogenesis.Agenda.items() |> Autogenesis.Agenda.on_day(today) do
        [] ->
          MapSet.put(fired, stamp)

        [first | _] ->
          if in_slot?("daily", daily_clock(first), local, times) do
            if Autogenesis.Words.on?(build, "arc.daily") do
              send_daily_line(build, today, n, of, first)
            end

            MapSet.put(fired, stamp)
          else
            fired
          end
      end
    else
      _ -> fired
    end
  rescue
    e ->
      Logger.warning("LifecycleSweeper: daily line failed for build #{build.id}: #{Exception.message(e)}")
      fired
  end

  # DAYS-AND-SLOTS-PLAN §B9 — BEFORE EACH PERSON'S OWN TIME.
  #
  # A list that says when each item happens (the claims pointer's `at`, an
  # appointment board's `at_key`) gets one line per person and time, `lead`
  # minutes before (`MessageTimes`, default an hour) – "Coming up at 2 PM:
  # you're on Greeter." Only their own items (`Commitments.due_soon/3`); never
  # to somebody who said they are not coming; stamped per person and time
  # ("soon:<key>:<at>"), so a 15-minute sweep sends it once and a slot moved
  # to another time is reminded afresh. The page is only read when its tree
  # could hold a time at all.
  defp maybe_soon(build, local, fired, times) do
    raw = Map.get(build, :raw_code) || ""

    # The page first – no read at all for the event whose tree could hold no
    # time (the batch's fixed reads stay fixed); the switch after.
    if (String.contains?(raw, "\"at\"") or String.contains?(raw, "\"at_key\"") or String.contains?(raw, "SlotBoard")) and
         Autogenesis.Words.on?(build, "arc.soon") do
      lead = Autogenesis.MessageTimes.lead(times)
      due = build |> Autogenesis.Claims.items() |> Autogenesis.Commitments.due_soon(local, lead)
      out = Autogenesis.Attendance.standing(build).out |> MapSet.new(&to_string/1)

      Enum.reduce(due, fired, fn p, acc ->
        stamp = "soon:#{p.key}:#{NaiveDateTime.to_iso8601(p.at)}"

        cond do
          MapSet.member?(acc, stamp) ->
            acc

          MapSet.member?(out, to_string(p.key)) ->
            MapSet.put(acc, stamp)

          true ->
            deliver(build, Autogenesis.Commitments.soon_message(build, p), only_keys: [to_string(p.key)], log: false)

            Autogenesis.Funnel.track("commitment_soon_sent", %{
              build_id: build.id,
              props: %{"lead" => lead, "items" => length(p.lines)}
            })

            MapSet.put(acc, stamp)
        end
      end)
    else
      fired
    end
  rescue
    e ->
      Logger.warning("LifecycleSweeper: soon reminder failed for build #{build.id}: #{Exception.message(e)}")
      fired
  end

  # The slot rides the day's FIRST item the way the day-of line rides the
  # start time: three hours ahead of an early one, 9 AM otherwise.
  defp daily_clock(%{at: %NaiveDateTime{} = n}), do: %{start_time: Calendar.strftime(n, "%H:%M")}
  defp daily_clock(_), do: %{}

  defp send_daily_line(build, today, n, of, first) do
    absent = absent_keys(build, today)
    # UX-AUDIT-4 M1: the people coming – nobody still waiting or undecided.
    stand = Autogenesis.Attendance.standing(build)
    hosts = host_keys(build) ++ MapSet.to_list(stand.out) ++ absent

    line_for = fn full? -> daily_line(build, n, of, first) <> place_suffix(build, "daily", full?) end
    deliver_arc(build, "daily", line_for, today, hosts, stand)

    Autogenesis.Funnel.track("multiday_daily_line_sent", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{"day" => n, "days" => of, "not_that_day" => length(absent)}
    })
  end

  @doc false
  # The daily line's words for one day, in this event's words (pure over the
  # item, for the tests and the host's preview).
  def daily_line(build, n, of, first) do
    Autogenesis.Words.text(build, "arc.daily", %{
      "title" => Map.get(build, :title) || "Your event",
      "day_number" => n,
      "days" => of,
      "first_up" => Autogenesis.Agenda.phrase(first)
    })
  end

  # MULTIDAY-PLAN §4: the member keys of going guests who said they are NOT
  # coming on `day` ("Which days?"), as strings. `RsvpDays` lands in the same
  # pass, so it is asked for only when it is there; without it, everyone
  # going is coming every day, which is the default answer anyway.
  @doc false
  def absent_keys(build, %Date{} = day) do
    mod = Autogenesis.RsvpDays

    if Code.ensure_loaded?(mod) and function_exported?(mod, :absent_keys, 2) do
      mod |> apply(:absent_keys, [build, day]) |> Enum.map(&to_string/1)
    else
      []
    end
  rescue
    _ -> []
  end

  def absent_keys(_build, _day), do: []

  # notify_all via the executor: owner caller + automation context, so the
  # privileged-notify gate passes and every delivery rule (participant email,
  # opt-outs, caps) applies. Effect-only — no state write, no broadcast.
  # ALERTS-PLAN §3.2 — THE SAME MESSAGE, FINISHED DIFFERENTLY FOR THE PEOPLE IT
  # IS ABOUT.
  #
  # Everybody already hears that it is tomorrow. The gap was never that the
  # people bringing something are not reminded — it is that the reminder they
  # get says "Game night is tomorrow" when it could say "and you're bringing
  # the ice". So this splits ONE send into two audiences rather than adding a
  # second message: the people with a commitment get the line plus their own
  # sentence, and `except_keys` takes them out of the general one so nobody
  # hears it twice.
  #
  # Composed by `Commitments`, which is deliberately not a function on
  # EventBrief: each person's entry holds only their own commitments, so this
  # can say "you are driving" and cannot say "and Priya needs a lift".
  #
  # An event where nobody took anything on — which is most of them — sends
  # exactly what it sent before.
  # `hosts` leaves the owner and co-hosts out of the GENERAL line only. A host
  # who took something on still gets their own sentence ("and you're bringing
  # the ice"), which their heads-up does not carry.
  #
  # UX-AUDIT M3 — AND WHERE, SPLIT THE SAME WAY. The day-before and day-of
  # lines said when and never where, and the day-of one is the message people
  # read on their way out of the door. `announce.ex` keeps the street out of a
  # BLAST because a blast has no viewer; this send is split by viewer, so it
  # can honour the gate instead: whoever the address gate admits
  # (`GuestPrivacy.address_keys/1`) gets the street and the arrival note, and
  # everybody else the place name the page already shows them.
  #
  # `line_for.(full?)` is the milestone line finished for one of the two
  # readings. An event with no place, or an open one, sends exactly one line.
  #
  # UX-AUDIT-4 M1 — AND ONLY TO THE PEOPLE COMING. `stand` is
  # `Attendance.standing/1`: on an event that asks, this line (and the street
  # in it) reaches the going and the checked-in by name, and nobody else –
  # `deliver_standing/5` tells the waitlist, the maybes and the unanswered
  # their own. An event that never asks keeps its one send to everyone.
  defp deliver_arc(build, key, line_for, today, hosts, stand, carried? \\ false) do
    # THE WRAP GOES TO EVERYONE WHO WAS PART OF IT (owner, Sep 19 2026), not
    # only the people an answer or a door recorded as there. On a casual link
    # event nobody taps an answer, so "going and checked-in" is NOBODY, and the
    # photo ask vanished from exactly the events it was built for – while the
    # memory is half the product. An ignored wrap costs an email; a memory
    # nobody was asked for costs the event. Somebody who was invited and did
    # not come has a reason to open it too: this is how the day went.
    #
    # WHO IS STILL OUT: a "no" and anybody the host turned away or removed
    # (`out`) – absolute; and the two groups who were never in the room and
    # have their own, better line about it (`deliver_standing/5` tells the
    # waitlist "no spot opened" and a request still waiting its own). What the
    # wrap gains is the SILENT: invited, never answered, and on a link event
    # that is nearly everybody.
    {stand, hosts} =
      if key == "wrap" and stand.split? do
        elsewhere =
          MapSet.to_list(stand.out) ++
            Map.keys(stand.waitlist) ++
            MapSet.to_list(stand.pending)

        {Map.put(stand, :split?, false), Enum.uniq(hosts ++ Enum.map(elsewhere, &to_string/1))}
      else
        {stand, hosts}
      end

    audience =
      if key in ~w(d0 d1 daily) and place_suffix(build, key, true) != place_suffix(build, key, false),
        do: Autogenesis.GuestPrivacy.address_keys(build),
        else: :all

    # :all, or the going keys this line may reach (hosts, "no"s and anybody
    # not there that day already taken out).
    scope = if stand.split?, do: stand.going |> MapSet.to_list() |> Enum.reject(&(&1 in hosts)), else: :all

    # ALERTS-PLAN §3.2: the day-before line is the one everybody already gets,
    # so the reminder about what somebody took on FINISHES it rather than
    # arriving beside it – unless the host switched that reminder off.
    # ASKING-PLAN §3: when the host has handed Mimi the reminders of what
    # people took on, that 5 PM reminder IS the one – the day-before line
    # stops carrying a second copy of it.
    nudge_owns? = key == "d1" and Autogenesis.Manager.handed_over?(build, "nudge")

    # THE EVENT'S PICTURE ON THE DAY-BEFORE LINE (MEDIA-AUDIT U8, Sep 28 2026):
    # the card every email about it already opens with – the event's drawing
    # or photo, its name and its day – so "is tomorrow" looks like the thing
    # it is about on a lock screen.
    img = if key == "d1", do: Autogenesis.ShareCard.email_image_url(build)

    if nudge_owns? and commitments(build, today) != [] do
      Autogenesis.Funnel.track("message_merged", %{user_id: build.owner_id, build_id: build.id, props: %{"kind" => "nudge_owns_commitments"}})
    end

    people =
      if key == "d1" and Autogenesis.Words.on?(build, "arc.commitments") and not nudge_owns?,
        do:
          build
          |> commitments(today)
          |> Enum.reject(&(to_string(&1.key) in hosts and not host_key?(build, &1.key)))
          |> Enum.filter(&(scope == :all or to_string(&1.key) in scope or host_key?(build, &1.key))),
        else: []

    full? = fn k -> audience == :all or MapSet.member?(audience, to_string(k)) end

    cond do
      # ASKING-PLAN §3: the plan for tomorrow already told the people coming;
      # only each person's own reminder of what they took on is left to say.
      carried? ->
        Enum.each(people, fn p -> deliver(build, Autogenesis.Commitments.own_line(p, build), only_keys: [p.key], log: false, image: img) end)
        track_countdown(build, key, "carried", length(people))

      people == [] and audience == :all and scope == :all ->
        deliver(build, line_for.(true), except_keys: hosts, image: img)
        track_countdown(build, key, "everyone", nil)

      true ->
        Enum.each(people, fn p ->
          deliver(build, line_for.(full?.(p.key)) <> " " <> Autogenesis.Commitments.own_line(p, build),
            only_keys: [p.key],
            log: false,
            image: img
          )
        end)

        taken = Enum.map(people, &to_string(&1.key)) ++ hosts

        reached =
          case {scope, audience} do
            {:all, :all} ->
              deliver(build, line_for.(true), except_keys: taken, log: false, image: img)
              nil

            {:all, admitted_set} ->
              admitted = admitted_set |> MapSet.to_list() |> Enum.reject(&(&1 in taken))
              # Never an empty `only_keys`: `maybe_keys/3` drops it, and the send
              # would go to EVERYONE with the street in it.
              if admitted != [], do: deliver(build, line_for.(true), only_keys: admitted, log: false, image: img)
              deliver(build, line_for.(false), except_keys: taken ++ admitted, log: false, image: img)
              nil

            # By name, so each half is guarded against the empty `only_keys`
            # that would reach everybody.
            {going, _} ->
              {with_street, without} = going |> Enum.reject(&(&1 in taken)) |> Enum.split_with(full?)
              if with_street != [], do: deliver(build, line_for.(true), only_keys: with_street, log: false, image: img)
              if without != [], do: deliver(build, line_for.(false), only_keys: without, log: false, image: img)
              length(with_street) + length(without)
          end

        track_countdown(build, key, if(scope == :all, do: "everyone", else: "going"), if(reached, do: reached + length(people)))

        if reached != 0 or people != [] do
          Autogenesis.AutomationLog.record("lifecycle_fire", %{
            build_id: build.id,
            user_id: build.owner_id,
            detail: %{
              "message" => String.slice(line_for.(false), 0, 200),
              "personal" => length(people)
            }
          })
        end
    end
  end

  # ── everybody else (UX-AUDIT-4 M1, Sep 19 2026) ──────────────────────────
  #
  # The same milestone, in the words that fit where each person stands, and
  # never with the street – the address is for the people with a seat:
  #
  #   * on the waitlist: their real place in line, a week out, the day
  #     before and on the day ("you're #2 on the waitlist, we'll tell you the
  #     moment a spot opens"), one send each;
  #   * waiting for the host to let them in: that they are not confirmed yet;
  #   * a maybe, or nobody answered: asked, a week out and the day before
  #     only – no "is today" for somebody who never said they were coming.
  #
  # No wrap and no daily line for any of them: those are for the people who
  # were there. Each line is switchable on its own, and goes quiet with its
  # milestone (the precedent `arc.commitments` set under the day before).
  # An event that never asks has nobody in any of these, and sends nothing
  # here.
  defp deliver_standing(build, key, %{split?: true} = stand, hosts, _today) when key in ~w(d7 d1 d0) do
    title = build.title || "Your event"

    waiting =
      stand.waitlist
      |> Enum.reject(fn {k, _} -> k in hosts end)
      |> Enum.sort_by(&elem(&1, 1))

    if waiting != [] and standing_on?(build, "arc.#{key}.waitlist") do
      Enum.each(waiting, fn {k, pos} ->
        line = Autogenesis.Words.text(build, "arc.#{key}.waitlist", %{"title" => title, "position" => pos})
        deliver(build, line, only_keys: [k], log: false)
      end)

      track_countdown(build, key, "waitlist", length(waiting))
    end

    pending = stand.pending |> MapSet.to_list() |> Enum.reject(&(&1 in hosts))

    if pending != [] and standing_on?(build, "arc.#{key}.pending") do
      deliver(build, Autogenesis.Words.text(build, "arc.#{key}.pending", %{"title" => title}), only_keys: pending, log: false)
      track_countdown(build, key, "pending", length(pending))
    end

    # The maybes and the people who never answered heard "… are you
    # coming?" here, a week out and the day before. ASKING-PLAN made that the
    # asks (`maybe_ask/4`): one schedule that fits the event, so the countdown
    # and the chase stopped asking the same people the same question.

    :ok
  rescue
    e ->
      Logger.warning("LifecycleSweeper: standing lines failed for build #{build.id}: #{Exception.message(e)}")
      :ok
  end

  defp deliver_standing(_build, _key, _stand, _hosts, _today), do: :ok

  # Only a line the table has (there is no "is today" for the undecided).
  defp standing_on?(build, id), do: Autogenesis.Words.entry(id) != nil and Autogenesis.Words.on?(build, id)

  defp track_countdown(build, key, audience, people) do
    props = %{"milestone" => key, "audience" => audience}

    Autogenesis.Funnel.track("countdown_sent", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: if(is_integer(people), do: Map.put(props, "people", people), else: props)
    })
  end

  # ── when the waitlist doesn't clear (UX-AUDIT-4 M1) ──────────────────────
  #
  # "Sorry – no spot opened for Supper Club. We'll let you know about the
  # next one." The morning after the event's LAST day (a weekend's line waits
  # for Monday), to everybody still in line – and after a series' final
  # round, which never rolls over. Every other round of a series says it when
  # the round rolls over and the line is cleared (`round_waitlist_line/1`,
  # read by `Epochs`).
  #
  # Stamped "waitlist_closed:<last day>" once decided – sent, switched off, or
  # nobody waiting – so the list is read once, not every fifteen minutes. A
  # record never gets one: nobody waited for last Saturday.
  @doc false
  def waitlist_closed_day(build, today) do
    cond do
      Autogenesis.Attendance.retro?(build) ->
        nil

      Map.get(build, :lifecycle) == "dated" ->
        last = Autogenesis.Occurrence.last_day(build) || event_date(Map.get(build, :lifecycle_param))
        if last && Date.diff(today, last) == 1, do: last

      Map.get(build, :lifecycle) == "recurring" ->
        with true <- Autogenesis.Occurrence.ended?(build, today),
             %Date{} = last <- Autogenesis.Occurrence.last_occurrence(build),
             1 <- Date.diff(today, last) do
          last
        else
          _ -> nil
        end

      true ->
        nil
    end
  end

  defp maybe_waitlist_closed(build, today, local, stored) do
    with %Date{} = last <- waitlist_closed_day(build, today),
         stamp = "waitlist_closed:#{last}",
         false <- MapSet.member?(stored, stamp),
         true <- in_slot?("waitlist_closed", build, local) do
      stand = Autogenesis.Attendance.standing(build)
      hosts = host_keys(build)
      keys = stand.waitlist |> Map.keys() |> Enum.reject(&(&1 in hosts))

      if keys != [] and Autogenesis.Words.on?(build, "arc.waitlist_closed") do
        line =
          Autogenesis.Words.text(build, "arc.waitlist_closed", %{
            "title" => build.title || "Your event",
            "host" => Autogenesis.HostAudience.host_name(build.owner_id)
          })
        deliver(build, line, only_keys: keys)
        waitlist_closed_sent(build, length(keys), if(build.lifecycle == "recurring", do: "series_end", else: "dated"))
      end

      stored = MapSet.put(stored, stamp)
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(stored)})
      stored
    else
      _ -> stored
    end
  rescue
    e ->
      Logger.warning("LifecycleSweeper: waitlist line failed for build #{build.id}: #{Exception.message(e)}")
      fired_set(build.id)
  end

  @doc """
  UX-AUDIT-4 M1: what the people still waiting hear when a series' round
  rolls over and the line is cleared – "no spot opened", then the round's own
  "the waitlist starts fresh" – as ONE message: `{text, closed?}`, where
  `closed?` says the "no spot opened" half is in it (for the funnel), or nil
  when the host switched both off. That half is a countdown line, so it also
  goes quiet with the countdown.
  """
  #
  # `room?` is the new round measured AFTER the regulars are seated (audit
  # review, Sep 19 2026): with a seat really there, "no spot opened" is simply
  # untrue and only the round's own "the waitlist starts fresh" is sent.
  def round_waitlist_line(build, room? \\ false) do
    title = build.title || "the event"

    closed =
      if not room? and arc_on?(build) and Autogenesis.Words.on?(build, "arc.waitlist_closed"),
        do: Autogenesis.Words.text(build, "arc.waitlist_closed", %{"title" => title, "host" => Autogenesis.HostAudience.host_name(build.owner_id)})

    round =
      if Autogenesis.Words.on?(build, "round.waitlist"),
        do: Autogenesis.Words.text(build, "round.waitlist", %{"title" => title})

    case Enum.reject([closed, round], &is_nil/1) do
      [] -> nil
      parts -> {Enum.join(parts, " "), is_binary(closed)}
    end
  end

  @doc "The funnel row for a \"no spot opened\" send (`kind`: dated | series_end | round)."
  def waitlist_closed_sent(build, people, kind) do
    Autogenesis.Funnel.track("waitlist_closed_sent", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{"people" => people, "kind" => kind}
    })
  end

  defp arc_on?(build) do
    Autogenesis.Running.arc_setting_on?(Sandbox.Store.get_raw(build.id, Autogenesis.Running.arc_key(), nil))
  rescue
    _ -> true
  end

  # UX-AUDIT M4 — THE REVEAL. A host can hold the street back until a set
  # time ("the address at 6 PM"); the gate opened on the dot and nothing
  # happened: an open page stayed locked until somebody reloaded it, and
  # nobody was told. For a secret-location night the reveal IS the moment.
  #
  # Once per declared instant ("reveal:<iso>", so moving the reveal fires it
  # again), and only within a day of it — a host who sets a time that has
  # already passed is not announcing anything. Every open page is re-sent its
  # details (each socket re-gated for its own viewer), and the people the gate
  # now admits get the sentence with the street. Stamped even when the
  # countdown is off, so switching it back on does not fire a stale reveal.
  defp maybe_reveal(build, now, stored, arc?) do
    with %DateTime{} = at <- Autogenesis.GuestPrivacy.reveal_at(build),
         true <- DateTime.compare(now, at) != :lt,
         true <- DateTime.diff(now, at, :second) < 86_400,
         stamp = "reveal:" <> DateTime.to_iso8601(at),
         false <- MapSet.member?(stored, stamp) do
      stored = MapSet.put(stored, stamp)
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(stored)})

      AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, build})

      if arc? and Autogenesis.Words.on?(build, "arc.reveal") do
        line =
          Autogenesis.Words.text(build, "arc.reveal", %{"title" => build.title || "Your event"}) <>
            place_suffix(build, "d0", true)

        # The reveal is for people who are coming: hosts have it, a "no" does
        # not need the secret street (UX-AUDIT-2 H4).
        # UX-AUDIT-4 M1: and on an event that asks, only the people coming –
        # a street arriving on the waitlist reads as a seat.
        stand = Autogenesis.Attendance.standing(build)
        hosts = host_keys(build) ++ MapSet.to_list(stand.out)

        case {Autogenesis.GuestPrivacy.address_keys(build), stand.split?} do
          {:all, false} ->
            deliver(build, line, except_keys: hosts)

          {set, _} ->
            keys = if set == :all, do: stand.going, else: set
            keys = if stand.split?, do: MapSet.intersection(keys, stand.going), else: keys

            case keys |> MapSet.to_list() |> Enum.reject(&(&1 in hosts)) do
              # Never an empty `only_keys` – it would reach everyone.
              [] -> :ok
              keys -> deliver(build, line, only_keys: keys)
            end
        end
      end

      stored
    else
      _ -> stored
    end
  rescue
    e ->
      Logger.warning("LifecycleSweeper: reveal failed for build #{build.id}: #{Exception.message(e)}")
      stored
  end

  # THE GUEST LIST'S REVEAL (owner, Sep 27 2026). The address's twin above,
  # with one difference: nobody is told. The names appear on every open page
  # (each socket re-gated for its own viewer by `{:details_changed, _}`), and
  # whether to tell people "see who's coming" is the host's – the desk offers
  # it (`Watchers.list_revealed/3`). Once per declared instant, within a day
  # of it, so moving the reveal fires it again.
  defp maybe_list_reveal(build, now, stored) do
    with %DateTime{} = at <- Autogenesis.GuestPrivacy.list_reveal_at(build),
         true <- DateTime.compare(now, at) != :lt,
         true <- DateTime.diff(now, at, :second) < 86_400,
         stamp = "list_reveal:" <> DateTime.to_iso8601(at),
         false <- MapSet.member?(stored, stamp) do
      stored = MapSet.put(stored, stamp)
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(stored)})
      AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:details_changed, build})
      stored
    else
      _ -> stored
    end
  rescue
    e ->
      Logger.warning("LifecycleSweeper: list reveal failed for build #{build.id}: #{Exception.message(e)}")
      stored
  end

  @doc false
  # " · Rosa's, 12 Main St · Gate code 4417" for a reader the address gate
  # admits, " · Rosa's" for one it does not; "" off the day-before and the
  # day itself, and wherever the event has no place. The arrival note travels
  # with the street and never ahead of it (EventContext's rule). A
  # several-day event's daily line is a day-of line too, so it carries it.
  def place_suffix(build, stamped, full?) do
    key = stamped |> to_string() |> String.split(":", parts: 2) |> hd()
    loc = if is_map(Map.get(build, :location)), do: build.location, else: %{}
    name = present(loc["name"] || loc[:name])
    street = present(loc["address"] || loc[:address])
    note = present(Map.get(build, :arrival_note))

    parts =
      cond do
        key not in ~w(d0 d1 daily) -> []
        full? -> [Enum.join(Enum.reject([name, street], &is_nil/1), ", "), note]
        true -> [name]
      end

    case Enum.reject(parts, &(is_nil(&1) or &1 == "")) do
      [] -> no_place_suffix(build, key)
      ps -> " · " <> Enum.join(ps, " · ")
    end
  end

  # UX-AUDIT-8 H1 – THE GUEST'S HALF. An empty string here is how "Taco night
  # is tomorrow" went out to thirty people with no way to tell whether that was
  # an event with a known venue or an event with none. Nobody was alarmed on
  # either side of it: the host had stopped seeing the desk row and the guest
  # was never told there was anything to see.
  #
  # Silence is what puts somebody outside a door, which is the same reading
  # `Announce` already makes about a cancellation, so the line says it.
  #
  # ONLY when the platform itself considers the place outstanding:
  # `SetupFacts.missing/1` returns "place" for an event that GATHERS and is
  # IN PERSON, so an online event, a goal and a record never reach this – and
  # an event whose venue is deliberately a secret still has a venue written
  # down, so it does not either. One sentence, no blame, and the one thing a
  # guest can actually do about it.
  defp no_place_suffix(build, key) do
    if key in ~w(d0 d1) and "place" in Autogenesis.SetupFacts.missing(build) do
      " · the host hasn't posted the address yet"
    else
      ""
    end
  rescue
    _ -> ""
  end

  defp present(v) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      s -> s
    end
  end

  defp present(_), do: nil

  # The member keys `notify_all` compares `except_keys` against are the account
  # ids as strings (`to_string(uid)`), and HostNotify.hosts reaches exactly
  # this set — the owner plus co-hosts.
  defp host_keys(build) do
    [build.owner_id | Autogenesis.Sandbox.cohost_user_ids(build.id)]
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.map(&to_string/1)
  rescue
    _ -> if is_integer(build.owner_id), do: [to_string(build.owner_id)], else: []
  end

  # `deliver_arc/5`'s exclusions are the hosts AND the people who declined; a
  # host who took something on keeps their own sentence, a "no" does not.
  defp host_key?(build, key), do: to_string(key) in host_keys(build)

  # The day-before line's commitments: the FIRST day's (a timed item on a
  # later day of a several-day event is that day's – DAYS-AND-SLOTS-PLAN §B6).
  defp commitments(build, today) do
    facts = Autogenesis.EventBrief.build(build.id, today: today)
    Autogenesis.Commitments.people(facts, Map.get(facts, :next_date))
  rescue
    _ -> []
  end

  defp deliver(build, message, opts \\ []) do
    context = %{
      "caller_id" => build.owner_id,
      "build_id" => build.id,
      "is_owner" => true,
      "automation" => true,
      "suppress_triggers" => true,
      "source" => "lifecycle"
    }

    action =
      %{"type" => "notify_all", "message" => message, "written_by" => "mimi"}
      |> maybe_keys("only_keys", opts[:only_keys])
      |> maybe_keys("except_keys", opts[:except_keys])
      |> then(&if(is_binary(opts[:image]), do: Map.put(&1, "image", opts[:image]), else: &1))

    ActionExecutor.execute(action, %{}, context)

    # A personalised d1 is several sends and ONE thing that happened, so the
    # split writes its own single entry and these stay quiet.
    if Keyword.get(opts, :log, true) do
      Autogenesis.AutomationLog.record("lifecycle_fire", %{
        build_id: build.id,
        user_id: build.owner_id,
        detail: %{"message" => String.slice(message, 0, 200)}
      })
    end
  rescue
    e ->
      Logger.error("LifecycleSweeper: deliver failed for build #{build.id}: #{Exception.message(e)}")
  end

  defp maybe_keys(action, _field, nil), do: action
  defp maybe_keys(action, _field, []), do: action
  defp maybe_keys(action, field, keys) when is_list(keys), do: Map.put(action, field, keys)
  defp maybe_keys(action, _field, _), do: action

  # GAP-PLAN B2 — the arc is the floor, the Blast is the host. At the same
  # milestones the platform arc fires, the OWNER gets a push: "Game night is
  # tomorrow — blast a reminder?" One tap opens the composer prefilled
  # (data.kind = "blast_suggested", data.prefill). Suggested, never automatic,
  # so the host's voice stays human. Pre-read in the timeline? No — it needs
  # the badge; it's a nudge to act, not a log line.
  @doc false
  def suggestion_for(milestone_key, title) do
    t = title || "Your event"

    case milestone_key do
      # "Blast" is the host's word for it (owner, Sep 29 2026 – reversing the
      # Sep 28 walk's "Send everyone"; every door to the composer says Blast).
      "d7" -> {"#{t} is a week out – blast everyone the details?", "One week to go until #{t}! Here's what to know: "}
      "d1" -> {"#{t} is tomorrow – blast a reminder?", "Reminder: #{t} is tomorrow! "}
      "d0" -> {"#{t} is today – blast a heads-up?", "It's today! #{t} – see you there. "}
      "wrap" -> {"#{t} just happened – blast a thank-you?", "Thanks for coming to #{t}! Drop your photos and settle up while it's fresh. "}
      _ -> nil
    end
  end

  defp suggest_blast(build, stamped, today) do
    key = stamped |> String.split(":", parts: 2) |> hd()

    case {build.owner_id, suggestion_for(key, build.title)} do
      {owner_id, {headline, prefill}} when is_integer(owner_id) ->
        # HOST-PLAN §3c/§3d: at d1 and wrap the push IS the brief when the
        # brief has anything to say — "12 going · 3 haven't answered ·
        # dessert unclaimed" — and its tap opens the assistant with the
        # manager question pre-asked. The generic "blast a reminder?" nudge
        # stays as the fallback. §1d: at d1 with unanswered guests, the
        # blast prefill targets not_responded (the chase).
        {headline, data} = manager_nudge(build, key, headline, prefill, today)

        notify_owner(build, headline, data)

      _ ->
        :ok
    end
  rescue
    e ->
      Logger.warning("LifecycleSweeper: blast suggestion failed for build #{build.id}: #{Exception.message(e)}")
  end

  @doc false
  def manager_nudge(build, key, headline, prefill, today \\ nil)

  def manager_nudge(build, key, headline, prefill, today) when key in ["d1", "wrap"] do
    # The brief must be computed against the OWNER's day, not UTC's. Every
    # other day decision in this worker goes through owner_day/2; this one
    # did not, so near midnight the d1 push could carry a brief whose
    # days_to_go — and therefore whose whole phase — was off by one.
    facts = Autogenesis.EventBrief.build(build.id, today: today || Date.utc_today())
    body = Autogenesis.EventBrief.push_body(facts, build)
    n = Map.get(facts, :not_responded, 0)
    t = build.title || "Your event"

    base = %{"kind" => "blast_suggested", "prefill" => prefill, "milestone" => key}

    # ASKING-PLAN §3: while Mimi is asking the people who haven't answered,
    # the day-before push does not aim the host's composer at them too.
    asking? = key == "d1" and n > 0 and Autogenesis.AutoChase.on?(build.id)
    n = if asking?, do: 0, else: n

    cond do
      asking? and not is_binary(body) ->
        {"#{t} is tomorrow – #{Map.get(facts, :not_responded, 0)} still haven't answered. Mimi has been asking them for you.",
         %{"kind" => "manager_brief", "milestone" => key, "open" => "desk", "question" => "Who still hasn't answered?"}}

      is_binary(body) and key == "d1" ->
        {"#{t} is tomorrow – #{body}",
         %{
           "kind" => "manager_brief",
           "milestone" => key,
           "brief" => body,
           "open" => "desk",
           "question" => "What should I do before tomorrow?",
           "prefill" => if(n > 0, do: "Quick nudge – #{t} is tomorrow and we haven't heard from you yet. Are you in? ", else: prefill),
           "audience" => if(n > 0, do: "not_responded", else: "everyone")
         }}

      is_binary(body) and key == "wrap" ->
        {"That's a wrap on #{t} – #{body}",
         %{
           "kind" => "manager_brief",
           "milestone" => key,
           "brief" => body,
           "open" => "desk",
           "question" => "How did it go, and what's left to wrap up?",
           "prefill" => prefill,
           "audience" => "going"
         }}

      n > 0 and key == "d1" ->
        {"#{t} is tomorrow – #{n} haven't answered. Nudge them?",
         Map.merge(base, %{
           "audience" => "not_responded",
           "prefill" => "Quick nudge – #{t} is tomorrow and we haven't heard from you yet. Are you in? "
         })}

      true ->
        {headline, base}
    end
  rescue
    _ -> {headline, %{"kind" => "blast_suggested", "prefill" => prefill, "milestone" => key}}
  end

  def manager_nudge(_build, key, headline, prefill, _today),
    do: {headline, %{"kind" => "blast_suggested", "prefill" => prefill, "milestone" => key}}

  # A push + in-app nudge to the OWNER (and co-hosts — they run the event
  # too). `data` rides to the client: kind "blast_suggested" opens the
  # composer prefilled; kind "manager_brief" opens the assistant with the
  # question pre-asked.
  defp notify_owner(build, headline, data), do: Autogenesis.HostNotify.hosts(build, headline, data)

  defp time_suffix(build, stamped) do
    [key | rest] = String.split(stamped, ":", parts: 2)

    # UX-AUDIT-2 M2: an online event's reminder names its zone ("at 7 PM CDT").
    day =
      with [iso] <- rest,
           {:ok, d} <- Date.from_iso8601(iso) do
        d
      else
        _ -> nil
      end

    time =
      case {Autogenesis.ShareCopy.time_phrase(Map.get(build, :start_time), nil), Autogenesis.ShareCopy.zone_label(build, day)} do
        {t, z} when is_binary(t) and is_binary(z) -> t <> " " <> z
        {t, _} -> t
      end

    case {key, time} do
      {k, t} when k in ["d0", "d1"] and is_binary(t) -> " at #{t}" <> kickoff_suffix(build)
      {k, _} when k in ["d0", "d1"] -> kickoff_suffix(build)
      _ -> ""
    end
  end

  # LIVE-DATA-PLAN §4: a watch party's countdown names the kickoff, read off
  # the cached conditions (`Conditions.match/3`) and only when the fixture is
  # on the event's day at a known venue clock. Nothing cached → nothing added.
  defp kickoff_suffix(build) do
    case Autogenesis.Conditions.for_build(build)["match"] do
      %{"on_event_day" => true, "kickoff" => k} when is_binary(k) ->
        case Autogenesis.ShareCopy.time_phrase(k, nil) do
          t when is_binary(t) -> " – kickoff #{t}"
          _ -> ""
        end

      _ ->
        ""
    end
  rescue
    _ -> ""
  end

  # The itinerary is the Agenda: on the day itself the push names what the
  # day opens with ("— first up: Judging at 11 AM"), read through the page's
  # declared "agenda" pointer. Nothing declared → nothing added.
  defp agenda_suffix(build, "d0:" <> _, %Date{} = event_date) do
    build |> Autogenesis.Agenda.items() |> Autogenesis.Agenda.first_up_suffix(event_date)
  rescue
    _ -> ""
  end

  defp agenda_suffix(_build, _stamped, _date), do: ""

  # ── the asks (ASKING-PLAN) ────────────────────────────────────────────────

  # Coming up's view of the asks: the schedule's moments inside the window
  # that have not gone, each with the words it will send. The same pure
  # pieces the send uses, so Coming up can never promise an ask that will not
  # go or miss one that will. Works for an event with no date too (a vote).
  defp upcoming_asks(build, today, days, fired, times) do
    if Autogenesis.AutoChase.on?(build.id) do
      row = Autogenesis.AutoChase.get(build.id) || %{}
      last = Date.add(today, days)

      main = planned_asks(build, Autogenesis.AskSchedule.inputs(build, today, row), row, today, last, times)
      # THE PLACE VOTE'S ASKS (owner, Sep 25 2026), beside the event's own.
      # On a day both go, somebody owed both gets one message – said on the
      # place's line, so Coming up never reads as two messages to one person.
      place = planned_asks(build, Autogenesis.AskSchedule.place_inputs(build, today, row), row, today, last, times)
      joint_days = MapSet.new(main, & &1.date)

      place =
        Enum.map(place, fn a ->
          if MapSet.member?(joint_days, a.date),
            do: %{a | audience: a.audience <> " – one message with the ask above for anyone owed both"},
            else: a
        end)

      (main ++ place) |> Enum.reject(&MapSet.member?(fired, &1.key))
    else
      []
    end
  rescue
    _ -> []
  end

  defp planned_asks(build, %{} = inputs, row, today, last, times) do
    inputs
    |> Autogenesis.AskSchedule.plan(Autogenesis.AutoChase.effective_row(build, row, inputs.kind))
    |> Enum.filter(&(Date.compare(&1.date, today) != :lt and Date.compare(&1.date, last) != :gt))
    |> Enum.map(fn ask ->
      %{
        key: Autogenesis.AutoChase.stamp(ask, inputs),
        job: "chase",
        moment: ask.moment,
        date: ask.date,
        minute: Autogenesis.MessageTimes.minute(times, "ask:" <> ask.moment, slot_minute("chase", build)),
        moved: ask.placed or Autogenesis.MessageTimes.moved?(times, "ask:" <> ask.moment),
        title: Autogenesis.AutoChase.line(build, ask, inputs),
        words_id: Autogenesis.AutoChase.words_id(ask.moment, ask.kind),
        audience: ask_audience(ask)
      }
    end)
  end

  defp planned_asks(_build, _inputs, _row, _today, _last, _times), do: []

  defp ask_audience(%{kind: :vote}), do: "whoever hasn't voted"
  defp ask_audience(%{kind: :place}), do: "whoever hasn't voted on the place"
  defp ask_audience(%{moment: "last"}), do: "whoever hasn't answered, and the maybes"
  defp ask_audience(_), do: "whoever hasn't answered"

  @doc false
  # The asks due today, sent. `row` is the asking row the batch already read
  # (nil reads it). Returns the fired set with each ask's stamp added, sent or
  # not – a moment is asked once.
  #
  # CHEAP ON A QUIET DAY: the batch already read the row (`:unread` reads it
  # here), and the page (its RSVP, its PlaceVote) and the job's pause are only
  # looked at once something is actually due today.
  def maybe_ask(build, today, fired, row \\ :unread, clock \\ nil) do
    row = if row == :unread, do: Autogenesis.AutoChase.get(build.id) || %{}, else: Autogenesis.AutoChase.from_row(row) || %{}

    # The event's own ask and the place vote's (owner, Sep 25 2026), each
    # `[{ask, inputs}]` – at most one moment of each a day. UX-AUDIT-12 M2:
    # with a `clock` (`{now_minute, times, default}`), a moment whose time
    # has not come yet today waits – unstamped – for a later sweep.
    due =
      (main_due(build, today, fired, row) ++ place_due(build, today, fired, row))
      |> Enum.filter(fn {ask, _} -> ask_time_come?(ask, clock) end)

    # The host may have stopped or rewritten an ask from Coming up.
    going =
      for {ask, inputs} <- due,
          (gate = Autogenesis.Intents.gate(build, ask.stamp)) != :stop do
        words = if match?({:go, _}, gate), do: elem(gate, 1), else: Autogenesis.AutoChase.line(build, ask, inputs)
        %{ask: ask, inputs: inputs, words: words, bid: Autogenesis.SentMessages.new_id()}
      end

    results =
      case going do
        # ONE MESSAGE A MOMENT: both on one day go together.
        [%{ask: %{kind: k}} = main, %{ask: %{kind: :place}} = place] when k != :place ->
          build
          |> Autogenesis.AutoChase.send_together({main.ask, main.words}, {place.ask, place.words},
            broadcast_ids: %{main.ask.stamp => main.bid, place.ask.stamp => place.bid}
          )
          |> Enum.zip([main, place])
          |> Enum.map(fn {{_ask, result}, g} -> {g, result} end)

        _ ->
          Enum.map(going, fn g -> {g, Autogenesis.AutoChase.send(build, g.ask, g.words, broadcast_id: g.bid)} end)
      end

    Enum.each(results, fn
      {g, {:ok, reached}} -> record_ask(build, g, reached)
      _ -> :ok
    end)

    # A moment is asked once, sent or not.
    Enum.reduce(due, fired, fn {ask, _}, acc -> MapSet.put(acc, ask.stamp) end)
  rescue
    e ->
      Logger.warning("LifecycleSweeper: asking failed for build #{build.id}: #{Exception.message(e)}")
      fired
  end

  defp ask_time_come?(_ask, nil), do: true

  defp ask_time_come?(%{moment: moment}, {now_minute, times, default}),
    do: now_minute >= Autogenesis.MessageTimes.minute(times, "ask:" <> moment, default)

  # The event's own ask (the RSVP's or the date vote's).
  defp main_due(build, today, fired, row) do
    with %{} = inputs <- Autogenesis.AskSchedule.inputs(build, today, row, check_rsvp: false),
         [_ | _] <- Autogenesis.AutoChase.due(inputs, row, today, fired),
         true <- inputs.kind == :vote or Autogenesis.AskSchedule.asks?(build),
         true <- Autogenesis.AutoChase.on?(build.id),
         # The asks' own switches (their lines in the countdown's words),
         # read only now that something is due.
         row = Autogenesis.AutoChase.effective_row(build, row, inputs.kind),
         [_ | _] = due <- Autogenesis.AutoChase.due(inputs, row, today, fired) do
      Enum.map(due, &{&1, inputs})
    else
      _ -> []
    end
  end

  # The same, for the place vote: the page is read for its PlaceVote only
  # once one of its asks is due.
  defp place_due(build, today, fired, row) do
    with %{} = inputs <- Autogenesis.AskSchedule.place_inputs(build, today, row, check_page: false),
         [_ | _] <- Autogenesis.AutoChase.due(inputs, row, today, fired),
         true <- Autogenesis.PlaceVote.open?(build),
         true <- Autogenesis.AutoChase.on?(build.id),
         row = Autogenesis.AutoChase.effective_row(build, row, :place),
         [_ | _] = due <- Autogenesis.AutoChase.due(inputs, row, today, fired) do
      Enum.map(due, &{&1, inputs})
    else
      _ -> []
    end
  end

  defp record_ask(build, %{ask: ask, inputs: inputs, words: words, bid: bid}, reached) do
    who =
      case ask.kind do
        :vote -> "hadn't voted"
        :place -> "hadn't voted on the place"
        _ -> "hadn't answered"
      end

    Autogenesis.Intents.record_sent(build, ask.stamp, %{
      job: "chase",
      title: "An ask to whoever #{who}",
      words: words,
      audience: "whoever #{who}",
      recipients: reached,
      broadcast_id: bid,
      result: "Asked #{reached} who #{who}"
    })

    notify_owner(build, "Mimi asked #{reached} who #{who} about #{build.title}.", %{
      "kind" => "auto_chase_sent",
      "milestone" => ask.moment,
      "open" => "desk"
    })

    Autogenesis.Funnel.track("ask_sent", %{
      user_id: build.owner_id,
      build_id: build.id,
      props: %{
        "moment" => ask.moment,
        "kind" => Atom.to_string(ask.kind),
        "runway" => if(inputs[:answer_by], do: Date.diff(inputs.answer_by, inputs.start), else: nil),
        "reached" => reached,
        "placed" => ask.placed,
        "archetype" => Autogenesis.Archetype.for_build(build) || "",
        "lifecycle" => build.lifecycle || ""
      }
    })
  end

  # The lifecycle_param as a Date: plain ISO date, or the date half of an
  # ISO datetime. Anything unparseable is skipped (never a crash).
  defp event_date(param) when is_binary(param) do
    case Date.from_iso8601(String.slice(param, 0, 10)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp event_date(_), do: nil

  # "Today" in the OWNER's timezone — the organizer's day decides when
  # "tomorrow" flips. Same owner_tz Store key the join path persists and the
  # ScheduleRunner falls back to; UTC when absent/garbage.
  @doc """
  The occurrence a rollover is due FOR, or nil: the most recent occurrence
  strictly before `today` — looking back at most `lookback` days so a day of
  sweeper downtime doesn't skip a round, and never before `since` (the page's
  creation date, so a page made on Wednesday isn't "rolled over" for a
  Thursday that predates it) — that hasn't been stamped "rollover:<date>".
  Pure — testable without a DB.
  """
  def rollover_due(build, today, fired, since \\ nil, lookback \\ 7)

  # A bare cadence string is accepted for tests and callers without a build.
  def rollover_due(cadence, today, fired, since, lookback) when is_binary(cadence),
    do: rollover_due(%{lifecycle: "recurring", lifecycle_param: cadence}, today, fired, since, lookback)

  def rollover_due(%{} = build, today, fired, since, lookback) do
    build
    |> Autogenesis.Occurrence.past_occurrences(today, since, lookback)
    |> Enum.find(&(not MapSet.member?(fired, "rollover:#{&1}")))
  end

  # ROUNDS-PLAN §2: the round ends by itself only when the host left
  # round_reset on "next_day" (the default). "manual" means the sweeper
  # still stamps passed occurrences (so a later switch back does not fire a
  # backlog of resets) but never rolls over.
  defp maybe_auto_rollover(%{lifecycle: "recurring", lifecycle_param: param} = build, today, fired)
       when is_binary(param) do
    since = build.inserted_at && DateTime.to_date(build.inserted_at)

    case rollover_due(build, today, fired, since) do
      %Date{} = occurrence ->
        # One rollover covers every unstamped occurrence in the window (three
        # missed days of a daily page are one reset, not three), so stamp
        # them all — otherwise the older ones would each fire on later days.
        stamps =
          build
          |> Autogenesis.Occurrence.past_occurrences(today, since, 7)
          |> Enum.filter(&(Date.compare(&1, occurrence) != :gt))
          |> Enum.map(&"rollover:#{&1}")
          |> Kernel.++(replaced_cadence_stamps(build, occurrence))

        # SERIES-END §3: do NOT roll the LAST round over. Rolling archives the
        # round and reseeds the page for the next one — so a finished series
        # would be wiped clean for a round that never comes, and a host opening
        # it would find an empty page instead of how it ended. The stamps are
        # still laid down (below) so nothing re-fires; only the reset is
        # withheld.
        final? =
          case Autogenesis.Occurrence.last_occurrence(build) do
            %Date{} = last -> Date.compare(occurrence, last) != :lt
            nil -> false
          end

        manual? = Map.get(build, :round_reset) == "manual" or final?

        # EVERY series rolls (UX-AUDIT-3 H2): the platform's half of a round –
        # answers, check-ins, the chase, the round number – is the platform's,
        # declared or not. A page's `epochs` block only adds its own state.
        fired =
          if not manual? and Autogenesis.Epochs.has_rounds?(build) do
            case Autogenesis.Epochs.rollover(build.id, "internal", undeclared: :platform, date: Date.to_iso8601(occurrence)) do
              {:ok, _summary} ->
                suggest_next_round(build)
                Enum.reduce(stamps, fired, &MapSet.put(&2, &1))

              # The host started the next one by hand for this meeting: done,
              # not a failure to retry every night.
              {:error, :already_rolled} ->
                Enum.reduce(stamps, fired, &MapSet.put(&2, &1))

              {:error, reason} ->
                Logger.warning("LifecycleSweeper: auto-rollover of build #{build.id} failed: #{inspect(reason)}")
                fired
            end
          else
            # Nothing declared (or manual): stamp anyway so we don't re-decode the AST daily.
            Enum.reduce(stamps, fired, &MapSet.put(&2, &1))
          end

        # A passed override has done its job — clear it so the projection
        # falls back to the cadence (and the host can set the next one).
        clear_passed_override(build, occurrence)
        fired

      nil ->
        fired
    end
  end

  defp maybe_auto_rollover(_build, _today, fired), do: fired

  # SERIES-END §3: say goodbye once, the day after the last meeting.
  #
  # Stamped through the same "lifecycle_fired" set the milestones use, keyed
  # by the last occurrence, so moving the end moves the goodbye rather than
  # silencing it.
  #
  # Takes the stored set and returns it — with the key added when it fired,
  # having written it — so the countdown after it need not read it back.
  defp maybe_series_wrap(build, today, fired) do
    with true <- Autogenesis.Occurrence.ended?(build, today),
         false <- Autogenesis.Announce.cancelled?(build),
         %Date{} = last <- Autogenesis.Occurrence.last_occurrence(build),
         true <- Date.compare(today, last) == :gt,
         key = "series_wrap:#{last}",
         false <- MapSet.member?(fired, key) do
      rounds = Autogenesis.Epochs.round_number(build.id)
      id = if is_integer(rounds) and rounds > 1, do: "arc.series_wrap.rounds", else: "arc.series_wrap.last"

      # Switched off on its own (Sep 17 2026): stamped, not sent.
      if Autogenesis.Words.on?(build, id) do
        deliver(
          build,
          msg_series_wrap(
            build.title || "Your event",
            rounds,
            Autogenesis.Occurrence.round_label(build),
            build
          )
        )
      end

      fired = MapSet.put(fired, key)
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(fired)})
      fired
    else
      _ -> fired
    end
  rescue
    # A raise may land after the write, so the set in hand is not known to be
    # the stored one: after a raise, ask the Store.
    _ -> fired_set(build.id)
  end

  # -- the day after EVERY round (UX-AUDIT-8 H2) -----------------------------
  #
  # A Thursday run club, a monthly book club, a weekly standup. Each round
  # happened, and the day after, nothing was sent. The platform keeps a
  # per-round memory shelf for the event (`Archive.rounds/2`, `Epochs.history/5`
  # slice the album round by round) and in forty weeks it had never once said
  # "add the photos" or "add the notes and the next book". The only wrap a
  # repeating event ever got was the goodbye when the WHOLE SERIES ends, which
  # for most of them is never – so the shelf filled only when somebody thought
  # of it unprompted, and half of what Mimi is for happens after the event.
  #
  # NOT IN THE MILESTONE TABLE, and the reason is mechanical rather than a
  # preference. `due_milestones/5` measures every key off `resolve_event_date/2`,
  # which for a recurring build is `Occurrence.next/2` – the occurrence still
  # to come. The day after Thursday, that is NEXT Thursday, so a "wrap" at
  # d-1 would need `Date.diff` to be -1 against a date six days in the future
  # and could never fire. The wrap counts from the round that CLOSED, so it
  # reads the same thing the rollover reads: `Occurrence.past_occurrences/4`,
  # which already knows that a host override WAS the meeting and that a day
  # past the declared end never was one.
  #
  # The restraint is the arc's own:
  #
  #   * lookback of 1 – only ever yesterday's round. Three days of sweeper
  #     downtime must not fire a stale "that's a wrap" for a night everyone
  #     has already moved on from;
  #   * silent on `daily`, which gets no countdown either (`milestones_for/1`);
  #     a standup does not want a daily "add your files";
  #   * silent once the series has ENDED, where `maybe_series_wrap/3` says the
  #     real goodbye. The two are mutually exclusive on `ended?/2`, so the last
  #     night is wrapped once, not twice;
  #   * one line, switchable on its own like every other arc sentence, and
  #     stamped whether or not it is sent so switching it back on never fires
  #     a backlog.
  @doc """
  The round a wrap is due FOR, or nil: yesterday's occurrence, when this build
  is a repeat that earns one and has not already been wrapped for that day.
  Pure - testable without a DB, for `rollover_due/5`'s reason.
  """
  def round_wrap_due(build, today, fired, since \\ nil) do
    with true <- Map.get(build, :lifecycle) == "recurring",
         true <- round_wrap_cadence?(Map.get(build, :lifecycle_param)),
         false <- Autogenesis.Announce.cancelled?(build),
         false <- Autogenesis.Occurrence.ended?(build, today),
         [%Date{} = closed | _] <- Autogenesis.Occurrence.past_occurrences(build, today, since, 1),
         false <- MapSet.member?(fired, "round_wrap:#{closed}") do
      closed
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp maybe_round_wrap(build, today, fired) do
    since = build.inserted_at && DateTime.to_date(build.inserted_at)

    with %Date{} = closed <- round_wrap_due(build, today, fired, since),
         key = "round_wrap:#{closed}" do
      if Autogenesis.Words.on?(build, "arc.round_wrap") do
        label = build |> Autogenesis.Occurrence.round_label() |> String.downcase()

        line =
          Autogenesis.Words.text(build, "arc.round_wrap", %{
            "title" => build.title || "Your event",
            "round_label" => label
          })

        # The same ask the dated wrap carries, and nobody who said they were
        # not coming to the round that just closed (`stand.out`), for the
        # reason the countdown already leaves them out.
        stand = Autogenesis.Attendance.standing(build)
        deliver(build, line <> after_suffix(build, key), except_keys: MapSet.to_list(stand.out))
      end

      fired = MapSet.put(fired, key)
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(fired)})
      fired
    else
      _ -> fired
    end
  rescue
    _ -> fired_set(build.id)
  end

  @doc false
  # Every cadence that earns a countdown earns a wrap. `daily` earns neither.
  def round_wrap_cadence?(param) when is_binary(param),
    do: String.starts_with?(param, ["weekly:", "biweekly:", "monthly:", "yearly:"])

  def round_wrap_cadence?(_), do: false

  # A SERIES THAT WAS EXTENDED CAN SAY GOODBYE AGAIN.
  #
  # The goodbye is keyed by the last meeting, so moving the end to a new day
  # already earns a new one. What that key cannot tell apart is a host who
  # extends a finished series and later ends it on the SAME last day it had
  # before (clears the end, then puts it back) — the old stamp would silence
  # the second goodbye for a run the guests really did come back for.
  #
  # So while a series is running again, its old goodbye stamps are forgotten.
  # Written only when there is one to drop, which is once per extension, and
  # independent of the arc switch so a host who turns the countdown back on
  # later is not left holding a stale stamp.
  defp forget_series_wrap(build, today, fired) do
    stale = for key <- fired, is_binary(key), String.starts_with?(key, "series_wrap:"), do: key

    if stale != [] and Map.get(build, :lifecycle) == "recurring" and
         not Autogenesis.Occurrence.ended?(build, today) do
      fired = Enum.reduce(stale, fired, &MapSet.delete(&2, &1))
      Sandbox.Store.put_quiet(build.id, "lifecycle_fired", %{"keys" => MapSet.to_list(fired)})
      fired
    else
      fired
    end
  rescue
    _ -> fired
  end

  # What the wrap asks for, if anything. Archetype.afterwards/1 is the table;
  # this is the only place its answer becomes words.
  # Matched on the KEY, with or without its date. The sweep hands this the
  # stamped key ("wrap:2026-09-13"), and the clause used to match only the bare
  # "wrap" — so the photo ask it exists to add never reached a single wrap.
  # UX-AUDIT-8 H2: a round's wrap asks for the same thing an event's does. The
  # `series` archetype's `:files` answer was written for exactly this and, until
  # the round wrap existed, had no wrap that could ever reach it.
  # A ROUND'S WRAP GETS THE ASK AND NOT THE FOLLOW. Mid-series is the wrong
  # moment to offer "hear about their next one" — the next one is already on
  # this person's home, and the offer would repeat every week.
  defp after_suffix(build, "round_wrap" <> _rest), do: memory_ask(build)

  defp after_suffix(build, "wrap" <> rest) when rest == "" or binary_part(rest, 0, 1) == ":" do
    memory_ask(build) <> follow_offer(build)
  end

  defp after_suffix(_build, _stamped), do: ""

  defp memory_ask(build) do
    case Autogenesis.Archetype.afterwards(archetype_of(build)) do
      # The same pair of questions the archive nudge asks, and for the same
      # reason: this is the line that goes to EVERYONE the moment the event is
      # over, so it must not ask for something the page cannot receive.
      :photos -> if Autogenesis.Memories.home?(build), do: " – add the photos you took while they're fresh", else: ""
      # AFTER-PLAN §4. The same pair of questions, a different ask: a book
      # club or a decision rarely has pictures worth chasing, but it nearly
      # always has something somebody took away — the notes, the write-up —
      # and the drop now takes those.
      :files -> if Autogenesis.Memories.home?(build), do: " – add any photos or files from it while they're fresh", else: ""
      _ -> ""
    end
  end

  # UX-AUDIT-9 L1 — THE WRAP NEVER MENTIONED THE ONE THING THAT KEEPS PEOPLE.
  #
  # `HostFollowCard` — "Hear about <host>'s next events" — is live on the page
  # at exactly this moment (the RSVP's closed_reason is "over" for every past
  # event, which is what the card keys on). The wrap goes to EVERYONE who was
  # part of it, including the silent, who on a link event are nearly
  # everybody, and it is the only channel a link guest has. So the one
  # delivery timed to the moment a guest is warmest linked to the offer and
  # never said it was there: a guest who tapped through and scrolled found it,
  # and a guest who read the email and did not tap never learned it existed.
  #
  # ONE SENTENCE, POINTING AT THE CARD, and deliberately not a one-tap follow
  # link in the mail. The public page's own form makes an address CONFIRM
  # before it follows, because anybody can type anybody's; a link in mail that
  # address already received is arguably the same proof, but "arguably" is not
  # the standard for putting somebody on a list. The tap happens on the event,
  # signed in, like every other follow.
  #
  # `HostAudience.host_name/1` NEVER RETURNS "" — it falls back to the words
  # "the host", which is a sentence fragment written for exactly this slot and
  # is what `arc.waitlist_closed` already ships ("Open it to hear about
  # {host}'s next one"). So there is no empty case to guard: an earlier version
  # of this had one and it was dead code claiming to suppress a line it could
  # never see.
  defp follow_offer(build) do
    name = Autogenesis.HostAudience.host_name(Map.get(build, :owner_id))
    ". Want to hear about #{name}'s next one? It's on the event."
  rescue
    _ -> ""
  end

  defp archetype_of(build) do
    (is_map(build) && Map.get(build, :archetype)) || nil
  end

  # The cadence day the override stood in for (Autogenesis.Occurrence
  # excludes it while the override is set; once the override is cleared it
  # would count again) — stamp it with the override's rollover so a meeting
  # that never happened does not fire a second reset.
  defp replaced_cadence_stamps(build, occurrence) do
    with %Date{} = override <- Autogenesis.Occurrence.date_of(Map.get(build, :next_date)),
         true <- Date.compare(override, occurrence) == :eq,
         %Date{} = replaced <- Autogenesis.Occurrence.replaced_day(build) do
      ["rollover:#{replaced}"]
    else
      _ -> []
    end
  end

  # A floating round's day is KEPT after it passes: it is how the projection
  # knows this round already happened (`Occurrence.tba_window/2`), and the
  # next round's day replaces it when it is set.
  defp clear_passed_override(%{lifecycle_param: p}, _occurrence) when p in ["weekly:any", "monthly:any"], do: :ok

  defp clear_passed_override(build, occurrence) do
    case Autogenesis.Occurrence.date_of(Map.get(build, :next_date)) do
      %Date{} = d ->
        if Date.compare(d, occurrence) != :gt do
          case Sandbox.set_next_date(build.id, nil) do
            {:ok, updated} ->
              AutogenesisWeb.BuildChannel.Components.broadcast_build(build.id, {:lifecycle_changed, updated})

            _ ->
              :ok
          end
        end

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  # ROUND-DAY-PLAN §2/§3 — A ROUND THAT ENDED WITH NO DAY. On a series whose
  # day changes, the round (a week, a month) can pass with nobody having set
  # its day: nothing happened, and the record should say so rather than
  # carry the answers into the next round as if it were the same one. It
  # closes as `lapsed` – the same marker a call-off leaves, holding no number
  # – and NOBODY IS TOLD: guests were never given a day, so there is nothing
  # to take back.
  #
  # Only the round just gone, once (`lapse:<first day>`), and never:
  #   * one that happened – its day is in it, or it rolled over;
  #   * one the host called off – that is already on the record;
  #   * the round the event was MADE in – the first week is setup, and a
  #     series created on a Thursday owes nobody a karaoke night that week;
  #   * a series whose rounds the host ends by hand (`round_reset: manual`).
  @doc false
  def lapse_due(build, today, fired) do
    param = Map.get(build, :lifecycle_param)

    with true <- Autogenesis.Occurrence.floating?(build),
         false <- Map.get(build, :round_reset) == "manual",
         {first, _} <- Autogenesis.Cadence.window(param, today),
         {pfirst, plast} = prev <- Autogenesis.Cadence.window(param, Date.add(first, -1)),
         false <- MapSet.member?(fired, "lapse:#{pfirst}"),
         true <- made_before?(build, pfirst),
         false <- ended_before?(build, pfirst),
         false <- happened_in?(build, fired, prev),
         false <- Enum.any?(Autogenesis.Occurrence.skipped(build), &in_range?(&1, pfirst, plast)) do
      pfirst
    else
      _ -> nil
    end
  end

  defp maybe_lapse(build, today, fired) do
    case lapse_due(build, today, fired) do
      %Date{} = first ->
        case Autogenesis.Epochs.close_off(build.id, Date.to_iso8601(first), "lapsed") do
          {:ok, _} ->
            Autogenesis.Funnel.track("round_lapsed", %{
              user_id: build.owner_id,
              build_id: build.id,
              props: %{"cadence" => build.lifecycle_param, "by" => Autogenesis.Sandbox.Build.day_by(build) || ""}
            })

          _ ->
            :ok
        end

        MapSet.put(fired, "lapse:#{first}")

      _ ->
        fired
    end
  rescue
    e ->
      Logger.warning("LifecycleSweeper: lapse check failed for build #{build.id}: #{Exception.message(e)}")
      fired
  end

  defp made_before?(build, %Date{} = day) do
    case Map.get(build, :inserted_at) do
      %DateTime{} = at -> Date.compare(DateTime.to_date(at), day) == :lt
      %NaiveDateTime{} = at -> Date.compare(NaiveDateTime.to_date(at), day) == :lt
      _ -> true
    end
  end

  defp ended_before?(build, %Date{} = day) do
    case Autogenesis.Occurrence.ends_on(build) do
      %Date{} = last -> Date.compare(last, day) == :lt
      _ -> false
    end
  end

  defp happened_in?(build, fired, {pfirst, plast}) do
    in_range?(Map.get(build, :next_date), pfirst, plast) or
      Enum.any?(fired, fn
        "rollover:" <> iso -> in_range?(iso, pfirst, plast)
        _ -> false
      end)
  end

  defp in_range?(iso, first, last) do
    case Autogenesis.Occurrence.date_of(iso) do
      %Date{} = d -> Date.compare(d, first) != :lt and Date.compare(d, last) != :gt
      _ -> false
    end
  end

  defp suggest_next_round(build) do
    next_label =
      case build.lifecycle_param do
        p when is_binary(p) -> Autogenesis.ShareCopy.next_phrase(p)
        _ -> nil
      end

    # In the event's own word for a round ("Meeting", "Week"), as its desk
    # says it – "new round" on a book club that calls them meetings read as
    # somebody else's event (Sep 29 2026).
    noun = build |> Autogenesis.Occurrence.round_label(Autogenesis.Epochs.label_for(build)) |> String.downcase()

    prefill =
      "A new #{noun} of #{build.title || "the event"} is open" <>
        if(next_label, do: " – see you #{next_label}! ", else: "! ")

    headline = "#{build.title || "Your event"} – a new #{noun} has started. Blast the group?"

    if is_integer(build.owner_id) do
      Autogenesis.Notifications.deliver(
        %{
          id: nil,
          user_id: build.owner_id,
          build_id: build.id,
          channels: ["push"],
          display_text: headline
        },
        %{
          rule_id: nil,
          origin: :mine,
          user_id: build.owner_id,
          build_id: build.id,
          topic: "lifecycle",
          message: headline,
          data: %{"kind" => "blast_suggested", "prefill" => prefill, "milestone" => "rollover"}
        }
      )
    end
  rescue
    e -> Logger.warning("LifecycleSweeper: next-round suggestion failed: #{Exception.message(e)}")
  end

  # TWO QUESTIONS, not one. They shared an `if` and should not have.
  #
  #   "Is the date close enough to read the world for?" — the forecast, the
  #   daylight, the air. Seven days, and rightly so: there is no useful
  #   forecast for a party six weeks out.
  #
  #   "Should the manager think about this event today?" — `Care.due?/2`.
  #
  # Answering the second with the first is why a dated event had no manager
  # until d-7: no digest, no autonomous acting, and `quiet_since`'s
  # fourteen-day intent silently capped at seven. Each watcher already
  # carries its own window, so this gate was a redundant second one that
  # only ever suppressed the watchers that did not want it.
  #
  # MULTIDAY-PLAN §2: "close enough" is the SPAN overlapping the next seven
  # days, not the first day being inside them – or a weekend's forecast stops
  # refreshing on its Saturday, while everybody is outdoors. For one day the
  # two tests are the same.
  @forecast_days 7

  defp refresh_conditions(build, today, care_swept, needs_cache) do
    if Autogenesis.Occurrence.span_overlaps?(build, today, @forecast_days) do
      unless Autogenesis.Conditions.fresh?(build, today) do
        Autogenesis.Conditions.refresh(build, today)
      end
    end

    # CARE-PLAN §3d: the watchers run once a day — act on what the host
    # handed to Mimi, digest the rest to the hosts. Idempotent per owner-day
    # (`care_swept`), and `watch_fired` keeps a concern to one push per
    # severity, so the daily call is cheap in sends as well as in noise.
    # The batch's `care_swept` row answers "already done today" without a
    # read; `Care.sweep/2` still checks for itself on the run that sweeps.
    due? = Autogenesis.Care.due?(build, today)

    if due? and not Autogenesis.Care.swept_on?(care_swept, today) do
      Autogenesis.Care.sweep(build, today)
    end

    # UX-AUDIT-11 M2: the manager has stood down, so nothing will write the
    # home's "Waiting on you" for this event again – take its last number off.
    # Only when there is one (read with the batch), so a past event costs
    # nothing on every later morning.
    if not due? and is_map(needs_cache), do: Autogenesis.OpenDecisions.forget(build.id)

    :ok
  rescue
    _ -> :ok
  end

  # THE DAY AND THE HOUR MUST COME OFF ONE CLOCK (audit review, Sep 19 2026).
  # `owner_day/2` below reads only the host's captured offset while
  # `owner_clock/3` prefers the EVENT's zone, so on an event whose zone differs
  # from the host's device the two disagreed: a host in Tokyo with an event in
  # Chicago rolled over to the event's day at 15:00 UTC, where the hour gate
  # read Chicago's 10:00 and let it through – so "🎉 is today" reached every
  # guest at the host's midnight, a day early where the event actually is.
  # That is the very thing M1's hour gate was added to stop. Both dated sweeps
  # now take their date off `owner_clock/3` itself.
  #
  # Over the "owner_tz" row the batch already read (nil when absent). For a
  # sweep with no build in hand (the undated pass, which is about the HOST's
  # own day rather than any event's).
  @doc false
  def owner_day(row, now) do
    minutes =
      case row do
        %{"minutes" => m} when is_integer(m) and abs(m) <= 900 -> m
        _ -> 0
      end

    now |> DateTime.add(minutes * 60, :second) |> DateTime.to_date()
  end

  # ── UX-AUDIT-2 M1: THE HOUR, NOT JUST THE DAY ─────────────────────────────
  #
  # Every milestone fired the first sweep after the owner's midnight: "🎉 is
  # today" buzzed guests at 12:05 AM, the wrap asked for photos while the
  # party was still going, and the host's "RSVPs close tomorrow – nudge them?"
  # arrived at the same hour. The day math above stays as it was (a date is a
  # date); each send now also waits for its slot on the owner's clock.
  #
  # The clock is the event's own zone when it has one – the place the event
  # happens is the better answer than the device the host last opened it on –
  # else the host's captured offset, else UTC.

  @doc false
  def owner_clock(build, row, now) do
    case zone_of(build) do
      tz when is_binary(tz) ->
        case DateTime.shift_zone(now, tz) do
          {:ok, local} -> DateTime.to_naive(local)
          _ -> offset_clock(row, now)
        end

      _ ->
        offset_clock(row, now)
    end
  end

  defp offset_clock(row, now) do
    minutes =
      case row do
        %{"minutes" => m} when is_integer(m) and abs(m) <= 900 -> m
        _ -> 0
      end

    now |> DateTime.add(minutes * 60, :second) |> DateTime.to_naive()
  end

  defp zone_of(build) do
    case Map.get(build || %{}, :time_zone) do
      tz when is_binary(tz) and tz != "" -> tz
      _ -> nil
    end
  end

  @doc """
  The minute of the owner's day a send may go out from — pure, so the slots
  are pinned without a clock.

    * a week out and the day before: 10 AM;
    * the day itself: 9 AM, or three hours before a start earlier than noon
      (a 10 AM brunch hears at 7), never before 6 AM;
    * the day after (the wrap and its photo ask): noon;
    * the host's own nudges ride the milestone they belong to;
    * "RSVPs close tomorrow": 10 AM; the close itself: 8 AM.
  """
  def slot_minute(key, build \\ %{})

  # ASKING-PLAN §3: with the plan for tomorrow handed to Mimi (5 PM), the
  # day-before line waits until just after it – so it can stand down for the
  # people the plan already told, and still go if the plan did not.
  def slot_minute("d1", %{id: id} = build) when is_integer(id) do
    if Autogenesis.Manager.handed_over?(build, "roundup"), do: 17 * 60 + 15, else: 10 * 60
  end

  def slot_minute(key, _build) when key in ["d7", "d1", "rsvp_d1", "chase"], do: 10 * 60
  def slot_minute("wrap", _build), do: 12 * 60
  def slot_minute("rsvp_close", _build), do: 8 * 60
  def slot_minute("care", _build), do: 9 * 60

  def slot_minute("d0", build) do
    case start_minute(Map.get(build || %{}, :start_time)) do
      m when is_integer(m) -> m |> Kernel.-(180) |> min(9 * 60) |> max(6 * 60)
      _ -> 9 * 60
    end
  end

  # MULTIDAY-PLAN: the daily line is each later day's "is today", timed off
  # that day's first item (the sweep hands its clock in as `start_time`).
  def slot_minute("daily", build), do: slot_minute("d0", build)

  # UX-AUDIT-4 M1: "no spot opened" is the morning after – before the wrap,
  # which it is not part of.
  def slot_minute("waitlist_closed", _build), do: 9 * 60

  def slot_minute(_key, _build), do: 0

  defp start_minute(hhmm) when is_binary(hhmm) do
    case Regex.run(~r/^(\d{1,2}):(\d{2})/, String.trim(hhmm)) do
      [_, h, m] -> String.to_integer(h) * 60 + String.to_integer(m)
      _ -> nil
    end
  end

  defp start_minute(_), do: nil

  @doc false
  def in_slot?(key, build, %NaiveDateTime{} = local, times \\ %{}),
    do: local.hour * 60 + local.minute >= Autogenesis.MessageTimes.minute(times, key, slot_minute(key, build))

  defp fired_set(build_id) do
    build_id |> Sandbox.Store.get_raw("lifecycle_fired", nil) |> fired_from()
  end

  # An absent row reads as the empty set, exactly as the per-event read did.
  defp fired_from(%{"keys" => list}) when is_list(list), do: MapSet.new(list)
  defp fired_from(_), do: MapSet.new()
end
