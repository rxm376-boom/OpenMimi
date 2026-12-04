defmodule Autogenesis.Running do
  @moduledoc """
  RUNNING-PLAN §1 — everything that acts on this event without a tap, as ONE
  list, with ONE log and ONE control.

  ## Why this exists

  Four different things can act on an event with nobody in the app, and they
  were built years apart for two different products:

    * WATCHERS — the platform's own (`Autogenesis.Watchers`), pure functions
      over the brief's facts, evaluated at read time;
    * THE ARC — `LifecycleSweeper`'s d7 / d1 / d0 / wrap countdown;
    * ALERTS — `notification_rules`, which the host authors in words and a
      sweeper polls;
    * AUTOMATIONS — the four kinds the build model baked into the AST:
      `schedules` and `due` triggers run by `ScheduleRunner` /
      `ReminderSweeper`, the `when` / `becomes` / `on_change` triggers
      `ActionExecutor.Triggers` fires on a data change, and the one-offs a
      `schedule_once` queues.

  The bottom layer already holds: everything reaches a person through
  `Notifications.deliver/2`, so category mutes, per-day caps and quiet hours
  apply to all four. Everything above it had drifted. The desk's "What Mimi
  did" read three of AutomationLog's nineteen kinds; the alerts dialog showed
  deliveries; the countdown had no off switch at all while a desk row offered
  to change it. A host had no way to answer "what runs by itself on my event",
  which is the one question that has to be answerable before they can be asked
  to add anything to it.

  ## What this is NOT

  It is not a fifth engine, and it must never become one. The four are right as
  they are: a watcher is a function over facts because the platform's own
  manager should not live behind a database table, and a rule is a row because
  adding one should not need a recompile. This module only READS them into a
  common shape and dispatches a pause back to whichever subsystem owns the row.
  If a later pass "unifies the notification systems" by turning watchers into
  rows, that is the mistake RUNNING-PLAN exists to prevent.

  ## The row

      %{id:, kind:, author:, title:, detail:, cadence:, audience:,
        acts?:, enabled:, pausable:, last_run:}

  `audience` is the field that makes the list worth reading: a host scanning it
  can see which of these can speak to their guests in their name, a fact that
  was previously spread across a doctrine document, a verb table and an
  act-family list. For a page automation it is read off the ADDRESSEE
  (`Automations.audience_of/2`), never off the message's prose, and the desk
  draws it — a field nobody reads is a field that drifts.

  `pausable` and `cancellable` are different questions, which is why they are
  two fields: a standing job goes quiet and can come back, a queued one-off can
  only be called off. `cancellable` is derived from the id in `list_json/2`
  rather than carried on every row.

  `author` is the honest answer to "why is this here" — `:platform` (Mimi always
  does this), `:mimi` (the model built it into your page when you described the
  event), `:you` (you asked for it). A host who does not recognise a row can put
  it down on the spot.

  ## `enabled` means WATCHES, not ACTS

  These are two different questions and conflating them would quietly break the
  manager's approval model. Care's `weather` toggle and Manager's act families
  answer "may Mimi handle this without me" — with them off, the watcher still
  fires and still shows a desk row. So `enabled` here is backed by its own
  Store row (`"watch_off"`, a list of paused families) and means "notice this
  at all", while `acts?` reports whether the family is currently handed over.
  Pausing a family here silences it everywhere, through the one shared
  suppression rule (`EventBrief.visible_concerns/4`, which `Care.sweep/2` also
  applies) rather than through a second filter that could diverge from it.
  """

  require Logger

  alias Autogenesis.{AutomationLog, Automations, Manager, Sandbox}

  @paused_key "watch_off"
  @arc_key "arc"

  # Families that are OFF until a host turns them on (SCREENING, Sep 18 2026):
  # every other family watches from the start, and this one costs a model call
  # per thing a guest adds. Stored as "resumed" beside the paused list.
  @default_off ~w(screen)

  # ── the watcher families ───────────────────────────────────────────────────
  #
  # One row per FAMILY, not per concern: a host wants to know that Mimi watches
  # the weather, not that it currently has nothing to say about it. Ordered as
  # the host would scan them — what reaches guests first, then what reaches only
  # them, then the page itself.
  #
  # `guards?` marks the two families that are not pausable, and both for the
  # same reason: they exist so the platform cannot be silently wrong. `announce`
  # is the gap between what the event IS and what its guests were last told —
  # a host who turns that off is asking not to be told their friends are
  # holding the wrong day. `hello` fires once, in the first week, and explains
  # what every other row is for.
  @families [
    {"announce", %{
       # Renamed Sep 17 2026 (owner: "confusing") – the job is the telling,
       # which a host can hand to Mimi now; the old name described the gap.
       title: "Telling people about changes",
       detail: "When you move the day, time or place, makes sure everyone hears – it reminds you, or with Handle it, tells them itself.",
       cadence: "when you change something", audience: :you, guards?: true}},
    # THE FLOOR (FLOOR-PLAN). Second in the list, under the changes nobody has been told,
    # because it is the other thing a host must never learn about too late:
    # this one can end the event. `audience: :guests` — the run-up proposal is
    # words asking the last few people to commit, and a host scanning this list
    # should see that it can speak in their name.
    {"shortfall", %{
       title: "Not enough to go ahead",
       detail:
         "When you've said it only runs at a certain number, tells you while there's still time to fix it – and calls it off if it's still short on the day you set.",
       cadence: "as the deadline gets closer", audience: :guests}},
    # UX-AUDIT-9 H1 — THE OTHER END OF THE SAME NUMBER, so it reads directly
    # under the floor: a host scanning this list sees that Mimi watches a
    # target from both sides. `audience: :guests` because the proposal is
    # words in the host's name, and a host must be able to see that before
    # they ever tap it. Pausable like everything here, which is the honest
    # setting for the one row that is good news: a host who would rather say
    # it themselves, in their own time, can turn this off and still have the
    # number on the desk.
    {"met", %{
       title: "You hit the number",
       detail:
         "When the event reaches the target you set, tells you the day it happens and offers one message to the people who got you there.",
       cadence: "once, when it's reached", audience: :guests}},
    # UX-AUDIT-8 H1. Third, under the two things that can end the event, because
    # it is the thing that can empty one: an event nobody can find is an event
    # nobody comes to. PAUSABLE on purpose, and the pause means what it says on
    # every other row – Mimi stops telling you, the desk keeps asking. The
    # concern shares the desk row's id, so pausing it uncovers the plain row
    # rather than leaving the host with nothing (see `Watchers.setup/3`).
    {"setup", %{
       title: "The place, day or time is still blank",
       detail:
         "In the last week, tells you when the event still has no place, day or start time – the reminders go out without it.",
       cadence: "from a week out", audience: :you}},
    # ROUND-DAY-PLAN: a series whose day changes, and this round has none
    # yet. Under the blank-day row because it is the same fact about one
    # round. Never acts – setting the day, or locking in the vote, is the
    # host's; it only reminds them.
    {"round_day", %{
       title: "This round's day",
       detail:
         "On a series whose day changes, reminds you while this round has no day – to set it, or to lock in the vote. A round that ends with no day is marked as not happening, and nobody is told.",
       cadence: "while a round has no day", audience: :you}},
    # THE PLACE VOTE (owner, Sep 25 2026). Under the round's day because it is
    # the same fact about the place. Never acts – locking a place in is the
    # host's; it tells them how the vote stands and offers a nudge to the
    # people who haven't voted, in words they read before the tap. Mimi's own
    # asks to them are the countdown's (`ask.place.*`), like the date vote's.
    {"place_vote", %{
       title: "The place vote",
       detail:
         "While the group picks where, tells you how the vote stands and when to lock one in – louder in the last week – and offers a nudge to the people who haven't voted. The countdown asks them too.",
       cadence: "while the place is a vote", audience: :you}},
    # ("chase" – "People who haven't answered" – was a row here. ASKING-PLAN,
    # owner Sep 25 2026: the asks are part of THE COUNTDOWN now, one job for
    # the messages as the day gets closer, each line with its own switch.)
    # ASSISTANT-BLUEPRINT §3.2: split from the chase so it has a position of
    # its own – asking a maybe to decide is a different message from chasing
    # somebody who never answered.
    {"maybes", %{
       title: "People still saying maybe",
       detail: "A few days out, asks the maybes to decide – with Handle it, in your words, by herself.",
       cadence: "a few days before", audience: :guests}},
    {"roundup", %{
       title: "The plan for tomorrow",
       detail: "Drafts one message to everyone who's coming, the day before.",
       cadence: "the day before", audience: :guests}},
    {"nudge", %{
       title: "Reminders for what people took on",
       detail: "Drafts a private line to each person who's driving or bringing something.",
       cadence: "the day before", audience: :guests}},
    {"coverage", %{
       title: "Gaps on the list",
       detail: "Notices when what people need isn't covered by what's been claimed.",
       cadence: "while the list is open", audience: :guests}},
    {"weather", %{
       title: "Rain on the day",
       detail: "Watches the forecast for where and when it happens.",
       cadence: "from a week out", audience: :guests}},
    # LIVE-DATA-PLAN §4. Only on a page that watches a match (see irrelevant?/3).
    {"match", %{
       title: "The match you're watching",
       detail: "Notices when the fixture moves, is called off, or kicks off before your event starts.",
       cadence: "from a week out", audience: :you}},
    {"conditions", %{
       title: "Heat, daylight and holidays",
       detail: "Notices a scorching afternoon, an outdoor evening finishing after dark, or a public holiday on the day.",
       cadence: "from a week out", audience: :you}},
    {"transport", %{
       title: "How people are getting there",
       detail: "Notices when more people need a lift than there are seats, and asks who's driving.",
       cadence: "while people are answering", audience: :guests}},
    {"asks", %{
       title: "Your questions, unanswered",
       detail: "Asks exactly the people who still owe an answer to something you asked.",
       cadence: "while the questions are open", audience: :guests}},
    {"guests", %{
       title: "Guests brought without a name",
       detail: "Asks somebody bringing a head you have no name for, on an event that asks for them.",
       cadence: "while people are answering", audience: :guests}},
    {"questions", %{
       title: "Questions guests asked",
       detail: "Notices a question in the chat that nobody has answered.",
       cadence: "whenever someone asks", audience: :guests}},
    {"photos", %{
       title: "Photos waiting for you",
       detail: "While you're checking photos first, tells you when some are waiting. Nobody else sees them until you say so – whoever added one still can.",
       cadence: "while you're checking photos", audience: :you, guards?: true}},
    # THE CHAT'S REPORTS. A guard like `photos`, for the same reason: pausing
    # it would leave flagged messages in front of everyone with nothing left
    # to say so. Never acts — which words stay up is the host's call.
    {"reports", %{
       title: "Reported messages",
       detail: "When somebody reports a message in the chat, tells you and lets you remove it or keep it. You never see who reported it.",
       cadence: "whenever someone reports one", audience: :you, guards?: true}},
    # ASKING TO JOIN (walk, Journey 67). A guard like `reports`: pausing it
    # would leave somebody waiting at a private event's door with nothing on
    # the desk to say so. Never acts – who gets in is the host's call.
    {"join", %{
       title: "People asking to join",
       detail: "When somebody asks to join and can't see the event yet, puts them on your desk to let in or not.",
       cadence: "whenever someone asks", audience: :you, guards?: true}},
    # SCREENING (Sep 18 2026): Mimi checks what guests add. OFF BY DEFAULT —
    # the one family that is (`@default_off`), because it costs a model call
    # per photo and per message and is the premium job. Tell me flags on the
    # desk; Handle it keeps what isn't okay out by itself.
    # Named "Moderate content" (owner, Sep 18 2026) – the plain word for it.
    {"screen", %{
       title: "Moderate content",
       detail:
         "Mimi looks at every photo, message, guestbook entry and review guests add, and anything reported. What isn't okay is held back and she tells you why – with Handle it, she keeps it out herself.",
       cadence: "whenever a guest adds something", audience: :you}},
    {"waitlist", %{
       title: "Seats opening up",
       detail: "Notices a drop-out with people waiting, and can let the next one in.",
       cadence: "when somebody drops out", audience: :guests}},
    {"access", %{
       title: "Getting in",
       detail: "Notices when somebody can't reach the event or the page.",
       cadence: "while people are joining", audience: :you}},
    # UX-AUDIT-7 M4: a section of the event that is not drawing on other
    # people's devices. A GUARD, like `photos` and `reports`: pausing it would
    # leave a hole on the page for every guest with nothing anywhere left to
    # say so, and the host is the only person who can fix it. Never acts –
    # repairing a page is the "shape" switch's business, not this row's.
    {"render", %{
       title: "Something on the event not drawing",
       detail:
         "When a block on your event fails to draw for the people you sent it to, tells you which one. Your own copy often looks fine, so this is the only way you'd hear.",
       cadence: "whenever somebody opens it", audience: :you, guards?: true}},
    # The page's own words naming another day than the event's (walk, Sep 28
    # 2026). A GUARD, like `render`: pausing it would leave guests reading the
    # wrong day with nothing left to say so. Never acts – the words are the
    # host's.
    {"page_words", %{
       title: "What the page says",
       detail: "Notices when the event's own words name a different day from the one it's on – after you move it, say. Only you change the words.",
       cadence: "whenever the day changes", audience: :you, guards?: true}},
    {"hello", %{
       title: "Mimi's first word",
       detail: "Says once, in the first week, what it's watching for you.",
       cadence: "once, at the start", audience: :you, guards?: true}},
    {"shape", %{
       title: "The page itself",
       detail: "Suggests a block the event evidently needs, or hides one it doesn't.",
       cadence: "at most once a day", audience: :you}},
    # PUBLIC-PAGE-PLAN. A suggestion, never an act: `set_event_details` is
    # tap-only, so nothing here can put an event on a public page by itself.
    {"public_page", %{
       title: "Your public page",
       detail:
         "When your other events are on your public page and this one looks ready, suggests putting it there too. Only ever on your tap.",
       cadence: "once, when it looks ready", audience: :you}},
    # SETTINGS ON THE DESK (owner, Sep 27 2026). Suggestions, never acts, like
    # the public page's: `set_event_details` is tap-only, and only the host
    # knows the way in.
    {"invites", %{
       title: "Letting guests invite",
       detail:
         "When only you and your co-hosts can invite and there's still room, suggests letting people on the list bring friends. Only ever on your tap.",
       cadence: "in the last three weeks", audience: :you}},
    {"arrival", %{
       title: "How to find the way in",
       detail:
         "A few days out, when an in-person event has an address and no arrival note, suggests adding one – the door, parking, a buzzer code.",
       cadence: "a few days before", audience: :you}},
    # WALK-LOG Journey 40: a Pay button with nowhere to send anybody.
    {"pay", %{
       title: "A way to pay",
       detail:
         "When the event asks people to pay and there's nowhere to send them, asks you to add your Venmo, Cash App or PayPal.",
       cadence: "while it's missing", audience: :you}},
    # The guest list's own reveal. `audience: :guests` – its proposal is words
    # to everyone, and a host scanning this list should see that it can
    # speak in their name (it never does by itself).
    {"list_reveal", %{
       title: "The guest list showing",
       detail:
         "When the guest list you held back starts showing, offers one message telling people to take a look – in your words, on your tap.",
       cadence: "once, when it shows", audience: :guests}},
    # HOST AS SENSOR (Autogenesis.HostCheck). Audience :you and `acts?` false
    # by construction — "check" is not in Manager.act_families/0, because a
    # question cannot be handed over: no switch can answer one on somebody's
    # behalf. It earns a row anyway, and this parity test is why: a family
    # with no row is something happening on the event that the host cannot
    # see or put down.
    {"check", %{
       title: "The things Mimi can't see",
       detail: "When the page takes payment through a link, she asks you once whether everyone settled up rather than guessing at it.",
       cadence: "once, after it's over", audience: :you}}
  ]

  # ── the areas (RUN-IT-PLAN part 2, §C) ────────────────────────────────────
  #
  # Mimi's jobs was ~35 rows, each with its own control, grouped by what the
  # CONTROL could do ("can handle", "tells you", "on a schedule") — which filed
  # the chat's posts and the countdown under "On a schedule". A host thinks
  # about their event by TOPIC, so the list is five topics, each one row with
  # one control, and every job one tap inside its topic.
  #
  # The table is the contract: the client renders areas in this order and
  # holds no copy of which job is where. `area_of/1` is total — a row it cannot
  # place lands in "built" rather than disappearing — and running_test holds
  # every family, room kind and news kind to an explicit entry, so adding one
  # without deciding its topic fails a test instead of silently mis-filing.
  @areas [
    {"people", %{title: "Who's coming",
       detail: "Answers, the waitlist, questions and anyone who hasn't replied"}},
    {"bring", %{title: "What people bring",
       detail: "The bring list, rides and what people need"}},
    {"day", %{title: "The day",
       detail: "The countdown, the forecast, changes and the plan for tomorrow"}},
    {"page", %{title: "The page",
       detail: "Photos, the guestbook and what's on the page"}},
    {"built", %{title: "Built into your event",
       # UX-AUDIT-10 H1: this area holds four kinds now, not two – the triggers
       # that fire when something on the page changes, and the one-off
       # reminders the page queues, were never listed anywhere.
       detail: "Schedules, reminders and the things that happen when your page changes"}},
    # The host's own alerts. Listed so every row has an area; the desk shows
    # them under "Watching for you", not in the jobs list.
    {"yours", %{title: "Watching for you",
       detail: "What you asked Mimi to tell you about"}}
  ]

  @area_of %{
    "watch:shortfall" => "people",
    # UX-AUDIT-9 H1 — beside the floor, because they are the same number read
    # from the two ends and a host looks for both in the same place. "people"
    # rather than "day": the number is a headcount or an amount that PEOPLE
    # put there, and the row's whole proposal is telling them.
    "watch:met" => "people",
    "watch:maybes" => "people",
    "watch:waitlist" => "people",
    "watch:asks" => "people",
    "watch:guests" => "people",
    "watch:access" => "people",
    "watch:invites" => "people",
    "watch:list_reveal" => "people",
    "watch:questions" => "people",
    "watch:reports" => "people",
    "watch:join" => "people",
    "watch:screen" => "page",
    "news:joins" => "people",
    "news:rsvps" => "people",
    "room:rsvp" => "people",
    "watch:coverage" => "bring",
    "watch:nudge" => "bring",
    "watch:transport" => "bring",
    "room:claims" => "bring",
    "arc" => "day",
    # UX-AUDIT-8 H1. "The day" rather than "The page": the place and the start
    # time are what the countdown, the invite and the calendar file carry, and
    # this row fires because they are about to go out without them.
    "watch:setup" => "day",
    # Beside the blank place: the same question, one step on – there is a
    # place, and nothing about getting in.
    "watch:arrival" => "day",
    "watch:round_day" => "day",
    "watch:place_vote" => "day",
    "watch:announce" => "day",
    "watch:roundup" => "day",
    "watch:weather" => "day",
    "watch:conditions" => "day",
    "watch:match" => "day",
    "watch:hello" => "day",
    "room:announce" => "day",
    "room:poll" => "day",
    "room:conditions" => "day",
    "room:epochs" => "day",
    "watch:shape" => "page",
    "watch:public_page" => "page",
    "watch:photos" => "page",
    "watch:check" => "page",
    # A Pay button with nowhere to send anybody: what IS on the page.
    "watch:pay" => "page",
    # UX-AUDIT-7 M4's row. "The page" for the reason a host would look there:
    # a block that will not draw is what IS on the page, and the repair is the
    # "shape" switch two rows above it. It is a guard, so the tap inside this
    # topic reads it and cannot switch it off.
    "watch:render" => "page",
    # The page's own words naming another day (walk, Sep 28 2026): what IS on
    # the page, beside `render`. A guard as well.
    "watch:page_words" => "page",
    "room:archive" => "page",
    "news:guestbook" => "page",
    "news:stickers" => "page"
  }

  @doc "The areas, in the order the jobs list shows them."
  def areas do
    for {id, m} <- @areas, do: %{"id" => id, "title" => m.title, "detail" => m.detail}
  end

  @doc "The area a row belongs to. Total: an unplaced row is `built`, never lost."
  def area_of("alert:" <> _), do: "yours"
  def area_of("auto:" <> _), do: "built"
  def area_of("send:" <> _), do: "day"
  def area_of(id) when is_binary(id), do: Map.get(@area_of, id, "built")
  def area_of(_), do: "built"

  @doc false
  # The explicit table, for the parity test.
  def area_table, do: @area_of

  @doc "Every watcher family the platform ships, in the order a host reads them."
  def families, do: Enum.map(@families, fn {f, _} -> f end)

  # ── the list ───────────────────────────────────────────────────────────────

  @doc """
  Everything that acts on this build without a tap. `user_id` scopes the
  host's own alerts (a rule belongs to one person); pass nil for the
  platform-only view.
  """
  def list(build, user_id \\ nil)

  def list(%{id: build_id} = build, user_id) when is_integer(build_id) do
    paused = paused_families(build_id)
    manager = Manager.settings_for(build)
    log_index = last_runs(build_id)

    watch_rows(build, paused, manager, log_index) ++
      [arc_row(build, log_index)] ++
      # ALERTS-PLAN §2: the room's own voice. These belong in this list and not
      # in a settings screen of their own — they are the second thing that
      # reaches every guest without a tap, and the countdown is the first.
      Autogenesis.Room.rows(build, log_index) ++
      # What people do on the event, told to the hosts (HostNews). Listed so a
      # host who finds "Sam's coming" too chatty can put it down right here.
      Autogenesis.HostNews.rows(build, log_index) ++
      alert_rows(build_id, user_id, log_index, manager) ++
      # UX-AUDIT-3 M9: a host's own "send later" messages – they act on the
      # event without a tap, so they are rows here like everything else.
      Autogenesis.AgentAutomations.Reminder.running_rows(build, user_id) ++
      scheduled_rows(build_id) ++
      automation_rows(build_id, log_index)
  rescue
    e ->
      Logger.warning("Running.list failed for build #{Map.get(build, :id)}: #{Exception.message(e)}")
      []
  end

  def list(_, _), do: []

  @doc "The same list as JSON-ready maps for the channel."
  def list_json(build, user_id \\ nil) do
    build
    |> list(user_id)
    |> Enum.map(fn r ->
      %{
        "id" => r.id,
        "kind" => Atom.to_string(r.kind),
        "author" => Atom.to_string(r.author),
        "title" => r.title,
        "detail" => r.detail,
        "cadence" => r.cadence,
        "audience" => Atom.to_string(r.audience),
        "has_alert_effects" => Map.get(r, :has_alert_effects?, false),
        # AUTOMATIONS: what the HOST set up on the desk sits with their alerts
        # ("yours" – the desk's Coming up group), whatever store it lives in.
        "area" => if(r.author == :you and r.kind == :automation, do: "yours", else: area_of(r.id)),
        # Their own words, for "You asked" on the row's page.
        "asked" => Map.get(r, :asked),
        "acts" => r.acts?,
        "enabled" => r.enabled,
        "pausable" => r.pausable,
        # A one-off cannot be paused – it happens once. Cancelling is the
        # honest control, and it is derived here rather than carried on every
        # row literal, the way `area_of/1` is.
        "cancellable" => cancellable?(r.id),
        # WORDS-PLAN: does this row send guests words the host can read,
        # change and test? The sheet itself loads on tap (`words_for_row`).
        "words" => Autogenesis.Words.speaks?(r.id),
        "last_run" => r.last_run && Map.new(r.last_run, fn {k, v} -> {to_string(k), v} end)
      }
    end)
  end

  defp watch_rows(build, paused, manager, log_index) do
    lifecycle = Map.get(build, :lifecycle)

    @families
    |> Enum.reject(fn {family, _} -> irrelevant?(family, build, lifecycle) end)
    |> Enum.map(fn {family, meta} ->
      guard? = Map.get(meta, :guards?, false)

      %{
        id: "watch:" <> family,
        kind: :watch,
        author: :platform,
        title: meta.title,
        detail: meta.detail,
        cadence: meta.cadence,
        audience: meta.audience,
        # Handed over = it may run without a tap. Every other family can only
        # ever propose, so this is false for it by construction.
        acts?: family in Manager.act_families() and Manager.acts?(manager, family),
        enabled: guard? or family not in paused,
        pausable: not guard?,
        last_run: Map.get(log_index, "watch:" <> family)
      }
    end)
  end

  # A family with nothing to watch on THIS event is not a row a host should
  # have to read past. The test is the event's own shape, never a setting —
  # a paused family still shows, because "off" is information.
  # UX-AUDIT-8 H1: it counts down to a day, so an event with no day yet has
  # nothing for it to count. The `deciding` phase is what chases the date.
  defp irrelevant?("setup", _build, lifecycle), do: lifecycle == "tbd"
  # ROUND-DAY-PLAN: only a series whose day changes has rounds without a day.
  defp irrelevant?("round_day", build, _lifecycle), do: not Autogenesis.Occurrence.floating?(build)
  # Only an event whose host said the group picks the place, or whose page
  # carries a PlaceVote, has a place vote to watch.
  defp irrelevant?("place_vote", build, _lifecycle), do: not Autogenesis.PlaceVote.open?(build)
  defp irrelevant?("roundup", _build, lifecycle), do: lifecycle == "tbd"
  defp irrelevant?("nudge", _build, lifecycle), do: lifecycle == "tbd"
  # An invite-only event can never go on a public page, and nothing can while
  # the host's page is switched off (Sep 27 2026) – the row would describe a
  # suggestion that cannot come, as on the invites precedent below.
  defp irrelevant?("public_page", build, _lifecycle),
    do: Map.get(build, :visibility) != "link" or not Autogenesis.PublicPages.on?(Autogenesis.Teams.host_id(build))
  # On the photos precedent below: with guests already free to invite there
  # is nothing to suggest, so the row would describe something that cannot
  # happen. It appears the moment the host makes inviting theirs alone.
  defp irrelevant?("invites", build, _lifecycle), do: (Map.get(build, :invite_policy) || "members") != "hosts"
  # No guest-list reveal set: nothing will ever show.
  defp irrelevant?("list_reveal", build, _lifecycle), do: is_nil(Autogenesis.GuestPrivacy.list_reveal_at(build))
  # Nowhere to arrive at: an online event, or one with no day to count to.
  defp irrelevant?("arrival", build, lifecycle), do: lifecycle == "tbd" or not Autogenesis.Channel.in_person?(build)
  defp irrelevant?(f, build, _lifecycle) when f in ["weather", "conditions"],
    do: Map.get(build, :setting) == "indoor"

  # PHOTO APPROVAL. The one family whose row keys off a column rather than the
  # occasion's shape, and it is worth saying why against the note above.
  #
  # `photo_approval` is not this family's PAUSED state — it is whether the
  # thing being watched exists at all. With the gate off there is no queue, the
  # watcher can never fire, and listing it would answer "what runs by itself on
  # my event" with something that does not. With the gate on it appears, which
  # is exactly the moment the answer to that question changed.
  #
  # And it is a GUARD, so it cannot be silenced. Pausing it would leave the
  # gate holding photographs with nothing left to say so — guests' pictures
  # invisible indefinitely and no reminder anywhere. The way to stop this row
  # is to turn the gate off, which is the honest control and lives with the
  # other two gates in the event's details.
  # By the same convention the watcher reads: no matchup fetch on the page, no
  # match to watch.
  defp irrelevant?("match", build, lifecycle),
    do: lifecycle not in ["dated", "recurring"] or is_nil(Autogenesis.Conditions.match_spec(build))

  defp irrelevant?("photos", build, _lifecycle),
    do: Map.get(build, :photo_approval) != true

  # HOST AS SENSOR, on the `photos` precedent directly above. The check keys
  # off the page's own shape rather than a column: it can only ever fire where
  # money is collected through a link nothing on the page records, and on
  # every other event listing it would answer "what runs by itself on my
  # event" with something that cannot.
  #
  # A decode per list call, which is the same order of work `Shape.watch/3`
  # already does on every desk render, and only when this clause is reached.
  # An undecodable page hides the row: the watcher's own fact comes from that
  # same tree, so a row it can never raise is not worth listing.
  defp irrelevant?("check", build, _lifecycle), do: not pay_link?(build)

  # THE CHAT'S REPORTS, on the `photos` precedent: listed only while there is
  # something waiting on a host. An event nobody has reported anything on
  # does not need a row saying Mimi would tell them if somebody did.
  defp irrelevant?("reports", build, _lifecycle),
    do: Autogenesis.Moderation.open_for_hosts(Map.get(build, :id)) == []

  # ASKING TO JOIN, on the `reports` precedent: listed only while somebody
  # is waiting.
  defp irrelevant?("join", build, _lifecycle),
    do: Autogenesis.Notifications.pending_join_requests(Map.get(build, :id)) == []

  # SCREENING: the premium door. An event that cannot have it is not shown a
  # job it cannot switch on.
  defp irrelevant?("screen", build, _lifecycle), do: not Autogenesis.Screening.available?(build)

  # NOTHING TO MEASURE, NOTHING TO WATCH (WALK-LOG journey 3). A floor, a
  # target and a cap are the host's own facts; until one is set its job can
  # never fire, and a taco night listed "Not enough to go ahead", "You hit the
  # number" and "Seats opening up" all the same. Setting the fact brings the
  # job back, on the `photos` precedent.
  defp irrelevant?("shortfall", build, _lifecycle), do: is_nil(Autogenesis.Outcome.floor_number(build))
  defp irrelevant?("met", build, _lifecycle), do: not positive?(Map.get(build, :outcome_target))
  defp irrelevant?("waitlist", build, _lifecycle), do: not positive?(Map.get(build, :capacity))

  defp irrelevant?(_, _, _), do: false

  defp positive?(%Decimal{} = d), do: Decimal.compare(d, 0) == :gt
  defp positive?(n) when is_number(n), do: n > 0
  # `outcome_target` is stored as the host typed it ("500", "$500").
  defp positive?(v) when is_binary(v) do
    case Integer.parse(String.replace(v, ~r/[^\d]/, "")) do
      {n, _} -> n > 0
      _ -> false
    end
  end

  defp positive?(_), do: false

  defp pay_link?(build) do
    types =
      build
      |> Map.get(:raw_code)
      |> Jason.decode!()
      |> Autogenesis.PagePhase.types_in()

    MapSet.member?(types, "PayButton") and not MapSet.member?(types, "Settlement")
  rescue
    _ -> false
  end

  # THE COUNTDOWN. Until now the loudest thing Mimi does had no switch at all:
  # every dated or recurring build got d7 / d1 / d0 / wrap whether or not it
  # suited the occasion, and the desk showed a "Reminders are set … Change" row
  # whose Change button opened a dialog that could not touch it.
  #
  # ASKING-PLAN (owner, Sep 25 2026): and the ASKS are part of it – the people
  # who haven't answered are asked early on, halfway and the day before
  # answers close, at the days that fit this event. One job for the messages
  # as the day gets closer; each line has its own switch in its words sheet.
  # A date the group is still voting on has no countdown yet but does have
  # its asks (for the vote), so the row is on there too. A date the HOST will
  # announce has neither until it is set.
  defp arc_row(build, log_index) do
    lifecycle = Map.get(build, :lifecycle)

    dated? =
      (lifecycle in ["dated", "recurring"] and not is_nil(Map.get(build, :lifecycle_param))) or
        (lifecycle == "tbd" and not Autogenesis.Sandbox.Build.host_announces?(build))

    %{
      id: "arc",
      kind: :arc,
      author: :platform,
      title: "The countdown",
      detail:
        case lifecycle do
          "recurring" ->
            "Everyone coming hears the day before and on the day. Whoever hasn't answered is asked before each one. People on the waitlist or waiting for you to let them in hear their own line, and anyone still waiting hears if no spot opened."

          "tbd" ->
            "While the group picks a day, whoever hasn't voted is asked – early on and before it closes. Once there's a day, everyone coming hears the countdown to it."

          _ ->
            "Everyone coming hears a week out, the day before, on the day, the day after for their photos, and when photos arrive. Whoever hasn't answered is asked early on, halfway and the day before answers close – the maybes too, on the last call. People on the waitlist or waiting for you to let them in hear their own line."
        end,
      cadence: "as the date arrives",
      audience: :guests,
      acts?: true,
      enabled: dated? and arc_on?(Map.get(build, :id)),
      pausable: dated?,
      last_run: Map.get(log_index, "arc")
    }
  end

  defp alert_rows(build_id, user_id, log_index, manager) do
    # An alert may carry an EVENT ACTION (close or reopen RSVPs), and that only
    # runs while the host has handed the `alerts` family over. So the row asks
    # the switch before claiming the alert acts — a list that says something
    # runs by itself when it cannot is the exact defect the reminders row was.
    doors? = Manager.acts?(manager, "alerts")

    build_id
    |> Autogenesis.Notifications.list_for_build()
    |> Enum.filter(fn r -> is_nil(user_id) or r.user_id == user_id end)
    |> Enum.map(fn r ->
      %{
        id: "alert:#{r.id}",
        kind: :alert,
        author: :you,
        title: presence(r.display_text) || "Your alert",
        detail: presence(r.source_prompt) || "Tells you when the conditions you set are met.",
        cadence: cadence_label(r.poll_interval_minutes),
        # The alert itself reports to its subscriber. Optional effects can
        # also change the event or prepare a message for the guests.
        audience: :you,
        has_alert_effects?: r.on_fire_actions not in [nil, []] or is_binary((r.shape || %{})["tell_everyone"]),
        acts?: alert_acts?(r.on_fire_actions, doors?),
        enabled: r.enabled == true and is_nil(r.paused_reason),
        pausable: true,
        last_run:
          if r.last_fired_at do
            %{at: to_string(r.last_fired_at), ok: is_nil(r.last_error), summary: r.display_text}
          else
            Map.get(log_index, "alert:#{r.id}")
          end
      }
    end)
  rescue
    _ -> []
  end

  @doc """
  Does this alert DO anything when it fires?

  Page changes always count. An EVENT ACTION counts only while the `alerts`
  family it needs is switched on. Public so a test can pin that second half
  without standing up a build and a settings row.
  """
  def alert_acts?(on_fire, doors?) do
    {page, events} = Autogenesis.Notifications.split_on_fire(on_fire)
    page != [] or (events != [] and doors?)
  end

  # A message the host wrote to go later. The switch holds it back (or lets it
  # go again) until it has gone; one dropped because the event was called off
  # is shown off and cannot be switched back on.
  defp scheduled_rows(build_id) do
    for m <- Autogenesis.ScheduledMessages.list(build_id) do
      %{
        id: "send:#{m.id}",
        kind: :scheduled,
        author: :you,
        title: String.slice(m.message, 0, 80),
        detail: "A message you wrote to go " <> Autogenesis.ScheduledMessages.when_label(m) <> ".",
        cadence: Autogenesis.ScheduledMessages.when_label(m),
        audience: :guests,
        acts?: true,
        enabled: is_nil(m.cancelled_at),
        pausable: m.cancelled_reason in [nil, "host"],
        last_run: nil
      }
    end
  rescue
    _ -> []
  end

  # The model's own work: the schedules, date reminders, condition triggers and
  # queued one-offs it baked into the page when the host described the event.
  # Host-authored in exactly the sense every block on the page is, which is why
  # they belong in this list and not in a separate dialog.
  #
  # UX-AUDIT-10 H1: this read two of the four kinds `Automations.list/1`
  # returns. A `when` / `becomes` / `on_change` trigger fires without a tap and
  # can push a guest — on the shipped exemplars it tells somebody their order
  # is ready — and answering "what runs by itself on my event" without it was
  # wrong by omission, in the one surface built to be complete. The pause path
  # had been wired for conditions the whole time; nothing ever emitted a row
  # for it to act on.
  defp automation_rows(build_id, log_index) do
    autos = Automations.list(build_id)

    scheduled =
      for e <- Map.get(autos, "scheduled", []) do
        %{
          id: "auto:scheduled:#{e["id"]}",
          kind: :automation,
          author: author_of(e),
          asked: e["asked"],
          title: e["summary"] || "Something on a schedule",
          detail: host_detail(e, "Built into your event when you described it."),
          cadence: e["cadence_label"] || "on a schedule",
          audience: audience_of(e),
          acts?: true,
          enabled: e["enabled"] != false,
          pausable: true,
          last_run: last_run_of(e["last_run_at"], log_index, "auto:scheduled:#{e["id"]}")
        }
      end

    reminders =
      for e <- Map.get(autos, "reminders", []) do
        %{
          id: "auto:reminder:#{e["id"]}",
          kind: :automation,
          author: author_of(e),
          asked: e["asked"],
          title: e["summary"] || "A due-date reminder",
          detail: host_detail(e, "Built into your event when you described it."),
          cadence: e["lead_label"] || "when something falls due",
          audience: audience_of(e),
          acts?: true,
          enabled: e["enabled"] != false,
          pausable: true,
          last_run: Map.get(log_index, "auto:reminder:#{e["id"]}")
        }
      end

    # WHEN SOMETHING ON THE PAGE CHANGES. One row per trigger, with the same
    # switch every other row has — `set_enabled/4` already dispatched
    # "condition", and `Triggers.run_triggers/4` already refuses to fire a
    # trigger whose override is off, so this is a real control rather than a
    # label. The words link comes free: `Words.for_row/2` reads any `auto:*`
    # row and `Automations.message_root/4` has known "condition" all along.
    conditions =
      for e <- Map.get(autos, "conditions", []) do
        %{
          id: "auto:condition:#{e["id"]}",
          kind: :automation,
          author: author_of(e),
          asked: e["asked"],
          title: e["summary"] || "Something on your page",
          detail: host_detail(e, condition_detail(e)),
          cadence: cadence_of_condition(e),
          audience: audience_of(e),
          acts?: true,
          enabled: e["enabled"] != false,
          pausable: true,
          last_run: last_run_of(e["last_fired_at"], log_index, "auto:condition:#{e["id"]}")
        }
      end

    # QUEUED ONCE, THEN GONE. A one-off is not a standing job, so it is not
    # pausable: the honest control is cancelling it, and there was none — the
    # only cancel in the app sat behind a flag that has been off since the bolt
    # became history. Listed newest last, the order they will fire in.
    once =
      autos
      |> Map.get("once", [])
      |> Enum.sort_by(& &1["fire_at"])
      |> Enum.map(fn e ->
        %{
          id: "auto:once:#{e["id"]}",
          kind: :automation,
          author: author_of(e),
          asked: e["asked"],
          title: e["summary"] || "A one-off reminder",
          detail: host_detail(e, "Queued by something on your event. It happens once, then it's gone."),
          cadence: presence(e["fires_label"]) || "once, shortly",
          audience: audience_of(e),
          acts?: true,
          enabled: true,
          pausable: false,
          last_run: nil
        }
      end)

    scheduled ++ reminders ++ conditions ++ once
  rescue
    _ -> []
  end

  # AUTOMATIONS: one the host set up on the desk is theirs, not the page's –
  # it is listed with their alerts and says what they asked.
  defp author_of(%{"by" => "host"}), do: :you
  defp author_of(_), do: :mimi

  defp host_detail(%{"by" => "host"} = e, _built) do
    case e["asked"] do
      s when is_binary(s) and s != "" -> "You asked: “#{String.slice(s, 0, 140)}”"
      _ -> "You set this up on the desk."
    end
  end

  defp host_detail(_e, built), do: built

  # WHO HEARS IT, read off the addressee rather than the prose. `Automations`
  # stamps this on every entry it lists from the actions themselves; the
  # fallback is the honest unknown, not a guess.
  #
  # UX-AUDIT-10 L1: this used to look for "remind" / "notify" / "tell" in the
  # row's summary — and for a notify the summary IS the message, so a weekly
  # "Bring your swimsuit tomorrow!" was recorded as reaching nobody.
  defp audience_of(%{"audience" => a}) when a in ["guests", "you", "nobody"], do: String.to_existing_atom(a)
  defp audience_of(_), do: :nobody

  # A trigger's own sentence for when it runs. `condition_label` is the tree's
  # words ("orders.status becomes ready"), which is as close to the host's own
  # as the page gets.
  defp cadence_of_condition(%{"condition_label" => l}) when is_binary(l) and l != "", do: "when " <> l
  defp cadence_of_condition(_), do: "when something on the page changes"

  # The effects are the model's own sentences, so they are shown as written –
  # the title already carries the first one, and the rest are counted rather
  # than glued into a sentence that would read as the platform's.
  defp condition_detail(%{"effects" => [_, _ | _] = effects}),
    do: "Built into your event when you described it. #{length(effects)} things happen when it fires."

  defp condition_detail(_), do: "Built into your event when you described it."

  # ── the log ────────────────────────────────────────────────────────────────

  @doc """
  ONE timeline of what has actually run on this event.

  `Manager.recent_log/1` read three of AutomationLog's nineteen kinds, so the
  desk's "What Mimi did" panel was a claim the data did not support. This reads
  every kind and labels each entry with the row it came from, so the list and
  the history are the same object seen twice.
  """
  def log(build_id, limit \\ 12)

  def log(build_id, limit) when is_integer(build_id) do
    AutomationLog.recent_any(build_id, limit * 2)
    |> Enum.map(&entry/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.take(limit)
  rescue
    _ -> []
  end

  def log(_, _), do: []

  defp entry(e) do
    detail = e.detail || %{}

    %{
      "at" => e.inserted_at && to_string(e.inserted_at),
      "kind" => e.kind,
      "row" => row_id_for(e.kind, detail, Map.get(e, :rule_id)),
      "ok" => Map.get(e, :ok, true) != false,
      "summary" => summary_for(e.kind, detail),
      "auto" => Map.get(detail, "auto") != false,
      "undo" => Map.get(detail, "undo")
    }
  end

  # Which row in `list/2` produced this entry. nil is honest — some kinds
  # (a host's own blast) are not autonomous at all and simply have no row.
  defp row_id_for(kind, detail, rule_id) do
    case kind do
      "manager" -> concern_family(detail) && "watch:" <> concern_family(detail)
      "care" -> concern_family(detail) && "watch:" <> concern_family(detail)
      "manager_shape" -> "watch:shape"
      "auto_chase" -> "arc"
      "announce" -> "watch:announce"
      "lifecycle_fire" -> "arc"
      "room" -> detail["kind"] && "room:" <> detail["kind"]
      "host_news" -> detail["kind"] && "news:" <> detail["kind"]
      k when k in ["rule_fire", "rule_effect", "rule_paused", "rule_repaired", "rebaseline"] ->
        # The association, not a detail key — every rule-kind row carries it.
        rule_id && "alert:#{rule_id}"

      # A deferred run is a one-off firing, and it names its own entry.
      "scheduled_run" ->
        cond do
          detail["kind"] == "deferred_once" and detail["entry_id"] -> "auto:once:#{detail["entry_id"]}"
          detail["schedule_id"] -> "auto:scheduled:#{detail["schedule_id"]}"
          true -> nil
        end

      "reminder_fire" -> detail["idx"] && "auto:reminder:#{detail["idx"]}"
      # UX-AUDIT-10 H1: a trigger stamps the index it fired from, so the list
      # and the history stay the same object seen twice.
      "trigger_run" -> detail["idx"] && "auto:condition:#{detail["idx"]}"
      _ -> nil
    end
  end

  defp concern_family(%{"concern" => c}) when is_binary(c), do: c |> String.split(":") |> hd() |> family_of_prefix()
  defp concern_family(_), do: nil

  # A concern id's first segment is usually its family, and three are not:
  # the air and heat concerns belong to `weather`, a seat opening to
  # `waitlist`. Read literally they named rows that do not
  # exist, so what Mimi did never showed under the job that did it.
  defp family_of_prefix("air"), do: "weather"
  defp family_of_prefix("heat"), do: "weather"
  defp family_of_prefix("seat_opened"), do: "waitlist"
  defp family_of_prefix(prefix), do: prefix

  defp summary_for(kind, detail) do
    Map.get(detail, "summary") ||
      Map.get(detail, "message") ||
      # A trigger run describes itself under "action" ("Sent a message", or the
      # message itself) – without this every one read "trigger run".
      Map.get(detail, "action") ||
      case {kind, Map.get(detail, "title")} do
        {_, t} when is_binary(t) -> t
        {"lifecycle_fire", _} -> "Sent the countdown"
        {"scheduled_run", _} -> "Ran a scheduled action"
        {"reminder_fire", _} -> "Sent a due-date reminder"
        # WALK-LOG journey 4: the alert's own sentence, which both fire paths
        # already record – the same line as its page title and its push
        # (EVENT-ALERTS-PLAN §3.3). "One of your alerts fired" named none.
        {"rule_fire", _} -> text_or(detail["display_text"], "One of your alerts fired")
        # The host's Test tap; it read "run now" (the kind, spelled out).
        {"run_now", _} ->
          base = if(is_binary(detail["display_text"]), do: "Test – " <> detail["display_text"], else: "Sent a test")
          # A Test never changes the event (WALK-LOG journey 4); say so where
          # the alert would have.
          if detail["held_back"] == true, do: base <> " (RSVPs left as they were)", else: base
        {"broadcast", _} -> "Sent a message"
        {k, _} -> String.replace(k, "_", " ")
      end
  end

  defp text_or(t, fallback) when is_binary(t), do: if(String.trim(t) == "", do: fallback, else: t)
  defp text_or(_, fallback), do: fallback

  # The most recent run per row, so the list can say "last ran 2 days ago"
  # without every row doing its own query.
  defp last_runs(build_id) do
    build_id
    |> log(60)
    |> Enum.reduce(%{}, fn e, acc ->
      case e["row"] do
        nil -> acc
        row -> Map.put_new(acc, row, %{at: e["at"], ok: e["ok"], summary: e["summary"]})
      end
    end)
  end

  defp last_run_of(nil, index, id), do: Map.get(index, id)
  defp last_run_of(at, index, id), do: Map.get(index, id) || %{at: to_string(at), ok: true, summary: nil}

  # ── the one control ────────────────────────────────────────────────────────

  @doc """
  Pause or resume one row, dispatching to whichever subsystem owns it. Host
  gate is the caller's (the channel); this trusts its argument the same way
  `Manager.run/4` does.
  """
  def set_enabled(build, row_id, enabled, user_id \\ nil)

  def set_enabled(build, "proposed-reminder:" <> ref, true, user_id),
    do: Autogenesis.AgentAutomations.Reminder.activate_proposal(build, ref, user_id)

  def set_enabled(build, "agent-reminder:" <> id = job, enabled, user_id) when is_boolean(enabled) do
    with :ok <- Autogenesis.AgentAutomations.Reminder.set_enabled(build, id, enabled, user_id),
      do: {:ok, %{"id" => job, "enabled" => enabled}}
  end

  def set_enabled(build, row_id, enabled, user_id) when is_binary(row_id) and is_boolean(enabled) do
    case String.split(row_id, ":", parts: 3) do
      ["watch", family] -> set_family(build.id, family, enabled)
      ["arc"] -> set_arc(build.id, enabled)
      ["room", kind] -> Autogenesis.Room.set_on(build.id, kind, enabled)
      ["news", kind] -> Autogenesis.HostNews.set_on(build.id, kind, enabled)
      ["alert", id] -> set_alert(id, enabled, user_id)
      ["send", id] -> set_scheduled(build.id, id, enabled)
      ["auto", kind, id] when kind in ["scheduled", "reminder", "condition"] ->
        set_automation(build.id, kind, id, enabled)

      # A one-off happens once. "Off" for it would have to mean cancelled, and
      # a switch that cannot be switched back is not a switch.
      ["auto", "once", _id] -> {:error, :not_pausable}
      _ -> {:error, :unknown_row}
    end
  rescue
    e ->
      Logger.warning("Running.set_enabled #{row_id} failed: #{Exception.message(e)}")
      {:error, :failed}
  end

  def set_enabled(_, _, _, _), do: {:error, :bad_args}

  defp set_family(build_id, family, enabled) do
    known = families()
    guards = for {f, m} <- @families, Map.get(m, :guards?, false), do: f

    cond do
      family not in known -> {:error, :unknown_row}
      family in guards -> {:error, :not_pausable}
      # SCREENING keeps a column in step (the photo gate reads it) and can
      # refuse — its switch-on batch can fail — so it goes first and the
      # stored switch follows only when it held.
      family == "screen" ->
        case Autogenesis.Screening.set_on(%{id: build_id}, enabled) do
          {:error, _} ->
            {:error, :failed}

          result ->
            write_family(build_id, family, enabled)
            kept? = match?({:ok, _, :kept_photo_check}, result)
            {:ok, %{"id" => "watch:" <> family, "enabled" => enabled, "kept_photo_check" => kept?}}
        end

      true ->
        write_family(build_id, family, enabled)
        {:ok, %{"id" => "watch:" <> family, "enabled" => enabled}}
    end
  end

  # A DEFAULT-OFF family is "paused" until somebody resumes it, so it is kept
  # in its own list of resumed families rather than the paused one.
  defp write_family(build_id, family, enabled) do
    stored = stored_watch(build_id)
    paused = Map.get(stored, "families", [])
    resumed = Map.get(stored, "resumed", [])

    {paused, resumed} =
      if family in @default_off do
        {List.delete(paused, family), if(enabled, do: Enum.uniq([family | resumed]), else: List.delete(resumed, family))}
      else
        {if(enabled, do: List.delete(paused, family), else: Enum.uniq([family | paused])), resumed}
      end

    Sandbox.Store.put_quiet(build_id, @paused_key, %{"families" => paused, "resumed" => resumed})
  end

  defp stored_watch(build_id) do
    case Sandbox.Store.get_raw(build_id, @paused_key, nil) do
      %{} = m ->
        %{
          "families" => m |> Map.get("families", []) |> List.wrap() |> Enum.filter(&is_binary/1),
          "resumed" => m |> Map.get("resumed", []) |> List.wrap() |> Enum.filter(&is_binary/1)
        }

      _ ->
        %{"families" => [], "resumed" => []}
    end
  end

  defp set_arc(build_id, enabled) do
    Sandbox.Store.put_quiet(build_id, @arc_key, %{"on" => enabled})
    {:ok, %{"id" => "arc", "enabled" => enabled}}
  end

  defp set_alert(_id, _enabled, nil), do: {:error, :forbidden}

  defp set_alert(id, enabled, user_id) do
    case Integer.parse(id) do
      {rule_id, ""} ->
        # A rule belongs to ONE person; set_rule_enabled/3 refuses somebody
        # else's. A co-host pausing the owner's alert would be editing a
        # subscription that was never theirs.
        case Autogenesis.Notifications.set_rule_enabled(rule_id, user_id, enabled) do
          {:ok, _} -> {:ok, %{"id" => "alert:#{rule_id}", "enabled" => enabled}}
          other -> other
        end

      _ ->
        {:error, :unknown_row}
    end
  end

  defp set_scheduled(build_id, id, enabled) do
    with {n, ""} <- Integer.parse(id),
         {:ok, _} <- Autogenesis.ScheduledMessages.set_enabled(build_id, n, enabled) do
      {:ok, %{"id" => "send:#{n}", "enabled" => enabled}}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :unknown_row}
    end
  end

  @doc """
  Call off ONE row that cannot be paused, which today is a queued one-off.

  Separate from `set_enabled/4` on purpose: pausing is reversible and this is
  not, so the two cannot be reached by the same tap with a different boolean.
  """
  def cancel(build, row_id) when is_binary(row_id) do
    case String.split(row_id, ":", parts: 3) do
      ["auto", "once", id] ->
        case Automations.cancel_once(build.id, id) do
          {:ok, _} -> {:ok, %{"id" => row_id, "cancelled" => true}}
          {:error, :not_found} -> {:error, :gone}
          other -> other
        end

      _ ->
        {:error, :unknown_row}
    end
  rescue
    e ->
      Logger.warning("Running.cancel #{row_id} failed: #{Exception.message(e)}")
      {:error, :failed}
  end

  def cancel(_, _), do: {:error, :bad_args}

  @doc false
  def cancellable?("auto:once:" <> _), do: true
  def cancellable?(_), do: false

  defp set_automation(build_id, kind, id, enabled) do
    case Automations.set_enabled(build_id, kind, id, enabled) do
      {:ok, _} -> {:ok, %{"id" => "auto:#{kind}:#{id}", "enabled" => enabled}}
      other -> other
    end
  end

  # ── reads other modules need ───────────────────────────────────────────────

  @doc """
  Families this host has put down. Read by the ONE shared suppression rule
  (`EventBrief.visible_concerns/4`) so a paused family is silent on the desk
  AND in the sweep, rather than in one of them.
  """
  def paused_families(build_id) when is_integer(build_id) do
    %{"families" => paused, "resumed" => resumed} = stored_watch(build_id)
    Enum.uniq(paused ++ (@default_off -- resumed))
  rescue
    _ -> @default_off
  end

  def paused_families(_), do: @default_off

  @doc "Is the platform countdown on for this build? Default yes."
  def arc_on?(build_id) when is_integer(build_id) do
    build_id |> Sandbox.Store.get_raw(@arc_key, nil) |> arc_setting_on?()
  rescue
    _ -> true
  end

  def arc_on?(_), do: true

  @doc """
  `arc_on?/1` over a row the caller already read — the LifecycleSweeper reads
  "arc" for a whole batch in one query. One predicate, so the two cannot
  disagree about what off means.
  """
  def arc_setting_on?(%{"on" => false}), do: false
  def arc_setting_on?(_), do: true

  @doc false
  def arc_key, do: @arc_key

  @doc """
  What Mimi already watches, as plain sentences — the custom-alert composer's
  empty state.

  RUNNING-PLAN §3b: this control does three jobs. It teaches what the manager
  does, which is otherwise invisible until something fires (and is why a
  healthy event's desk reads as empty). It stops a host authoring an alert for
  a fact a watcher already covers, at the moment they would author it rather
  than by deduplicating afterwards. And it frames a custom alert as extending
  Mimi rather than as a second system, which is the whole reconciliation in one
  screen.
  """
  def already_watched(build) do
    paused = paused_families(Map.get(build, :id))

    @families
    |> Enum.reject(fn {f, _} -> f in paused or irrelevant?(f, build, Map.get(build, :lifecycle)) end)
    |> Enum.reject(fn {f, _} -> f in ["hello", "shape"] end)
    |> Enum.map(fn {f, m} -> %{"family" => f, "title" => m.title, "detail" => m.detail} end)
  rescue
    _ -> []
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp cadence_label(n) when is_integer(n) and n >= 1440, do: "checked daily"
  defp cadence_label(n) when is_integer(n) and n >= 60, do: "checked every #{div(n, 60)}h"
  defp cadence_label(n) when is_integer(n) and n > 0, do: "checked every #{n} min"
  defp cadence_label(_), do: "checked regularly"

  defp presence(s) when is_binary(s), do: if(String.trim(s) == "", do: nil, else: String.trim(s))
  defp presence(_), do: nil
end
