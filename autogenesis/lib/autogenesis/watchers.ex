defmodule Autogenesis.Watchers do
  @moduledoc """
  CARE-PLAN §3 — the manager as WATCHERS.

  Each watcher is a pure function from the brief's facts (EventBrief.assemble
  output, which already folds in the roster's needs and the world readers)
  to zero or more CONCERNS. The desk, the day-before push, the assistant's
  prompt and the daily digest are all views over the concern list; the
  "Let Mimi handle it" toggles (Autogenesis.Care) act on the same shape.

  A concern:

      %{
        id:        "coverage:vegetarian",          # stable → dedup / re-fire key
        family:    "coverage",                     # the toggle it belongs to
        severity:  :info | :attention | :urgent,
        about:     :everyone | :hosts | [member_key],
        title:     "A vegetarian is coming – no veggie main claimed",
        detail:    "Priya. The bring list has no vegetarian dish.",
        proposal:  %{kind: :blast | :chat | :details | :review_photos | :open_orders | :none,
                     audience: "everyone" | "going" | "not_responded" | nil,
                     topic: "needs" | "weather" | …,        # NudgeDrafter topic
                     draft: "…",                             # the fallback text
                     voice: :host | :mimi},
        icon:      "cloud-rain"                    # desk bubble
      }

  THE RULES. Mimi proposes; the host sends — a concern's proposal is a
  button the host taps, and the only sends that happen without a tap are
  the ones a host approved once per family (Care). A name next to a need
  goes to hosts only: no concern text that reaches guests ever names a
  person's need. Conditions speak for outdoor/mixed events only, except a
  holiday, which is a fact about the day for everyone.
  """

  alias Autogenesis.Needs

  @severity_rank %{info: 0, attention: 1, urgent: 2}

  @doc "Every watcher, in the order concerns are shown when severities tie."
  def watchers do
    [
      # ANNOUNCE-PLAN §1: the host moved it and the guests do not know. First
      # in the list because it is the only concern about something the host
      # DID rather than something that happened to the event, and because it
      # is the one thing an event platform cannot afford to be wrong about.
      &announce/3,
      # UX-AUDIT-6 M6: the page's schedule moved (dinner from 7 to 8).
      &schedule_changed/3,
      # The page's own words still name the old day (walk, Sep 28 2026):
      # beside the move it follows, because a guest reading "every Thursday"
      # turns up on the wrong day however right the when-line is.
      &page_day/3,
      # ARC: the manager's first word. Listed first because on a brand new
      # event it is the only thing Mimi has to say, and it is the one row
      # that explains what all the others are for.
      &hello/3,
      # THE FLOOR: it may not be happening at all. Ahead of every other problem
      # watcher because "is this on" outranks "will it rain" -- a host reading
      # one row should read this one.
      &shortfall/3,
      # UX-AUDIT-9 H1: THE CEILING, directly under the floor, because they are
      # the same fact read from the two ends and a host who set a number cares
      # about both. It is the one row here that is good news, which is why it
      # sits with the problems rather than down with `roundup`: the moment the
      # target is passed is not a thing to mention tomorrow.
      &met/3,
      # UX-AUDIT-8 H1: it is happening, and nobody can find it. Directly under
      # the floor because "is this on" and "can anyone get there" are the same
      # size of problem, and every watcher below assumes the answer to both.
      &setup/3,
      # ROUND-DAY-PLAN: a series whose day changes, and this round has none
      # yet – set it, or lock in the vote. Beside `setup` because it is the
      # same kind of fact: the one thing this round cannot happen without.
      &round_day/3,
      # THE PLACE VOTE (owner, Sep 25 2026 – a platform primitive "including
      # having a watcher over it"): the group is picking where, and the day is
      # coming. Beside `round_day` because it is the same kind of fact – the
      # one thing the event cannot happen without, still a vote.
      &place_vote/3,
      # LIVE-DATA-PLAN §4: the match a watch party is built around moved, was
      # called off, or kicks off before the party starts.
      &fixture/3,
      &weather/3,
      &heat/3,
      &daylight/3,
      &coverage/3,
      &access/3,
      &questions/3,
      &collision/3,
      # PHASE-PLAN §2: nobody has a way of getting there.
      &transport/3,
      &asks/3,
      # GUESTS §1: somebody is bringing a head nobody has a name for.
      &guest_names/3,
      &seat_opened/3,
      # Somebody asked to join an event they can't open (walk, Journey 67:
      # the request was an Alert on home, never on the event).
      &join_requests/3,
      # PHOTO APPROVAL: pictures the host has not let through yet.
      &photos_waiting/3,
      # UX-AUDIT-6 M2 – EVERYTHING TO LOOK AT, ONE ROW: the chat's reports,
      # photos, guestbook entries and reviews somebody asked about, and what
      # Mimi flagged on "Tell me". One row per ITEM used to crowd the desk the
      # moment an event had a few; the review screen holds them now, and this
      # row opens it. `reported_messages/3` and `screened/3` below still word
      # each item – for that screen (`EventBrief.review_rows/1`).
      &to_review/3,
      # (`quiet_since/3` – "N haven't answered · quiet for N days", with a
      # send on Handle it – RETIRED by ASKING-PLAN, Sep 25 2026: its send is
      # the asks' schedule now, and its telling was the desk's own "haven't
      # answered · No new answers in a few days" row, twice.)
      # PUBLIC-PAGE-PLAN: a host with a public page, and an event that looks
      # ready for it but is not on it. A suggestion, never a problem – after
      # every watcher that is about something wrong.
      &public_page/3,
      # SETTINGS ON THE DESK (owner, Sep 27 2026): two Settings choices the
      # desk had no reading of. Suggestions, beside the public page's – after
      # every watcher that is about something wrong.
      &invites/3,
      &arrival/3,
      &pay_nowhere/3,
      &list_revealed/3,
      # GOOD-CASE §1: the ordinary state of an event that is going fine. LAST of
      # the substantive watchers on purpose — everything above it is a problem,
      # and if any of them fired, that is the thing to say tomorrow, not this.
      # UX-AUDIT-2 M4: the maybes, asked to decide a few days out. Before the
      # roundup, because a headcount with nine unknowns in it is a problem the
      # plan for tomorrow is about to inherit.
      &maybes/3,
      &roundup/3,
      # GOOD-CASE §2: the four people who took something on, each reminded of
      # their own thing. AFTER the roundup deliberately — a host who does one
      # thing the day before should send everyone the plan, and this is the
      # follow-on for the people who promised something inside it.
      &nudge/3,
      # RUNNING-PLAN §3: the host's OWN alerts, answered. Listed after the
      # platform's watchers because Mimi's own concerns are about problems and
      # this is about a question the host asked; if both have something to say,
      # the problem is the thing to read first.
      &own_alert/3,
      # SERIES-END: the one coming up is the LAST one. Registered beside the
      # closing word because it is the same arc seen from the other side, and
      # after every problem watcher because "this is the last one" is news
      # about a series that is going fine.
      &last_round/3,
      # ARC: the manager's last word, once, in the days after.
      &closing/3,
      # A SECTION OF THE PAGE IS NOT DRAWING for the people it is for. Urgent
      # by severity rather than by position: every message the event sends
      # drives traffic to the page, so a broken section is paid for on each one.
      &render_broken/3,
      # HOST AS SENSOR: the one question the platform cannot answer for
      # itself. Last of the substantive watchers because it only exists once
      # the event is over, and because a question should never lead a desk
      # that still has problems on it.
      &settle/3,
      &one_day_trip/3,
      # UX-AUDIT-3 M7: the going who haven't paid, once the host is ticking.
      &unpaid/3,
      # WALKS-37-40-PLAN §4: a shop's orders nobody marked paid.
      &orders_unpaid/3,
      # MANAGER-PLAN §3: Level 3 — add / tidy proposals (Autogenesis.Shape).
      &shape_ideas/3
    ]
  end

  # THE NIGHT IS NOT FOR IDEAS (walk, Journey 33, Oct 3 2026): on a beer pong
  # night the desk led with "Split the cost?", "Show the next one on the
  # event?" and "Stop asking about food at RSVP?" above "It's today" and Check
  # people in. Set-up proposals wait out the event's own days – every day of
  # a trip – and come back after it.
  defp shape_ideas(facts, build, today) do
    if during?(facts), do: [], else: Autogenesis.Shape.watch(facts, build, today)
  end

  @doc false
  # On one of the event's days: from the first (`days_to_go` 0) to the last.
  def during?(facts) do
    days = Map.get(facts, :days_to_go)
    ends = end_days(facts)
    is_integer(days) and is_integer(ends) and days <= 0 and ends >= 0
  end

  @doc "Run every watcher; concerns sorted most urgent first."
  def concerns(facts, build, today \\ Date.utc_today())

  def concerns(facts, build, today) when is_map(facts) do
    watchers()
    |> Enum.flat_map(fn w ->
      try do
        List.wrap(w.(facts, build, today))
      rescue
        _ -> []
      end
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&Map.update!(&1, :id, fn id -> round_id(id, facts) end))
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(&(-rank(&1.severity)))
  end

  def concerns(_, _, _), do: []

  # UX-AUDIT-11 M1 – ONE ROUND AT A TIME. Everything Mimi remembers about a
  # concern is keyed on its id for the life of the event: what the host was
  # told (`watch_fired`), what they put down (`concern_dismissed`) and what
  # Mimi queued (`mimi_intents`, one row per key). These ids name no round, so
  # on a weekly potluck "nobody's bringing a vegetarian dish" was asked in
  # week 1 and never again, a "Not now" hid it every week after, and Handle it
  # found its one intent row already spent. On a series they carry the round's
  # date, so each round starts clean – `maybes` already did, by hand.
  # `check:settle` is not here: it asks how the whole series went.
  @per_round ["coverage:", "transport:", "met:", "asks:", "item:", "check:unpaid"]

  @doc """
  A concern id for the round in `facts`: `"coverage:vegan@2026-10-06"` on a
  series, the id unchanged on anything else. Public for the desk's own rows
  that share an id with a concern (`EventBrief.asks_row/1`).
  """
  def round_id(id, facts) when is_binary(id) and is_map(facts) do
    with "recurring" <- Map.get(facts, :lifecycle),
         %Date{} = d <- Map.get(facts, :next_date),
         true <- Enum.any?(@per_round, &String.starts_with?(id, &1)) do
      id <> "@" <> Date.to_iso8601(d)
    else
      _ -> id
    end
  end

  def round_id(id, _facts), do: id

  @doc "The id without its round, for the readers that take one apart."
  def base_id(id) when is_binary(id), do: String.replace(id, ~r/@\d{4}-\d{2}-\d{2}$/, "")
  def base_id(id), do: id

  @doc "Numeric rank of a severity (for sorting and the re-fire rule)."
  def rank(severity), do: Map.get(@severity_rank, severity, 0)

  @doc "The desk headline: \"On track\" or \"3 things to sort\"."
  def headline(concerns, urgent_rows \\ 0) do
    n = Enum.count(concerns, &(rank(&1.severity) >= 1)) + urgent_rows

    cond do
      n == 0 -> "On track"
      n == 1 -> "1 thing to sort"
      true -> "#{n} things to sort"
    end
  end

  @doc """
  SKELETON §6: the same headline, but when there is nothing to sort it says
  where the event actually STANDS rather than "On track".

  "On track" was only ever a statement about noise — no watcher is
  complaining — and a fundraiser at 12% of its target with three days left
  has nothing to complain about. With an outcome reading in hand the host
  gets "£320 of £500 · 64% of the way" instead, which is the thing they
  opened the desk to find out.
  """
  def headline(concerns, urgent_rows, outcome) do
    case headline(concerns, urgent_rows) do
      "On track" ->
        case outcome do
          %{line: line} when is_binary(line) and line != "" -> line
          _ -> "On track"
        end

      other ->
        other
    end
  end

  # ── the change notice (ANNOUNCE-PLAN §1) ───────────────────────────────────
  #
  # Every other watcher reads the world. This one reads the gap between what
  # the event IS and what its guests were last told it was — the one thing
  # only the platform can know, because only the platform holds both.
  #
  # THE BACKSTOP, NOT THE FRONT DOOR. The place a host is actually asked is on
  # the save that caused the change, where their attention already is; this row
  # catches every other door — the manager's own `set_when` /
  # `set_event_details` verbs, a DatePoll lock-in, a rollover, and the host who
  # tapped "Not now" and then forgot.
  #
  # The id carries a fingerprint of the diff, so it is a NEW concern every time
  # the gap changes: `watch_fired` delivers each distinct change once, and
  # dismissing one ("that didn't need saying") can never silence the next.
  #
  # Nobody plans around a finished event's old details, so the row goes once
  # it is over (WALK-LOG journey 6: "You moved the date – Tell everyone" the
  # day after Taco Night).
  def announce(facts, _build, _today) do
    if over?(facts), do: nil, else: announce_row(facts)
  end

  defp announce_row(facts) do
    case Map.get(facts, :announce) do
      # Everybody on it joined after the change and saw only the new details –
      # there is nobody left to tell.
      %{count: 0, everyone: n} when is_integer(n) and n > 0 ->
        nil

      %{id: id, changes: changes, draft: draft} = a ->
        %{
          id: id,
          family: "announce",
          # The only watcher that is urgent by OBLIGATION rather than by
          # degree: there is no version of this that can wait, because the
          # people it concerns are making plans around the old answer.
          severity: :urgent,
          about: :hosts,
          title: announce_title(changes, Map.get(a, :count), Map.get(a, :first_day) == true),
          detail: draft,
          proposal: %{
            kind: :act,
            verb: "announce_send",
            args: %{"message" => draft},
            audience: "everyone",
            topic: "announce",
            draft: draft,
            voice: :host,
            # The words travel WITH the row: a host must see exactly what is
            # about to go out in their name before it does, and the copy lives
            # server-side so the desk and the save confirm cannot drift. The
            # sentences themselves are `Announce.confirm/1` — the same table
            # the post-move follow-on reads.
            confirm: Autogenesis.Announce.confirm(draft)
          },
          icon: "megaphone"
        }

      _ ->
        nil
    end
  end

  # UX-AUDIT-6 M6 — THE SCHEDULE MOVED. The change notice's own row, family
  # and verb (`announce_send`), so handing "Telling people about changes" to
  # Mimi covers it too – but not urgent: dinner at 8 is worth a message, and it
  # is not the event moving. Plain wording edits never reach here
  # (`ScheduleNotice` reads the schedule, nothing else on the page).
  # As with `announce/3`: a finished event's schedule is nobody's plan.
  def schedule_changed(facts, _build, _today) do
    if over?(facts), do: nil, else: schedule_row(facts)
  end

  defp schedule_row(facts) do
    case Map.get(facts, :schedule_change) do
      %{id: id, draft: draft, lines: lines} ->
        %{
          id: id,
          family: "announce",
          severity: :attention,
          about: :hosts,
          title: if(length(lines) == 1, do: "You changed the schedule – blast everyone?", else: "You changed the schedule in #{length(lines)} places – blast everyone?"),
          detail: draft,
          proposal: %{
            kind: :act,
            verb: "announce_send",
            args: %{"message" => draft},
            audience: "everyone",
            topic: "announce",
            draft: draft,
            voice: :host,
            confirm: Autogenesis.Announce.confirm(draft)
          },
          icon: "megaphone"
        }

      _ ->
        nil
    end
  end

  # THE PAGE SAYS ANOTHER DAY (walk, Sep 28 2026). The when-line is bound and
  # right; the words the model wrote around it at creation ("Every Thursday",
  # "Runs every Thursday") stayed when the host moved it to Tuesday. Only a
  # schedule phrase counts (Autogenesis.PageDays), and nothing is rewritten:
  # the words are the host's, so the row opens Make it yours on the page. One
  # row per wrong day, so a "Not now" holds until the page names another.
  def page_day(facts, build, _today) do
    with false <- over?(facts),
         false <- Map.get(facts, :cancelled) == true,
         day when is_binary(day) <- Autogenesis.PageDays.expected(build),
         [wrong | _] <- Enum.reject(Map.get(facts, :page_days) || [], &(&1 == day)) do
      series? = Map.get(build, :lifecycle) == "recurring"

      %{
        id: "page_day:" <> wrong,
        family: "page_words",
        severity: :attention,
        about: :hosts,
        title: "Your event still says #{String.capitalize(wrong)}",
        detail:
          if(series?,
            do: "It's on #{String.capitalize(day)}s now – someone reading it could turn up on the wrong day.",
            else: "It's on #{String.capitalize(day)} – someone reading it could turn up on the wrong day."
          ),
        proposal: %{kind: :edit_page, label: "Fix it"},
        icon: "clock"
      }
    else
      _ -> nil
    end
  end

  # A ROUND'S DAY ARRIVING IS NEWS (walk, Journey 16): nobody holds an old
  # day, so the row says who hasn't heard it, not who has "the old details".
  defp announce_title(_changes, count, true) do
    case count do
      n when is_integer(n) and n > 0 -> "You set the day – #{n} #{if(n == 1, do: "person hasn't", else: "people haven't")} heard it yet"
      _ -> "You set the day – nobody has been told"
    end
  end

  defp announce_title(changes, count, _) do
    what =
      case Enum.sort(changes) do
        ["date"] -> "You moved the date"
        ["time"] -> "You changed the time"
        ["venue"] -> "You changed where it is"
        ["date", "time"] -> "You moved the day and the time"
        ["date", "venue"] -> "You moved the date and the place"
        ["time", "venue"] -> "You changed the time and the place"
        _ -> "You changed when and where it is"
      end

    case count do
      n when is_integer(n) and n > 0 ->
        "#{what} – #{n} #{if(n == 1, do: "person still has", else: "people still have")} the old details"

      _ ->
        "#{what} – nobody has been told"
    end
  end

  # ── the arc: first word, last word ─────────────────────────────────────────
  #
  # Every other watcher is a CONDITION — rain, an unclaimed dish, a question
  # nobody answered. Which means the manager only ever spoke when something
  # was wrong, and a host whose event went smoothly never heard from it at
  # all. "Every event gets its own AI manager" was true the way a smoke alarm
  # is true: real, and silent until it isn't.
  #
  # These two are the exception, and the only two that fire on TIME rather
  # than on trouble. The first says what Mimi is aiming at, in this event's
  # own terms; the last says how it went. Both fire exactly once, for free:
  # `Care`'s `watch_fired` map keys on the concern id and only re-fires when
  # severity RISES, so a constant-severity id is a once-in-a-lifetime send.

  # How long after creation the hello is still the right thing to say.
  @hello_days 7
  # How long after the event the manager keeps talking. Past this it has lost
  # track rather than kept it.
  @closing_days 3

  @doc """
  How many days after the event the manager still has something to say.
  `Care.due?/2` reads this rather than keeping its own number: if the sweep
  stopped before the closing word fired, the concern would be computed and
  never delivered, which is the failure this whole pass exists to fix.
  """
  def closing_days, do: @closing_days

  @doc """
  The first word. On a young event, before anyone has been chased about
  anything: what Mimi is watching for, phrased as this event's own outcome,
  and the one thing a host most needs to know up front — that nothing gets
  sent in their name unless they hand a job over.
  """
  def hello(facts, build, today) do
    days = Map.get(facts, :days_to_go)
    age = age_days(build, today)

    if is_integer(age) and age >= 0 and age <= @hello_days and (is_nil(days) or days >= 0) do
      kind = Autogenesis.Outcome.kind_for(build)

      %{
        id: "hello",
        family: "hello",
        severity: :attention,
        about: :hosts,
        title: hello_title(kind, build),
        detail: hello_detail(kind, build, days),
        # Never an action. The desk's own "just created" rows already carry
        # the share link as the primary thing to do, and a second row saying
        # the same thing is how a desk stops being read.
        proposal: %{kind: :none, audience: nil, topic: nil, draft: nil, voice: :mimi},
        icon: "hand"
      }
    end
  end

  # THE TITLE IS THE WHOLE MESSAGE. `Care.sweep/2` delivers titles only, so
  # this has to read as a finished sentence on its own in the host's feed.
  # It used to splice the outcome's chip LABEL into a template ("I'll be
  # watching for: kept going"), and a label is a noun phrase for a chip,
  # not something Mimi can say. One sentence per kind, naming the event.
  defp hello_title(kind, build) do
    name = hello_name(build)

    case kind do
      "ready" -> "I'll help make sure #{name} is ready on the day"
      "headcount" -> "I'll help get enough people to #{name}"
      "amount" -> "I'll help #{name} reach its total"
      "decided" -> "I'll help the group come to a decision on #{name}"
      "kept" -> "I'll help keep #{name} going – and tell you if it goes quiet"
      _ -> "I'll keep an eye on #{name}"
    end
  end

  defp hello_name(build) do
    case Map.get(build, :title) do
      t when is_binary(t) -> if String.trim(t) == "", do: "this event", else: String.trim(t)
      _ -> "this event"
    end
  end

  defp hello_detail(kind, build, days) do
    forecast =
      if Autogenesis.Conditions.outdoors?(build),
        do: ", and check the forecast the week before",
        else: ""

    # "As it gets closer" needs something to get closer TO. An ongoing or
    # tbd event has no day yet, and a series is judged round by round.
    when_line = if is_integer(days), do: "as it gets closer", else: "as things come up"

    [
      Autogenesis.Outcome.question(kind),
      "I'll flag what's missing #{when_line}#{forecast}.",
      "Nothing goes out in your name unless you hand me the job."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" ")
  end

  @doc """
  GOOD-CASE §1 — what Mimi says when nothing is wrong.

  Every other watcher fires because something broke: rain, an unclaimed dish,
  silence, a moved date. So a host whose event is going FINE hears from Mimi
  only when it stops going fine, and their guests hear only relayed bad news.
  Meanwhile the platform is holding the time, the place, the agenda, the bring
  list and the headcount, and never offers to say any of it.

  This is the day-before message: the one people act on, while there is still
  time to buy the dessert and work out a lift.

  ## Severity: `:attention`, rendered unurgent — the arc's trick

  `urgent` and `pushable` are the same lever: `concern_row/2` marks anything at
  `:attention` or above `urgent: true` (which leads the desk, takes the primary
  slot and counts toward the badge), and `Care.sweep/2` only delivers at rank
  >= 1. A roundup wants one and not the other — it is time-sensitive, so a host
  who does not open the app tomorrow morning should still hear about it, but it
  is emphatically NOT a thing to sort.

  `:info` would have been silent: on the desk, never pushed. So this does what
  the arc's hello/closing already do — keep `:attention` so Care delivers it
  once, and let `desk_from` force `urgent: false` on the family. Shipping it
  urgent would make every healthy event read "1 thing to sort", which is the
  exact bug the arc work had to fix once already.

  ## Why the day before only

  A roundup at `closing_in` has nothing to say that `coverage`, `transport` and
  `asks` do not already say more sharply, and with nothing wrong it reduces to
  "hi, your event is still on", which is the message that teaches people to
  ignore the next one.
  """
  def roundup(facts, build, today) do
    # MULTIDAY-PLAN §2: the evening before EACH day of a several-day event,
    # with that day's items; on the eve of day one (and of any one-day
    # event) exactly what it always was.
    facts = for_tomorrow(facts, today)

    if roundup_due?(facts, build) do
      [
        %{
          # A FINGERPRINT of what the message would say, not the date.
          #
          # `watch_fired` already delivers each distinct concern id once, so
          # this gets the recurring rule for free and with no new state: a
          # weekly event whose Thursday never changes produces the same id
          # every week and is delivered ONCE, while a week that moved, changed
          # venue or opened new items produces a new id and is delivered again.
          # Same trick the announce watcher uses on the diff.
          id: "roundup:#{fingerprint(facts)}",
          family: "roundup",
          # See the docstring: :attention so Care delivers it, with desk_from
          # forcing urgent: false. It must never join the urgent set.
          severity: :attention,
          # The first concern that is genuinely ABOUT the guests rather than
          # about the host's to-do list. `about:` has been on every concern
          # since the beginning and nothing has ever read it.
          about: :everyone,
          title: "Blast the plan for tomorrow",
          detail: roundup_detail(facts),
          proposal: %{
            kind: :blast,
            # GOOD-CASE §1: the people who will be there. NOT everyone — a
            # non-responder needs the chase, not tomorrow's plan, and sending
            # them the plan quietly teaches that answering was optional.
            audience: "coming",
            topic: "roundup",
            draft: roundup_draft(facts),
            voice: :host
          },
          icon: "calendar-check"
        }
      ]
    else
      []
    end
  end

  # Dated and goal-with-deadline events, the day before. Undated shapes have no
  # tomorrow to write about, and `tbd` already has the poll watchers doing the
  # real work.
  defp roundup_due?(facts, build) do
    # The lifecycle comes from FACTS first. `push_body/1` and `prompt_block/1`
    # hand the watchers a SYNTHETIC build (`%{}` and `%{title:, setting:}`), so
    # a watcher that reads `build.lifecycle` is right on the desk and nil
    # everywhere else — which would silently stop the ongoing/tbd exclusion
    # applying on exactly those paths. `assemble/7` carries the lifecycle in
    # the facts for this reason; archetype was moved there for the same one.
    lifecycle = Map.get(facts, :lifecycle) || Map.get(build, :lifecycle)

    tomorrow_on?(facts) and
      lifecycle != "tbd" and
      Map.get(facts, :when_line) not in [nil, ""] and
      # A later day of a several-day event with nothing on its schedule has
      # no plan to send – the daily line's rule, from the host's side.
      (not under_way?(facts) or Map.get(facts, :agenda, []) != []) and
      not told_recently?(facts) and
      not change_untold?(facts)
  end

  # ── the span (MULTIDAY-PLAN §2) ────────────────────────────────────────────
  #
  # Countdown things count to the FIRST day (`days_to_go`); after-things count
  # from the LAST (`days_to_end`); during-things apply on every day between.
  # On a one-day event the two numbers are the same, so none of these needs to
  # ask whether the event runs several days. A hand-built facts map without
  # `days_to_end` reads `days_to_go`, which is what a one-day event means.

  defp end_days(facts) do
    case Map.fetch(facts, :days_to_end) do
      {:ok, n} when is_integer(n) -> n
      _ -> Map.get(facts, :days_to_go)
    end
  end

  # Is TOMORROW one of the event's days? A one-day event: the day before it.
  defp tomorrow_on?(facts) do
    days = Map.get(facts, :days_to_go)
    ends = end_days(facts)
    is_integer(days) and is_integer(ends) and days <= 1 and ends >= 1
  end

  # Tomorrow is day two or later: the event is already on.
  defp under_way?(facts) do
    days = Map.get(facts, :days_to_go)
    is_integer(days) and days <= 0
  end

  # The facts as the evening before a LATER day reads them: tomorrow's items
  # only, and a when-line about tomorrow ("Tomorrow is day 3 of 3.") rather
  # than today's "Day 2 of 3 – ends Sunday". Untouched on the eve of day one,
  # which is every one-day event's only eve.
  defp for_tomorrow(facts, today) do
    # DAYS-AND-SLOTS-PLAN §B6: whatever eve it is, a timed commitment is
    # tomorrow's only when it happens tomorrow (the Friday set-up crew is not
    # reminded on Saturday's eve, the Sunday shift not on Friday's).
    facts =
      if tomorrow_on?(facts) do
        tomorrow = Date.add(Map.get(facts, :today) || today, 1)
        Map.update(facts, :claims, [], fn items -> Enum.filter(items || [], &Autogenesis.Commitments.on_day?(&1, tomorrow)) end)
      else
        facts
      end

    if tomorrow_on?(facts) and under_way?(facts) do
      days = Map.get(facts, :days_to_go)
      tomorrow = Date.add(Map.get(facts, :today) || today, 1)

      facts
      |> Map.put(:when_line, "Tomorrow is day #{2 - days} of #{end_days(facts) - days + 1}")
      |> Map.put(:agenda, Autogenesis.Agenda.on_day(Map.get(facts, :agenda) || [], tomorrow))
      |> Map.put(:tomorrow, tomorrow)
    else
      facts
    end
  end

  # The event's days as ISO strings; [] when the brief carries none.
  defp span_iso(facts) do
    case Map.get(facts, :span_days) do
      [_ | _] = ds -> Enum.map(ds, &to_string/1)
      _ -> []
    end
  end

  # A several-day event's concerns about ONE of its days carry that day in the
  # id, so Sunday's storm is news after Friday's. "" on a one-day event, whose
  # ids stay what they always were.
  defp day_tag(facts, date) do
    case span_iso(facts) do
      [_, _ | _] when is_binary(date) -> ":" <> date
      _ -> ""
    end
  end

  # The forecast readings a weather watcher judges. One day: the headline
  # reading, exactly as before. Several: every day of the span from today on,
  # read off the forecast strip's days, the headline standing in for its own
  # date, each carrying its date.
  defp forecast_days(facts, today) do
    w = get_in(facts, [:conditions, "weather"]) || %{}

    case span_iso(facts) do
      [_, _ | _] = span ->
        from = Date.to_iso8601(Map.get(facts, :today) || today)
        strip = Map.get(w, "days") || []

        span
        |> Enum.filter(&(&1 >= from))
        |> Enum.flat_map(fn iso ->
          cond do
            w["date"] == iso ->
              [w]

            true ->
              case Enum.find(strip, &(is_map(&1) and &1["date"] == iso)) do
                %{} = d -> [strip_reading(d, w)]
                _ -> []
              end
          end
        end)

      _ ->
        [w]
    end
  end

  defp strip_reading(d, w) do
    %{
      "date" => d["date"],
      "precip_chance" => num(d["precip_chance_raw"]) || num(d["precip_chance"]),
      "high" => num(d["high_raw"]) || num(d["high"]),
      "unit" => w["unit"],
      "sunset" => d["sunset"]
    }
  end

  # The worst reading for `key`: the highest, the earliest day on a tie.
  defp worst([], _key), do: %{}
  defp worst(readings, key), do: Enum.max_by(readings, &(num(&1[key]) || -1))

  defp num(n) when is_number(n), do: n
  defp num(_), do: nil

  # The host already wrote to these people today. A second message from Mimi on
  # top of one they wrote themselves is the fastest way to get muted.
  #
  # `last_blast.ago` is the desk's human string ("3h ago", "2d ago"); anything
  # without a day in it happened inside the last day.
  defp told_recently?(%{last_blast: %{ago: ago}}) when is_binary(ago),
    do: not String.contains?(ago, "d ago")

  defp told_recently?(_), do: false

  # ANNOUNCE-PLAN: the host moved something and the guests have not been told.
  # That outranks a roundup outright — and a cheerful "here's where we're at"
  # that omits the moved date is not merely lower priority, it is actively
  # misleading.
  defp change_untold?(facts), do: is_map(Map.get(facts, :announce))

  # Everything a guest would actually read. Two roundups that would say the
  # same words are the same concern.
  defp fingerprint(facts) do
    {
      Map.get(facts, :when_line),
      Map.get(facts, :details_line),
      open_items(facts)
    }
    |> :erlang.phash2()
    |> Integer.to_string(36)
  end

  defp roundup_detail(facts) do
    counts = Map.get(facts, :counts) || %{}
    going = Map.get(counts, :going, 0)
    open = open_items(facts)

    [
      going > 0 && "#{going} coming.",
      open != [] && "Still open: #{Enum.join(open, ", ")}.",
      "Nothing is wrong – this is the message people act on."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" ")
  end

  # The host's own voice. Assembled from facts that already exist — a roundup
  # computes nothing of its own, which is what keeps it honest: every line here
  # is something the page already says.
  # IN THE HOST'S WORDS since Sep 17 2026 ("roundup.plan"), read from the
  # brief's `:words` fact so this stays pure. Each fact is a sentence-sized
  # slot; a missing one leaves no gap.
  defp roundup_draft(facts) do
    open = open_items(facts)
    s = fn v -> if is_binary(v), do: sentence(v) end

    Autogenesis.Words.render(Map.get(facts, :words) || %{}, "roundup.plan", %{
      # No "Tomorrow:" prefix. At d-1 `when_line` already reads "It's tomorrow
      # at 6pm", and prefixing produced "Tomorrow: It's tomorrow at 6pm" — the
      # kind of thing only rendering the sentence catches.
      "when" => s.(Map.get(facts, :when_line)),
      "details" => s.(present(Map.get(facts, :details_line))),
      "schedule" => s.(agenda_line(Map.get(facts, :agenda))),
      "still_to_sort" => s.(open != [] && "Still to sort: #{Enum.join(open, ", ")}"),
      "rides" => s.(transport_offer(facts))
    })
  end

  @doc """
  GOOD-CASE §2 — the personal half of the day before.

  The roundup tells everybody where things stand. This tells ONE person the
  one thing they said they would do, and it is the message that actually
  changes an outcome: an event rarely fails because the group was
  under-informed, it fails because the only person bringing a dessert forgot.

  ## One row, not one row per person

  Four people with commitments must not become four desk rows — that is a
  desk nobody reads. So this is a single concern carrying every draft, sent
  in one tap, and each person receives ONLY their own sentence. The host sees
  all of them in the confirm before any of them go, which is what "guests
  only ever get host-approved words" means when the words differ per guest.

  ## Who is in it

  Whoever `Autogenesis.Commitments` can both name and KEY. Transport has
  carried a key since it was built; a claim carries one when the page
  declares its identity field (GOOD-CASE §0). A bring list of typed-in names
  yields nobody, and correctly so.

  ## Severity, and why it does not badge

  `:attention`, rendered unurgent, exactly like the hello and the roundup —
  `urgent` and `pushable` are one lever, and a reminder about tomorrow needs
  delivering without telling a host whose event is going fine that they have
  something to sort.
  """
  def nudge(facts, build, today) do
    # MULTIDAY-PLAN §2: the evening before each day of a several-day event,
    # reading tomorrow's when-line.
    facts = for_tomorrow(facts, today)

    with true <- nudge_due?(facts, build),
         [_ | _] = drafts <- Autogenesis.Commitments.drafts(facts) do
      [
        %{
          # A fingerprint of the people AND their commitments: somebody
          # claiming the dessert after this fired is a new row, the same four
          # people tomorrow are not. On a several-day event the eve of each
          # later day is its own reminder, so that day rides in the id.
          id: "nudge:#{nudge_fingerprint(drafts)}" <> nudge_day(facts),
          family: "nudge",
          severity: :attention,
          # The first concern `about:` has ever pointed at named people. It has
          # been on the shape since the beginning and only the roundup gave it
          # a value before this.
          about: Enum.map(drafts, & &1.key),
          title: nudge_title(drafts),
          detail: nudge_detail(drafts),
          proposal: %{
            kind: :act,
            verb: "nudge_send",
            args: %{
              "people" =>
                Enum.map(drafts, &%{"key" => &1.key, "name" => &1.name, "text" => &1.text})
            },
            topic: "nudge",
            # No composer draft: there is no single set of words here, which
            # is the point. The confirm carries what each person gets.
            draft: nil,
            voice: :host,
            confirm: %{
              "title" => nudge_title(drafts),
              "body" => nudge_confirm_body(drafts),
              "ok" => if(length(drafts) == 1, do: "Send it", else: "Send them")
            }
          },
          icon: "bell"
        }
      ]
    else
      _ -> []
    end
  end

  # The same window as the roundup, and for the same reason: the day before is
  # when somebody can still act on it.
  #
  # `told_recently?` is deliberately NOT applied. It exists because a blast
  # from Mimi on top of a blast the host just wrote is the same message twice;
  # a private line to one person about their own promise is not that message,
  # and the day a host is busy writing to everyone is exactly the day the
  # dessert gets forgotten. `change_untold?` DOES apply — reminding somebody
  # about a plan whose date has moved and not been announced is worse than
  # saying nothing.
  defp nudge_due?(facts, build) do
    lifecycle = Map.get(facts, :lifecycle) || Map.get(build, :lifecycle)

    tomorrow_on?(facts) and
      lifecycle != "tbd" and
      not change_untold?(facts)
  end

  defp nudge_day(%{tomorrow: %Date{} = d}), do: ":" <> Date.to_iso8601(d)
  defp nudge_day(_), do: ""

  defp nudge_fingerprint(drafts) do
    drafts
    |> Enum.map(&{&1.key, &1.lines})
    |> :erlang.phash2()
    |> Integer.to_string(36)
  end

  defp nudge_title([one]), do: "Remind #{one.name} what they're on"
  defp nudge_title(drafts), do: "Remind #{length(drafts)} people what they're on"

  defp nudge_detail(drafts) do
    names = drafts |> Enum.map(& &1.name) |> Enum.take(3) |> Enum.join(", ")
    rest = length(drafts) - 3

    who = if rest > 0, do: "#{names} and #{rest} more", else: names

    "#{who}. Each one hears about their own thing and nobody else's."
  end

  # What the host reads before anything goes. The WORDS, per person – this is
  # the whole approval, because there is no one message to show them.
  defp nudge_confirm_body(drafts) do
    people =
      drafts
      |> Enum.map(fn p -> "#{p.name} – #{p.text}" end)
      |> Enum.join("\n\n")

    "Sends each of these privately, in your name. Nobody sees anyone else's.\n\n" <> people
  end

  @doc """
  RUNNING-PLAN §3 — ONE LIST, TWO AUTHORS.

  A custom alert is a watcher the host wrote. Until now it lived in a different
  system with a different surface: it delivered a push and left no trace on the
  desk, so a host who asked to be told when twenty people said yes had to check
  two places to find out that they had. This renders their own fired alerts as
  concerns beside Mimi's, marked as theirs.

  ## What this deliberately is NOT

  It is not the two engines merged. A watcher is still a pure function over the
  facts map and a rule is still a row a sweeper polls; this reads the ROW's
  outcome into the concern shape and nothing more. Turning watchers into rows
  would put the platform's own manager behind a database table, which is the
  mistake RUNNING-PLAN exists to prevent.

  ## Severity

  `:attention` rendered unurgent, like `hello`, `roundup` and `nudge`. The
  platform cannot know whether a host's alert is good news or bad — "twenty
  people said yes" and "attendance dropped below ten" are the same object here
  — so badging every fired alert as a thing to sort would be wrong more often
  than right. The delivery carries the urgency; this carries the record.
  """
  def own_alert(facts, _build, _today) do
    # WALK-LOG journey 6: "When 5 people are going" still sat under Needs you
    # the day after. What an alert said before the event is old news once it
    # is over; the Alerts timeline keeps the record.
    if(over?(facts), do: [], else: own_alert_rows(facts)) ++ stuck_edit_rows(facts)
  end

  # AUTOMATIONS: one of the host's automations changes the page, and the
  # thing it changes is gone – deleted, or rebuilt as something else – so
  # Mimi could not place the change even after working it out again. Never
  # skipped in silence: the host is told which one, and where to fix it.
  defp stuck_edit_rows(facts) do
    facts
    |> Map.get(:stuck_edits, [])
    |> List.wrap()
    |> Enum.filter(&is_map/1)
    |> Enum.map(fn s ->
      label = s[:label] || s[:summary] || "One of your automations"

      %{
        id: "yours:stuck:#{s[:id]}",
        family: "yours",
        severity: :attention,
        about: :hosts,
        title: "Mimi couldn't make a change you asked for",
        detail:
          "“#{String.slice(label, 0, 90)}” changes something that is no longer on the page. " <>
            "Open it under Coming up to say what it should change now, or delete it.",
        proposal: %{kind: :none, audience: nil, topic: "yours", draft: nil, voice: :mimi},
        icon: "bell"
      }
    end)
  end

  defp own_alert_rows(facts) do
    facts
    |> Map.get(:own_alerts, [])
    |> Enum.filter(&is_map/1)
    |> Enum.map(fn a ->
      %{
        # The fire TIME is in the id, so the same alert firing again is a new
        # row rather than one a host already put down staying down.
        id: "yours:#{a[:id]}:#{stamp(a[:at])}",
        family: "yours",
        severity: :attention,
        about: :hosts,
        title: a[:text] || "Your alert fired",
        detail: own_alert_detail(a),
        proposal: %{
          # Nothing to propose: the host asked to be told, and they have been.
          # Turning it off lives in "Runs by itself", one row away, where every
          # other autonomous thing on this event is also paused.
          kind: :none,
          audience: nil,
          topic: "yours",
          draft: nil,
          voice: :mimi
        },
        icon: "bell"
      }
    end)
  end

  defp own_alert_detail(a) do
    [
      "You asked Mimi to watch this",
      a[:asked] && "– “#{String.slice(a[:asked], 0, 90)}”",
      a[:ok] == false && "(it errored on the last check)"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" ")
  end

  defp stamp(%DateTime{} = at), do: at |> DateTime.to_unix() |> Integer.to_string(36)
  defp stamp(_), do: "0"

  # Every line is written without knowing what follows it, and several come
  # from elsewhere (`when_line`, `details_line`) already punctuated or not.
  # This is what stopped the draft reading "Maya's place, 14 Elm St Still to
  # sort: a dessert".
  defp sentence(line) do
    trimmed = String.trim(line)

    if String.last(trimmed) in [".", "!", "?"], do: trimmed, else: trimmed <> "."
  end

  defp present(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp present(_), do: nil

  defp open_items(facts) do
    facts
    |> Map.get(:unclaimed, [])
    |> Enum.flat_map(fn
      {_label, items} when is_list(items) -> items
      item when is_binary(item) -> [item]
      _ -> []
    end)
    |> Enum.take(4)
  end

  defp agenda_line([%{} = first | _] = items) do
    case {Map.get(first, :title), length(items)} do
      {label, n} when is_binary(label) and label != "" and n > 1 ->
        "We start with #{label}"

      {label, _} when is_binary(label) and label != "" ->
        "The plan: #{label}"

      _ ->
        nil
    end
  end

  defp agenda_line(_), do: nil

  # Only when the page actually asked, and only when someone said they have
  # room. An offer nobody can take is worse than no offer.
  defp transport_offer(facts) do
    with true <- Map.get(facts, :transport_asked) == true,
         %{seats: seats, need: need} when seats > 0 and need > 0 <- Map.get(facts, :transport) do
      "There are spare seats if you still need a lift – say so and I'll match you up"
    else
      _ -> nil
    end
  end

  @doc """
  SERIES-END: the one coming up is the LAST one.

  A host who set an end months ago has nothing that reminds them of it. The
  rail shows the next date and the cadence and neither says "and then that is
  it", `lifecycle_end` reaches no watcher, and the first anyone hears of the
  ending today is the goodbye the sweeper sends the morning AFTER the last
  meeting. This is the only word before a series stops.

  Fires for the whole run-up rather than at d-1: the id carries the last
  date, so `watch_fired` delivers it once while the desk row stays up until
  the day itself, and MOVING the end changes the date and therefore says it
  again. Same trick the wrap's stamped key and the change notice's diff
  fingerprint already use.

  Not in `@act_families` and never will be: telling people a series is ending
  is speech in the host's name when nothing is wrong, which is the same line
  the roundup sits behind.
  """
  def last_round(facts, build, _today) do
    days = Map.get(facts, :days_to_go)

    with true <- Map.get(facts, :final_round) == true,
         true <- is_integer(days) and days >= 0,
         %Date{} = last <- Map.get(facts, :last_date) do
      [
        %{
          id: "last_round:#{Date.to_iso8601(last)}",
          family: "hello",
          # :attention so Care delivers it once; desk_from forces urgent:
          # false for the "hello" family, which is right — an ending is news,
          # not a problem, and it must never join the badge.
          severity: :attention,
          about: :everyone,
          title: last_round_title(facts),
          detail: last_round_detail(days),
          proposal: %{
            kind: :blast,
            # The people who will be there, matching the roundup. A
            # non-responder needs the chase; the last night is for the people
            # who have been coming.
            audience: "coming",
            topic: "last_round",
            draft: last_round_draft(build, facts),
            voice: :host
          },
          icon: "calendar-check"
        }
      ]
    else
      _ -> []
    end
  end

  defp last_round_title(facts) do
    case Map.get(facts, :round) do
      n when is_integer(n) and n > 1 ->
        "The last #{String.downcase(Map.get(facts, :round_label) || "round")} is coming up"

      _ ->
        "This is the last one"
    end
  end

  defp last_round_detail(days) do
    when_ =
      case days do
        0 -> "It's today"
        1 -> "It's tomorrow"
        n -> "#{n} days to go"
      end

    [
      "#{when_}, and then the series is done.",
      "Nobody has been told yet unless you tell them."
    ]
    |> Enum.join(" ")
  end

  defp last_round_draft(build, facts) do
    title = Map.get(build, :title) || "it"

    [
      "Heads up – this is the last #{title}.",
      present(Map.get(facts, :when_line)),
      present(Map.get(facts, :details_line)),
      "It'd be good to see you there to finish it off."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&sentence/1)
    |> Enum.join(" ")
  end

  @doc """
  The last word. The days after a dated event: how it actually finished,
  and the offer to run it again.

  Not on a recurring page — `EventBrief.phase/4` sends those back to
  "invited" the day after, because for a weekly thing the next occurrence
  IS the wrap. A series that has genuinely stopped is not this one's
  business (it was `quiet_since`'s, retired by ASKING-PLAN; a series that
  ends has its goodbye in the countdown).
  """
  def closing(facts, build, today) do
    # MULTIDAY-PLAN §2: "How it went" is for the days after the LAST day –
    # on a weekend's Saturday it is still going.
    days = end_days(facts)

    cond do
      # SERIES-END: a repeat that has run its course gets the same last word
      # every other event gets. The recurring exclusion below is right for a
      # series that is STILL RUNNING — its next occurrence IS the wrap — and
      # was silently swallowing the one series that has an ending to speak
      # about. `days_to_go` is nil once a series ends, so the tail is measured
      # from the last MEETING instead.
      is_integer(series_days(facts, today)) ->
        closing_concern(facts, build, "closing:#{Map.get(facts, :last_date)}")

      is_integer(days) and days < 0 and days >= -@closing_days and
          Map.get(build, :lifecycle) != "recurring" ->
        closing_concern(facts, build, "closing")

      true ->
        nil
    end
  end

  # Whole days since the last meeting of a FINISHED series, inside the same
  # tail the dated arc uses, else nil.
  defp series_days(facts, today) do
    with true <- Map.get(facts, :ended) == true,
         %Date{} = last <- Map.get(facts, :last_date),
         n when n >= 0 and n <= @closing_days <- Date.diff(today, last) do
      n
    else
      _ -> nil
    end
  end

  defp closing_concern(facts, build, id) do
    outcome = Map.get(facts, :outcome) || Autogenesis.Outcome.progress(build, facts)
    title = Map.get(build, :title) || "it"

    %{
      id: id,
      family: "hello",
      severity: :attention,
      about: :hosts,
      title: "How #{title} went",
      detail: closing_detail(outcome, facts),
      # "Do it again" — the one verb that makes a new event, so it is never
      # auto-eligible and the "hello" family is not one Mimi can be handed.
      # Two locks on the same door, deliberately.
      proposal: %{
        kind: :act,
        verb: "reuse_fork",
        args: %{},
        audience: nil,
        topic: "reuse",
        draft: nil,
        voice: :mimi
      },
      icon: "calendar"
    }
  end

  defp closing_detail(outcome, facts) do
    going = get_in(facts, [:counts, :going]) || 0
    came = Map.get(facts, :came)
    missed = Map.get(facts, :no_shows) || 0

    [
      closing_line(outcome),
      # Who came, when the door counted them; else who said they would. A
      # kept door also names who said yes and never came (walk, Journey 15).
      cond do
        is_integer(came) and came > 0 and missed > 0 -> "#{came} came · #{missed} said yes but didn't come."
        is_integer(came) and came > 0 -> "#{came} came."
        going > 0 -> "#{going} said they were coming."
        true -> nil
      end,
      "Run it again and the event, its lists and its questions come across – the answers don't."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" ")
  end

  # An outcome that was MET is worth saying after the fact, and so is a
  # number — "£420 of £500" is the record of what happened. A readiness
  # checklist is not: "1 of 3 ready" the morning after is a nag about an
  # event that is already over, and there is nothing left to do about it.
  # "Ready." leading the morning after read like a status code (walk, Journey
  # 15): a readiness checklist met is not news once the night is over.
  defp closing_line(%{kind: "ready"}), do: nil

  defp closing_line(%{met?: true, line: line}) when is_binary(line) and line != "", do: line <> "."

  defp closing_line(%{kind: kind, line: line})
       when kind in ["headcount", "amount"] and is_binary(line) and line != "",
       do: line <> "."

  defp closing_line(_), do: nil

  # Whole days since the build was created, in the day the caller is working
  # in. nil when the build has no timestamp (a bare map in a test).
  defp age_days(build, today) do
    case Map.get(build, :inserted_at) do
      %DateTime{} = dt -> Date.diff(today, DateTime.to_date(dt))
      %NaiveDateTime{} = dt -> Date.diff(today, NaiveDateTime.to_date(dt))
      %Date{} = d -> Date.diff(today, d)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # ── weather ────────────────────────────────────────────────────────────────
  #
  # Outdoor/mixed + rain inside the window. The id carries the BAND (50 / 70 /
  # 90) so a forecast that worsens re-fires and one that wobbles inside a
  # band does not. Channel: the group chat when the event has one going
  # (a discussion), else a blast. Voice: Mimi — information, not the
  # host's decision (moving the time is the host's; the detail says so).
  #
  # MULTIDAY-PLAN §2: on a several-day event, the wettest day of the span still
  # ahead, named, with its date in the id – so Sunday's storm is its own news
  # once Friday's rain has been told.
  def weather(facts, build, today) do
    w = facts |> forecast_days(today) |> worst("precip_chance")
    p = w["precip_chance"]

    if Autogenesis.Conditions.outdoors?(build) and is_number(p) and p >= 50 do
      band = cond do
        p >= 90 -> 90
        p >= 70 -> 70
        true -> 50
      end

      day = short_day(w["date"])
      title = Map.get(build, :title) || "the event"

      %{
        id: "weather:rain:#{band}" <> day_tag(facts, w["date"]),
        family: "weather",
        severity: if(band >= 70, do: :urgent, else: :attention),
        about: :everyone,
        title: "#{round(p)}% chance of rain #{day}",
        detail: "#{title} is outdoors. #{w["label"] || ""}" |> String.trim(),
        proposal: %{
          kind: chat_or_blast(facts),
          audience: "everyone",
          topic: "weather",
          # WORDS-PLAN: the host's words for this event when they changed them.
          draft:
            Autogenesis.Words.render(Map.get(facts, :words), "weather.rain", %{
              "title" => title,
              "chance" => round(p),
              "day" => day,
              "high" => high_of(w)
            }),
          voice: :mimi
        },
        icon: "cloud-rain"
      }
      |> with_reading(facts, w)
    end
  end

  # A several-day event's weather concern carries the day's reading, so the
  # room's bare fact (`Care`) names the day the concern is about rather than
  # the first one. A one-day concern is unchanged: that fact is its reading.
  defp with_reading(concern, facts, w) do
    if day_tag(facts, w["date"]) == "", do: concern, else: Map.put(concern, :reading, w)
  end

  # ── heat / air ─────────────────────────────────────────────────────────────
  # The hottest day of the span still ahead (MULTIDAY-PLAN §2); the air is a
  # reading for today only, wherever it comes from.
  def heat(facts, build, today) do
    w = facts |> forecast_days(today) |> worst("high")
    a = get_in(facts, [:conditions, "air"]) || %{}
    high = w["high"]
    unit = w["unit"] || "°F"
    hot? = is_number(high) and ((unit == "°C" and high >= 32) or (unit != "°C" and high >= 90))
    aqi = a["aqi"]
    smoky? = is_number(aqi) and aqi >= 100
    title = Map.get(build, :title) || "the event"

    cond do
      not Autogenesis.Conditions.outdoors?(build) ->
        nil

      smoky? ->
        %{
          id: "air:aqi",
          family: "weather",
          severity: :urgent,
          about: :everyone,
          title: "Air quality is #{String.downcase(a["category"] || "poor")} today (AQI #{round(aqi)})",
          detail: "#{title} is outdoors – worth a word to anyone sensitive to it.",
          proposal: %{
            kind: chat_or_blast(facts),
            audience: "everyone",
            topic: "weather",
            draft:
              Autogenesis.Words.render(Map.get(facts, :words), "weather.air", %{
                "title" => title,
                "air" => String.downcase(a["category"] || "poor"),
                "aqi" => round(aqi)
              }),
            voice: :mimi
          },
          icon: "sun"
        }

      hot? ->
        %{
          id: "heat:#{round(high)}" <> day_tag(facts, w["date"]),
          family: "weather",
          severity: :attention,
          about: :everyone,
          title: "High of #{round(high)}#{unit} #{short_day(w["date"])}",
          detail: "#{title} is outdoors – water, shade, sunscreen.",
          proposal: %{
            kind: chat_or_blast(facts),
            audience: "everyone",
            topic: "weather",
            draft:
              Autogenesis.Words.render(Map.get(facts, :words), "weather.heat", %{
                "title" => title,
                "day" => short_day(w["date"]),
                "high" => "#{round(high)}#{unit}"
              }),
            voice: :mimi
          },
          icon: "sun"
        }
        |> with_reading(facts, w)

      true ->
        nil
    end
  end

  # ── daylight ───────────────────────────────────────────────────────────────
  #
  # MULTIDAY-PLAN §2: on a several-day event the start is the FIRST day's and
  # the end the LAST day's, so the first day is judged at its start and the
  # last at its end, each against its own sunset off the forecast strip. The
  # day is named and rides in the id. A one-day event is both, and reads the
  # daylight fact exactly as before.
  def daylight(facts, build, today) do
    {d, on, id} =
      case span_iso(facts) do
        [_, _ | _] -> span_daylight(facts, build, today)
        _ -> {get_in(facts, [:conditions, "daylight"]) || %{}, "", "daylight"}
      end

    m = d["minutes_of_light_at_start"]

    if Autogenesis.Conditions.outdoors?(build) and is_binary(d["sunset"]) and
         (d["dark_at_start"] == true or (is_integer(m) and m <= 60) or d["dark_before_end"] == true) do
      dusk = clock_phrase(d["sunset"])

      {title, detail} =
        cond do
          d["dark_at_start"] == true ->
            {"Dark by the start#{on} – sunset is #{dusk}", "Start earlier, or mention lighting in the details."}

          is_integer(m) and m <= 60 ->
            {"Sunset is #{dusk}#{on}, #{m} minutes after the start", "Worth saying where the light goes, or starting earlier."}

          true ->
            {"Dark before it ends#{on} – sunset is #{dusk}", "Mention lighting, or an earlier finish."}
        end

      %{
        id: id,
        family: "weather",
        severity: :attention,
        about: :hosts,
        title: title,
        detail: detail,
        proposal: %{kind: :details, audience: nil, topic: nil, draft: nil, voice: :host},
        icon: "sun"
      }
    end
  end

  # The first day of the span still ahead whose light runs out: the first day
  # at its start, the last at its end. `{reading, " on Friday", id}`, or an
  # empty reading when none does.
  defp span_daylight(facts, build, today) do
    fact = get_in(facts, [:conditions, "daylight"]) || %{}
    span = span_iso(facts)
    {first, last} = {List.first(span), List.last(span)}
    start = minute_of(Map.get(build, :start_time) || fact["start_time"])
    finish = minute_of(Map.get(build, :end_time) || fact["end_time"])

    facts
    |> forecast_days(today)
    |> Enum.find_value({%{}, "", "daylight"}, fn w ->
      with date when is_binary(date) <- w["date"],
           sunset when is_binary(sunset) <- w["sunset"],
           dusk when is_integer(dusk) <- minute_of(sunset) do
        light = if date == first and is_integer(start), do: dusk - start
        dark_end? = date == last and is_integer(finish) and finish > dusk

        reading = %{
          "sunset" => sunset,
          "minutes_of_light_at_start" => light,
          "dark_at_start" => is_integer(light) and light <= 0,
          "dark_before_end" => dark_end?
        }

        if (is_integer(light) and light <= 60) or dark_end?,
          do: {reading, " on #{short_day(date)}", "daylight:" <> date}
      else
        _ -> nil
      end
    end)
  end

  # "18:40" → minutes into the day; nil when it is not a clock.
  defp minute_of(<<h::binary-size(2), ":", m::binary-size(2), _::binary>>) do
    with {hh, ""} <- Integer.parse(h),
         {mm, ""} <- Integer.parse(m) do
      hh * 60 + mm
    else
      _ -> nil
    end
  end

  defp minute_of(_), do: nil

  # ── coverage (needs × the bring list) ──────────────────────────────────────
  #
  # Only on a page that HAS a bring list (claim rows with a holder field):
  # a dinner where the host cooks needs no dish claimed. The need's synonyms
  # are matched against every claimed item's text.
  @synonyms %{
    "vegetarian" => ["vegetarian", "veggie", "vegan", "meatless", "plant-based", "plant based"],
    "vegan" => ["vegan", "plant-based", "plant based"],
    "gluten_free" => ["gluten-free", "gluten free", "glutenfree", "gf"],
    "dairy_free" => ["dairy-free", "dairy free", "vegan", "no dairy"],
    "nut_allergy" => ["nut-free", "nut free", "no nuts"],
    "halal" => ["halal"],
    "kosher" => ["kosher"]
  }

  # Words that flip a following property claim. "no" is here and is safe:
  # a synonym that starts with its own "no" is matched as a whole phrase, so
  # the lookback lands before it.
  @negators ~w(no not non none never without except lacks lacking sorry
               isnt arent unfortunately minus)

  # How far back to look for one. Long enough for "definitely not vegetarian",
  # short enough not to reach the previous clause.
  @lookback 24

  @doc false
  def synonyms, do: @synonyms

  # ── shortfall: the event has a floor and is under it ───────────────────────
  #
  # FLOOR-PLAN. Read it before changing what fires when.
  #
  # The host declared a number below which this does not happen ("it only runs
  # if six of us commit", "the house is £800") and a moment to judge it by. The
  # floor is OPTIONAL and its absence is the norm -- setting one is the whole
  # opt-in, so this watcher is silent on nearly every event.
  #
  # ONE watcher, two moments, because they are the same fact seen either side
  # of the deadline:
  #
  #   * BEFORE -- there is still time to fix it, so the proposal is WORDS to
  #     the guests ("we need three more by Friday"). It stays a proposal: the
  #     words rule is that guests only ever get what the host approved.
  #   * AFTER -- there is nothing left to fix, so the proposal is the ACT.
  #     Under "let Mimi act · call_off" the sweep runs it; otherwise it is a
  #     desk row with one tap.
  #
  # Kind-agnostic on purpose: `Outcome.progress/2` normalises a headcount and
  # an amount into the same {at, floor, short?}, so people and money take the
  # same path and the copy differs only in its units.
  def shortfall(facts, build, today) do
    out = Map.get(facts, :outcome) || Autogenesis.Outcome.progress(build, facts)
    by = Autogenesis.Outcome.decide_by(build)

    cond do
      not match?(%{short?: true}, out) -> []
      is_nil(by) -> []
      Autogenesis.Announce.cancelled?(build) -> []
      true -> shortfall_row(build, facts, out, by, Date.diff(by, today))
    end
  end

  # ── met: the event got where the host was aiming ───────────────────────────
  #
  # UX-AUDIT-9 H1. THE PLATFORM WAS SCRUPULOUS ABOUT THE FLOOR AND SILENT
  # ABOUT THE CEILING. `shortfall/3` above escalates by day, drafts the words
  # that reach guests and offers the call-off; reaching the target got no
  # watcher, no desk row, and no offer to tell the people who got it there. A
  # fundraiser that hit its number on day three kept sending "we're still
  # short" wording to people who had already fixed it, and the one message
  # everybody would have opened — we made it, thank you — was never drafted.
  # The first word about it anywhere was the arc's closing line, days later.
  #
  # KEYED ON THE CROSSING, not on the day. `"met:<target>"` fires the once, on
  # the morning it becomes true, and never again — where `shortfall` is keyed
  # on the day precisely because being short is a thing that keeps being true
  # and keeps needing doing something about. Passing the target is an event.
  # The target is in the id so that raising it re-arms this: a host who moves
  # £500 to £800 has set a new mark, and reaching that one is news again.
  #
  # `about: :hosts`. [Until Sep 21 2026 NOT in `@act_families`, on the argument
  # that Mimi may chase on a host's behalf but never celebrate on it.] The
  # owner ruled it in on Sep 20 (ASSISTANT-BLUEPRINT, "Handle it all means
  # all": the target-met thanks). It is off by default like every family, and
  # a host who hands it over has approved the words – which is the same answer
  # `nudge_send` got.
  #
  # Only the two kinds with a NUMBER. "ready" is met by every event the day
  # everyone has answered, "kept" is met by every series that has not gone
  # quiet, and "decided" already has the lock-in to mark it — announcing any
  # of those would be the platform congratulating a host on an ordinary
  # Tuesday, which is how a manager becomes noise.
  def met(facts, build, _today) do
    out = Map.get(facts, :outcome) || Autogenesis.Outcome.progress(build, facts)
    kind = Autogenesis.Outcome.kind_for(build)
    target = Map.get(build, :outcome_target)

    cond do
      kind not in ~w(headcount amount) -> []
      not match?(%{met?: true}, out) -> []
      Autogenesis.Announce.cancelled?(build) -> []
      true -> met_row(build, out, kind, target, Map.get(facts, :words))
    end
  end

  defp met_row(build, out, kind, target, words) do
    title = Map.get(build, :title) || "it"

    [
      %{
        id: "met:#{target}",
        family: "met",
        severity: :attention,
        about: :hosts,
        title: met_title(out, kind),
        detail: "Tell the people who got you there – they have not heard.",
        proposal: %{
          kind: :blast,
          audience: "going",
          topic: "met",
          draft: met_draft(words, title, out, kind),
          voice: :host
        },
        icon: "party-popper"
      }
    ]
  end

  defp met_title(out, "amount"), do: "#{out.line} – you made it"
  defp met_title(out, _), do: "#{out.line} – it's on"

  # The host reads this BEFORE it goes, and it is saved verbatim if they send
  # it. Names the number on a fund because the number is the thing people gave
  # to; says the event is happening on a headcount because that is what the
  # people who answered were waiting to hear.
  defp met_draft(words, title, out, "amount"),
    do: Autogenesis.Words.render(words, "met.amount", %{"title" => title, "total" => out.line})

  defp met_draft(words, title, _out, _kind),
    do: Autogenesis.Words.render(words, "met.headcount", %{"title" => title})

  # -- setup: it is happening, and it still has no place, day or time --------
  #
  # UX-AUDIT-8 H1. `SetupFacts.missing/1` is the platform's own "what is this
  # event still short of" reader, and until now its ONLY surface was a desk
  # row - so it could not reach a host who had not opened the app. It is the
  # one thing on the desk that can make every other row moot, and the one
  # thing on it that cannot wait for the host to come and look.
  #
  # Deliberately narrow, because this is the loudest channel the manager has:
  #
  #   * only inside the last week, and only on an event with a real day to
  #     count to (an undated or tbd event has no deadline to escalate against,
  #     and `deciding` is the phase that chases its date);
  #   * only on what `SetupFacts` itself calls NON-OPTIONAL - the place, the
  #     day, the time, the link. Cost, capacity and audience never reach here;
  #   * never on an event that has been called off, which needs no address;
  #   * `about: :hosts`, always. Where it is has not been decided, so there is
  #     nothing here to tell a guest that the countdown does not already say
  #     (`LifecycleSweeper.place_suffix/3` carries the guest's half).
  #
  # NOT in `@act_families` and it never will be: nobody but the host knows
  # where it is, so there is nothing here for Mimi to do on their behalf.
  #
  # THE ID IS `"details"` ON PURPOSE - the same id the desk's own phase row
  # carries (`EventBrief.details_row/1`). `assemble_desk/*` drops any phase
  # row whose id is already a concern, so inside the window the two are one
  # row rather than two saying the same thing. It also gives the pause its
  # exact meaning: `Running` silences the family, the concern goes, the
  # dedup stops firing, and the plain desk row comes back. Pausing this
  # stops Mimi TELLING you, it never stops the desk ASKING - which is what
  # keeps a paused family from re-opening the hole this watcher closed.
  #
  # Two pushes at most: once at `:attention` when the event enters the last
  # week, once at `:urgent` inside two days (`watch_fired` holds the severity,
  # so a stable id re-fires only when it gets worse).
  def setup(facts, build, _today) do
    days = Map.get(facts, :days_to_go)

    with true <- is_integer(days) and days >= 0 and days <= 7,
         false <- Autogenesis.Announce.cancelled?(build),
         false <- Map.get(facts, :finished_today) == true,
         # FROM THE FACTS, never from the build. `push_body/1` hands the
         # watchers a synthetic build, and `SetupFacts.missing/1` over an empty
         # map answers "everything" - which is the absence of information, not
         # an event with nothing set. A missing key is silence.
         [_ | _] = keys <- Map.get(facts, :setup_missing) do
      what = keys |> Enum.map(&setup_noun/1) |> Enum.join(" or ")
      title = Map.get(build, :title) || "it"

      [
        %{
          id: "details",
          family: "setup",
          severity: if(days <= 2, do: :urgent, else: :attention),
          about: :hosts,
          title: "#{title} has no #{what} – #{setup_when(days)}",
          detail:
            "The reminders are already going out and they go out without it. " <>
              "It is the one thing the event cannot happen without.",
          proposal: %{kind: :details, audience: nil, topic: nil, draft: nil, voice: :host},
          icon: "pin"
        }
      ]
    else
      _ -> []
    end
  end

  # ROUND-DAY-PLAN §2/§3 — THIS ROUND HAS NO DAY. On a series whose day
  # changes, the open round (a week, a month) needs one: the host announces
  # it, or locks in the guests' vote. One row for the whole round, keyed on the
  # round's last day, and louder only in its last two days.
  #
  # What it never says is "call it off" – a round that passes with no day
  # closes quietly by itself, and whether a night happens is the host's call,
  # never Mimi's suggestion (ROUND-DAY-PLAN §1).
  #
  # From the FACTS (`day_tba`, `round_ends`, `round_vote`): the watchers see a
  # synthetic build on two paths.
  def round_day(facts, build, today) do
    with noun when noun in ["week", "month"] <- Map.get(facts, :day_tba),
         %Date{} = ends <- Map.get(facts, :round_ends),
         false <- Autogenesis.Announce.cancelled?(build) do
      left = Date.diff(ends, today)
      title = Map.get(build, :title) || "it"
      severity = if left <= 1, do: :attention, else: :info

      case {Map.get(facts, :day_by), Map.get(facts, :round_vote)} do
        {"guests", %{date: %Date{} = d, votes: n, next: next}} ->
          [
            %{
              id: "round_day:#{ends}",
              family: "round_day",
              severity: severity,
              about: :hosts,
              title: "#{Autogenesis.Announce.long_date(d)} leads the vote – #{n} to #{next}",
              detail: "Lock it in and everyone hears the day. #{round_end_line(noun, left)}",
              proposal: %{kind: :open_poll, audience: nil, topic: nil, draft: nil, voice: :host},
              icon: "calendar"
            }
          ]

        {"guests", _} ->
          [
            %{
              id: "round_day:#{ends}",
              family: "round_day",
              severity: severity,
              about: :hosts,
              title: "Nobody has voted on #{round_day_words(build, today, noun)} yet",
              detail: "#{round_end_line(noun, left)}",
              proposal: %{kind: :open_poll, audience: nil, topic: nil, draft: nil, voice: :host},
              icon: "calendar"
            }
          ]

        _ ->
          [
            %{
              id: "round_day:#{ends}",
              family: "round_day",
              severity: severity,
              about: :hosts,
              title: "#{cap_first(round_day_words(build, today, noun))} for #{title} isn't set",
              detail: "Set it and everyone hears the day. #{round_end_line(noun, left)}",
              proposal: %{kind: :details, audience: nil, topic: nil, draft: nil, voice: :host},
              icon: "calendar"
            }
          ]
      end
    else
      _ -> []
    end
  end

  # The round named by its own window, not the calendar's (walk, Journey 16:
  # "This month's day isn't set" of November's round, on Oct 2).
  defp round_day_words(build, today, noun), do: Autogenesis.Occurrence.round_day(build, today) || "this #{noun}'s day"

  defp cap_first(<<c::utf8, rest::binary>>), do: String.upcase(<<c::utf8>>) <> rest
  defp cap_first(s), do: s

  # THE PLACE VOTE (owner, Sep 25 2026). While the group picks the place on
  # the platform's PlaceVote (`facts.place_vote`, nil otherwise): how it stands
  # and what the host can do about it, louder as the day comes – a week out it
  # asks for attention, in the last two days it is urgent, because an event
  # with nowhere to go is the one thing the reminders cannot fix.
  #
  # TWO ROWS, AS THE DATE VOTE HAS ("make place poll designed after date
  # poll"): the vote itself, which lands on the vote (the host locks a place
  # in there), and – while anybody hasn't voted – who hasn't, with a Nudge and
  # when Mimi asks them next. The Nudge used to show only while NOBODY had
  # voted, so the rest were never asked once one person had. It never locks a
  # place in by itself – where the event happens is the host's call.
  def place_vote(facts, build, _today) do
    with %{options: options, leader: leader, next: next, voted: voted} = pv <- Map.get(facts, :place_vote),
         false <- Autogenesis.Announce.cancelled?(build) do
      days = Map.get(facts, :days_to_go)

      severity =
        cond do
          is_integer(days) and days <= 2 -> :urgent
          is_integer(days) and days <= 7 -> :attention
          true -> :info
        end

      when_line =
        case days do
          d when is_integer(d) and d <= 0 -> "It's today."
          1 -> "It's tomorrow."
          d when is_integer(d) -> "#{d} days to go."
          _ -> "There's no date yet."
        end

      see = %{kind: :open_place_vote, audience: nil, topic: nil, draft: nil, voice: :host}

      concern =
        cond do
          leader != nil ->
            %{
              title:
                if(next > 0,
                  do: "#{leader.place} leads the place vote – #{leader.votes} to #{next}",
                  else: "#{leader.place} leads the place vote with #{leader.votes} #{if leader.votes == 1, do: "vote", else: "votes"}"
                ),
              detail: "Lock it in and everyone hears where it is. #{voted} voted so far. #{when_line}"
            }

          options != [] ->
            %{
              title: "Nobody has voted on the place yet",
              detail: "#{length(options)} #{if length(options) == 1, do: "place is", else: "places are"} up. #{when_line}"
            }

          true ->
            %{
              title: "Nobody has put a place up yet",
              detail: "The group is picking where – nothing is on the list. #{when_line}"
            }
        end

      vote = Map.merge(%{id: "place_vote", family: "place_vote", severity: severity, about: :hosts, icon: "pin", proposal: see}, concern)

      [vote | place_vote_chase(pv, severity)]
    else
      _ -> []
    end
  end

  # "N haven't voted on the place" – the date vote's "N haven't picked days",
  # for the place: a Nudge to exactly them, and when Mimi asks them next.
  # Quieter than the vote's row by a step: the vote is the decision, this is
  # the people it waits on.
  defp place_vote_chase(%{not_voted: n} = pv, severity) when is_integer(n) and n > 0 do
    detail =
      case pv[:asking_next] do
        %Date{} = d -> "Mimi asks them next on #{Autogenesis.Announce.long_date(d)}."
        _ -> "A nudge usually settles it."
      end

    [
      %{
        id: "place_vote_chase",
        family: "place_vote",
        severity: if(severity == :urgent and is_nil(pv[:asking_next]), do: :attention, else: :info),
        about: :hosts,
        icon: "bell",
        title: "#{n} #{if n == 1, do: "hasn't", else: "haven't"} voted on the place",
        detail: detail,
        proposal: %{kind: :nudge, audience: "not_voted_place", topic: "place_vote", count: n, draft: nil, voice: :host}
      }
    ]
  end

  defp place_vote_chase(_, _), do: []

  defp round_end_line(noun, left) do
    case left do
      n when n <= 0 -> "The #{noun} ends today – with no day, it's marked as not happening and nobody is told."
      1 -> "The #{noun} ends tomorrow – with no day, it's marked as not happening and nobody is told."
      n -> "#{n} days left in the #{noun}."
    end
  end

  defp setup_noun("when"), do: "day"
  defp setup_noun("time"), do: "start time"
  defp setup_noun("place"), do: "place"
  defp setup_noun("link"), do: "link"
  defp setup_noun(other), do: to_string(other)

  defp setup_when(0), do: "it's today"
  defp setup_when(1), do: "it's tomorrow"
  defp setup_when(n), do: "#{n} days to go"

  defp shortfall_row(build, facts, out, by, days) when days > 0 do
    gap = Autogenesis.Outcome.gap_phrase(build, facts)
    floor = Autogenesis.Outcome.floor_phrase(build)
    title = Map.get(build, :title) || "it"

    [
      %{
        # Keyed on the DAY, so a host hears it as the deadline closes in rather
        # than once and never again -- but only once per day, and `watch_fired`
        # holds the severity so a wobble inside a band does not re-fire.
        id: "shortfall:#{by}:#{days}",
        family: "shortfall",
        severity: if(days <= 2, do: :urgent, else: :attention),
        about: :hosts,
        title: "#{out.line} – #{needs_phrase(gap, floor)} #{when_phrase(days)}",
        detail:
          "You said #{title} only runs at #{floor}. " <>
            "If it is short on #{Calendar.strftime(by, "%a, %b %-d")} it is off.",
        proposal: %{
          kind: :blast,
          audience: "not_responded",
          topic: "shortfall",
          draft: shortfall_draft(build, gap, days),
          voice: :host
        },
        icon: "alert-triangle"
      }
    ]
  end

  defp shortfall_row(build, facts, out, by, _days) do
    floor = Autogenesis.Outcome.floor_phrase(build)
    title = Map.get(build, :title) || "it"

    [
      %{
        # NOT keyed on the day: past the deadline this is one decision, and
        # re-offering it every morning would be nagging a host about something
        # they have already chosen to sit on.
        id: "shortfall:missed:#{by}",
        family: "shortfall",
        severity: :urgent,
        about: :hosts,
        title: "#{title} didn't reach #{floor}",
        detail:
          "#{out.line}, and the #{Calendar.strftime(by, "%b %-d")} deadline has passed. " <>
            "Calling it off keeps everything – the answers, the chat and the guest list – exactly as it is.",
        proposal: %{
          kind: :act,
          verb: "call_off",
          args: %{"reason" => call_off_reason(build, facts)},
          topic: "shortfall",
          draft: call_off_reason(build, facts),
          voice: :host,
          confirm: %{
            "title" => "Call it off?",
            "body" =>
              "Everyone on the event is told, and the calendar entry is withdrawn. " <>
                "Nothing is deleted – you can put it back on.",
            "ok" => "Call it off"
          }
        },
        icon: "circle-slash"
      }
    ]
  end

  defp needs_phrase(nil, floor), do: "needs #{floor}"
  defp needs_phrase(gap, _floor), do: "needs #{gap}"

  defp when_phrase(1), do: "by tomorrow"
  defp when_phrase(d), do: "in #{d} days"

  # The words that reach GUESTS, so they say what is true and ask for the one
  # thing that fixes it. Never "it is cancelled" -- it is not, yet.
  defp shortfall_draft(build, gap, days) do
    title = Map.get(build, :title) || "it"
    by = if days == 1, do: "tomorrow", else: "in #{days} days"

    case Autogenesis.Outcome.kind_for(build) do
      "amount" ->
        "We're #{gap} short on #{title} and we decide #{by} – if you meant to chip in, now's the moment."

      _ ->
        "#{title} needs #{gap} to go ahead and we decide #{by}. If you're in, say so?"
    end
  end

  # The reason recorded ON the event and shown to guests. Softer for money: a
  # fund that fell short was not "cancelled" by anybody, it just did not get
  # there, and the harsher word would be a small lie in the host's name.
  defp call_off_reason(build, facts) do
    floor = Autogenesis.Outcome.floor_phrase(build)
    words = Map.get(facts, :words)

    case Autogenesis.Outcome.kind_for(build) do
      "amount" -> Autogenesis.Words.render(words, "shortfall.reason.amount", %{"floor" => floor})
      _ -> Autogenesis.Words.render(words, "shortfall.reason.people", %{"floor" => floor})
    end
  end

  def coverage(facts, build, _today) do
    counts = Map.get(facts, :needs, %{})
    # Only the lists about food (Claims.food_items/1): with a carpool and a
    # shift rota beside the dishes, their words are not dishes.
    claims = Map.get(facts, :claims, [])
    # A seating plan's tables are places, never dishes (Claims.seat_lists/1).
    seats = Autogenesis.Claims.seat_lists(build)
    all = Enum.reject(claims, &MapSet.member?(seats, Map.get(&1, :list)))
    declared = Autogenesis.Claims.food_items(all)

    # A PAGE WHOSE LISTS ARE NOT FOOD HAS NOTHING TO COVER (walk, Journey 16):
    # a beach cleanup's jobs list was read as its dishes, and the desk led
    # with a ready Blast asking the volunteers for a vegetarian dish.
    items =
      cond do
        declared != [] -> Enum.map(declared, &to_string(Map.get(&1, :text) || Map.get(&1, :item)))
        claims != [] -> []
        true -> Map.get(facts, :claim_items, [])
      end

    if items == [] or counts == %{} do
      []
    else
      haystack = items |> Enum.map(&String.downcase/1) |> Enum.join(" | ")
      title = Map.get(build, :title) || "the event"
      tags = Autogenesis.Claims.taken_diet(declared)

      @synonyms
      |> Enum.filter(fn {key, _} -> Map.get(counts, key, 0) > 0 end)
      |> Enum.reject(fn {key, words} -> covered?(declared, haystack, words, key, tags) end)
      |> Enum.map(fn {key, _} ->
        n = counts[key]
        label = Needs.label(key)
        thing = thing_for(key)

        %{
          id: "coverage:#{key}",
          family: "coverage",
          severity: :attention,
          about: :hosts,
          title: "#{n} #{String.downcase(label)} coming – nothing #{thing} on the list",
          detail: "Nobody has claimed a #{thing} dish for #{title} yet.",
          proposal: %{
            kind: :blast,
            audience: "everyone",
            topic: "needs",
            draft: "We've got #{n == 1 && "someone" || "a few people"} who #{n == 1 && "is" || "are"} #{String.downcase(label)} coming to #{title} – could someone bring a #{thing} dish? Label it and you're a hero.",
            voice: :host
          },
          icon: "heart-handshake"
        }
      end)
    end
  end

  # SKELETON §1. Without a declared bring list this is the old match: does the
  # word appear anywhere across the claim rows — which answers "is a veggie
  # dish ON the list", counting an empty slot labelled "veggie main" as
  # covered. With the pointer we can ask the question that actually matters:
  # has anyone BROUGHT one. Only claimed rows and filled quota slots count.
  # DOCTRINE-AUDIT §10a. TWO ways a need can be answered, and the page decides
  # which it gets by whether it declares `claims.diet`:
  #
  #   * DECLARED TAGS -- what the person bringing it SAID the dish is, against
  #     the closed dish vocabulary. Exact, and the only one that can see a dish
  #     nobody described in words ("Sweet potato casserole" is vegetarian and
  #     says so nowhere).
  #   * THE WORDS -- the old read, kept as the fallback for every page that
  #     declares no diet field, which is nearly all of them today and every
  #     build that shipped before the pointer existed.
  #
  # ONCE THE PAGE IS USING TAGS THEY ARE AUTHORITATIVE, and the words stop
  # being consulted at all. Falling back to them anyway lets a dish called
  # "Vegetarian-style gravy (chicken stock)" answer a vegetarian need that its
  # own tags say it does not -- the exact false silence the tags were added to
  # stop. An empty tag set means the page is not tagging (a legacy build, or a
  # host who has not started), so the words still answer.
  defp covered?(declared, haystack, words, need, tags) do
    if MapSet.size(tags) > 0 do
      tagged?(need, tags)
    else
      worded?(declared, haystack, words)
    end
  end

  defp tagged?(need, tags) do
    need |> Needs.satisfied_by() |> Enum.any?(&MapSet.member?(tags, &1))
  end

  defp worded?([], haystack, words), do: satisfied?(haystack, words)

  defp worded?(declared, _haystack, words) when is_list(declared) do
    case String.downcase(Autogenesis.Claims.taken_text(declared)) do
      "" -> false
      taken -> satisfied?(taken, words)
    end
  end

  defp worded?(_, haystack, words), do: satisfied?(haystack, words)

  # Does the claim text POSITIVELY claim one of these properties?
  #
  # This used to be `String.contains?`, which reads a negation as a match: a
  # row saying "roast turkey - not vegetarian" contains "vegetarian", so four
  # vegetarians got no concern at all. Silence is this watcher's worst failure
  # -- it is the whole reason the watcher exists -- so a negated mention now
  # counts as NOT covered, which at worst asks a host to confirm something
  # already handled.
  #
  # A synonym that is ITSELF a negative claim ("no nuts", "nut-free",
  # "dairy free") keeps working: the lookback starts before the matched
  # phrase, so its own "no" is never read as negating it.
  defp satisfied?(text, words) do
    Enum.any?(words, fn w ->
      text |> occurrences(w) |> Enum.any?(&(not negated_before?(text, &1)))
    end)
  end

  # Byte offsets where `word` appears as a WORD, not inside one. The old match
  # was a bare substring, which is why the table carried " gf" with a leading
  # space -- and why "GF stuffing" (nothing before the g) was missed while
  # "sage and gf stuffing" matched. A trailing plural "s" still counts.
  defp occurrences(text, word) do
    len = byte_size(word)

    text
    |> :binary.matches(word)
    |> Enum.filter(fn {pos, _} -> bounded?(text, pos, len) end)
    |> Enum.map(fn {pos, _} -> pos end)
  end

  defp bounded?(text, pos, len) do
    starts? = pos == 0 or not letter?(binary_part(text, pos - 1, 1))
    tail = pos + len
    rest = byte_size(text) - tail

    ends? =
      cond do
        rest == 0 -> true
        not letter?(binary_part(text, tail, 1)) -> true
        binary_part(text, tail, 1) == "s" and
            (rest == 1 or not letter?(binary_part(text, tail + 1, 1))) -> true
        true -> false
      end

    starts? and ends?
  end

  defp letter?(<<c>>) when c >= ?a and c <= ?z, do: true
  defp letter?(_), do: false

  # A negator in the SAME clause, immediately before the match. Clause-scoped
  # on purpose, and the row separator "|" is one of the boundaries: rows are
  # joined into one haystack, and "not vegetarian | veggie chilli" must not
  # read as a negated veggie chilli. Within a clause only the word directly
  # before the match counts, so "no meat, vegetarian friendly" stays covered.
  defp negated_before?(_text, 0), do: false

  defp negated_before?(text, pos) do
    start = max(pos - @lookback, 0)

    text
    |> binary_part(start, pos - start)
    |> String.split(~r/[,.;:|]/)
    |> List.last()
    |> to_string()
    |> String.replace(~r/[^a-z]+/, " ")
    |> String.split(" ", trim: true)
    |> List.last()
    |> then(&(&1 in @negators))
  end

  # The word for the DISH that answers this need -- "nut-free" for a nut
  # allergy. This was a hand-written table that happened to agree with
  # Needs.@satisfied_by; two tables of one fact is the drift this codebase
  # keeps removing, so it reads the real one and falls back for a need
  # nothing can automatically satisfy ("other", the access needs).
  defp thing_for(key) do
    case Needs.satisfied_by(key) do
      [tag | _] -> String.downcase(Needs.dish_label(tag))
      [] -> String.replace(to_string(key), "_", " ")
    end
  end

  # ── access ─────────────────────────────────────────────────────────────────
  #
  # An access need with no mention anywhere the host writes (the details,
  # the page's text). The proposal is to the HOST: confirm, then tell that
  # guest privately — never a group message.
  @access_words %{
    "step_free" => ["step-free", "step free", "stairs", "stair", "elevator", "lift", "ramp", "wheelchair", "ground floor"],
    "seating" => ["seating", "chairs", "chair", "seats", "sit "],
    "quiet_space" => ["quiet", "calm", "sensory"],
    "sign_language" => ["sign language", "asl", "interpreter"],
    "large_print" => ["large print"],
    "service_animal" => ["service animal", "dogs welcome", "pets welcome", "dog-friendly", "pet-friendly"]
  }

  def access(facts, build, _today) do
    counts = Map.get(facts, :needs, %{})
    text = String.downcase(Map.get(facts, :page_text, "") <> " " <> (Map.get(facts, :details_line) || ""))
    title = Map.get(build, :title) || "the event"

    @access_words
    |> Enum.filter(fn {key, _} -> Map.get(counts, key, 0) > 0 end)
    |> Enum.reject(fn {_key, words} -> Enum.any?(words, &String.contains?(text, &1)) end)
    |> Enum.map(fn {key, _} ->
      who =
        Map.get(facts, :needs_people, [])
        |> Enum.filter(&(key in (&1[:access] || [])))
        |> Enum.map(& &1[:name])

      %{
        id: "access:#{key}",
        family: "access",
        severity: :attention,
        about: who,
        title: "#{Needs.label(key)} needed – nothing about it in the details",
        detail: "#{Enum.join(who, ", ")} asked for it. Confirm #{title}'s place works, then tell them directly.",
        proposal: %{kind: :details, audience: nil, topic: nil, draft: nil, voice: :host},
        icon: "heart-handshake"
      }
    end)
  end

  # ── the public page (PUBLIC-PAGE-PLAN) ─────────────────────────────────────
  #
  # The owner: an event goes public only when the host says so – "the
  # occasional meant-to-be private showing up in public is a problem" – and
  # not at create, because the event is not set up yet. So it starts off, the
  # switch lives in Settings, and this row is the nudge: one tap, only for a
  # host who ALREADY uses their page (another event is on it), and only once
  # the event looks ready – it has a date ahead and somebody has answered.
  #
  # The id is constant, so a dismissed row stays dismissed for this event.
  # The verb is `set_event_details`, which is auto: false: nothing puts an
  # event on a public page without a host's tap, whatever is handed to Mimi.
  def public_page(facts, _build, _today) do
    counts = Map.get(facts, :counts) || %{}
    answered = Map.get(counts, :going, 0) + Map.get(counts, :maybe, 0)
    days = Map.get(facts, :days_to_go)
    others = Map.get(facts, :public_page_others, 0)

    cond do
      Map.get(facts, :visibility) != "link" -> nil
      Map.get(facts, :share_with) in ["everyone", "people"] -> nil
      Map.get(facts, :cancelled) == true or Map.get(facts, :ended) == true or Map.get(facts, :finished_today) == true -> nil
      not is_integer(others) or others < 1 -> nil
      not is_integer(days) or days < 0 -> nil
      answered < 1 -> nil
      true -> public_page_concern(facts, others)
    end
  end

  defp public_page_concern(facts, others) do
    title = Map.get(facts, :title) || "this event"

    # UX-AUDIT-6 L2: making the EVENT public is not making the LIST public. On
    # an event whose names show to anyone who opens it, the one tap also keeps
    # them to people who've answered – said in the confirm, changeable in
    # Settings. A host who already chose a gate keeps it.
    open_list? = Map.get(facts, :list_level, "open") == "open"
    details = if open_list?, do: %{"share_with" => "everyone", "guest_list" => "rsvp"}, else: %{"share_with" => "everyone"}

    %{
      id: "public_page",
      family: "public_page",
      severity: :info,
      about: :hosts,
      title: "Put #{title} on your public page?",
      detail:
        "#{if others == 1, do: "Your other event is", else: "#{others} of your events are"} on your public page " <>
          "and your website. This one isn't, so people who find you there won't see it.",
      proposal: %{
        kind: :act,
        verb: "set_event_details",
        args: %{"details" => details},
        audience: nil,
        topic: nil,
        draft: nil,
        voice: :host,
        label: "Put it on",
        confirm: %{
          "title" => "Put it on your public page?",
          "body" =>
            "Anyone who finds your public page or your website will see it, and friends see it on their home. " <>
              if(open_list?, do: "Who's coming shows only to people who've answered. ", else: "") <>
              "You can change either in Settings whenever you like.",
          "ok" => "Put it on"
        }
      },
      icon: "globe"
    }
  end

  # ── invites: only the hosts invite, and there's still room ────────────────
  #
  # SETTINGS ON THE DESK (owner, Sep 27 2026). "Guests can invite others" off
  # is a fine choice for a dinner of twelve and the wrong one for a night that
  # is short of people with the day coming – and nothing said so. The row is
  # a suggestion, on the public page's pattern: one tap, `set_event_details`,
  # which is auto: false, so Mimi never opens the invitations by herself.
  #
  # "Room" is a number the HOST set, never a guess at what is a good turnout:
  # spots left under a capacity (at least two, and a quarter of it), or a
  # headcount aim not reached yet. An event with neither has no way to be
  # short, and stays quiet. Inside three weeks, never on the day itself
  # (an invitation that lands the morning of is not a seat).
  #
  # The id is constant, so a "Not now" stays down for this event.
  def invites(facts, build, _today) do
    days = Map.get(facts, :days_to_go)

    cond do
      Map.get(facts, :invite_policy) != "hosts" -> nil
      Map.get(facts, :cancelled) == true or Map.get(facts, :ended) == true or Map.get(facts, :finished_today) == true -> nil
      not (is_integer(days) and days >= 1 and days <= 21) -> nil
      true -> with(room when is_binary(room) <- invite_room(facts, build), do: invites_concern(facts, room))
    end
  end

  defp invite_room(facts, build) do
    cap = Map.get(facts, :capacity)
    left = Map.get(facts, :spots_left)

    case Autogenesis.Outcome.progress(build, facts) do
      %{kind: "headcount", met?: false, at: at, of: of} when is_number(at) and is_number(of) and of > at ->
        "#{trunc(at)} of the #{trunc(of)} you're hoping for"

      _ when is_integer(cap) and cap > 0 and is_integer(left) and left >= 2 and left * 4 >= cap ->
        "#{left} spot#{if left == 1, do: "", else: "s"} still open"

      _ ->
        nil
    end
  end

  defp invites_concern(facts, room) do
    title = Map.get(facts, :title) || "this event"

    %{
      id: "invites",
      family: "invites",
      severity: :info,
      about: :hosts,
      title: "#{String.capitalize(room)} – let guests invite?",
      detail:
        "Only you and your co-hosts can invite to #{title} right now. " <>
          "People on the list could bring in their friends – you can switch it back in Settings › Who.",
      proposal: %{
        kind: :act,
        verb: "set_event_details",
        args: %{"details" => %{"invite_policy" => "members"}},
        audience: nil,
        topic: nil,
        draft: nil,
        voice: :host,
        label: "Let them invite",
        confirm: %{
          "title" => "Let guests invite?",
          "body" => "Anyone on the list can send invitations to #{title}. Switch it back in Settings › Who whenever you like.",
          "ok" => "Let them invite"
        }
      },
      icon: "users"
    }
  end

  # ── arrival: an address, and nothing about finding the way in ─────────────
  #
  # SETTINGS ON THE DESK (owner, Sep 27 2026). The arrival note – the door, the
  # parking, the buzzer code – travels with the street to the people coming,
  # and on most events nobody fills it in until somebody is standing outside.
  # A few days out, on an in-person event that HAS a place (no place is
  # `setup/3`'s row, and a place still being voted on has no door yet), one
  # quiet row that opens Where. Never acts: only the host knows the way in.
  def arrival(facts, _build, _today) do
    days = Map.get(facts, :days_to_go)

    cond do
      Map.get(facts, :in_person) != true -> nil
      # A missing key is silence, never "not set" (the moduledoc's rule).
      Map.get(facts, :arrival_note_set) != false -> nil
      Map.get(facts, :cancelled) == true or Map.get(facts, :ended) == true or Map.get(facts, :finished_today) == true -> nil
      not (is_integer(days) and days >= 0 and days <= 3) -> nil
      not is_list(Map.get(facts, :setup_missing)) -> nil
      "place" in Map.get(facts, :setup_missing) -> nil
      Map.get(facts, :place_vote) != nil -> nil
      true -> arrival_concern(facts, days)
    end
  end

  defp arrival_concern(facts, days) do
    title = Map.get(facts, :title) || "the event"

    %{
      id: "arrival",
      family: "arrival",
      severity: if(days <= 1, do: :attention, else: :info),
      about: :hosts,
      title: "How do people find the way in to #{title}?",
      detail:
        "Add an arrival note – the door, parking, a buzzer code. The people coming see it with the address.",
      proposal: %{kind: :details, section: "where", label: "Add a note", audience: nil, topic: nil, draft: nil, voice: :host},
      icon: "pin"
    }
  end

  # ── a Pay button with nowhere to send anybody ────────────────────────────
  #
  # WALK-LOG Journey 40: a bake sale's order said "Send the money below" and
  # there was nothing below – the Pay button draws nothing for a buyer until
  # the host has a payment link, and it sat behind "you owe something", which
  # the host never does, so neither the page nor the desk ever asked for one.

  def pay_nowhere(facts, _build, _today) do
    cond do
      Map.get(facts, :pay_nowhere) != true -> nil
      Map.get(facts, :cancelled) == true or Map.get(facts, :ended) == true or Map.get(facts, :finished_today) == true -> nil
      true -> pay_nowhere_concern(facts)
    end
  end

  defp pay_nowhere_concern(facts) do
    title = Map.get(facts, :title) || "the event"

    %{
      id: "pay_nowhere",
      family: "pay",
      severity: :attention,
      about: :hosts,
      title: "Nobody can pay for #{title} yet",
      detail:
        "The event asks people to pay and has nowhere to send them. Add your Venmo, Cash App or PayPal – every Pay button on your events uses it.",
      # Straight to the payment handles (walk, Journey 66: "who" opened the
      # Who page, and the handles live on the profile – a detour).
      proposal: %{kind: :details, section: "pay", label: "Add a way to pay", audience: nil, topic: nil, draft: nil, voice: :host},
      icon: "wallet"
    }
  end

  # ── the guest list is showing ─────────────────────────────────────────────
  #
  # THE GUEST LIST'S OWN REVEAL (owner, Sep 27 2026). The host held the names
  # back until a moment; the moment passed and the names appeared on every
  # open page (`LifecycleSweeper.maybe_list_reveal/3`) – but nobody was told,
  # on purpose: whether "see who's coming" is worth a message is the host's.
  # So, in the day after, one row offering it, in words they read and change
  # before anything goes. Never acts: it is not in `@act_families`.
  #
  # Keyed on the instant, so a host who moves the reveal gets the offer again
  # for the new one, and a "Not now" stays down for this one.
  def list_revealed(facts, _build, _today) do
    hours = Map.get(facts, :list_revealed_hours)
    counts = Map.get(facts, :counts) || %{}

    cond do
      not (is_integer(hours) and hours < 24) -> nil
      not is_binary(Map.get(facts, :list_reveal_at)) -> nil
      Map.get(facts, :cancelled) == true or Map.get(facts, :ended) == true or Map.get(facts, :finished_today) == true -> nil
      Map.get(counts, :going, 0) + Map.get(counts, :maybe, 0) < 1 -> nil
      true -> list_revealed_concern(facts)
    end
  end

  defp list_revealed_concern(facts) do
    title = Map.get(facts, :title) || "the event"

    %{
      id: "list_reveal:" <> Map.get(facts, :list_reveal_at),
      family: "list_reveal",
      severity: :info,
      about: :hosts,
      title: "Who's coming to #{title} is showing now",
      detail: "The guest list you held back just opened. Tell people so they go and look?",
      proposal: %{
        kind: :blast,
        audience: "everyone",
        topic: "list_reveal",
        draft: "Who's coming to #{title} is up – have a look on the event.",
        voice: :host
      },
      icon: "users"
    }
  end

  # ── transport (PHASE-PLAN §2) ──────────────────────────────────────────────
  #
  # Fires only on a page that ASKS. Two shapes, and neither one assigns
  # anyone to anyone: people need lifts and nobody has offered (ask the
  # group), or the seats do not cover the need (say how short it is). The
  # match itself is a desk row with a draft the host posts.
  def transport(facts, build, _today) do
    summary = Map.get(facts, :transport) || %{}

    cond do
      not Map.get(facts, :transport_asked, false) -> nil
      Map.get(summary, :need, 0) == 0 -> nil
      Map.get(summary, :short, 0) == 0 -> nil
      true -> short_of_seats(summary, build)
    end
  end

  # ── asks (ASKS-PLAN §1) ────────────────────────────────────────────────────
  #
  # The host asked their guests something and some of them haven't answered.
  # ONE concern for the worst question, never one per question — six chases
  # on a desk is how a host learns to stop reading it. Deliberately NOT in
  # @act_families: nothing here sends itself, because the words that would go
  # to guests are about the host's own question and only the host can judge
  # them. The desk row opens the composer with a draft.
  def asks(facts, _build, _today) do
    days = Map.get(facts, :days_to_go)

    case Map.get(facts, :asks_owing, []) |> Enum.sort_by(&(-&1.count)) do
      [] ->
        nil

      [worst | _] ->
        required? = required_ask?(facts, worst.key)

        # Before the last week it is too early to be nagging about a shirt
        # size; a REQUIRED question is a different thing and speaks up as
        # soon as somebody is late with it.
        cond do
          not required? and (is_nil(days) or days > 7) -> nil
          # Once it has happened there is nothing left to ask before it (walk,
          # Journey 35: the day after a race the desk still chased the waiver).
          is_integer(days) and days < 0 and not during?(facts) -> nil
          true -> asks_concern(worst, required?, days, facts)
        end
    end
  end

  # ── guests by name (GUESTS §1) ─────────────────────────────────────────────
  #
  # Somebody is bringing a head the host has no name for. On a page that only
  # ASKS for names this is a nicety and waits until the last week; on one that
  # REQUIRES them the gap can only have come from the host recording an answer
  # themselves, or from turning the rule on after people had already answered
  # — both worth saying sooner, because the door list is wrong until somebody
  # fixes it and only the host can.
  #
  # Deliberately NOT in @act_families, for the same reason `asks` is not: the
  # words that chase a name are about the host's own door policy, and nobody
  # but the host can judge them.
  def guest_names(facts, _build, _today) do
    mode = Map.get(facts, :guest_names) || "off"
    owing = Map.get(facts, :guests_owing, []) || []
    days = Map.get(facts, :days_to_go)

    cond do
      not Autogenesis.Guests.asked?(mode) -> nil
      owing == [] -> nil
      mode != "required" and (is_nil(days) or days > 7) -> nil
      true -> guest_names_concern(owing, mode, days, facts)
    end
  end

  defp guest_names_concern(owing, mode, days, facts) do
    heads = owing |> Enum.map(& &1.missing) |> Enum.sum()
    required? = mode == "required"
    soon? = is_integer(days) and days <= 2

    %{
      # The id carries the size of the gap, so closing part of it and leaving
      # the rest is a NEW row rather than one the host already put down.
      id: "guests:#{heads}:#{length(owing)}",
      family: "guests",
      severity: if(required? and soon?, do: :attention, else: :info),
      about: :hosts,
      title:
        "#{heads} guest#{if heads == 1, do: "", else: "s"} coming without a name" <>
          if(required?, do: " – and this event needs every one", else: ""),
      detail: guest_names_detail(owing),
      # ASSISTANT-BLUEPRINT §3.2: a message to the people BRINGING the unnamed
      # guests, and only them, in words the host can change ("guests.ask").
      # This was a row with no draft on the argument that only the host knows
      # why they want the names; the words are theirs to change now, which is
      # that same argument answered.
      proposal: %{
        kind: :act,
        verb: "send_blast",
        args: %{
          "keys" => Enum.map(owing, & &1.key),
          "text" => Autogenesis.Words.render(Map.get(facts, :words), "guests.ask", %{"title" => facts_title(facts)})
        },
        topic: "guests",
        audience: nil,
        draft: nil,
        voice: :host
      },
      icon: "users"
    }
  end

  defp guest_names_detail(owing) do
    shown = owing |> Enum.take(3) |> Enum.map(& &1.name)
    rest = length(owing) - length(shown)
    who = if rest == 0, do: Enum.join(shown, ", "), else: "#{Enum.join(shown, ", ")} and #{rest} more"
    "Waiting on #{who}"
  end

  defp required_ask?(facts, key) do
    Enum.any?(Map.get(facts, :asks, []) || [], &(&1["key"] == key and &1["required"]))
  end

  defp asks_concern(worst, required?, days, facts) do
    soon? = is_integer(days) and days <= 2
    keys = Map.get(worst, :keys) || []

    %{
      id: "asks:#{worst.key}",
      family: "asks",
      severity: if(required? and soon?, do: :attention, else: :info),
      about: :hosts,
      title:
        "#{worst.count} of #{worst.of} haven't answered \"#{worst.label}\"" <>
          if(required?, do: " – and it's one you need", else: ""),
      # Name them. The concern row wins over the desk's own phase row, so if
      # the names only lived there the host would never see one.
      detail: asks_detail(worst),
      # ASSISTANT-BLUEPRINT §3.2: to EXACTLY the people who owe the answer,
      # in the host's words ("asks.ask") – the row is one tap, and a host who
      # hands the job to Mimi has it sent without the tap. It used to open a
      # composer addressed to everyone coming.
      proposal:
        if keys != [] do
          %{
            kind: :act,
            verb: "send_blast",
            args: %{
              "keys" => keys,
              "text" => Autogenesis.Words.render(Map.get(facts, :words), "asks.ask", %{"title" => facts_title(facts), "question" => worst.label})
            },
            topic: "asks",
            items: [worst.label],
            audience: nil,
            draft: nil,
            voice: :host
          }
        else
          %{kind: :blast, audience: "going", topic: "asks", items: [worst.label], draft: nil, voice: :host}
        end,
      icon: "help-circle"
    }
  end

  defp asks_detail(%{names: names} = worst) when is_list(names) and names != [] do
    shown = Enum.take(names, 3)
    rest = length(names) - length(shown)
    who = if rest == 0, do: Enum.join(shown, ", "), else: "#{Enum.join(shown, ", ")} and #{rest} more"

    case worst[:line] do
      nil -> "Waiting on #{who}"
      line -> "Waiting on #{who} · so far: #{line}"
    end
  end

  defp asks_detail(worst) do
    case worst[:line] do
      nil -> "Nobody has answered it yet"
      line -> "So far: #{line}"
    end
  end

  defp short_count(summary) do
    case Map.get(summary, :short) do
      n when is_integer(n) -> n
      _ -> Map.get(summary, :need, 0)
    end
  end

  defp short_of_seats(summary, build) do
    need = summary.need
    seats = summary.seats
    short = summary.short
    title = Map.get(build, :title) || "the event"

    %{
      id: "transport:short",
      family: "transport",
      severity: if(seats == 0, do: :attention, else: :info),
      about: :hosts,
      title:
        if seats == 0 do
          "#{need} #{if need == 1, do: "person needs", else: "people need"} a ride – nobody has offered"
        else
          "#{short} still #{if short == 1, do: "needs", else: "need"} a ride – #{seats} spare seat#{if seats == 1, do: "", else: "s"} between everyone driving"
        end,
      detail: "Ask whoever is driving to #{title} whether they have room.",
      # ASSISTANT-BLUEPRINT §3.2: the ask is a template now ("transport.ask"),
      # so the row is one tap and the job can be handed to Mimi.
      proposal: %{
        kind: :blast,
        audience: "going",
        topic: "transport",
        draft: Autogenesis.Words.text(build, "transport.ask", %{"short" => max(short_count(summary), 1), "title" => title}),
        voice: :host
      },
      icon: "car"
    }
  end

  # ── questions ──────────────────────────────────────────────────────────────
  # ASSISTANT-BLUEPRINT §3.4: a question one of the host's SAVED answers
  # answers gets those words, ready – on the page Mimi may post them by herself
  # when the questions job is on Handle it; a private one is always the host's
  # to send. The pick is a model's, made once and cached (`Answers`); the words
  # are only ever the host's. [Until Sep 21 2026 this matched "what time",
  # "when", "where" and "address" against the details (`details_answer/3`),
  # which answered nothing else; the details are live saved answers now.]
  #
  # A GUEST'S PRIVATE LINE IS NOT A DESK ROW (owner, Sep 25 2026 –
  # MESSAGES-PLAN): it reaches the hosts as a push and in Messages → Guests,
  # and a row here as well was the same news twice. The brief still carries
  # them (`:private`), because Mimi answers them from the saved answers.
  def questions(facts, _build, _today) do
    case Map.get(facts, :open_questions, []) |> Enum.reject(&(&1[:source] == :private)) do
      [] ->
        nil

      qs ->
        first = hd(qs)

        # The saved answer's own words, as the host saved them; Mimi says
        # them in her voice ("questions.answer").
        saved =
          case Autogenesis.Answers.question_key(first) do
            key when is_binary(key) ->
              case Map.get(Map.get(facts, :answer_matches, %{}), key) do
                text when is_binary(text) -> text
                _ -> nil
              end

            _ ->
              nil
          end

        answer = saved && Autogenesis.Words.render(Map.get(facts, :words), "questions.answer", %{"answer" => saved})

        %{
          id: "questions:#{first[:source] || :chat}:#{first[:id]}",
          family: "questions",
          severity: :attention,
          about: :hosts,
          title: questions_title(qs, first, answer),
          detail: question_detail(first),
          proposal: question_proposal(first, answer),
          icon: "hand"
        }
    end
  end

  # FACTS-HANDOFF §3: a question reaches the host from TWO places now, and the
  # row has to say which — the words differ, and so does where the answer goes.
  # A page question carries `from` only when its box lets the hosts see who
  # asked (Autogenesis.GuestNames); an anonymous one has no name to reach for,
  # and the row says "Someone".
  defp questions_title(qs, first, answer) do
    n = length(qs)
    page? = first[:source] == :page

    cond do
      # `is_binary/1` rather than the bare value: `answer` is the drafted TEXT
      # or nil, and Elixir's `and` demands a boolean on the left — `nil and x`
      # raises rather than reading as false. The original single-condition
      # `cond` was truthy and safe; pairing it with a second test is what
      # needed the guard.
      is_binary(answer) and page? -> "#{first[:from] || "Someone"} asked something you've answered before – it's ready to go on the page"
      is_binary(answer) -> "#{first[:from]} asked something you've answered before"
      n == 1 and page? and is_binary(first[:from]) -> "#{first[:from]}'s question on your page is waiting on you"
      n == 1 and page? -> "A question on your page is waiting on you"
      n == 1 -> "A question in the chat is waiting on you"
      true -> "#{n} questions are waiting on you"
    end
  end

  defp question_detail(%{source: :page, from: from} = q) when is_binary(from),
    do: "#{from}: “#{String.slice(q[:body] || "", 0, 120)}”"

  defp question_detail(%{source: :page} = q),
    do: "“#{String.slice(q[:body] || "", 0, 120)}”"

  defp question_detail(q),
    do: "#{q[:from]}: “#{String.slice(q[:body] || "", 0, 120)}”"

  # THE ANSWER GOES BACK WHERE THE QUESTION WAS ASKED. A page question is
  # answered ON the page, which is the whole point of a Q&A box — one answer
  # serves everybody who opens it afterwards — and posting it to the chat
  # instead would leave the box still reading "no questions yet" to every guest.
  #
  # WITH NO DRAFT THE ROW IS STILL AN ACT, not a dead end: the verb carries the
  # row it answers and the desk opens a box to type in. The alternative was a
  # :none row telling the host to go and find the component themselves, which
  # is a notification rather than a manager.
  # No draft: the details answer is worded as Mimi ("Mimi here – …"), and
  # this reply goes out as the host, to one person, about whatever they asked.
  # ASSISTANT-BLUEPRINT §3.4: the question rides in the args (`question`) so
  # "Save as an answer" on the desk saves the question the guest asked, not
  # the row's sentence about it. (A guest's PRIVATE question is not a row at
  # all since MESSAGES-PLAN – it is answered in Messages → Guests.)
  defp question_proposal(%{source: :page} = q, answer) do
    args = %{"collection" => q[:collection], "id" => q[:id], "question" => q[:body]}

    %{
      kind: :act,
      verb: "answer_question",
      args: if(answer, do: Map.put(args, "text", answer), else: args),
      audience: nil,
      topic: "questions",
      draft: answer,
      voice: if(answer, do: :mimi, else: :host)
    }
  end

  defp question_proposal(_q, answer) when is_binary(answer) do
    %{kind: :act, verb: "post_chat", args: %{"text" => answer}, audience: nil, topic: "questions", draft: answer, voice: :mimi}
  end

  defp question_proposal(_q, _answer) do
    %{kind: :chat, audience: nil, topic: nil, draft: nil, voice: :host}
  end

  # ── seat opened (the waitlist) ────────────────────────────────────────────
  #
  # A seat freed up and someone is waiting: the first in line takes it. An
  # `:act` (admit_next) the "waitlist" family may run by itself; the desk's
  # capacity row already shows the same fact as "Let them in".
  #
  # DAYS-AND-SLOTS-PLAN §A2: the same row for a DAY with its own limit that
  # has room again while somebody waits for it ("Sat 4: 1 spot open · 2
  # waiting"). The same verb lets them in – on that day.
  def seat_opened(facts, build, _today) do
    left = Map.get(facts, :spots_left)
    waiting = Map.get(facts, :waiting, 0)
    open_days = Map.get(facts, :day_openings) || []
    closed? = Map.get(build, :rsvp_closed) == true

    cond do
      is_integer(left) and left > 0 and is_integer(waiting) and waiting > 0 and not closed? ->
        %{
          id: "seat_opened:#{left}:#{waiting}",
          family: "waitlist",
          severity: :attention,
          about: :hosts,
          title: "#{left} spot#{if(left == 1, do: "", else: "s")} open · #{waiting} waiting",
          detail: "The first in line can take it – they get a note the moment they're in.",
          proposal: %{kind: :act, verb: "admit_next", args: %{}, audience: nil, topic: "waitlist", draft: nil, voice: :mimi},
          icon: "users"
        }

      open_days != [] and not closed? ->
        d = hd(open_days)

        %{
          id: "seat_opened:day#{d["n"]}:#{d["left"]}:#{d["waiting"]}",
          family: "waitlist",
          severity: :attention,
          about: :hosts,
          title: "#{d["label"]}: #{d["left"]} spot#{if(d["left"] == 1, do: "", else: "s")} open · #{d["waiting"]} waiting",
          detail: "The first in line for #{d["label"]} can take it – they get a note the moment they're in.",
          proposal: %{kind: :act, verb: "admit_next", args: %{}, audience: nil, topic: "waitlist", draft: nil, voice: :mimi},
          icon: "users"
        }

      true ->
        nil
    end
  end

  # ── asking to join ───────────────────────────────────────────────────────
  #
  # REQUESTS GO ON THE DESK (walk, Journey 67). Somebody holding the link to
  # an event they are not on asks to join; the request reached every host as
  # an Alert on home, and the event's own desk never showed it – the host
  # running the event from inside it never saw anybody waiting. One row for
  # the newest person, the rest counted, like Mimi's flags: an answer to one
  # brings up the next. The answer settles the home Alert too.
  def join_requests(facts, _build, _today) do
    case Map.get(facts, :join_requests, []) do
      [%{requester_id: id, name: name} | rest] when is_integer(id) ->
        more = if rest == [], do: "", else: " · #{length(rest)} more asking"

        %{
          id: "join:#{id}",
          family: "join",
          severity: :attention,
          about: :hosts,
          title: "#{name || "Someone"} asked to join" <> more,
          detail: "They can't see the event until you let them in.",
          proposal: %{
            kind: :join_request,
            requester_id: id,
            options: [%{"value" => "approve", "label" => "Let them in"}, %{"value" => "decline", "label" => "Not this time"}],
            audience: nil,
            topic: "join",
            draft: nil,
            voice: :host
          },
          icon: "users"
        }

      _ ->
        nil
    end
  end

  # ── photos waiting (the album gate) ───────────────────────────────────────
  #
  # The host turned the gate on and pictures are queued behind it. Purely a
  # consequence of a switch they threw themselves, so it is an ordinary
  # `:info` row rather than something to be alarmed by — but it MUST exist,
  # because a gate nobody is told about is just a wall that quietly stopped
  # working, and the person it stops working for is a guest who thinks their
  # upload failed.
  #
  # NOT in @act_families, and it never will be. Letting Mimi decide which
  # photographs of somebody's party the rest of the party may see is not a
  # judgement the platform gets to make on a host's behalf — the whole reason
  # the gate exists is that a person wanted to look first.
  #
  # `pending_photos` comes off the brief, which reads it through
  # `Memories.partitioned/1` — the same function the album's own markers read,
  # so the count here and the pictures over there cannot disagree.
  def photos_waiting(facts, _build, _today) do
    waiting = Map.get(facts, :pending_photos, 0)

    if is_integer(waiting) and waiting > 0 do
      %{
        id: "photos_waiting:#{waiting}",
        family: "photos",
        severity: :info,
        about: :hosts,
        title: "#{waiting} photo#{if(waiting == 1, do: "", else: "s")} waiting for you",
        detail:
          "Nobody else can see #{if(waiting == 1, do: "it", else: "them")} until you say so – " <>
            "whoever added #{if(waiting == 1, do: "it", else: "them")} still can.",
        # A DOOR, not a decision (PRODUCT-FLOW "Dead ends"): the row used to
        # carry no action at all, so a host told photos were waiting had to go
        # and find them. "Review" opens them, one Show or Keep hidden each –
        # the host still decides every one, and Mimi never does.
        proposal: %{kind: :review_photos, audience: nil, topic: "photos", draft: nil, voice: :host},
        icon: "camera"
      }
    end
  end

  # ── to review (UX-AUDIT-6 M2) ──────────────────────────────────────────────
  #
  # ONE ROW for everything waiting on a host's look. Its id carries the newest
  # thing in each queue, so "Not now" (the desk's put-down, `Care.dismiss`)
  # holds until something NEW arrives and then the row is back – and the desk
  # always has its own Review button besides, so putting the row down never
  # takes the screen away.
  def to_review(facts, _build, _today) do
    reports = Map.get(facts, :reported_messages, []) || []
    flags = Map.get(facts, :screen_flags, []) || []
    items = Map.get(facts, :reported_items, []) || []
    n = length(reports) + length(flags) + length(items)

    if n > 0 do
      marker =
        [
          reports |> Enum.map(& &1[:latest_report_id]) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> 0 end),
          flags |> Enum.map(& &1[:id]) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> 0 end),
          items |> Enum.map(& &1[:latest_report_id]) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> 0 end)
        ]
        |> Enum.join("-")

      %{
        id: "review:#{marker}",
        family: "reports",
        severity: :attention,
        about: :hosts,
        title: review_title(reports, flags, items, n),
        detail: review_detail(reports, flags, items),
        proposal: %{kind: :review, count: n, audience: nil, topic: "review", draft: nil, voice: :host},
        icon: "flag"
      }
    end
  end

  defp review_title([_], [], [], 1), do: "Someone reported a message"
  defp review_title([], [_], [], 1), do: "Mimi flagged something a guest added"
  defp review_title([], [], [%{kind: "photo"}], 1), do: "Someone asked to take a photo down"
  defp review_title([], [], [%{kind: "review"}], 1), do: "Someone reported a review"
  defp review_title([], [], [_], 1), do: "Someone reported a guestbook entry"
  defp review_title(_, _, _, n), do: "#{n} things to look at"

  defp review_detail(reports, flags, items) do
    [
      reports != [] && "reported in the chat",
      items != [] && "reported on the event",
      flags != [] && "flagged by Mimi"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(", ")
    |> then(fn line -> String.capitalize(String.first(line) || "") <> String.slice(line, 1..-1//1) end)
  end

  @doc """
  One reported photo, guestbook entry or review, worded for the review screen
  (UX-AUDIT-6 M2) – the same shape a chat report's row has. `item` is
  `Moderation.open_items_for_hosts/1`'s, with `from` (who added it) and
  `mimi` (her read) filled in by the caller.
  """
  def reported_item(item) do
    what = %{"photo" => "a photo", "guestbook" => "a guestbook entry", "review" => "a review"}[item.kind] || "something"
    who = item[:from] || "someone"

    title =
      cond do
        item.kind == "photo" and item.count > 1 -> "#{item.count} people asked to take down a photo from #{who}"
        item.kind == "photo" -> "Someone asked to take down a photo from #{who}"
        item.count > 1 -> "#{item.count} people reported #{what} from #{who}"
        true -> "Someone reported #{what} from #{who}"
      end

    reasons =
      case Enum.map(item[:reasons] || [], &Map.get(%{"spam" => "spam", "harassment" => "harassment", "inappropriate" => "inappropriate", "other" => "something else", "in_it" => "they're in it"}, &1, &1)) do
        [] -> nil
        words -> Enum.join(words, ", ")
      end

    quote_line = if item.kind != "photo", do: "“#{String.slice(item[:excerpt] || "", 0, 120)}”"

    detail =
      [quote_line, reasons, is_binary(item[:mimi]) && item[:mimi] != "" && "Mimi: #{item[:mimi]}"]
      |> Enum.filter(&is_binary/1)
      |> Enum.join(" – ")

    %{
      id: "item:#{item.target}",
      family: "reports",
      severity: :attention,
      about: :hosts,
      title: title,
      detail: if(detail == "", do: "Nobody else is told who asked.", else: detail),
      proposal: %{
        kind: :item_report,
        target: item.target,
        item_kind: item.kind,
        image: if(item.kind == "photo", do: item[:excerpt]),
        member_key: item[:author_key],
        options: [
          %{"value" => "remove", "label" => "Take it down"},
          %{"value" => "keep", "label" => "Keep it"}
        ],
        audience: nil,
        topic: "reports",
        draft: nil,
        voice: :host
      },
      icon: if(item.kind == "photo", do: "camera", else: "flag")
    }
  end

  # ── reported messages (the chat's report) ─────────────────────────────────
  #
  # A guest flagged something said in the event's chat. The HOSTS moderate
  # their own event, so the row is theirs: the message, why, and two answers —
  # "Remove message" (a host delete) or "Keep it" (closed for the desk; the
  # platform's own queue is untouched either way) — plus a way to the person,
  # because the roster is where remove and ban already live.
  #
  # ONE ROW PER MESSAGE, most recently reported first, so the id carries the
  # message and a decision on one never hides the next. Never who reported it:
  # `Moderation.open_for_hosts/1` does not read the reporter at all, so there
  # is nothing here that could leak it. A host's own (or Mimi's) message never
  # arrives — that report went to the platform only.
  #
  # NOT an act family, and never will be. Which of somebody's guests' words the
  # rest of the party may read is a host's judgement, like which photographs —
  # and the proposal is a `:report`, which no Care path runs by itself.
  def reported_messages(facts, _build, _today) do
    case Map.get(facts, :reported_messages, []) do
      [%{message_id: id} = r | rest] when is_integer(id) ->
        more = if rest == [], do: "", else: " · #{length(rest)} more waiting"

        %{
          id: "reports:#{id}",
          family: "reports",
          severity: :attention,
          about: :hosts,
          title: reported_title(r) <> more,
          detail: reported_detail(r),
          proposal: %{
            kind: :report,
            message_id: id,
            member_key: r[:sender_key],
            options: [
              %{"value" => "remove", "label" => "Remove message"},
              %{"value" => "keep", "label" => "Keep it"}
            ],
            audience: nil,
            topic: "reports",
            draft: nil,
            voice: :host
          },
          icon: "flag"
        }

      _ ->
        nil
    end
  end

  defp reported_title(%{from: from, count: n}) when is_integer(n) and n > 1,
    do: "#{n} people reported a message from #{from || "someone"}"

  defp reported_title(%{from: from}), do: "Someone reported a message from #{from || "someone"}"

  @reason_words %{"spam" => "spam", "harassment" => "harassment", "inappropriate" => "inappropriate", "other" => "something else"}

  defp reported_detail(r) do
    quote_line = "“#{String.slice(r[:body] || "", 0, 120)}”"

    line =
      case Enum.map(r[:reasons] || [], &Map.get(@reason_words, &1, &1)) do
        [] -> quote_line
        words -> "#{quote_line} – #{Enum.join(words, ", ")}"
      end

    # SCREENING: Mimi's read of it, when she is checking this event. Host-only
    # words like everything on the desk; never shown to a guest.
    case r[:mimi] do
      m when is_binary(m) and m != "" -> "#{line}\nMimi: #{m}"
      _ -> line
    end
  end

  # ── screened (Mimi checked something a guest added) ───────────────────────
  #
  # SCREENING (Sep 18 2026, owner). With the "screen" job on "Tell me", Mimi
  # checks every photo, video and file added to the drop and every guest's
  # chat message, and what she says is not okay waits here for the host:
  #
  #   * a PHOTO waits unseen by other guests (the gate holds it) – Show
  #     everyone / Keep hidden;
  #   * a MESSAGE stays in the chat, but its push and email wait – Remove
  #     message / Keep it, and keeping it sends them.
  #
  # With the job on "Handle it" nothing arrives here: Mimi decided, and what
  # she did is in the log with an Undo. The description is Mimi's words to the
  # HOST, and nothing on this row ever reaches a guest.
  #
  # ONE ROW PER ITEM, newest first, like the reports above, so a decision on
  # one never hides the next.
  def screened(facts, _build, _today) do
    case Map.get(facts, :screen_flags, []) do
      [%{id: id, subject: subject} = f | rest] when is_integer(id) ->
        more = if rest == [], do: "", else: " · #{length(rest)} more waiting"

        %{
          id: "screen:#{id}",
          family: "screen",
          severity: :attention,
          about: :hosts,
          title: screened_title(f) <> more,
          detail: screened_detail(f),
          proposal: %{
            kind: :screen,
            screening_id: id,
            subject: subject,
            member_key: f[:author_key],
            options: screened_options(subject, is_binary(f[:blur])),
            audience: nil,
            topic: "screen",
            draft: nil,
            voice: :host
          },
          icon: if(subject in ["photo", "upload"], do: "camera", else: "flag")
        }

      _ ->
        nil
    end
  end

  defp screened_title(%{subject: "photo", from: from}), do: "Mimi held back a photo from #{from || "someone"}"
  defp screened_title(%{subject: "upload", kind: "video", from: from}), do: "Mimi held back a video #{from || "someone"} put on the page"
  defp screened_title(%{subject: "upload", kind: "audio", from: from}), do: "Mimi held back a voice clip from #{from || "someone"}"
  defp screened_title(%{subject: "upload", from: from}), do: "Mimi held back a picture #{from || "someone"} put on the page"
  defp screened_title(%{subject: "entry", kind: "review", from: from}), do: "Mimi flagged a review from #{from || "someone"}"
  defp screened_title(%{subject: "entry", from: from}), do: "Mimi flagged a guestbook entry from #{from || "someone"}"
  defp screened_title(%{from: from}), do: "Mimi flagged a message from #{from || "someone"}"

  # BLUR (Sep 27 2026): Mimi made a blurred copy the host can share instead.
  defp screened_detail(%{subject: s, blur: b} = f) when s in ["photo", "upload"] and is_binary(b),
    do: "#{f[:description] || "It may not be okay to show."} Mimi blurred that part – nobody else sees either until you say."

  defp screened_detail(%{subject: s} = f) when s in ["photo", "upload"],
    do: "#{f[:description] || "It may not be okay to show."} Nobody else can see it until you say so."

  defp screened_detail(%{subject: "entry"} = f),
    do: "“#{String.slice(f[:excerpt] || "", 0, 120)}”\nMimi: #{f[:description] || "It may not be okay."} It's still on the page."

  defp screened_detail(f) do
    "“#{String.slice(f[:excerpt] || "", 0, 120)}”\nMimi: #{f[:description] || "It may not be okay."} " <>
      "It's still in the chat – nobody's been notified yet."
  end

  defp screened_options(s, true) when s in ["photo", "upload"],
    do: [
      %{"value" => "blur", "label" => "Share blurred"},
      %{"value" => "show", "label" => "Share the original"},
      %{"value" => "hide", "label" => "Keep hidden"}
    ]

  defp screened_options(s, _) when s in ["photo", "upload"],
    do: [%{"value" => "show", "label" => "Show everyone"}, %{"value" => "hide", "label" => "Keep hidden"}]

  defp screened_options("entry", _),
    do: [%{"value" => "remove", "label" => "Take it down"}, %{"value" => "keep", "label" => "Keep it"}]

  defp screened_options(_, _),
    do: [%{"value" => "remove", "label" => "Remove message"}, %{"value" => "keep", "label" => "Keep it"}]

  # -- who has and has not LOOKED: removed (owner, Sep 19 2026) --------------
  #
  # SEND-PLAN section 1: the host is never told what a guest did with a
  # MESSAGE. Not who opened it, not who has the app, not who has muted,
  # blocked or stopped anything. Those are facts about a guest's relationship
  # with Mimi, and a host is a third party to them.
  #
  # SCOPED, not absolute. What a guest did with a message goes; what they
  # ANSWERED stays, because an answer is something they gave the host. So the
  # chase, the maybes, the unpaid and the unopened-invitation row are all
  # untouched, and two rows came out:
  #
  #   * `unseen_change/3` - "told, and hasn't opened anything since", with each
  #     person named and marked reachable or not. Its whole act was to put a
  #     name in front of a host so they could ring somebody who had been
  #     ignoring them, so there was no version that kept the act and lost the
  #     exposure.
  #   * `drifted_regulars/3` - the same shape for a regular who had not opened
  #     a recurring event in four rounds (UX-AUDIT-7 H3).
  #
  # WHAT SURVIVES, and is the more important half of H3: the platform still
  # stops WRITING a Going it has no evidence for (`StandingRsvps` dormancy),
  # and still asks the GUEST, one tap, in their own card. That was never about
  # telling the host anything - it is the platform declining to assert a fact,
  # which is the opposite of reporting one.
  #
  # `Autogenesis.LastSeen` stays for exactly that, and `Reach.unseen_since/3`
  # and `unreachable_of/1` keep their live callers in `AutoChase`, where they
  # SUPPRESS - do not nag somebody who already looked, do not spend the cap on
  # somebody nobody can reach. Reading a guest to send them less is the
  # legitimate use; reading them to tell a host about it is not.

  @doc """
  A SECTION ISN'T DRAWING, AND THE HOST IS THE ONLY ONE WHO CAN FIX IT
  (UX-AUDIT-7 M4).

  The renderer catches the failure and keeps the page up – "This section hit a
  snag", or nothing at all for a component it does not know – and reports it as
  a funnel row. The guest sees a hole where the schedule, the bring list or the
  sign-up was, and until now the host was never told: not a row, not a push, no
  offer to fix it. They are also the least likely to notice for themselves,
  because half these failures depend on the viewer or on data that arrives
  later, and the host's own copy renders fine.

  `Autogenesis.RenderFaults` does the holding-off: non-owner viewers, two
  sessions before it is a fault at all, and the window opens at the page's last
  change so a fix clears it.

  NO PROPOSAL. Repairing a generated page is the "let Mimi shape the page"
  path, which is a card-shaped act (`Care.act/4` on `:add`) and a node repair
  is not a card – wiring one through would be a new kind of automatic page
  write, which is a plan of its own and not something to slip in under a
  watcher. The host has both doors already: edit mode, or asking Mimi in the
  desk. What was missing was being told, and that is what this is.
  """
  def render_broken(facts, _build, _today) do
    case Map.get(facts, :render_faults, []) do
      [%{} = worst | rest] ->
        more = length(rest)

        %{
          # One id per node, so fixing one does not re-raise the others and a
          # dismissed row comes back if the same section breaks again after a
          # later change to the page.
          id: "render:#{worst.component}:#{worst.path}",
          # ITS OWN FAMILY, not "shape". A shape row is :info, never pushed
          # (`Care.do_sweep/2` drops the whole family from `told`) and hidden
          # from a co-host – all three right for "would you like a photo wall?"
          # and all three wrong for "the schedule is a hole on everyone's
          # device". It is not in `Manager.act_families/0`, so it can only ever
          # tell; it is a guard in `Running` for the same reason `reports` is.
          family: "render",
          severity: :urgent,
          about: :hosts,
          title: render_broken_title(worst, more),
          detail: render_broken_detail(worst),
          proposal: %{kind: :none, audience: nil, topic: "shape", draft: nil, voice: :mimi},
          icon: "alert-triangle"
        }

      _ ->
        nil
    end
  end

  defp render_broken_title(%{component: component}, 0), do: "#{friendly_component(component)} isn't drawing for people"
  defp render_broken_title(%{component: component}, n), do: "#{friendly_component(component)} isn't drawing for people · #{n} more section#{if n == 1, do: "", else: "s"} too"

  defp render_broken_detail(%{sessions: sessions, kind: kind}) do
    # SEND-PLAN §12 – SAID AS A RENDER FACT, NOT AS SOMETHING GUESTS DID. This
    # read "4 people have opened the event and seen a hole where it should be",
    # which is a count of guests OPENING – what `ux_audit_7_watchers_test`
    # refuses in the test right beside this one, and the rule §1 turns on.
    #
    # What the number actually is, is SESSIONS: how many times the block failed
    # to draw. That is a fact about the host's own page, it is the number that
    # tells them how bad the breakage is, and it names nobody.
    who =
      case sessions do
        n when n >= 2 -> "It has come up blank #{n} times on people's devices"
        _ -> "It has come up blank on people's devices"
      end

    what =
      case kind do
        "unknown" -> "It's a part this version of Mimi can't draw."
        _ -> "The part breaks when it tries to draw."
      end

    "#{who}. #{what} Make it yours will let you fix or hide it, or ask Mimi to have a look."
  end

  # "Agenda" reads as a thing on the page; "Agenda component" reads as a bug
  # report. The host did not choose these names and should not have to learn
  # them to understand the row.
  defp friendly_component(component) when is_binary(component) and component != "" do
    component
    |> String.replace(~r/([a-z])([A-Z])/, "\\1 \\2")
    |> String.capitalize()
  end

  defp friendly_component(_), do: "A section"

  @doc """
  THE HOST AS SENSOR (see `Autogenesis.HostCheck`). A page with a `PayButton`
  collects money through somebody else's link: the platform can see that money
  is owed and can never see who paid, so the only honest first move is to ask
  the one person who knows.

  Three states, and nothing else:

    * never asked   -> the question, as a desk row. Never a push: a question
                      is not a problem, and `:info` keeps it off the badge and
                      out of `Care.sweep/2`'s fresh set.
    * "no"          -> the ordinary blast proposal, which the host still taps.
                      The words ask everyone rather than naming anybody: the
                      host knows who owes, the PLATFORM still does not, and a
                      message that names a person would be inventing the one
                      fact this whole mechanism exists to admit it lacks.
    * "yes"/"never" -> silence, for good.

  NOT RAISED when the event declares `outcome_kind: "amount"`. That outcome
  reads the page's own headline number, so the platform IS counting the money
  and a question about it would be asking after something already on screen.
  """
  @doc """
  DAYS-AND-SLOTS-PLAN §A4 — A TRIP THAT IS QUIETLY ONE DAY.

  A trip made from the gallery, from a sentence that never said when it ends,
  or recorded afterwards, is a one-day event until somebody gives it a last
  day – and nothing said so. It is a QUESTION (`HostCheck`), never a block: a
  day trip is real. "Yes" ends it for good; "no" turns the row into "Add the
  last day", which opens the When settings, and giving it one makes this
  silent. Before it starts only, and `:info` – never a push.
  """
  def one_day_trip(facts, build, _today) do
    with "trip" <- Map.get(facts, :archetype),
         "dated" <- Map.get(facts, :lifecycle),
         nil <- Map.get(facts, :last_day),
         days when is_integer(days) and days >= 0 <- Map.get(facts, :days_to_go),
         false <- Autogenesis.Announce.cancelled?(build) do
      title = Map.get(facts, :title) || "it"

      case Autogenesis.HostCheck.answer(Map.get(build, :id), "one_day") do
        nil ->
          %{
            id: "check:one_day",
            family: "check",
            severity: :info,
            about: :hosts,
            title: "Is #{title} just one day?",
            detail: "A trip that runs longer gets the right countdown, a line each morning and its days on the invite.",
            proposal: %{
              kind: :check,
              check: "one_day",
              options: Autogenesis.HostCheck.options("one_day"),
              audience: nil,
              topic: "one_day",
              draft: nil,
              voice: :mimi
            },
            icon: "calendar"
          }

        "no" ->
          %{
            id: "check:one_day:longer",
            family: "check",
            severity: :info,
            about: :hosts,
            title: "Add #{title}'s last day",
            detail: "Everything from the countdown to the calendar file follows it.",
            proposal: %{kind: :details, section: "when", label: "Add the last day", audience: nil, topic: nil, draft: nil, voice: :host},
            icon: "calendar"
          }

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  def settle(facts, build, _today) do
    cond do
      Map.get(facts, :pay_button) != true ->
        nil

      not over?(facts) ->
        nil

      Map.get(build, :outcome_kind) == "amount" ->
        nil

      true ->
        settle_row(facts, build)
    end
  end

  defp settle_row(facts, build) do
    title = Map.get(facts, :title) || "the event"

    case Autogenesis.HostCheck.answer(Map.get(build, :id), "settle") do
      nil ->
        %{
          id: "check:settle",
          family: "check",
          severity: :info,
          about: :hosts,
          title: "Has everyone settled up for #{title}?",
          detail: "The event takes payment through a link, so this is the one thing Mimi can't see for herself.",
          proposal: %{
            kind: :check,
            check: "settle",
            options: Autogenesis.HostCheck.options("settle"),
            audience: nil,
            topic: "settle",
            draft: nil,
            voice: :mimi
          },
          icon: "wallet"
        }

      "no" ->
        %{
          id: "check:settle:owed",
          family: "check",
          severity: :info,
          about: :hosts,
          title: "Remind everyone to settle up",
          detail: "You said not everyone has. Mimi can ask the group – you know who still owes, so nobody is named.",
          proposal: %{
            kind: :blast,
            audience: "everyone",
            topic: "settle",
            draft: "Quick one: if you haven't settled up for #{title} yet, the payment link is on the page. Thanks!",
            voice: :mimi
          },
          icon: "wallet"
        }

      _ ->
        nil
    end
  end

  @doc """
  UX-AUDIT-3 M7 — THE GOING WHO HAVEN'T PAID. On an event with a price, the
  host ticks who has paid (People, or at the door). Once they have ticked
  anybody – so the host is keeping track here, and the count means something –
  and while the event is still ahead, the ones left are one row with a message
  to exactly them (the `unpaid` audience). A proposal, never an act: it is the
  host's words about the host's money.

  CHIP-IN IS CHASED ONLY WHEN IT IS REQUIRED (owner, Oct 2 2026: "why would
  we chase someone on an optional ask?"). Chip-in with its gate off is a
  request – nobody's place depends on it – so it raises nothing. With the
  gate on the host chose to collect, so the row does not wait for a first
  tick; the ones it counts are the going who got in without paying (the
  ones still held are the approvals row's).
  """
  def unpaid(facts, build, _today) do
    days = Map.get(facts, :days_to_go)
    chip_in? = Autogenesis.Payment.chip_in?(build)
    required? = Autogenesis.Payment.required?(build)

    case Map.get(facts, :payments) do
      %{paid: paid, unpaid: n}
      when (required? or (not chip_in? and paid > 0)) and n > 0 and is_integer(days) and days >= 0 and days <= 7 ->
        title = Map.get(facts, :title) || "the event"

        %{
          id: "check:unpaid",
          family: "check",
          severity: :info,
          about: :hosts,
          title: if(n == 1, do: "One person going hasn't paid", else: "#{n} going haven't paid"),
          detail: "Only the people you haven't ticked as paid get it.",
          proposal: %{
            kind: :blast,
            audience: "unpaid",
            topic: "unpaid",
            # UX-AUDIT-7 M1: THE DRAFT READS WHAT THE PAGE ACTUALLY HAS. This
            # said "The details are on the page" whatever was on it – and a
            # price is an ordinary details field a host can set from Settings
            # at any time, with nothing on that path looking at the page. So a
            # guest went looking for a way to pay, found none, and concluded
            # the event was broken, in the host's own words. Pointing at
            # nothing is worse than saying nothing.
            draft:
              cond do
                # SETTINGS-PLAN §4: the RSVP's own button, named as guests see it.
                Autogenesis.Payment.chip_in?(build) ->
                  "Quick one before #{title}: it looks like we haven't got your chip-in yet. The Chip in button is on the event – thanks!"

                Map.get(facts, :pay_link) == true ->
                  "Quick one before #{title}: it looks like we haven't got your payment yet. The payment link is on the event – thanks!"

                true ->
                  "Quick one before #{title}: it looks like we haven't got your payment yet. Give me a shout and I'll send you the details – thanks!"
              end,
            voice: :host
          },
          icon: "wallet"
        }

      _ ->
        nil
    end
  end

  @doc """
  WALKS-37-40-PLAN §4 — A SHOP'S ORDERS NOBODY MARKED PAID. At the bake sale
  an order went unpaid and the event left the host's home all the same. On a
  page whose orders carry a "paid" field the host ticks, once the sale has
  started: "3 orders not marked paid", beside the event's own order list where
  the host ticks them. Info while the sale runs, ATTENTION once it is over,
  so it is the event's Needs you on the home until they are settled
  (`Care.due?/2` keeps the manager awake for it, up to `Care.orders_tail/0`
  days). Never an act: the money is the host's.
  """
  def orders_unpaid(facts, _build, _today) do
    days = Map.get(facts, :days_to_go)

    case Map.get(facts, :orders_unpaid) do
      n when is_integer(n) and n > 0 and (is_nil(days) or days <= 0) ->
        over? = over?(facts)
        title = Map.get(facts, :title) || "the event"

        %{
          id: "orders_unpaid",
          family: "check",
          severity: if(over?, do: :attention, else: :info),
          about: :hosts,
          title: if(n == 1, do: "One order not marked paid", else: "#{n} orders not marked paid"),
          detail:
            if(over?,
              do: "#{title} is over – tick them paid on the order list once the money's in.",
              else: "Tick each one paid on the order list as the money comes in."
            ),
          # "See orders" lands on the page's own order list, where the host
          # ticks them. It had no button, and the desk shows only rows that
          # ask something, so the warning never reached Needs you
          # (MANUAL-LIFECYCLE-AUDIT F29). A page with no list to land on keeps
          # the plain line.
          proposal: %{
            kind: if(is_map(Map.get(facts, :orders_list)), do: :open_orders, else: :none),
            audience: nil,
            topic: "orders",
            draft: nil,
            voice: :mimi
          },
          icon: "wallet"
        }

      _ ->
        nil
    end
  end

  # Over, by either reading — a dated event past its day, or a series that has
  # run out. Both are already facts; this is only which of them counts.
  # MULTIDAY-PLAN §2: "past its day" is past its LAST day – settle-up is not
  # asked mid-trip, and a change nobody saw still matters on day two.
  # Public for the desk's own rows (`EventBrief`), so both read "over" alike.
  @doc false
  def over?(facts) do
    days = end_days(facts)
    # Walk Oct 10 2026, F22: a one-day event past its end time is over today.
    Map.get(facts, :ended) == true or Map.get(facts, :finished_today) == true or (is_integer(days) and days < 0)
  end

  # ── the maybes (UX-AUDIT-2 M4) ────────────────────────────────────────────
  #
  # Two days out, 12 going and 9 maybe, and nothing said a word: no desk row,
  # no chase – the chase is for people who have not answered at all, and a
  # maybe HAS. A maybe is the biggest unknown in a headcount (food, chairs,
  # the caterer), and the easiest to firm up with one question a few days
  # out. So, from four days to two before, while answers are open: one row,
  # once per event, a message to the maybes in the host's own voice.
  #
  # A PROPOSAL, never an act: it is the host's words to the host's guests,
  # and the composer is where the host says them. Worth raising only when the
  # maybes are a real share of the count – two or more, and at least a fifth
  # of everyone who said yes or maybe.
  def maybes(facts, _build, _today) do
    days = Map.get(facts, :days_to_go)
    counts = Map.get(facts, :counts, %{})
    maybe = Map.get(counts, :maybe, 0)
    going = Map.get(counts, :going, 0)

    if is_integer(days) and days >= 2 and days <= 4 and Map.get(facts, :rsvp_open, true) != false and
         maybe >= 2 and maybe * 5 >= maybe + going do
      %{
        id: "maybes:#{Map.get(facts, :next_date) || days}",
        # ASSISTANT-BLUEPRINT §3.2: its own job now ("Maybes"), so a host can
        # hand it to Mimi without handing over the chase, and with its own
        # words in `Words` ("maybes.ask") instead of a blank composer.
        family: "maybes",
        severity: :attention,
        about: :hosts,
        title: "#{maybe} maybes – ask them to decide?",
        detail: "#{going} going, #{maybe} maybe, #{days} days out. One question now firms up the numbers.",
        proposal: %{
          kind: :blast,
          audience: "maybe",
          topic: "maybes",
          draft: Autogenesis.Words.render(Map.get(facts, :words), "maybes.ask", %{"title" => facts_title(facts), "when" => Map.get(facts, :when_line)}),
          voice: :host
        },
        icon: "users"
      }
    end
  end

  # The event's name for a job's words, off the facts (the watchers stay pure).
  defp facts_title(facts) do
    case Map.get(facts, :title) do
      t when is_binary(t) and t != "" -> t
      _ -> "the event"
    end
  end

  # ── collision ──────────────────────────────────────────────────────────────
  #
  # A public holiday on the day, said as a FACT. It used to read "Expect travel
  # and family plans around it", which treats the holiday as a problem — and a
  # lot of events exist BECAUSE of the holiday (her call, Sep 13 2026:
  # "not a clash but the want"). The id and the family keep their old names so
  # a dismissed row stays dismissed.
  #
  # MULTIDAY-PLAN §2: any holiday in the span, each its own row (the id already
  # carries the date) and named by its day on a several-day event. The reading
  # may be one holiday or a list of them.
  def collision(facts, _build, _today) do
    span = span_iso(facts)
    multi? = length(span) > 1

    rows =
      for %{"kind" => "holiday", "name" => name, "date" => date} <- List.wrap(get_in(facts, [:conditions, "collisions"])),
          not multi? or date in span do
        %{
          id: "collision:#{date}",
          family: "conditions",
          severity: :info,
          about: :hosts,
          title: if(multi?, do: "It's #{name} on #{short_day(date)}", else: "It's #{name} that day"),
          detail: "A public holiday where the event is.",
          proposal: %{kind: :none, audience: nil, topic: nil, draft: nil, voice: :host},
          icon: "calendar"
        }
      end

    case rows do
      [] -> nil
      [one] -> one
      many -> many
    end
  end

  # ── the match (LIVE-DATA-PLAN §4) ───────────────────────────────────────────
  #
  # Read BY CONVENTION: `Conditions.match/3` finds the page's own sports matchup
  # fetch, so only a page that watches a match can ever hear from this. Three
  # things a host needs to know and cannot see from the page:
  #
  #   called off   the fixture is postponed / cancelled / abandoned
  #   moved        the event's day has no such fixture, the league lists it on
  #                another day — the party is on the wrong day
  #   late         the event starts after kickoff
  #
  # The lifecycle is still only the host's to move: every proposal is
  # `:details`, never an act.
  @called_off ~w(Postponed Canceled Abandoned Suspended)

  def fixture(facts, build, _today) do
    m = get_in(facts, [:conditions, "match"]) || %{}
    title = Map.get(build, :title) || "the event"
    game = Autogenesis.Conditions.matchup(m)

    cond do
      m["status"] in @called_off ->
        %{
          id: "match:off:#{m["date"]}",
          family: "match",
          severity: :urgent,
          about: :everyone,
          title: "#{game} is #{String.downcase(m["status"])}",
          detail: "#{title} is built around it – decide whether it still goes ahead.",
          proposal: %{kind: :details, audience: nil, topic: nil, draft: nil, voice: :host},
          icon: "calendar"
        }

      is_map(m["moved_to"]) and m["moved_to"]["date"] not in [nil, m["date"]] ->
        moved = m["moved_to"]
        at = if is_binary(moved["kickoff"]), do: " at #{clock_phrase(moved["kickoff"])}", else: ""

        %{
          id: "match:moved:#{moved["date"]}",
          family: "match",
          severity: :urgent,
          about: :everyone,
          title: "#{game} is on #{short_day(moved["date"])}#{at}",
          detail: "#{title} is on #{short_day(m["date"])}. Move the date if you're watching it together.",
          proposal: %{kind: :details, audience: nil, topic: nil, draft: nil, voice: :host},
          icon: "calendar"
        }

      m["on_event_day"] == true and is_binary(m["kickoff"]) and late_start?(Map.get(build, :start_time), m["kickoff"]) ->
        %{
          id: "match:late:#{m["kickoff"]}",
          family: "match",
          severity: :attention,
          about: :hosts,
          title: "Kickoff is #{clock_phrase(m["kickoff"])} – #{title} starts at #{clock_phrase(Map.get(build, :start_time))}",
          detail: "Anyone arriving at the start misses the first part of #{game}.",
          proposal: %{kind: :details, audience: nil, topic: nil, draft: nil, voice: :host},
          icon: "clock"
        }

      true ->
        nil
    end
  end

  defp late_start?(<<sh::binary-size(2), ":", sm::binary-size(2), _::binary>>, <<kh::binary-size(2), ":", km::binary-size(2), _::binary>>) do
    with {s1, ""} <- Integer.parse(sh), {s2, ""} <- Integer.parse(sm), {k1, ""} <- Integer.parse(kh), {k2, ""} <- Integer.parse(km) do
      s1 * 60 + s2 > k1 * 60 + k2
    else
      _ -> false
    end
  end

  defp late_start?(_, _), do: false

  # ── helpers ────────────────────────────────────────────────────────────────

  # A discussion (anyone has posted in the chat) → the chat; else a blast.
  defp chat_or_blast(facts), do: if(Map.get(facts, :chat_count, 0) > 0, do: :chat, else: :blast)

  # A `{high}` slot for the host's words; Mimi's own rain line no longer
  # carries it (WORDS-PLAN), since a clause that vanishes when there is no
  # forecast high cannot be written as a sentence a host edits.
  defp high_of(%{"high" => h, "unit" => u}) when is_number(h), do: "#{round(h)}#{u}"
  defp high_of(_), do: nil

  defp short_day(date) when is_binary(date) do
    case Date.from_iso8601(date) do
      {:ok, d} -> Enum.at(~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday), Date.day_of_week(d) - 1)
      _ -> "that day"
    end
  end

  defp short_day(_), do: "that day"

  defp clock_phrase(<<h::binary-size(2), ":", m::binary-size(2), _::binary>>) do
    hh = String.to_integer(h)
    suffix = if hh >= 12, do: "PM", else: "AM"
    h12 = rem(hh, 12)
    h12 = if h12 == 0, do: 12, else: h12
    if m == "00", do: "#{h12} #{suffix}", else: "#{h12}:#{m} #{suffix}"
  end

  defp clock_phrase(other), do: to_string(other)
end
