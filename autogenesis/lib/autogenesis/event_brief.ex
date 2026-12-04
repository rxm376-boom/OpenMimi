defmodule Autogenesis.EventBrief do
  @moduledoc """
  HOST-PLAN §3a — the manager's facts. One function assembles what an
  organizer needs to know to RUN their event, every line derived from
  platform-owned or structurally-detected data — never inferred from prose:

    * time shape + days to go (the lifecycle row, the cadence grammar)
    * headcount / maybe / not responded (Autogenesis.Rsvps)
    * capacity + spots left, RSVP deadline / closed
    * the declared details (time, place, cost — HOST-PLAN §2)
    * unclaimed items — any list in state whose rows carry a holder-shaped
      field (claimed_by / taken_by / assigned_to / …) that is still empty
    * the split — expenses logged, and the payments still open as the page's
      settle-up shows them (`SettleUp.open_transfers/3`)
    * photos / messages counts where a wall or guestbook exists
    * the last Blast sent, and the reminders scheduled

  `build/2` does the reads (build row, roster, RSVPs, state, log);
  `lines/1` turns the facts into the short, ranked lines the day-before
  push and the assistant's MANAGER section show ("12 going · 3 haven't
  answered · dessert unclaimed"). `assemble/…` and `lines/1` are pure and
  tested without a database.
  """

  alias Autogenesis.{Rsvps, Sandbox, ShareCopy}

  @holder_fields ~w(claimed_by taken_by assigned_to holder claimer volunteer brought_by signed_up_by owner_name who by)

  # ── reads ──────────────────────────────────────────────────────────────────

  @doc """
  The brief for a build: a facts map (see `assemble/6`). `build:` reads the
  brief off a given copy of the event instead of the saved row –
  ONE-PANEL-PLAN §5: Preview draws the run from the event as the host's
  unsaved changes would leave it (`StagedSettings.preview/2`, the draft's
  page as its `raw_code`).
  """
  def build(build_id, opts \\ []) when is_integer(build_id) do
    build =
      case Keyword.get(opts, :build) do
        %{id: ^build_id} = given -> given
        _ -> Sandbox.get_build!(build_id)
      end

    today = Keyword.get(opts, :today) || Autogenesis.Occurrence.event_today(build)
    ast = decode(build.raw_code)
    state = Sandbox.Store.get_raw(build.id, "app_state", nil) || Map.get(ast, "state", %{})
    rsvp_rows = Rsvps.list(build.id)
    media = Autogenesis.Memories.counts(build)
    roster_size = roster_size(build.id)
    last_blast = last_blast(build)
    reminders = reminders(build.id)
    # One lookup for every name the brief shows.
    names = names_for(build.id, Enum.map(rsvp_rows, &Map.get(&1, :member_key)))
    agenda = Autogenesis.Agenda.items(build)
    page_questions = Autogenesis.Questions.open(build)
    private_questions = Autogenesis.HostMessages.open(build.id)

    assemble(build, ast, state, rsvp_rows, roster_size, today,
      last_blast: last_blast,
      reminders: reminders,
      # UX-AUDIT-2 H3: invitations nobody has opened (`Unopened`) get their own
      # row and their own action, Resend. They ARE counted as "hasn't answered"
      # as well (audit review, Sep 19 2026: the Nudge reaches them, so the row
      # above them has to be about them too) – that row is a subset of this
      # one. A host who has not answered their own event is neither. Read here:
      # assemble is pure.
      unopened: Autogenesis.Unopened.count(build.id),
      hosts_unanswered: hosts_unanswered(build, rsvp_rows),
      # UX-AUDIT-5 M3: on a date-to-be-picked event the answer is the VOTE.
      # Read here: assemble is pure.
      voting: voting_facts(build),
      # ROUND-DAY-PLAN §3: this round's vote on a series whose guests pick the
      # day – the day in front and by how much. Read here: it is a collection
      # query and assemble is pure.
      round_vote: round_vote_facts(build, today),
      # THE PLACE VOTE (owner, Sep 25 2026 – a platform primitive): how it
      # stands while the group is still picking the place – nil otherwise.
      # Read here: it is a collection query and assemble is pure.
      place_vote: place_vote_facts(build, today),
      words: Autogenesis.Words.overrides(build.id),
      agenda: agenda,
      # UX-AUDIT-6 M6: the schedule moved since the audience was last told.
      # Read here: the watermark is a Store row (`ScheduleNotice`).
      schedule_change: schedule_change_for(build, agenda, today),
      names: names,
      conditions: conditions_for(build, today),
      chat: chat_facts(build),
      # FACTS-HANDOFF §3: questions asked in the page's own Q&A box. Read here
      # rather than inside `assemble/7` for the same reason `announce` is — it
      # is a collection query and assemble is pure.
      page_questions: page_questions,
      # UX-AUDIT-2 M5: a guest's private words to the hosts (Ask the host, the
      # RSVP note, a reply to an event email) waiting for an answer.
      private_questions: private_questions,
      answer_matches:
        Autogenesis.Answers.matched_texts(build, Enum.map(private_questions ++ page_questions, &Autogenesis.Answers.question_key/1) |> Enum.reject(&is_nil/1)),
      activity: last_activity(build.id),
      # ANNOUNCE-PLAN §1: what the audience has not been told yet, with the
      # count of who is holding the old answer. Read here rather than inside
      # `assemble/7` because that count is a roster query and assemble is pure.
      announce: Autogenesis.Announce.pending(build),
      # PHOTO APPROVAL: how many pictures are waiting for the host, and how
      # many there are at all. Read here rather than in `assemble/7` for the
      # same reason `announce` is — it is a table query and assemble is pure.
      # ONE read for both numbers (FACTS-HANDOFF §1.5): they walk the same rows,
      # and computed apart they could disagree about one album.
      #
      # SCREENING (Sep 18 2026): Mimi checking photos gates them too, but what
      # waits on HER is not waiting on the host. So the host's count is the
      # host's gate only, minus what Mimi flagged — each of those is its own
      # desk row (`screen_flags`), and counting it here as well said it twice.
      # With the job switched off again, its flags are the host's ordinary
      # waiting photos once more — the screen rows are paused with it.
      pending_photos:
        cond do
          Map.get(build, :photo_approval) != true -> 0
          Map.get(build, :screening) == true -> max(media.pending - Autogenesis.Screening.open_photo_flags(build.id), 0)
          true -> media.pending
        end,
      photos: media.count,
      # SCREENING: what Mimi flagged that no host has decided on yet
      # (Watchers.screened/3). Host-only, like the reports below.
      screen_flags: Autogenesis.Screening.open_for_hosts(build.id),
      # People asking to join (Watchers.join_requests/3). A deliveries read,
      # so it is read here like the screening above.
      join_requests: Autogenesis.Notifications.pending_join_requests(build.id),
      # UX-AUDIT-7 M4: sections of the page that are not drawing on other
      # people's devices. A table query, so it is read here like `announce`.
      render_faults: Autogenesis.RenderFaults.open_for_hosts(build),
      # DESK-PLAN §2: the roster minus whoever has answered, BY NAME — what
      # the chase row's widget lists. Read here rather than in `assemble/7`
      # for the same reason `announce` is: it is a roster query and assemble
      # is pure.
      outstanding: outstanding_people(build, rsvp_rows, ast),
      # THE CHAT'S REPORTS: messages guests flagged that no host has decided
      # on. Host-only by construction (this whole module is), and it never
      # carries who reported. Read here because it is a table query and
      # assemble/7 is pure.
      reported_messages: Autogenesis.Moderation.open_for_hosts(build.id),
      # UX-AUDIT-6 M2: photos, guestbook entries and reviews somebody asked a
      # host to look at. Same standing as the chat's reports.
      reported_items: Autogenesis.Moderation.open_items_for_hosts(build.id),
      # THE KEEP-THEM QUESTION NOBODY ANSWERED (Sep 17 2026): on an invite-only
      # event, how many people only came by the link and are shut out until a
      # host keeps or removes them. 0 while the link is open — there is no
      # question then. Read here because it is a roster query.
      link_participants:
        # TEAMS-PLAN §1: and on the domain door, the ones not at the domain.
        if(Map.get(build, :visibility) in ["private", "domain"], do: length(Sandbox.link_participants(build.id)), else: 0),
      # UX-AUDIT-4 M2: guest records whose address BOUNCED – an invitation
      # that never arrived, or the address a guest gave when they answered.
      # Read here because it is a roster read (served by the open ReadScope's
      # participant list) and assemble/7 is pure.
      bounced: bounced_counts(build.id),
      # UX-AUDIT-5 M1: bring-list items freed by a no or a leave
      # (`freed_rows/1`). A Store read, so it is read here.
      claims_freed: Autogenesis.ClaimRelease.recent(build.id),
      # RUNNING-PLAN §3: this VIEWER's own alerts that fired lately. Per-viewer
      # because a rule belongs to one person — a co-host's desk shows theirs,
      # not the owner's.
      own_alerts:
        case Keyword.get(opts, :viewer) do
          uid when is_integer(uid) -> Autogenesis.Notifications.recently_fired(build.id, uid)
          _ -> []
        end,
      # AUTOMATIONS: an automation's page change Mimi could not place – the
      # thing it changes is gone. A Store read, so here.
      stuck_edits: Autogenesis.AutomationEdit.stuck(build.id),
      # UX-AUDIT-8 M3: who is actually reading this desk. Per-viewer for
      # `own_alerts`' reason - a co-host who HAS answered must not be asked,
      # and the owner who has not must be, and `hosts_unanswered` cannot tell
      # them apart. Just the key; `assemble/7` reads it against the rows it
      # already holds, so this costs no query.
      viewer: Keyword.get(opts, :viewer),
      # AI-DOOR-PLAN: the owner's edits that are not live yet (the draft), for
      # the row that replaced the floating "unpublished changes" bar. The
      # OWNER's only – an edit session is theirs – and a Store read, so here.
      unpublished: unpublished_for(build, Keyword.get(opts, :viewer)),
      # WALK (Sep 23 2026): lines of the event's own words that still name
      # the date, time or place it had before it moved (`StaleWords`). A
      # Store read, so here.
      stale_words: Autogenesis.StaleWords.offer(build),
      # WALK-LOG journey 6: how many came, on an event whose door was used.
      # The wrap said "6 said they were coming" the morning after a night
      # whose door had counted who walked in. The number is the memory's own
      # (`Attendance.count/2`: the going headcount plus whoever the door saw
      # beyond it), so the desk and the memory never disagree. No query when
      # check-in is off.
      came: came_at_door(build, rsvp_rows),
      # …and who said yes and the kept door never saw (`Attendance.no_shows/1`).
      no_shows: if(Autogenesis.CheckIns.used?(build.id), do: Autogenesis.Attendance.no_shows(build.id), else: 0)
    )
  rescue
    _ -> %{}
  end

  defp came_at_door(build, rsvp_rows) do
    if Autogenesis.CheckIns.enabled?(build) and Autogenesis.CheckIns.used?(build.id),
      do: Autogenesis.Attendance.count(build, Rsvps.counts(rsvp_rows))
  end

  # ── the host desk (HOST-PLAN "Run it") ─────────────────────────────────────
  #
  # The desk is PHASE-AWARE, not a dump of every fact the brief can compute:
  # each phase of the event's life has one job, and the rows are the verbs
  # that job affords. The thresholds are the design (see the Run It canvas):
  #
  #   just_created  nobody invited yet → share, add details, reminders;
  #                 an untouched bring list is a footnote, never rows
  #   invited       people are in, the date is >7 days out → quiet unless
  #                 something stalls (no answers for 3+ days)
  #   closing_in    ≤7 days → the brief: chase, capacity, unclaimed (ONE
  #                 row per list), the split
  #   day_of        today → check-in facts, last blast
  #   after         it happened → thank-you, settle up, photos
  #   always_on     no date (ongoing / tbd without a date, goal) → activity
  #                 only; there is nothing to chase
  #
  # Everything here is deterministic; no model writes a desk row's words.

  @doc "The desk for a build: phase, subtitle, rows, footnote, badge, the asks."
  def desk(build_id, opts \\ []) when is_integer(build_id) do
    build = Sandbox.get_build!(build_id)
    today = Keyword.get(opts, :today) || Autogenesis.Occurrence.event_today(build)
    facts = build(build_id, today: today, viewer: Keyword.get(opts, :viewer))
    roster = roster_size(build_id)
    activity = last_activity(build_id)
    asking = asking(build, today)
    desk_from(build, facts, roster, activity, asking, today)
  rescue
    _ -> %{"phase" => "unknown", "subtitle" => "", "rows" => [], "footnote" => nil, "badge" => 0}
  end

  @doc """
  Pure: the desk from already-loaded pieces (facts = assemble/7 output).
  `asking` is `asking/2`'s answer (nil or `%{}` reads as Mimi not asking).
  """
  def desk_from(build, facts, roster_size, activity, asking, today) do
    # ASKING-PLAN §3: while Mimi is asking the people who haven't answered,
    # the desk's "haven't answered" rows say when she asks next instead of
    # urging the host to send a second message. The Nudge stays – the door
    # by hand.
    facts = Map.put(facts, :asking_next, next_ask(asking, today))
    phase = phase(build, facts, roster_size, today)
    counts = Map.get(facts, :counts, Rsvps.counts([]))
    title = Map.get(build, :title) || "Your event"

    # CARE-PLAN §3: the watchers' concerns lead (most urgent first); the
    # phase rows follow. A concern the phase already covers (same id) is
    # not doubled. An always-on / just-created event has no window for
    # conditions, so the watchers are naturally quiet there.
    # MANAGER-PLAN §3: shape proposals show in every phase (a page can be
    # wrong on day one); the world/guest watchers keep their window.
    all_concerns = Autogenesis.Watchers.concerns(facts, build, today)

    # SKELETON §3: "just_created" and "always_on" still show shape proposals
    # only — a page nobody has answered yet, or one with nothing to watch,
    # should not be noisy. "deciding" is NOT in that set: it is undated on
    # purpose and its watchers are the whole point. ("driving" was the other
    # one, and went with the `drive` shape — UX-AUDIT-9, Sep 20 2026.)
    # ANNOUNCE-PLAN §4: and then whatever this host has already put down,
    # unless it has got worse since. `Care.sweep/2` applies the same two
    # filters in the same order.
    concerns =
      all_concerns
      |> unpaused(Map.get(build, :id))
      |> visible_for_phase(phase)
      |> Autogenesis.Care.undismissed(Map.get(build, :id))

    outcome = Map.get(facts, :outcome) || Autogenesis.Outcome.progress(build, facts)

    # ARC: the first and last word are things Mimi is SAYING, not things to
    # sort — and so is the day-before roundup. Every other concern is a problem, so `concern_row/2` marks any
    # concern at :attention or above urgent — which leads the desk, takes the
    # primary slot and adds to the badge. Applied to these it produced "1
    # thing to sort" on a brand new event because Mimi had said hello, and
    # pushed "Thank them" off the top of the after desk. So they render
    # unurgent and sit BELOW the phase's own rows, while keeping :attention
    # so `Care.sweep/2` still delivers them once.
    # GOOD-CASE §1 rides with them for the same reason: the roundup keeps
    # :attention so `Care.sweep/2` delivers it (it is about TOMORROW, and a host
    # who does not open the app should still hear), but it is not a thing to
    # sort and must not badge a healthy event.
    # GOOD-CASE §2 joins them: the personal reminders are a thing to SEND, not
    # a thing to sort, and four people with commitments must not read as four
    # problems on an event that is going perfectly well.
    # "HOW IT WENT" IS NOT A THING TO DECIDE (owner, Sep 29 2026): the last
    # word, with its Run it again, is what the event came to – it lives under
    # the desk's Done, not in Needs you, and so never reaches the home.
    {wrap, concerns} = Enum.split_with(concerns, &closing_concern?/1)
    {arc, alerts} = Enum.split_with(concerns, &(&1.family in ["hello", "roundup", "nudge", "yours"]))
    concern_rows = Enum.map(alerts, &concern_row(&1, facts))
    arc_rows = Enum.map(arc, &(&1 |> concern_row(facts) |> Map.put("urgent", false)))
    concern_ids = MapSet.new(concern_rows ++ arc_rows, & &1["id"])
    # UX-AUDIT-5 M1: "Dessert is open again", after a no or a leave.
    freed = freed_rows(facts, phase)

    rows =
      case phase do
        "just_created" -> just_created_rows(build, facts, roster_size)
        "invited" -> invited_rows(build, facts, counts, activity, today)
        "closing_in" -> closing_rows(build, facts, counts)
        "day_of" -> day_of_rows(build, facts, counts)
        "after" -> after_rows(build, facts, counts)
        "cancelled" -> cancelled_rows(build, facts)
        "deciding" -> deciding_rows(build, facts, activity, today)
        _ -> always_on_rows(build, facts, activity, today)
      end
      |> Enum.reject(&is_nil/1)
      |> Enum.reject(&MapSet.member?(concern_ids, &1["id"]))
      |> Enum.reject(&freed_covers?(&1, freed, facts))
      # Requests to come in, and seats waiting on a chip-in, are moot once it
      # has happened (walk, Journey 35: the day after, still chasing the $35).
      |> then(&(List.wrap(unpublished_row(facts)) ++ List.wrap(words_row(facts)) ++ List.wrap(if(phase == "after", do: nil, else: approvals_row(facts))) ++ List.wrap(link_review_row(facts)) ++ List.wrap(bounced_row(facts)) ++ owed_rows(facts) ++ freed ++ concern_rows ++ &1 ++ arc_rows))
      |> door_first(phase)
      |> mark_primary()

    badge = Enum.count(rows, &(&1["urgent"] == true))

    # DESK-PLAN §1/§2: and then whatever each row can SHOW. The rows carry the
    # KEY; the payloads live once, in `views`.
    {rows, views} = with_views(rows, build, facts)

    %{
      "phase" => phase,
      "title" => title,
      "subtitle" => subtitle(build, facts, roster_size),
      "section" => section_label(phase),
      # The goal, stated: "On track" or "N things to sort" (urgent rows).
      "headline" => Autogenesis.Watchers.headline([], badge, outcome),
      # SKELETON §6: what done looks like, and how far off it is.
      "outcome" => outcome && Map.new(outcome, fn {k, v} -> {to_string(k), v} end),
      "rows" => rows,
      # Done's lead row: how it went, and Run it again.
      "wrap" => Enum.map(wrap, &(&1 |> concern_row(facts) |> Map.put("urgent", false))),
      # Coming up's rounds line (ROUNDS-PLAN §2): what the platform does after
      # each one – it happens by itself, so it is not a thing that needs you.
      "rounds" => rounds_row(build, facts),
      # The widget payloads, keyed by the `view` a row names. Shared rather
      # than copied onto each row: rain, heat and daylight are three rows of
      # one family that all open the forecast.
      "views" => views,
      # UX-AUDIT-6 M2: the desk's own Review button, there whether or not the
      # row is (a host who put the row down still gets to the screen).
      "review" => %{"count" => review_count(facts)},
      # CREATE-PLAN §9 — THE SETUP STRIP, on the event page itself.
      #
      # The confirm on the wait screen only exists on the lane that WAITS. A
      # gallery clone is instant and a host can leave the wait screen early, so
      # both arrive at a page with gaps and nothing on it saying so — the
      # `details` row knows, and it is behind the desk's door, which a host who
      # has never opened the desk does not know is there.
      #
      # THE SAME TABLE, handed over whole, so the host can fill a gap while
      # looking at the page it is for.
      #
      # `open` IS THE DESK'S OWN PHASE TEST and that is the whole rule: while
      # nobody has been invited the page is still the host's workbench, so the
      # platform may put chrome on it. Once it has been shared it is the
      # guests' page and the desk owns what is missing from then on — which is
      # also when a strip would start being seen over the host's shoulder.
      "setup" => %{
        "facts" => Autogenesis.SetupFacts.facts(build),
        "open" => phase == "just_created" and Autogenesis.SetupFacts.missing(build) != []
      },
      "concerns" => Enum.map(concerns, &concern_json/1),
      "footnote" => footnote(phase, build, facts, roster_size),
      "badge" => badge,
      # ASKING-PLAN: whether Mimi is asking, and when – the jobs screen's
      # "When she asks" sheet reads it.
      "asking" => asking || %{"on" => false},
      "chaseable" => chaseable?(build, facts),
      # CARE-PLAN §3d: the "Let Mimi handle it" toggles (Autogenesis.Care).
      # CHECKBACK-PLAN §2: both logs go out through Checkback.annotate/2, which
      # adds each row's result from the facts THIS desk was already built with —
      # so a result line costs no query, and the two logs cannot come to word
      # the same fact differently.
      "care" => Autogenesis.Checkback.annotate(Autogenesis.Care.settings_for(build), facts),
      # MANAGER-PLAN §1: the two switches, their families, and "What Mimi did".
      "manager" => Autogenesis.Checkback.annotate(Autogenesis.Manager.settings_for(build), facts)
      # RUNNING-PLAN §1: "running", "ran" and "watched" are added by the
      # channel, not here. They are per-VIEWER (a co-host's alerts are their
      # own) and they read four subsystems, and desk_from/6 is the pure half
      # that fixtures and the push path call with a synthetic build.
    }
  end

  # UX-AUDIT-6 M6: the schedule's pending notice, only while the event is
  # still ahead and on – there is nobody to warn about dinner at 8 once dinner
  # has happened, and a called-off event has one thing to say.
  defp schedule_change_for(build, agenda, today) do
    cond do
      not is_nil(Map.get(build, :cancelled_at)) -> nil
      Autogenesis.Occurrence.ended?(build, today) -> nil
      true -> Autogenesis.ScheduleNotice.diff(build, Autogenesis.ScheduleNotice.observe(build, agenda), agenda)
    end
  rescue
    _ -> nil
  end

  @doc """
  UX-AUDIT-6 M2 – THE REVIEW SCREEN: everything waiting on a host's look, one
  row each, newest first within each kind – the chat's reports, what Mimi
  flagged, and photos, entries and reviews somebody asked about. The rows are
  desk rows (the same words, the same answers the desk used to show one at a
  time), so the screen and the desk cannot describe one thing differently.
  """
  def review_rows(%{id: id} = build) when is_integer(id) do
    today = Date.utc_today()
    reports = Autogenesis.Moderation.open_for_hosts(id)
    flags = Autogenesis.Screening.open_for_hosts(id)
    items = review_items(id)
    facts = %{reported_messages: reports, screen_flags: flags, reported_items: items}

    # The short description is for scanning the desk. A reviewer also needs
    # the submitted text or media when choosing a decision.
    concerns =
      Enum.map(reports, &{Autogenesis.Watchers.reported_messages(%{reported_messages: [&1]}, build, today), &1.body}) ++
        Enum.map(flags, &{Autogenesis.Watchers.screened(%{screen_flags: [&1]}, build, today), Autogenesis.Screening.review_evidence(&1)}) ++
        Enum.map(items, &{Autogenesis.Watchers.reported_item(&1), &1.excerpt})

    for {concern, evidence} <- concerns, not is_nil(concern),
      do: concern |> concern_row(facts) |> Map.put("evidence", evidence)
  rescue
    _ -> []
  end

  def review_rows(_), do: []

  @doc "How many things wait on the review screen (the desk's Review button)."
  def review_count(facts) when is_map(facts),
    do: length(Map.get(facts, :reported_messages, []) || []) + length(Map.get(facts, :screen_flags, []) || []) + length(Map.get(facts, :reported_items, []) || [])

  # The reported things with who added them and Mimi's read, by name.
  defp review_items(build_id) do
    items = Autogenesis.Moderation.open_items_for_hosts(build_id)
    names = Rsvps.member_names(build_id, items |> Enum.map(& &1.author_key) |> Enum.reject(&is_nil/1))
    reads = Autogenesis.Screening.item_reads(build_id, Enum.map(items, & &1.target))

    Enum.map(items, fn i ->
      from =
        Map.get(names, i.author_key) ||
          case i.author_key && Autogenesis.Participants.get(build_id, i.author_key) do
            %{name: n} when is_binary(n) and n != "" -> n
            _ -> nil
          end

      Map.merge(i, %{from: from, mimi: Map.get(reads, i.target)})
    end)
  end

  # `Watchers.closing/3`'s last word – "closing", or "closing:<last day>" for
  # a series that ended.
  defp closing_concern?(%{id: "closing" <> _}), do: true
  defp closing_concern?(_), do: false

  # A concern as a desk row: the proposal is the row's action.
  defp concern_row(c, facts) do
    {action, label} = proposal_action(c, facts)

    row(c.id, c.icon || "sun", c.title, c.detail, action, label,
      urgent: Autogenesis.Watchers.rank(c.severity) >= 1)
    |> Map.put("family", c.family)
    |> Map.put("severity", Atom.to_string(c.severity))
  end

  defp proposal_action(%{proposal: %{kind: :blast} = p}, _facts) do
    # `items` is what the drafter names in the message (the unclaimed dishes,
    # the question still unanswered). It rides along when the proposal has
    # one, so the composer opens knowing what it is asking for.
    action =
      %{"kind" => "blast", "audience" => p.audience || "everyone", "topic" => p.topic, "draft" => p.draft, "voice" => Atom.to_string(p.voice)}
      |> then(fn a -> if p[:items], do: Map.put(a, "items", p.items), else: a end)

    {action, "Heads-up"}
  end

  # A watcher's Nudge (the place vote's, Sep 25 2026): the same row the
  # phase's own "haven't answered" rows are – the one composer on the row's
  # audience, with the event's own line in it (`Hosting.with_nudge_words/3`).
  defp proposal_action(%{proposal: %{kind: :nudge} = p}, _facts),
    do: {%{"kind" => "nudge", "audience" => p.audience, "topic" => p.topic, "count" => p[:count]}, "Nudge"}

  defp proposal_action(%{proposal: %{kind: :chat} = p}, _facts),
    do: {%{"kind" => "chat", "topic" => p.topic, "draft" => p.draft, "voice" => Atom.to_string(p.voice)}, if(p.draft, do: "Post it", else: "Reply")}

  # MANAGER-PLAN §2: a verb the host taps (or Mimi runs when the family is
  # handed over). The row carries the verb + args; the sheet posts them
  # through `manager_act` and the platform does what a host tap would.
  defp proposal_action(%{proposal: %{kind: :act} = p}, _facts) do
    # ATTRIBUTION: `voice` already says whose words these are — every watcher
    # sets it, and it has ridden to the client on every row since HOST-PLAN.
    # Folding it into the ARGS is what carries it through a "Do it" tap into
    # Manager.run and out to the guest, so a tapped row and an auto-run row
    # are attributed identically. No second signal, and nothing for the client
    # to decide on this path.
    args =
      case p.voice do
        :mimi -> Map.put(p.args || %{}, "written_by", "mimi")
        _ -> p.args || %{}
      end

    action =
      %{"kind" => "act", "verb" => p.verb, "args" => args, "topic" => p.topic, "draft" => p.draft, "voice" => Atom.to_string(p.voice)}
      |> then(fn a -> if Autogenesis.Manager.owner_only?(p.verb), do: Map.put(a, "owner_only", true), else: a end)
      |> then(fn a ->
        # The confirm's words travel WITH the row rather than living in the
        # client, so the desk and the event details sheet cannot end up
        # describing the same operation differently.
        #
        # A proposal may carry its OWN confirm, which wins: the verb table's
        # copy is fixed at compile time, and a change notice has to show this
        # event's actual words ("Change of plan for Supper Club – it's now
        # Sat, Sep 12") rather than a sentence about notices in general.
        case p[:confirm] || Autogenesis.Manager.confirm(p.verb) do
          nil -> a
          c -> Map.put(a, "confirm", c)
        end
      end)

    # A proposal may name its own button (PUBLIC-PAGE-PLAN: "Put it on"
    # reads better than the verb's generic "Update details").
    {action, p[:label] || Autogenesis.Manager.label(p.verb)}
  end

  # MANAGER-PLAN §3: a page change. :add rides the card's prompt into the
  # owner's edit session (Preview = the draft's Keep / Undo); :tidy is a
  # deterministic node change the platform applies through manager_shape.
  # HOST AS SENSOR: a row that ASKS rather than proposes. It carries its own
  # options, so the client renders the answers this check offers rather than
  # holding a copy of a vocabulary the server owns.
  defp proposal_action(%{proposal: %{kind: :check} = p}, _facts),
    do: {%{"kind" => "check", "check" => p.check, "options" => p.options}, "Answer"}

  # THE CHAT'S REPORTS: the same shape as a check — answers under the text,
  # carried by the row — but they go to `resolve_report` with the message id,
  # and `member_key` lets the desk open the person on the roster.
  defp proposal_action(%{proposal: %{kind: :report} = p}, _facts),
    do:
      {%{"kind" => "report", "message_id" => p.message_id, "member_key" => p.member_key, "options" => p.options},
       "Decide"}

  # SCREENING: the report's shape again — answers carried by the row — sent to
  # `screen_decide` with the screening id. A photo row also carries its URL so
  # the host can look before deciding (they are the one person who may).
  defp proposal_action(%{proposal: %{kind: :screen} = p}, facts) do
    flag = facts |> Map.get(:screen_flags, []) |> Enum.find(&(&1.id == p.screening_id))

    image =
      case {p.subject, flag} do
        # A clip shows its still; a file has no picture to show.
        {"photo", %{excerpt: url}} when is_binary(url) ->
          cond do
            poster = Autogenesis.Uploads.Stream.poster_for(url) -> poster
            String.ends_with?(String.downcase(url), ".pdf") -> nil
            true -> url
          end

        # A page upload: a video is a Stream uid (its still is public); a
        # picture is held at the proxy, so the host gets a signed pass.
        # (A voice clip has no picture to show.)
        {"upload", %{excerpt: ref}} when is_binary(ref) ->
          cond do
            not String.starts_with?(ref, "prompt-uploads/") ->
              Autogenesis.Uploads.Stream.poster_for("https://videodelivery.net/#{ref}")

            String.starts_with?(Autogenesis.Uploads.serve_content_type(ref), "image/") ->
              Autogenesis.Screening.preview_url(ref)

            true ->
              nil
          end

        _ ->
          nil
      end

    {%{
       "kind" => "screen",
       "screening_id" => p.screening_id,
       "subject" => p.subject,
       "member_key" => p.member_key,
       "options" => p.options,
       "image" => image,
       # BLUR (Sep 27 2026): the blurred copy beside it, when Mimi made one.
       "blurred_image" => flag && flag[:blur]
     }, "Decide"}
  end

  # ASKING TO JOIN: the report's shape again – answers carried by the row –
  # sent to `join_request_answer` with the person's account id.
  defp proposal_action(%{proposal: %{kind: :join_request} = p}, _facts),
    do: {%{"kind" => "join_request", "requester_id" => p.requester_id, "options" => p.options}, "Decide"}

  defp proposal_action(%{proposal: %{kind: :add} = p}, _facts),
    do: {%{"kind" => "add", "card" => p.card, "prompt" => p.prompt}, "Add it"}

  # `asks` names the fact a tidy stands in for (the map's "address"), so Make
  # it yours can ask for that fact before offering the tidy.
  defp proposal_action(%{proposal: %{kind: :tidy} = p}, _facts) do
    action = %{"kind" => "tidy", "nid" => p.nid, "prop" => p.prop, "value" => p.value}
    action = if is_binary(p[:asks]), do: Map.put(action, "asks", p[:asks]), else: action
    {action, if(p.prop == "hidden", do: "Hide it", else: "Do it")}
  end

  # UX-AUDIT-6 M2: the one row that opens the review screen, and each thing on
  # that screen that somebody asked about.
  defp proposal_action(%{proposal: %{kind: :review} = p}, _facts), do: {%{"kind" => "review", "count" => p.count}, "Review"}

  defp proposal_action(%{proposal: %{kind: :item_report} = p}, _facts),
    do:
      {%{
         "kind" => "item_report",
         "target" => p.target,
         "item_kind" => p.item_kind,
         "image" => p.image,
         "member_key" => p.member_key,
         "options" => p.options
       }, "Decide"}

  # A proposal may name the Settings page it is about ("where", "who") and
  # its own button; the app opens that page rather than the whole of Settings.
  defp proposal_action(%{proposal: %{kind: :details} = p}, _facts) do
    action = if is_binary(p[:section]), do: %{"kind" => "details", "section" => p[:section]}, else: %{"kind" => "details"}
    {action, p[:label] || "Details"}
  end
  # ROUND-DAY-PLAN §3: this round's vote, where the host locks the day in.
  defp proposal_action(%{proposal: %{kind: :open_poll}}, facts), do: see_votes(facts)
  # The place vote (Sep 25 2026): landing on the PlaceVote, where the host
  # locks a place in. Its own anchor – a page may carry the day vote too.
  defp proposal_action(%{proposal: %{kind: :open_place_vote}}, facts) do
    case Map.get(facts, :place_vote) do
      %{screen: screen} -> {%{"kind" => "open_poll", "screen" => screen, "anchor" => "place"}, "See votes"}
      _ -> {nil, nil}
    end
  end
  defp proposal_action(%{proposal: %{kind: :review_photos}}, _facts), do: {%{"kind" => "review_photos"}, "Review"}
  # MANUAL-LIFECYCLE-AUDIT F29: the orders not marked paid land on the
  # event's own order list, where Paid is ticked.
  defp proposal_action(%{proposal: %{kind: :open_orders}}, facts) do
    case Map.get(facts, :orders_list) do
      %{screen: screen} = at ->
        action = %{"kind" => "open_orders", "screen" => screen}
        {if(is_binary(at[:nid]) and at[:nid] != "", do: Map.put(action, "nid", at[:nid]), else: action), "See orders"}
      _ -> {nil, nil}
    end
  end
  # The page's own words need the host's hand (`page_day`): Make it yours, on
  # the page – the desk's "draft" door, which opens edit mode.
  defp proposal_action(%{proposal: %{kind: :edit_page} = p}, _facts), do: {%{"kind" => "draft"}, p[:label] || "Fix it"}
  defp proposal_action(_, _), do: {nil, nil}

  @doc """
  ONLY WORTH KNOWING – a concern with nothing for the host to do: its row
  would carry no action (one of their alerts that already told them, Mimi's
  hello, a holiday that day). The desk's "Good to know" section held these
  until the owner ruled it out (Sep 25 2026: "it doesn't seem useful"); they
  are now left off the desk and out of the assistant's brief. Read from the
  same `proposal_action/2` the desk row is built by, so the two cannot differ.
  Delivery is untouched – `Care.sweep/2` still tells the host once.
  """
  def only_to_know?(concern, facts), do: not is_map(elem(proposal_action(concern, facts), 0))

  # ── widgets: what a row SHOWS (DESK-PLAN §1, §2 and §5) ──────────────────
  #
  # THE RULE, from the plan: a row earns a widget when the decision needs data
  # the sentence cannot hold — and the widget is a VIEW over facts the platform
  # already has, plus verbs that already exist.
  #
  # THE SECOND HALF IS THE LOAD-BEARING ONE. A widget must never grow a second
  # write vocabulary, or the closed verb table stops being closed and the
  # two-switch trust model leaks out through the widgets. So every button
  # inside a widget carries an ACTION MAP of exactly the shape
  # `proposal_action/2` builds, and the client runs it through the same switch
  # a row's own button goes through. A widget shows and proposes; the verb acts.
  #
  # THE ROW'S OWN ACT IS ALWAYS THE WIDGET'S LAST BUTTON, and it is literally
  # the row's own `action`/`label` — the client reads the two fields it already
  # has rather than the server sending a second copy. Two doors into one act
  # that worded it differently is the drift the confirm copy was moved
  # server-side to stop; this closes it by construction.
  #
  # THE PAYLOAD IS SHARED, NOT COPIED (§5). Rain, heat and daylight are three
  # rows of one family that all open the forecast, so the views live in ONE map
  # on the desk and a row carries the KEY. The desk is fetched on join and on
  # every RSVP change, and three copies of a seven-day hour band is the kind of
  # thing that is invisible on one event and expensive on a busy one. It is
  # also the seam if this ever wants to be fetched on open instead of shipped:
  # the row says which view it wants, and nothing else changes.
  #
  # WHAT the row was about rides separately, as `view_focus` — the emphasis
  # belongs to the row (the heat row wants the temperature read, the rain row
  # the precipitation) while the data belongs to the event.
  #
  # ONE TABLE rather than a key sprinkled through fifteen row builders: §2's
  # table, in code. The five that earn one are weather/heat/daylight, coverage,
  # transport, chase and asks; the other nine are named in the doc with the
  # reason.
  defp with_views(rows, build, facts) do
    views =
      rows
      |> Enum.map(&view_key/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.flat_map(fn key ->
        case build_view(key, build, facts) do
          %{} = view -> [{key, view}]
          _ -> []
        end
      end)
      |> Map.new()

    {Enum.map(rows, &tag_view(&1, views)), views}
  rescue
    # A widget is a courtesy, exactly like a condition: a desk that cannot draw
    # one still has every row and every action it had before.
    _ -> {rows, %{}}
  end

  defp tag_view(row, views) do
    case view_key(row) do
      key when is_binary(key) ->
        if Map.has_key?(views, key) do
          row
          |> Map.put("view", key)
          |> then(fn r ->
            case view_focus(r) do
              nil -> r
              focus -> Map.put(r, "view_focus", focus)
            end
          end)
        else
          row
        end

      _ ->
        row
    end
  end

  # WHICH widget a row opens. Concerns answer by family; phase rows by id.
  defp view_key(row) do
    id = to_string(Map.get(row, "id") || "")

    case Map.get(row, "family") do
      "weather" ->
        "forecast"

      "coverage" ->
        "coverage"

      "transport" ->
        "rides"

      "chase" ->
        "roster"

      "asks" ->
        "asks"

      _ ->
        cond do
          id == "conditions" -> "forecast"
          id == "chase" -> "roster"
          id == "transport" -> "rides"
          String.starts_with?(id, "asks:") -> "asks"
          String.starts_with?(id, "unclaimed:") -> "coverage"
          true -> nil
        end
    end
  end

  # WHAT the row is about, inside that widget. The forecast is one sheet for
  # four different concerns and the difference is which number the host came to
  # read; the asks sheet opens on the question the row names.
  defp view_focus(row) do
    id = to_string(Map.get(row, "id") || "")

    cond do
      String.starts_with?(id, "weather:") -> "rain"
      String.starts_with?(id, "heat:") -> "heat"
      id == "air:aqi" -> "air"
      # "daylight:<day>" on a several-day event (MULTIDAY-PLAN §2).
      id == "daylight" or String.starts_with?(id, "daylight:") -> "light"
      String.starts_with?(id, "asks:") -> id |> Autogenesis.Watchers.base_id() |> String.replace_prefix("asks:", "")
      true -> nil
    end
  end

  defp build_view("forecast", build, facts), do: forecast_view(build, facts)
  defp build_view("coverage", _build, facts), do: coverage_view(facts)
  defp build_view("rides", _build, facts), do: rides_view(facts)
  defp build_view("roster", _build, facts), do: roster_view(facts)
  defp build_view("asks", _build, facts), do: asks_view(facts)
  defp build_view(_, _, _), do: nil

  # §1 THE FORECAST SHEET. The week, each day with its own hours, and the acts
  # in the order a host decides: move the day, move the time, tell everyone.
  defp forecast_view(build, facts) do
    w = get_in(facts, [:conditions, "weather"]) || %{}
    days = Map.get(w, "days") || []

    if days == [] do
      nil
    else
      start_t = present(Map.get(build, :start_time))
      end_t = present(Map.get(build, :end_time))

      compact(%{
        "kind" => "forecast",
        "title" => "The forecast",
        "subtitle" => w["label"],
        "place" => venue_name(build),
        "date" => w["date"],
        "unit" => w["unit"] || "°F",
        # The venue's offset from UTC, so the band can mark the hour it is
        # THERE. Dropped by `compact/1` when the reader never got one, which
        # is the client's signal to draw no marker at all rather than guess
        # with the device's own clock.
        "utc_offset" => w["utc_offset"],
        # The band is drawn across the whole waking day and SHADED outside the
        # event: the hours either side are how a host decides whether an hour
        # later would do it.
        "window" => %{"start" => start_t, "end" => end_t, "label" => view_window(start_t, end_t)},
        # MULTIDAY-PLAN §2: every day of the span is "current", and moving to
        # another day moves the whole span (`set_when` carries the end).
        "days" => Enum.map(days, &day_choice(&1, build, event_days(facts, w["date"]))),
        # Day-of only, and only when there is a reading: the air row opens this
        # same sheet, and a sheet that answered a question about smoke with a
        # rain forecast was the one place the one-sheet rule showed its seams.
        "air" => air_block(facts),
        "actions" => [
          %{
            "label" => "Move the time",
            "note" => "The start and end live in the event's details",
            "action" => %{"kind" => "details"}
          }
        ]
      })
    end
  end

  # A day in the strip, and — on an event whose shape HAS a day to move — the
  # proposal to move to it.
  #
  # `set_when` is the only bridge from a desk tap to the date, exactly as
  # DatePoll's lock-in is the only one from a page interaction; it is auto:
  # false in the verb table and stays that way, so this proposes and the host
  # taps. A recurring event moves THIS ROUND (`next_date`, the override the
  # cadence already understands) and never the cadence itself. A goal's day is
  # a deadline and a tbd event has none, so neither offers the move and the
  # strip is simply a forecast.
  defp day_choice(day, build, current) do
    date = day["date"]
    here? = date in current
    day = Map.put(day, "current", here?)

    case {Map.get(build, :lifecycle), is_binary(date), here?} do
      {"dated", true, false} ->
        Map.put(day, "action", %{
          "kind" => "act",
          "verb" => "set_when",
          "args" => %{"date" => date},
          "confirm" => %{
            "title" =>
              if(length(current) > 1, do: "Start it on #{view_day(date)} instead?", else: "Move it to #{view_day(date)}?"),
            "body" =>
              "The event moves now. Everyone invited still has the old date until you send the change – Mimi will offer it the moment this lands.",
            "ok" => "Move it"
          }
        })

      {"recurring", true, false} ->
        Map.put(day, "action", %{
          "kind" => "act",
          "verb" => "set_when",
          "args" => %{"next_date" => date},
          "confirm" => %{
            "title" => "Move this round to #{view_day(date)}?",
            "body" => "Just this one. The repeat carries on as it is.",
            "ok" => "Move this one"
          }
        })

      _ ->
        day
    end
  end

  # The ISO days the event occupies, for the strip: the span when the brief
  # has one, else the one day the forecast is for.
  defp event_days(facts, fallback) do
    case Map.get(facts, :span_days) do
      [_ | _] = ds -> Enum.map(ds, &Date.to_iso8601/1)
      _ -> List.wrap(fallback)
    end
  end

  defp air_block(facts) do
    a = get_in(facts, [:conditions, "air"]) || %{}
    aqi = Map.get(a, "aqi")
    uv = Map.get(a, "uv_index")

    if is_number(aqi) or is_number(uv) do
      compact(%{
        "aqi" => if(is_number(aqi), do: round(aqi)),
        "category" => Map.get(a, "category"),
        "uv" => if(is_number(uv), do: round(uv)),
        "uv_level" => Map.get(a, "uv_level")
      })
    end
  end

  # §2 COVERAGE — the bring list with the gap marked. Today the row says
  # "nobody is bringing a vegetarian dish" and opens NOTHING, so the host goes
  # hunting for the list.
  defp coverage_view(facts) do
    items = Map.get(facts, :claims) || []
    unclaimed = Map.get(facts, :unclaimed) || []

    rows =
      cond do
        items != [] ->
          Enum.map(items, &claim_line/1)

        unclaimed != [] ->
          for {list, names} <- unclaimed,
              name <- names,
              do: %{"item" => name, "have" => 0, "needed" => 1, "claimed" => false, "holders" => [], "category" => list}

        true ->
          []
      end

    if rows == [] do
      nil
    else
      {shown, more} = view_cap(rows, 60)
      open = Enum.count(rows, &(&1["claimed"] == false))

      %{
        "kind" => "coverage",
        "title" => "The bring list",
        "summary" =>
          if(open == 0,
            do: "Everything on the list is covered",
            else: "#{open} of #{length(rows)} still open"
          ),
        "rows" => shown,
        "more" => more
      }
    end
  end

  defp claim_line(item) do
    %{
      "item" => Map.get(item, :item) || "",
      "have" => Map.get(item, :have) || 0,
      "needed" => Map.get(item, :needed) || 1,
      "claimed" => Map.get(item, :claimed?) == true,
      "holders" => Map.get(item, :holders) || [],
      "category" => Map.get(item, :category)
    }
  end

  # §2 TRANSPORT — the rides view. `Transport.people/2` shipped with the prop
  # and the desk has only ever said a sentence over it.
  defp rides_view(facts) do
    people = Map.get(facts, :transport_people) || []
    summary = Map.get(facts, :transport) || %{}

    if people == [] do
      nil
    else
      {shown, more} = view_cap(Enum.map(people, &ride_line/1), 60)
      seats = Map.get(summary, :seats, 0)

      %{
        "kind" => "rides",
        "title" => "How everyone is getting there",
        "summary" =>
          "#{Map.get(summary, :driving, 0)} driving · #{Map.get(summary, :need, 0)} need a ride · " <>
            "#{seats} spare seat#{if seats == 1, do: "", else: "s"}",
        # NO ASSIGNMENT, here or anywhere: this hands the host the names and
        # the seats, and the arranging stays between the people. The moduledoc's
        # line about never growing a map, a route or a driver assignment is
        # exactly as true of the widget as of the prop.
        "rows" => shown,
        "more" => more
      }
    end
  end

  defp ride_line(p) do
    mode = to_string(Map.get(p, :mode) || "")

    %{
      "name" => Map.get(p, :name) || "Guest",
      "mode" => mode,
      "label" => Autogenesis.Transport.label(mode),
      "seats" => Map.get(p, :seats) || 0
    }
  end

  # §2 CHASE — the roster filtered to who has not answered. `open_rsvp_list`
  # lands on the page's own block, unfiltered, which is the wrong end of the
  # list: the host is looking for the people who are NOT on it.
  #
  # THE HOST IS IN THIS LIST when they have not answered their own event, and
  # deliberately: the row's count is the roster minus whoever answered, and a
  # list of four under a row that says five reads as a bug.
  defp roster_view(facts) do
    people = Map.get(facts, :outstanding) || []

    if people == [] do
      nil
    else
      counts = Map.get(facts, :counts) || %{}
      {shown, more} = view_cap(Enum.map(people, &%{"name" => Map.get(&1, :name) || "Guest"}), 60)

      %{
        "kind" => "roster",
        "title" => "Still to answer",
        "summary" =>
          "#{Map.get(counts, :headcount, 0)} going · #{Map.get(counts, :maybe, 0)} maybe · " <>
            "#{length(people)} yet to say",
        "rows" => shown,
        "more" => more
      }
    end
  end

  # §2 ASKS — who said what, per question. Already computed and already
  # rendered under the RSVP block; the desk names the worst question and cannot
  # show it. The row's `view_focus` is the question KEY, so the sheet opens on
  # the one the host tapped and leaves the other five folded.
  defp asks_view(facts) do
    questions = Map.get(facts, :asks) || []
    people = Map.get(facts, :asks_people) || []

    if questions == [] or people == [] do
      nil
    else
      %{
        "kind" => "asks",
        "title" => "What everyone said",
        "questions" => Enum.map(questions, &ask_block(&1, people))
      }
    end
  end

  defp ask_block(q, people) do
    key = q["key"]

    answered =
      for p <- people,
          v = get_in(p, ["answers", key]),
          not is_nil(v),
          do: %{"name" => p["name"] || "Guest", "value" => to_string(v)}

    owing = for p <- people, is_nil(get_in(p, ["answers", key])), do: %{"name" => p["name"] || "Guest"}
    {said, said_more} = view_cap(answered, 60)
    {waiting, waiting_more} = view_cap(owing, 60)

    %{
      "key" => key,
      "label" => q["label"],
      "required" => q["required"] == true,
      "answered" => said,
      "answered_more" => said_more,
      "owing" => waiting,
      "owing_more" => waiting_more,
      "of" => length(people)
    }
  end

  # A long list is capped rather than shipped whole: the desk is a payload on
  # every open, and a hundred names is a scroll nobody reads.
  defp view_cap(list, n) when is_list(list) do
    {Enum.take(list, n), max(length(list) - n, 0)}
  end

  # A nil is a key the client has to test for anyway; dropping it keeps the
  # payload honest about what this event actually has.
  defp compact(map) when is_map(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)

  defp venue_name(build) do
    case Map.get(build, :location) do
      %{"name" => n} when is_binary(n) and n != "" -> n
      _ -> nil
    end
  end

  # ONE formatter with `Manager`'s confirm/summary pair — see ShareCopy.
  defp view_day(date) when is_binary(date), do: ShareCopy.day_phrase(date) || date
  defp view_day(_), do: "the day"

  defp view_window(start_t, end_t) do
    case {start_t, end_t} do
      {s, nil} when is_binary(s) -> "From #{view_clock(s)}"
      {nil, _} -> nil
      {s, e} -> "#{view_clock(s)} – #{view_clock(e)}"
    end
  end

  defp view_clock(<<h::binary-size(2), ":", m::binary-size(2), _::binary>>) do
    hh = String.to_integer(h)
    suffix = if hh >= 12, do: "PM", else: "AM"
    h12 = rem(hh, 12)
    h12 = if h12 == 0, do: 12, else: h12
    if m == "00", do: "#{h12} #{suffix}", else: "#{h12}:#{m} #{suffix}"
  end

  defp view_clock(other), do: to_string(other)

  defp present(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp present(_), do: nil

  defp concern_json(c) do
    %{
      "id" => c.id,
      "family" => c.family,
      "severity" => Atom.to_string(c.severity),
      "title" => c.title,
      "detail" => c.detail,
      "kind" => Atom.to_string(c.proposal.kind),
      "verb" => Map.get(c.proposal, :verb),
      "args" => Map.get(c.proposal, :args),
      "card" => Map.get(c.proposal, :card),
      "nid" => Map.get(c.proposal, :nid),
      "prop" => Map.get(c.proposal, :prop),
      "value" => Map.get(c.proposal, :value),
      # Map.get: a proposal addressed to named people (the asks and guests
      # jobs) has keys in its args and no audience word, and a missing key
      # here took the whole desk down with a KeyError.
      "audience" => Map.get(c.proposal, :audience),
      "topic" => Map.get(c.proposal, :topic),
      "draft" => Map.get(c.proposal, :draft),
      "voice" => Atom.to_string(c.proposal.voice)
    }
  end

  @doc """
  Which of a build's concerns its phase actually shows.

  ONE RULE, TWO READERS. The desk applies this and `Care.sweep/2` did not,
  which was survivable only while the digest and the desk happened to see
  the same events. They no longer do: the sweep now reaches undated events,
  where the desk suppresses everything but shape proposals. Without a shared
  rule a host would get a push about a concern the desk refuses to show them,
  which is worse than either behaviour on its own.

  "hello" rides through with "shape" because the whole point of the first
  word is that it lands on an event nothing else has anything to say about.
  """
  def visible_concerns(concerns, build, facts, today \\ Date.utc_today()) do
    concerns
    |> unpaused(Map.get(build, :id))
    |> visible_for_phase(phase(build, facts, roster_size(Map.get(build, :id)), today))
  rescue
    _ -> concerns
  end

  @doc """
  RUNNING-PLAN §1: families the host has put down in "Runs by itself".

  This sits INSIDE the shared rule rather than beside it, so a paused family is
  silent on the desk and in `Care.sweep/2` by construction. The two filters
  diverged once before, and the symptom — the sweeper pushing something the
  desk refuses to show — is worse than either behaviour on its own.
  """
  def unpaused(concerns, build_id) when is_integer(build_id) do
    case Autogenesis.Running.paused_families(build_id) do
      [] -> concerns
      paused -> Enum.reject(concerns, &(&1.family in paused))
    end
  rescue
    _ -> concerns
  end

  def unpaused(concerns, _), do: concerns

  @doc "The same rule, when the caller already knows the phase."
  # ONCE IT HAS HAPPENED THE DESK STOPS PLANNING IT (walk, Journey 14): the
  # day after the dinner it still led with "Where is it? Add the address" – a
  # tidy for a Plans page nobody will open again. The page's tidies are for a
  # night still ahead.
  def visible_for_phase(concerns, phase) when phase in ["after", "cancelled"],
    do: Enum.reject(concerns, &(&1.family == "shape"))

  def visible_for_phase(concerns, phase) do
    # SKELETON §3: "just_created" and "always_on" show shape proposals only —
    # a page nobody has answered yet, or one with nothing to watch, should
    # not be noisy. "deciding" is NOT in that set: it is undated on purpose
    # and its watchers are the whole point. ("driving" was the other one, and
    # went with the `drive` shape — UX-AUDIT-9, Sep 20 2026.)
    if phase in ["just_created", "always_on"],
      # "announce" rides through with them, and for a harder reason than
      # either: a page with no countdown is exactly where a moved date goes
      # unnoticed, and an event whose guests are holding the wrong day is not
      # a quiet event.
      # "yours" rides through for a reason of its own: it is the ONE family the
      # host explicitly asked for, and a phase rule silencing it would be the
      # platform overruling a direct request.
      # "reports" rides through too: somebody flagging a message in the chat
      # needs a host the same day whatever phase the event is in.
      # "join" for the same reason (F90, Journey 68): somebody waiting at a
      # private event's door is waiting before anybody has answered – the
      # first person in is often the first to ask.
      do: Enum.filter(concerns, &(&1.family in ["shape", "hello", "announce", "yours", "reports", "join"])),
      else: concerns
  end

  @doc false
  def phase(build, facts, roster_size, _today) do
    days = Map.get(facts, :days_to_go)
    lifecycle = Map.get(build, :lifecycle)
    archetype = Map.get(facts, :archetype) || Autogenesis.Archetype.for_build(build)

    cond do
      # ANNOUNCE-PLAN §3. A called-off event has exactly one thing left to
      # say, and every countdown, chase and readiness row is now noise about
      # something that is not happening. First in the cond for that reason.
      Autogenesis.Announce.cancelled?(build) -> "cancelled"
      # SERIES-END: a repeat that has run its course is OVER, and `days` is
      # nil for it — which fell through to "always_on", the phase for a page
      # with no countdown to organise. So the desk of a finished run club
      # offered to blast everyone about how quiet it had gone. It belongs in
      # "after" with every other event that has happened, and second in the
      # cond for the same reason "cancelled" is first: it is a fact about the
      # whole event rather than about how far away the next thing is.
      Map.get(facts, :ended) == true -> "after"
      # Walk Oct 10 2026, F22: a one-day event past its end time.
      Map.get(facts, :finished_today) == true -> "after"
      # SKELETON §3. Before this, EVERY undated event fell to "always_on",
      # which emits one activity row and suppresses every watcher — a
      # fundraiser and a date poll had no manager at all. The shape says
      # what the page is FOR when there is no countdown to organise it.
      archetype == "decision" and is_nil(days) -> "deciding"
      # `drive` HAD A CLAUSE HERE ("driving") and the shape is gone
      # (UX-AUDIT-9, owner, Sep 20 2026). It fired WITH OR WITHOUT a deadline
      # and sat above every date clause, so the desk of an open-ended drive
      # was permanently "driving" — which is what made the manager into a
      # perpetual chaser on the one shape with no end: a standing "N haven't
      # answered / Nudge" row and a gone-quiet blast, for ever, on an event
      # that could never finish. A fundraiser now runs the dated arc below,
      # which ends.
      lifecycle in ["dated", "recurring"] and is_nil(days) -> "always_on"
      lifecycle not in ["dated", "recurring"] and is_nil(days) -> "always_on"
      is_nil(days) -> "always_on"
      days < 0 and lifecycle == "recurring" -> "invited"
      # MULTIDAY-PLAN §2: "after" from the day after the LAST day, "day_of" on
      # every day of the span. `days_to_end` is `days` on a one-day event.
      end_days(facts) < 0 -> "after"
      days <= 0 -> "day_of"
      # UX-AUDIT-2 H3: "nobody invited yet" only when nobody IS – a host who
      # just imported 150 people was told this, urgently, because invitees
      # who have not opened the link are not on the roster.
      roster_size <= 1 and Map.get(facts, :counts, %{}) |> Map.get(:responded, 0) == 0 and
          Map.get(facts, :unopened, 0) == 0 ->
        "just_created"
      days <= 7 -> "closing_in"
      true -> "invited"
    end
  end

  defp section_label("cancelled"), do: "Called off"
  defp section_label("just_created"), do: "Get it going"
  defp section_label("invited"), do: "So far"
  defp section_label("closing_in"), do: "Still needs doing"
  defp section_label("day_of"), do: "Today"
  defp section_label("after"), do: "Wrap it up"
  defp section_label("deciding"), do: "Getting it settled"
  defp section_label(_), do: "This week"

  defp subtitle(build, facts, roster_size) do
    title = Map.get(build, :title) || "Your event"
    when_ = Map.get(facts, :when_line)

    tail =
      case Map.get(build, :lifecycle) do
        "recurring" ->
          Autogenesis.ShareCopy.cadence_phrase(Map.get(build, :lifecycle_param)) || "recurring"

        _ ->
          nil
      end

    unopened = Map.get(facts, :unopened, 0)

    [
      title,
      tail,
      when_ && lower_first(when_),
      roster_size > 1 && "#{roster_size} people",
      unopened > 0 && "#{unopened} invited"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp lower_first(<<c::utf8, rest::binary>>) when c in ?A..?Z, do: String.downcase(<<c::utf8>>) <> rest
  defp lower_first(s), do: s

  # ── rows per phase ───────────────────────────────────────────────────────

  # ANNOUNCE-PLAN §3. Two rows and no organising: whether the guests have
  # been told, and the way back. Nothing was destroyed, so the way back is a
  # real button rather than a sentence about starting again.
  defp cancelled_rows(build, facts) do
    reason = Map.get(facts, :cancelled_reason)

    # Only claim what happened (PRODUCT-FLOW "Claims that can be false"): the
    # notice's own result, recorded when it went out. An older call-off with no
    # record says what was sent, not that it arrived.
    told =
      case Autogenesis.Announce.cancel_told(Map.get(build, :id)) do
        true -> "Everyone on it was told, and their calendars have struck it through."
        :sending -> "Telling everyone now."
        false -> "Mimi couldn't tell everyone – let them know yourself."
        nil -> "Everyone on it was sent the news."
      end

    [
      row("cancelled", "calendar-x", "This event is called off",
        [reason, told]
        |> Enum.filter(&is_binary/1)
        |> Enum.join(" · "),
        nil, nil, []),
      row("restore", "undo", "Put it back on",
        "Everything is exactly where you left it – the answers, the chat and the guest list.",
        %{
          "kind" => "restore",
          "confirm" => %{
            "title" => "Put it back on?",
            "body" => "Everyone gets told it's back on, with the date and time as they stand now.",
            "ok" => "Back on"
          }
        },
        "Back on", [])
    ]
  end

  defp just_created_rows(_build, facts, _roster) do
    [
      row("share", "link", "Nobody's been invited yet", "Send the link – guests RSVP without an account",
        %{"kind" => "share"}, "Share", urgent: true),
      details_row(facts)
      # reminders_row RETIRED — the countdown is a row in "Runs by itself" now,
      # with a switch that actually works. See its definition.
      # rounds_row is Coming up's, not a row here (desk's "rounds").
    ]
  end

  defp invited_rows(build, facts, counts, activity, today) do
    stalled = stalled?(activity, today, 3)

    [
      if(Map.get(facts, :not_responded, 0) > 0 and stalled,
        do:
          row("chase", "clock", "#{Map.get(facts, :not_responded)} haven't answered", asking_detail(facts, "No new answers in a few days"),
            %{"kind" => "nudge", "audience" => "not_responded", "count" => Map.get(facts, :not_responded)}, "Nudge", urgent: is_nil(facts[:asking_next]))
      ),
      moved_row(facts),
      unopened_row(facts, stalled),
      headcount_row(build, counts, facts),
      # The split earns its place in the RUN-UP, not only at the close: a room
      # is booked weeks out, which is exactly when the number is worth having.
      cohort_row(facts),
      days_row(facts),
      details_row(facts),
      # The run-up is exactly when an unanswered question is worth chasing —
      # it was only on the last two phases, so an event three weeks out never
      # showed it.
      asks_row(facts),
      asks_set_row(facts)
      # reminders_row RETIRED — see its definition.
    ]
  end

  defp closing_rows(build, facts, counts) do
    [
      # UX-AUDIT-8 H1: FIRST, and urgent by now. A forecast, a headcount and a
      # bring list are all worth nothing at an event nobody can find, so the
      # row that asks for the place outranks every row that assumes it.
      details_row(facts),
      conditions_row(build, facts),
      moved_row(facts),
      chase_row(facts),
      unclaimed_rows(facts),
      stock_row(facts),
      needs_row(facts),
      transport_row(facts),
      cohort_row(facts),
      days_row(facts),
      asks_row(facts),
      asks_set_row(facts),
      capacity_row(build, facts, counts),
      split_row(facts),
      headcount_row(build, counts, facts)
    ]
    |> List.flatten()
  end

  defp day_of_rows(build, facts, counts) do
    [
      # UX-AUDIT-8 H1: above the day's own blast. Sending "see you at 7" to
      # everyone is the wrong first tap on an event that still has no address.
      details_row(facts),
      row("today", "party", today_title(build, facts), headcount_text(counts),
        %{"kind" => "blast", "audience" => "going", "topic" => "day_of"}, "Message", urgent: false),
      check_in_row(build, counts),
      moved_row(facts),
      conditions_row(build, facts),
      unclaimed_rows(facts),
      stock_row(facts),
      needs_row(facts),
      transport_row(facts),
      cohort_row(facts),
      days_row(facts),
      asks_row(facts),
      asks_set_row(facts),
      chase_row(facts)
    ]
    |> List.flatten()
  end

  # MULTIDAY-PLAN §2: on a several-day event the desk says which day it is
  # ("Day 2 of 3 – ends Sunday"), the same line the brief carries.
  defp today_title(build, facts) do
    case {Map.get(facts, :span_day), Map.get(facts, :when_line)} do
      {{_, _}, line} when is_binary(line) -> line
      _ -> on_now(build) || "It's today#{time_suffix(build)}"
    end
  end

  # ON THE DAY THE DOOR LEADS (walk, Journey 35: race morning's desk listed
  # Check people in sixth, under money and asks). What is happening now comes
  # before what could have been settled yesterday.
  defp door_first(rows, "day_of") do
    {door, rest} = Enum.split_with(rows, &(&1["id"] == "check_in"))
    door ++ rest
  end

  defp door_first(rows, _phase), do: rows

  # CHECK-IN, on the day, for a host who turned it on: the door is one tap
  # from the desk, with the count so far. Nothing when it is off – it is an
  # optional tool, never a suggestion on every event.
  defp check_in_row(build, counts) do
    going = Map.get(counts || %{}, :going, 0)

    cond do
      Autogenesis.CheckIns.enabled?(build) -> check_in_open_row(build)
      # A BIG NIGHT GETS THE OFFER (owner, Oct 2 2026; walk Journey 15): on the
      # day, ten or more going and the door off, the desk asks once.
      going >= 10 ->
        row("check_in_offer", "people", "Check people in at the door?",
          "#{going} going – scan their codes or tick names off as they arrive.",
          %{"kind" => "details", "section" => "who"}, "Turn it on", urgent: false)

      true ->
        nil
    end
  rescue
    _ -> nil
  end

  defp check_in_open_row(build) do
    if Autogenesis.CheckIns.enabled?(build) do
      # DAYS-AND-SLOTS-PLAN §A1: today's own door when the host counts it.
      s = Autogenesis.CheckIns.summary(build, nil, nil, Autogenesis.CheckIns.door_day(build))

      detail =
        if s["checked_in"] == 0,
          do: "Scan guests' codes as they arrive, or tick them off the list.",
          else: "#{s["here"]} here · #{s["to_come"]} to come#{walk_ins_bit(s["walk_ins"])}"

      row("check_in", "people", "Check people in", detail, %{"kind" => "check_in"}, "Open", urgent: false, primary: true)
    end
  rescue
    _ -> nil
  end

  defp walk_ins_bit(n) when is_integer(n) and n > 0, do: " · #{n} walk-in#{if n == 1, do: "", else: "s"}"
  defp walk_ins_bit(_), do: ""

  # CARE-PLAN §2/§3: the day itself as a line to know. Anything that needs
  # DOING about it (rain, heat, dark, a holiday) is a watcher's concern and
  # leads the desk; this row is the calm forecast when nothing is wrong.
  defp conditions_row(_build, facts) do
    case Map.get(facts, :condition_lines, []) do
      [first | rest] ->
        if String.starts_with?(first, "Forecast"),
          do: row("conditions", "sun", first, Enum.join(rest, " · "), nil, nil, urgent: false)

      _ ->
        nil
    end
  end

  # CARE-PLAN §1: who needs what — the block shows the names (hosts).
  defp needs_row(facts) do
    case Autogenesis.Needs.summary(Map.get(facts, :needs, %{})) do
      nil ->
        nil

      s ->
        land = Map.get(facts, :rsvp_list)

        row("needs", "heart-handshake", "Needs: #{s}", "Plan the table and the space around them",
          if(land, do: %{"kind" => "open_rsvp_list", "screen" => land.screen}),
          if(land, do: "See who"), urgent: false)
    end
  end


  # ASKS-PLAN §1: per question, who is coming and still hasn't answered it.
  # Attending rows only — chasing an answer out of somebody who said no is
  # the fastest way to teach a host to switch the manager off.
  defp asks_owing(rsvp_rows, ast, names) do
    # The questions put to GUESTS – a host-set one (a race number) is the
    # host's to fill in, never a chase (`asks_to_set` below).
    questions = Autogenesis.Asks.for_guest(Autogenesis.Asks.questions(ast))
    # GOING only: the questions are the Going step's, and a Maybe is asked
    # only their name – so a maybe owes nothing they were never asked (walk,
    # Journey 35: the desk chased a maybe for the waiver question).
    coming = rsvp_rows |> attending_rows() |> Enum.filter(&(Map.get(&1, :status) == "going"))

    for q <- questions,
        owing = Autogenesis.Asks.owing(coming, q),
        owing != [],
        do: %{
          key: q["key"],
          label: q["label"],
          count: length(owing),
          of: length(coming),
          # `names` is already the resolved member_key -> display map assemble/7
          # was handed. Passing it to names_for/2 (which takes a build_id and
          # does its own lookup) quietly produced an empty map — invisible for
          # as long as nothing rendered it.
          names: Enum.map(owing, &Map.get(names || %{}, &1, "Someone")),
          # ASSISTANT-BLUEPRINT §3.2: WHO owes it, so Mimi can ask exactly those
          # people and nobody else (the `asks` job). Hosts only, like the names.
          keys: Enum.map(owing, &to_string/1),
          line: Autogenesis.Asks.line(coming, q)
        }
  rescue
    _ -> []
  end

  # HOST-SET QUESTIONS (owner, Sep 30 2026): per question, how many people
  # coming have no value yet. The host's own to-do, never a chase.
  defp asks_to_set(rsvp_rows, ast) do
    coming = attending_rows(rsvp_rows)

    for q <- Autogenesis.Asks.for_host(Autogenesis.Asks.questions(ast)),
        missing = length(Autogenesis.Asks.owing(coming, q)),
        missing > 0,
        do: %{key: q["key"], label: q["label"], kind: q["kind"], count: missing, of: length(coming)}
  rescue
    _ -> []
  end

  # ONE row for the question with the most people left, like `asks_row`. It
  # opens the RSVP list, where the host fills values in – or, for a number,
  # numbers everyone in order.
  defp asks_set_row(facts) do
    case Map.get(facts, :asks_to_set, []) |> Enum.sort_by(&(-&1.count)) do
      [] ->
        nil

      [%{} = worst | _] ->
        land = Map.get(facts, :rsvp_list)

        row(
          "asks_set:#{worst.key}",
          "people",
          "#{worst.count} of #{worst.of} have no #{String.downcase(worst.label)} yet",
          if(worst.kind == "number", do: "Number everyone in order, or fill them in one by one", else: "Fill them in from the guest list"),
          if(land, do: %{"kind" => "open_rsvp_list", "screen" => land.screen}),
          if(land, do: "Fill in"),
          urgent: false
        )
    end
  end

  # The desk row for the question with the most people still to answer. ONE
  # row however many questions there are: a desk that lists six chases is a
  # desk the host scrolls past.
  defp asks_row(facts) do
    case Map.get(facts, :asks_owing, []) |> Enum.sort_by(&(-&1.count)) do
      [] ->
        nil

      [%{} = worst | rest] ->
        others = if rest == [], do: "", else: " (+#{length(rest)} more unanswered)"

        row(
          # The watcher's `asks` concern has this id (a round on a series), and
          # the desk keeps one of the two.
          Autogenesis.Watchers.round_id("asks:#{worst.key}", facts),
          "help-circle",
          "#{worst.count} of #{worst.of} haven't answered \"#{worst.label}\"#{others}",
          asks_detail(worst),
          %{"kind" => "nudge", "audience" => "going", "topic" => "asks", "items" => [worst.label]},
          "Ask them",
          urgent: false
        )
    end
  end

  # Name them. "9 of 12 haven't answered" is a statistic; "Ana, Bo and 7 more"
  # is the thing the host can actually act on, and the names are already here.
  defp asks_detail(%{names: names} = worst) when is_list(names) and names != [] do
    shown = Enum.take(names, 3)
    rest = length(names) - length(shown)

    who =
      case rest do
        0 -> Enum.join(shown, ", ")
        n -> "#{Enum.join(shown, ", ")} and #{n} more"
      end

    case worst.line do
      nil -> "Waiting on #{who}"
      line -> "Waiting on #{who} · so far: #{line}"
    end
  end

  defp asks_detail(worst), do: worst.line || "Nobody has answered yet"

  # PHASE-PLAN §2: lifts. A line only once somebody has answered, and a
  # proposal only when there is an actual match to post — Mimi never invents
  # a driver assignment, it says who has room and who needs one and lets
  # them sort it between themselves.
  # VIRTUAL-PLAN §M4. THE CATERING COUNT, and the reason the "Both" chip is a
  # feature rather than a label: a host who marked an event hybrid is asking
  # how many are coming to the house, and until this the platform's answer was
  # a headcount that mixed them together.
  #
  # No proposal and no button. Unlike transport there is nothing to post — the
  # split is a fact the host reads and books a room against, not a problem
  # Mimi can help them solve. The one thing worth surfacing is the REMAINDER:
  # people who said yes before the event was hybrid, or who skipped the
  # question, are unplaced heads and the host should know the number is soft.
  defp cohort_row(facts) do
    if Map.get(facts, :cohort_asked) do
      summary = Map.get(facts, :cohort) || %{}

      case Autogenesis.Cohort.line(summary) do
        nil ->
          nil

        line ->
          unsaid = Map.get(summary, :unsaid, 0)

          detail =
            if unsaid > 0 do
              "#{unsaid} said yes without saying which – the room number is a floor"
            else
              "Everyone coming has said which way"
            end

          row("cohort", "users", line, detail, nil, nil, urgent: false)
      end
    end
  end

  # MULTIDAY-PLAN §4 — THE PER-DAY COUNT, the cohort row's twin for "Which
  # days?": a festival host books food per day, so the one headcount is the
  # wrong number the moment people pick. Only when the days differ
  # (`RsvpDays.line/1` is nil when every day holds the same count). No button:
  # a fact the host plans against, like the cohort split.
  #
  # DAYS-AND-SLOTS-PLAN §A2: a day with its own limit is on it too, full or
  # not ("Sat 4: 38 of 40 · Sun 5: full") – the row shows whenever any day
  # has one, because that is the number the host set and watches.
  # DAYS-AND-SLOTS-PLAN §C — SOMETHING SOLD OUT. A fact the host acts on at
  # the table (restock, or say so), so no button: the list is the page's own.
  defp stock_row(facts) do
    case Map.get(facts, :stock) do
      %{sold_out: [_ | _] = out} = s ->
        title =
          case out do
            [one] -> "#{one} sold out"
            many -> "#{length(many)} things sold out"
          end

        row("stock", "cart", title, Autogenesis.Stock.line(%{s | sold_out: []}) || Autogenesis.Stock.sold_line(s) || "Restock it on the event, or let people know.", nil, nil, urgent: false)

      _ ->
        nil
    end
  end

  defp days_row(facts) do
    limits = Map.get(facts, :day_limits) || []

    limits_line =
      case limits do
        [] ->
          nil

        l ->
          Enum.map_join(l, " · ", fn d ->
            if d["full"], do: "#{d["label"]}: full", else: "#{d["label"]}: #{d["headcount"]} of #{d["capacity"]}"
          end)
      end

    case {Map.get(facts, :days_line), limits_line} do
      {line, nil} when is_binary(line) -> row("days", "users", line, "Who's coming which day", nil, nil, urgent: false)
      {line, limit} when is_binary(line) -> row("days", "users", line, limit, nil, nil, urgent: false)
      {_, limit} when is_binary(limit) -> row("days", "users", limit, "Each day's own limit", nil, nil, urgent: false)
      _ -> nil
    end
  end

  defp transport_row(facts) do
    summary = Map.get(facts, :transport) || %{}

    case Autogenesis.Transport.line(summary) do
      nil ->
        nil

      line ->
        people = Map.get(facts, :transport_people, [])
        draft = Autogenesis.Transport.match_text(summary, people)
        short = Map.get(summary, :short, 0)

        {detail, action, label} =
          cond do
            draft ->
              {"Post the match and let them sort it between them",
               %{"kind" => "chat", "topic" => "transport", "draft" => draft, "voice" => "mimi"}, "Post it"}

            short > 0 ->
              {"#{short} still #{if short == 1, do: "has", else: "have"} no way of getting there – ask if anyone can drive",
               %{"kind" => "blast", "audience" => "going", "topic" => "transport"}, "Ask"}

            true ->
              {"Everyone getting there has a way", nil, nil}
          end

        row("transport", "car", line, detail, action, label, urgent: short > 0)
    end
  end

  defp after_rows(_build, facts, counts) do
    [
      ended_row(facts),
      row("thanks", "heart", "That's a wrap", headcount_text(counts) || "Say thanks to everyone who came",
        %{"kind" => "blast", "audience" => "going", "topic" => "thank_you"}, "Thank them", urgent: true),
      split_row(facts),
      if(Map.get(facts, :photos, 0) > 0,
        do: row("photos", "camera", "#{Map.get(facts, :photos)} photos on the wall", "Ask everyone to add theirs",
          %{"kind" => "blast", "audience" => "going", "topic" => "photos"}, "Ask", urgent: false),
        else: row("photos", "camera", "No photos yet", "Ask everyone to add theirs while it's fresh",
          %{"kind" => "blast", "audience" => "going", "topic" => "photos"}, "Ask", urgent: false))
    ]
    |> List.flatten()
  end

  # SERIES-END: a run that finished says how long it ran before it says
  # anything else. The line is the one `Outcome` already computes ("Ran its
  # course – 12 weeks"), so the desk, the rail and the share card cannot
  # describe one ending three different ways. [] rather than nil: after_rows
  # flattens, so an absent row costs nothing.
  defp ended_row(facts) do
    if Map.get(facts, :ended) == true do
      line =
        case Map.get(facts, :outcome) do
          %{line: l} when is_binary(l) and l != "" -> l
          _ -> "It ran its course"
        end

      row("ended", "calendar-check", line,
        "The last one has been and gone – nothing else is scheduled.", nil, nil, urgent: false)
    else
      []
    end
  end

  # SKELETON §3: the group is choosing something and that is the whole page.
  # What matters is whether the choice is converging, not how many days are
  # left — there is no day.
  #
  # UX-AUDIT-5 M3: on a date-to-be-picked event the answer is the VOTE, and a
  # vote writes no RSVP – so these rows read `:voting` (the same count the
  # home screen shows) and nudge `not_voted`. Reading the RSVP here told a
  # host whose group had voted that nobody had, and nudged the voters.
  defp deciding_rows(build, facts, activity, today) do
    counts = Map.get(facts, :counts, %{})
    voting = Map.get(facts, :voting)

    # ROUND-DAY-PLAN §2: the host will announce the date – nobody is voting,
    # so the desk asks the host for it and chases answers, not votes.
    announced? = Map.get(facts, :day_tba) == "date"

    {waiting, chase_title, chase_audience} =
      case voting do
        %{not_voted: n} -> {n, "#{n} haven't picked days", "not_voted"}
        _ when announced? -> (n = Map.get(facts, :not_responded, 0); {n, "#{n} haven't answered", "not_responded"})
        # (the nudge sheet reads its reach off the row: the RSVP counts it
        # otherwise uses carry no vote)
        _ -> (n = Map.get(facts, :not_responded, 0); {n, "#{n} haven't voted", "not_responded"})
      end

    {votes_action, votes_label} = see_votes(facts)

    date_row =
      if announced?,
        do:
          row("date", "calendar", "Date to be announced", "Set it when you know – everyone on it hears the day, and anyone who said yes is asked if it still works.",
            %{"kind" => "details"}, "Set the date", urgent: false),
        else: row("date", "calendar", "The date is still open", decide_detail(facts), votes_action, votes_label, urgent: true)

    [
      date_row,
      waiting > 0 &&
        row("chase", "bell", chase_title, asking_detail(facts, "A nudge usually settles it"), %{"kind" => "nudge", "audience" => chase_audience, "topic" => "chase", "count" => waiting}, "Nudge",
          urgent: waiting > 2 and is_nil(facts[:asking_next])
        ),
      unopened_row(facts, stalled?(activity, today, 5)),
      unclaimed_rows(facts),
      asks_row(facts),
      asks_set_row(facts),
      # With a vote to read, the date row already says how many have picked;
      # this row is then the RSVP's own ("in, whenever it lands").
      Map.get(counts, :responded, 0) > 0 &&
        row(
          "headcount",
          "users",
          if(voting,
            do: "#{Map.get(counts, :responded, 0)} in, whenever it lands",
            else: "#{Map.get(counts, :responded, 0)} have weighed in"
          ),
          nil,
          nil,
          nil,
          urgent: false
        ),
      stalled?(activity, today, 5) &&
        row("activity", "chart", quiet_line(activity), "A message to everyone usually gets it going.", %{"kind" => "blast", "audience" => "everyone", "topic" => "check_in"}, "Message", urgent: false)
    ]
    |> List.flatten()
    |> Enum.filter(&is_map/1)
    |> then(fn rows -> rows ++ [details_row(facts)] end)
  end

  # `driving_rows/4` WAS HERE and went with the `drive` shape (UX-AUDIT-9,
  # owner, Sep 20 2026). It was the desk of an event that could never finish,
  # and it is worth recording what that desk actually was, because it is the
  # argument: a standing "N haven't answered · Nudge", an unopened row, and a
  # gone-quiet "a push usually restarts it · Blast" — outreach rows with no
  # last day to stop on. Every row it drew has a home on a dated event's desk
  # already, bounded by the day.

  defp decide_detail(%{voting: %{voted: v, not_voted: n}}) do
    case v do
      0 -> "Nobody has picked days yet"
      v -> "#{v} of #{v + n} have picked days – lock one in when it settles"
    end
  end

  defp decide_detail(facts) do
    case Map.get(facts, :counts, %{}) |> Map.get(:responded, 0) do
      0 -> "Nobody has voted yet"
      n -> "#{n} in so far – lock one in when it settles"
    end
  end

  defp always_on_rows(build, facts, activity, today) do
    quiet = stalled?(activity, today, 5)
    {votes_action, votes_label} = see_votes(facts)

    [
      # SKELETON §5: a log's number is the only thing it has to say, so say
      # it. Without this the desk of a tracker read "12 entries this month"
      # and nothing else — true, and not what the page is about.
      case Map.get(facts, :pulse) do
        p when is_binary(p) and p != "" -> row("pulse", "target", p, nil, nil, nil, urgent: false)
        _ -> nil
      end,
      # ONLY WHEN IT HAS GONE QUIET (Sep 29 2026). It stood every day, as
      # "Nothing logged yet" / "12 entries this month" – a tracker's words on
      # a bake sale – with a Message button, so it counted as a need on the
      # home, under a footnote promising Mimi "only speaks up here when it
      # goes quiet". Now it is that promise, and nothing else.
      if(quiet,
        do:
          row("activity", "chart", quiet_line(activity), "A message to everyone usually gets it going.",
            %{"kind" => "blast", "audience" => "everyone", "topic" => "check_in"}, "Message", urgent: false)
      ),
      if(Map.get(build, :lifecycle) == "tbd",
        do: row("date", "calendar", "The date is still open", "Lock one in when the votes settle",
          votes_action, votes_label, urgent: true)
      )
    ]
  end

  # ── shared row builders ──────────────────────────────────────────────────

  # UX-AUDIT-5 M2 — "8 STILL COMING · 4 HAVEN'T SAID SINCE THE MOVE". The day
  # moved, and some yeses and maybes were given to the old one. Nobody is
  # dropped (they still count, labelled on the guest list); the row offers the
  # one thing that helps – asking those people, and only them.
  #
  # DEFERS to a notice that hasn't gone out: asking who hasn't re-answered a
  # move nobody has been told about is the wrong way round, and the change
  # notice asks the same question itself once it is sent.
  defp moved_row(facts) do
    case {Map.get(facts, :moved), Map.get(facts, :announce)} do
      {%{unconfirmed: n, still: still} = m, pending} when n > 0 and not is_map(pending) ->
        row(
          "moved",
          "calendar",
          "#{still} still coming · #{n} #{if n == 1, do: "hasn't", else: "haven't"} said since the move",
          if(is_binary(m[:day]),
            do: "They answered before it moved to #{m.day}. Their yes still counts until they say otherwise.",
            else: "They answered before it moved. Their yes still counts until they say otherwise."
          ),
          %{"kind" => "nudge", "audience" => "unconfirmed", "topic" => "moved"},
          "Nudge",
          urgent: true
        )

      _ ->
        nil
    end
  end

  # UX-AUDIT-8 M1: THE ROW CARRIES ITS OWN NUMBER. The desk has always counted
  # this correctly, and then handed the sheet nothing – so `showNudgeSheet`
  # fell back to the RSVP payload's count and a row reading "6 haven't
  # answered" opened a sheet whose button said "Send to 4". One event, two
  # taps, two numbers. `not_voted` already rode its count over on the row for
  # exactly this reason; the chase just never got the same treatment.
  #
  # Both numbers are now the same population anyway (`Rsvps.outstanding_people/2`),
  # so this is the belt to that braces: the sheet prints the number the host
  # tapped, not one it recomputed.
  defp chase_row(facts) do
    n = Map.get(facts, :not_responded, 0)
    act = %{"kind" => "nudge", "audience" => "not_responded", "count" => n}

    # While Mimi's next ask is still to come, the row is information, not a
    # thing to sort.
    urgent = is_nil(facts[:asking_next])

    chase =
      case n do
        0 -> nil
        1 -> row("chase", "clock", "1 person hasn't answered", asking_detail(facts, nil), act, "Nudge", urgent: urgent)
        n -> row("chase", "clock", "#{n} haven't answered", asking_detail(facts, nil), act, "Nudge", urgent: urgent)
      end

    # Close to the day, the invitations nobody opened are the same problem as
    # the answers nobody gave – so they sit beside the chase.
    case {chase, unopened_row(Map.put(facts, :not_responded, 0), true)} do
      {nil, nil} -> nil
      {c, nil} -> c
      {nil, u} -> u
      {c, u} -> [c, u]
    end
  end

  # UX-AUDIT-2 H3 — "130 HAVEN'T OPENED THE INVITE". The invitees the roster
  # cannot see (`Autogenesis.Unopened`), with the one thing that helps: the
  # same invitation again. Urgent when nobody has answered at all, or when the
  # answers have stalled – otherwise a quiet line the host can act on.
  # OFF THE DESK (owner, Sep 19 2026): "Mimi is not a CRM." A second copy of
  # an invitation, on the host's tap, as many times as they like, is the
  # platform handing a host a way to spam people who have simply not replied —
  # and it is every host's sending reputation that pays for it. If somebody has
  # not answered, Mimi's own follow-ups do the asking, once and in the host's
  # words, and beyond that it is for the host to reach out the way they would
  # have anyway.
  #
  # The people themselves did not disappear: they are counted and named on the
  # chase row above ("N haven't answered"), which is the one row and the one
  # population. What is gone is the RESEND. Hidden rather than deleted, the
  # house rule for a surface that may come back in another shape; the handler
  # (`resend_invites`) and `Autogenesis.Unopened` stay where they are, and the
  # BOUNCED row is untouched — a broken address is a different thing from
  # somebody ignoring you, and the host can fix it.
  defp unopened_row(_facts, _stalled), do: nil

  # ONE row per list, never one per item.
  # The schedule line — only for a day that HAS items (the brief is about
  # what needs doing; a schedule three days out is context, and lives in
  # the assistant's detail block instead). Keyed on the calendar day, not
  # days_to_go, so day three of a trip still reads its own day.
  # SKELETON §6: where the event stands against what done looks like.
  #
  # Only when there is a TARGET to be short of. "£320 of £500" and "12 of 20
  # coming" are worth a push line; "0 of 3 ready" is not — it is a status,
  # not a thing to do, and it displaced three concrete facts when it led.
  # Readiness expresses itself through the desk headline instead, which is
  # where a host looks for "how is this going" rather than "what needs me".
  defp outcome_line(facts) do
    case Map.get(facts, :outcome) do
      %{kind: k, line: line, of: of} when k in ["headcount", "amount"] and is_binary(line) and not is_nil(of) -> line
      _ -> nil
    end
  end

  # SKELETON §4: "Vote: Piranesi leads 5–3", one line per vote the page
  # declares (COMPONENT-CONTRACT-PLAN §3b: an event carries several – the
  # place vote reads "Place vote: …"). [] on a page with no declared poll, and
  # a vote nobody has voted in yet says nothing.
  defp poll_lines(facts), do: facts |> Map.get(:polls, []) |> Autogenesis.Poll.lines()

  # The place vote's standings, plus who hasn't voted on it and when Mimi
  # asks them next (owner, Sep 25 2026: the place vote asks like the date
  # vote, so its desk row says so as the date vote's does). nil while the
  # place is not the group's to pick.
  defp place_vote_facts(build, today) do
    with true <- Autogenesis.PlaceVote.open?(build),
         %{voters: voters} = st <- Autogenesis.PlaceVote.standings(build) do
      st
      |> Map.put(:not_voted, length(Rsvps.not_voted_keys(build.id, voters)))
      |> Map.put(:asking_next, next_place_ask(build, today))
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp next_place_ask(build, today) do
    row = Autogenesis.AutoChase.get(build.id) || %{}

    with true <- Autogenesis.AutoChase.on?(build.id),
         %{} = inputs <- Autogenesis.AskSchedule.place_inputs(build, today, row) do
      inputs
      |> Autogenesis.AskSchedule.plan(Autogenesis.AutoChase.effective_row(build, row, :place))
      |> Enum.map(& &1.date)
      |> Enum.filter(&(Date.compare(&1, today) != :lt))
      |> Enum.min_by(&Date.to_gregorian_days/1, fn -> nil end)
    else
      _ -> nil
    end
  end

  # THE PLACE VOTE (Sep 25 2026): how the platform's own place vote stands,
  # for the assistant – "what's winning?" and "who hasn't voted?".
  defp place_vote_detail(facts) do
    case Map.get(facts, :place_vote) do
      %{options: []} ->
        "Place vote: open, nowhere put up yet"

      %{options: options, voted: voted} = pv ->
        top = options |> Enum.take(3) |> Enum.map_join(", ", &"#{&1.place} #{&1.votes}")
        waiting = if is_integer(pv[:not_voted]) and pv.not_voted > 0, do: ", #{pv.not_voted} still to vote", else: ""
        "Place vote: open – #{top} (#{voted} voted#{waiting}); the host locks one in on the vote"

      _ ->
        nil
    end
  end

  defp poll_detail(facts) do
    for %{options: [_ | _] = options, total: total} = st <- Map.get(facts, :polls, []), total > 0 do
      top = options |> Enum.take(3) |> Enum.map_join(", ", &"#{&1.label} #{&1.count}")
      name = if Map.get(st, :settles) == :place, do: "Place vote", else: "Vote"
      "#{name}: #{top} (#{total} cast)"
    end
  end

  defp agenda_line(facts) do
    case {Map.get(facts, :agenda, []), Map.get(facts, :today)} do
      {[_ | _] = items, %Date{} = today} -> Autogenesis.Agenda.today_line(items, today)
      _ -> nil
    end
  end

  defp agenda_detail(facts) do
    case Map.get(facts, :agenda, []) do
      [] -> nil
      items -> "Schedule (#{length(items)}): " <> Enum.join(Autogenesis.Agenda.text_lines(items, 12), "; ")
    end
  end

  defp unclaimed_rows(facts) do
    for {list, items} <- Map.get(facts, :unclaimed, []) do
      n = length(items)
      title = if n == 1, do: "#{hd(items)} is unclaimed", else: "#{n} #{list} still open"
      detail = if n == 1, do: "Everything else on the list is covered", else: Enum.take(items, 4) |> Enum.join(", ")

      row("unclaimed:" <> list, "hand", title, detail,
        %{"kind" => "nudge", "audience" => "everyone", "topic" => "unclaimed", "items" => Enum.take(items, 6), "list" => list},
        "Ask the group", urgent: true)
    end
  end

  defp capacity_row(build, facts, counts) do
    cap = Map.get(build, :capacity)
    left = Map.get(facts, :spots_left)
    waiting = Map.get(facts, :waiting, 0)
    land = Map.get(facts, :rsvp_list)

    cond do
      not (is_integer(cap) and cap > 0) -> nil
      # A seat freed up and people are waiting: the one row that matters.
      is_integer(left) and left > 0 and waiting > 0 ->
        row("capacity", "users", "#{waiting} waiting · #{left} spot#{plural(left)} open",
          "Let the next in line in from the RSVP block",
          if(land, do: %{"kind" => "open_rsvp_list", "screen" => land.screen}),
          if(land, do: "Let them in"), urgent: true)
      left == 0 and waiting > 0 and Map.get(build, :rsvp_closed) != true ->
        row("capacity", "users", "Full – #{counts.headcount} going · #{waiting} waiting",
          "They'll be offered the next seat that opens", %{"kind" => "close_rsvp"}, "Close RSVPs", urgent: false)
      left == 0 and Map.get(build, :rsvp_closed) != true ->
        row("capacity", "users", "Full – #{counts.headcount} going", "Close RSVPs so nobody's left hanging",
          %{"kind" => "close_rsvp"}, "Close RSVPs", urgent: true)
      left <= max(2, div(cap, 5)) ->
        row("capacity", "users", "#{counts.headcount} going · #{left} spots left", "Capacity #{cap}",
          %{"kind" => "close_rsvp"}, "Close RSVPs", urgent: false)
      true -> nil
    end
  end

  defp split_row(facts) do
    case Map.get(facts, :unsettled, 0) do
      0 -> nil
      n -> row("split", "coins", "#{n} transfer#{plural(n)} still to settle", "Nudge the people who owe",
        %{"kind" => "blast", "audience" => "going", "topic" => "settle_up"}, "Settle up", urgent: true)
    end
  end

  # UX-AUDIT-8 M3 – THE HOST AND THEIR PARTY ARE IN NONE OF THE NUMBERS.
  #
  # A host books a table for 12, sets Spots to 12, twelve guests say Going,
  # the page says "0 spots left" and fourteen people turn up – because the
  # host is bringing their partner. Or they cater for the headcount Mimi
  # reports and are two plates short.
  #
  # Every number the platform derives about SIZE comes from RSVP rows
  # (`Rsvps.counts/1` folds rows and has no host term), and the host has no
  # row unless they think to make one. Nothing on the page, the desk or the
  # settings sheet asked them, so "Spots" meant seats-in-the-room to one host
  # and seats-for-guests to the next and the platform never stated its own
  # reading. The cost lands on the two decisions the number exists for – what
  # to book and what to buy – and it lands late, because the discrepancy is
  # invisible until people are standing in the room.
  #
  # A SILENCE, NOT A WALL: the host could always answer
  # (`canAnswer = open || isHost || lateAnswers`), which is the harder half to
  # notice. So this asks, once, on the surface where they are already reading
  # the number – and `event_details_sheet.dart` says the same thing under the
  # field, for the host who never opens the desk.
  #
  # Per VIEWER, never per `hosts_unanswered`: a co-host who answered must not
  # be asked because the owner has not. It lands on the RSVP block through the
  # action that already exists, so there is no new verb and no new client path.
  # A HOST IS NOT A GUEST WHO OWES AN ANSWER (owner, Oct 2 2026; walk Journey
  # 15): "Are you coming?" sat in Needs you on a restaurant's opening night,
  # asking its owner to take one of the three seats. Kept, unplaced: the
  # headcount row beside the number already says "not counting you", and its
  # See who lands on the list where a host who wants a seat answers.
  @doc false
  def host_rsvp_row(build, counts, facts) do
    asked? =
      Map.get(facts, :viewer_answered) == false and
        Map.get(counts, :going, 0) > 0 and
        Map.get(facts, :rsvp_open) == true and
        Autogenesis.Archetype.gathers?(build) and
        Map.get(build, :retro) != true and
        not Autogenesis.Announce.cancelled?(build)

    if asked? do
      detail =
        case Map.get(facts, :capacity) do
          cap when is_integer(cap) and cap > 0 ->
            "You're not in the #{Map.get(counts, :headcount, 0)} going, or in the spots left. Answer and both count you."

          _ ->
            "You're not in the #{Map.get(counts, :headcount, 0)} going. Answer and you're counted in the headcount."
        end

      case Map.get(facts, :rsvp_list) do
        %{screen: screen} ->
          row("host_rsvp", "user-check", "Are you coming?", detail,
            %{"kind" => "open_rsvp_list", "screen" => screen}, "Answer", urgent: false)

        _ ->
          row("host_rsvp", "user-check", "Are you coming?", detail, nil, nil, urgent: false)
      end
    end
  end

  defp headcount_row(_build, counts, facts) do
    # UX-AUDIT-8 M3: AND THE NUMBER SAYS WHAT IT COUNTS. A host handing "12
    # going" to a caterer is handing over a number that does not include them
    # until they have answered, and nothing said so.
    detail =
      [
        if(Map.get(facts, :capacity), do: "Capacity #{facts.capacity}"),
        if(Map.get(facts, :viewer_answered) == false, do: "not counting you – answer on the list to count yourself")
      ]
      |> Enum.reject(&is_nil/1)
      |> case do
        [] -> nil
        parts -> Enum.join(parts, " · ")
      end

    case {headcount_text(counts), Map.get(facts, :rsvp_list)} do
      {nil, _} ->
        nil

      # The page shows the list itself (the Rsvp block): "See who" LANDS on
      # it — its screen, then a scroll to the block — never a second list.
      {text, %{screen: screen}} ->
        row("headcount", "users", text, detail, %{"kind" => "open_rsvp_list", "screen" => screen}, "See who", urgent: false)

      # No listing Rsvp on the page: the count is a plain line.
      {text, _} ->
        row("headcount", "users", text, detail, nil, nil, urgent: false)
    end
  end

  # The screen id holding the first Rsvp node that lists people
  # (`show_list` defaults true), or %{screen: nil} for a single-root "ui";
  # nil when the page has none.
  defp rsvp_list_location(ast) when is_map(ast) do
    lists? = fn node -> is_map(node) and node["type"] == "Rsvp" and node["show_list"] != false end

    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Enum.find_value(screens, fn {id, tree} ->
          if Enum.any?(walk(tree), lists?), do: %{screen: id}
        end)

      _ ->
        if Enum.any?(walk(ast["ui"]), lists?), do: %{screen: nil}
    end
  end

  defp rsvp_list_location(_), do: nil

  # The screen holding the page's first DatePoll or AvailabilityGrid, on
  # rsvp_list_location's shape. CLEANUP-PLAN §9 live bug: "See votes" closed
  # the desk and landed nowhere, because the row carried no screen and the app
  # had no anchor to scroll to.
  defp group_pick_location(ast) when is_map(ast) do
    votes? = fn node -> is_map(node) and node["type"] in ["DatePoll", "AvailabilityGrid"] end

    case Map.get(ast, "screens") do
      screens when is_map(screens) and map_size(screens) > 0 ->
        Enum.find_value(screens, fn {id, tree} ->
          if Enum.any?(walk(tree), votes?), do: %{screen: id}
        end)

      _ ->
        if Enum.any?(walk(ast["ui"]), votes?), do: %{screen: nil}
    end
  end

  defp group_pick_location(_), do: nil

  # The screen holding the list of a shop's orders that carry a "paid" field –
  # the host's own board, where Paid is ticked (`Orders.specs/1` names the
  # list; a buyer's "Your orders" reads a derived key, never the list itself).
  # nil when the page has no such list, so the row stays a plain line.
  # The list's own nid rides along (MANUAL-LIFECYCLE-AUDIT F32): on a Manage
  # screen the ledger sits in a tab, and the screen alone opened on Listings.
  defp orders_list_location(ast) when is_map(ast) do
    sources =
      for %{paid: paid, orders: orders} <- Autogenesis.Orders.specs(ast), is_binary(paid), do: "$state." <> orders

    lists? = fn node -> is_map(node) and node["data_source"] in sources end

    cond do
      sources == [] ->
        nil

      is_map(ast["screens"]) and map_size(ast["screens"]) > 0 ->
        ast["screens"]
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.find_value(fn {id, tree} ->
          case Enum.find(walk(tree), lists?) do
            nil -> nil
            node -> %{screen: id, nid: node["nid"]}
          end
        end)

      (node = Enum.find(walk(ast["ui"]), lists?)) != nil ->
        %{screen: nil, nid: node["nid"]}

      true ->
        nil
    end
  end

  defp orders_list_location(_), do: nil

  # "See votes", landing on the vote when the page has one; a plain line when
  # it has nowhere to land (a desk button that closes the desk and goes nowhere
  # is the bug this replaces).
  defp see_votes(facts) do
    case Map.get(facts, :group_pick) do
      %{screen: screen} -> {%{"kind" => "open_poll", "screen" => screen}, "See votes"}
      _ -> {nil, nil}
    end
  end

  defp headcount_text(%{going: 0, maybe: 0}), do: nil
  defp headcount_text(%{headcount: h, maybe: m}), do: "#{h} going" <> if(m > 0, do: " · #{m} maybe", else: "")
  defp headcount_text(_), do: nil

  # A CONCERN THAT CAN NEVER BE RESOLVED IS WORSE THAN NO CONCERN — it teaches
  # the host to ignore the desk, which is the manager's whole surface. A pledge
  # drive has a target and no venue; a log has neither; a decision may be
  # deciding the place, which is what the poll pointer's "settles" exists for.
  # Ten shipped templates once carried "No place yet" permanently.
  #
  # THAT REASONING NOW LIVES IN `Autogenesis.SetupFacts.wanted/1`, with the
  # gates it is about (`Archetype.gathers?/1`, the `Channel` pair) — kept here
  # only because it is why the table has the shape it has.
  #
  # CREATE-PLAN §6 — WHAT THIS EVENT IS STILL MISSING, asked once.
  #
  # This row used to build its own list, and the reasoning it carried is now in
  # `Autogenesis.SetupFacts` with the rest: a virtual event is never asked for
  # a street, an event on a link is asked for the LINK instead, and a drive or
  # a log is asked for neither, because a concern that can never be resolved
  # trains hosts to ignore the desk.
  #
  # IT MOVED BECAUSE THE CONFIRM ASKS THE SAME QUESTION. The wait screen now
  # shows the host what the platform read out of their sentence and lets them
  # fill the gaps while the page builds; whatever is still blank when they
  # leave is this row. Two copies of "does this event want a place" would let
  # the two surfaces disagree about the same event within a minute of each
  # other.
  #
  # AND IT GAINED THE DAY. The old list only ever asked for a TIME, and only
  # once a day already existed — which was right when the create sheet made
  # the time shape its second question and could not be got past. A sentence
  # with no date in it now lands with no lifecycle at all, and the one row on
  # the desk whose job is to ask for what is missing was structurally unable
  # to ask for it.
  # UX-AUDIT-8 H1 - THE ONE FACT AN EVENT CANNOT HAPPEN WITHOUT, said loudest
  # when it is nearly too late. This row was wired into the four early phases
  # and neither of the two late ones, so an event with no address was flagged
  # from the day it was made and then went QUIET at exactly the moment the
  # cost of not knowing turns from a thing to do into thirty people with
  # nowhere to go. The disappearance was worse than never having said it: a
  # host who had read "No place yet" for three weeks and then stopped seeing
  # it had been given a reason to believe it was handled - and Mimi's own
  # introduction promises the opposite in as many words ("I'll flag what's
  # missing as it gets closer", `Watchers.hello_detail/3`).
  #
  # `SetupFacts.missing/1` already returns only the facts that are NOT
  # optional - cost, capacity and audience never reach here - so everything
  # it names is something the event needs, and the only question left is how
  # loudly to say it. Inside the last week it is urgent, which is also what
  # makes it eligible to be the desk's primary row; `Watchers.setup/3` beside
  # it is what carries the same fact to a host who has not opened the app.
  defp details_row(facts) do
    case Map.get(facts, :setup_missing) || [] do
      [] ->
        nil

      keys ->
        what = keys |> Enum.map(&missing_noun/1) |> join_nouns()
        days = Map.get(facts, :days_to_go)
        close? = is_integer(days) and days >= 0 and days <= 7

        {title, detail} =
          if close? do
            {"Still no #{what}", late_details_detail(days)}
          else
            {"No #{what} yet", "Guests will ask. Goes on the invite and the calendar file."}
          end

        row("details", "pin", title, detail, %{"kind" => "details"}, "Add", urgent: close?)
    end
  end

  # Inside the window the detail names the clock rather than the etiquette:
  # "guests will ask" is true three weeks out and beside the point the night
  # before. The second sentence is the mechanism - the countdown really is
  # already going out, and `place_suffix/3` really does append nothing.
  defp late_details_detail(days) do
    lead =
      case days do
        0 -> "It's today."
        1 -> "It's tomorrow."
        n -> "#{n} days to go."
      end

    "#{lead} The countdown is already going out, and it goes out without this."
  end

  defp missing_noun("when"), do: "day"
  defp missing_noun("time"), do: "time"
  defp missing_noun("place"), do: "place"
  defp missing_noun("link"), do: "link"
  defp missing_noun(other), do: other

  defp join_nouns([one]), do: one
  defp join_nouns([a, b]), do: "#{a} or #{b}"
  defp join_nouns(list) do
    {rest, [last]} = Enum.split(list, -1)
    "#{Enum.join(rest, ", ")} or #{last}"
  end

  # ROUNDS-PLAN §2: a series that declares per-round state says what the
  # platform will do with it — and hands the host the switch.
  defp rounds_row(build, facts) do
    if Map.get(build, :lifecycle) == "recurring" and Map.get(facts, :epochs) do
      round = Map.get(facts, :round, 1)
      noun = Autogenesis.Occurrence.round_label(build, Map.get(facts, :round_label))

      # It named the page's rollover action by its id ("first it will advance
      # book", Sep 29 2026) – an identifier read out as a sentence. What the
      # host needs is what happens to the round, in the event's own word.
      detail =
        case Map.get(build, :round_reset) do
          "manual" -> "Resets only when you start the next #{String.downcase(noun)}"
          _ -> "Archives and resets itself the morning after each #{String.downcase(noun)}"
        end

      row("rounds", "restart", "#{noun} #{round}", detail, %{"kind" => "details"}, "Change", urgent: false)
      # Coming up's group title for it, in the event's own word ("Meetings").
      |> Map.put("group", noun <> "s")
    end
  end

  defp footnote("just_created", _build, facts, _roster) do
    case Map.get(facts, :unclaimed, []) do
      [] -> nil
      lists ->
        n = lists |> Enum.map(fn {_l, items} -> length(items) end) |> Enum.sum()
        days = Map.get(facts, :days_to_go)
        "#{n} on the bring list, none claimed yet – that's normal#{if(days, do: " #{days} days out", else: "")}. Mimi will flag what's still open once people start answering."
    end
  end

  defp footnote("invited", _build, facts, _roster) do
    case {Map.get(facts, :last_blast), Map.get(facts, :reminders, [])} do
      {%{ago: ago}, _} -> "Last blast #{ago}"
      _ -> nil
    end
  end

  defp footnote("always_on", _build, _facts, _roster),
    do: "No date, no guest list to chase. Mimi only speaks up here when it goes quiet or you ask."

  defp footnote("deciding", _build, _facts, _roster),
    do: "No date yet, so no countdown. Mimi watches the votes and says when it has settled."

  defp footnote("driving", _build, _facts, _roster),
    do: "Measured against the target, not a date. Mimi speaks up when it stalls or the push lands."

  defp footnote(_, _build, facts, _roster) do
    case Map.get(facts, :last_blast) do
      %{ago: ago} -> "Last blast #{ago}"
      _ -> nil
    end
  end

  # SKELETON §3: a decision has people who have not answered yet, and chasing
  # them is the single most useful thing a host can do on one — the absence of
  # a date was never the reason not to. (`drive` was the other shape here and
  # is gone: UX-AUDIT-9, Sep 20 2026. A decision keeps the exemption because
  # it RESOLVES — lock-in gives it a date, and then the dated rule takes over.
  # That was exactly what a drive had no way of doing.)
  defp chaseable?(build, facts) do
    (Map.get(build, :lifecycle) in ["dated", "recurring"] and not is_nil(Map.get(facts, :days_to_go))) or
      (Map.get(facts, :archetype) == "decision" and Map.get(facts, :not_responded, 0) > 0)
  end

  # Guest privacy "approval": answers waiting on a host lead every phase —
  # someone is literally waiting for a reply.
  defp approvals_row(facts) do
    # UX-AUDIT-5 L4: somebody already let in asking to bring more waits on
    # the same sheet, so it rides the same row.
    more = Map.get(facts, :asks_more, 0)
    more_line = if more == 1, do: "1 person wants to bring more", else: "#{more} people want to bring more"

    chip_in = Map.get(facts, :chip_in_waiting, 0)

    case Map.get(facts, :pending, 0) do
      0 when more > 0 -> row("approvals", "user-check", more_line, "Waiting for your approval", %{"kind" => "approvals"}, "Review", urgent: true)
      0 -> nil
      # SETTINGS-PLAN §5: everyone waiting is waiting on their own chip-in –
      # say what to look for, and that "it arrived" is the one tap.
      n when n == chip_in and more == 0 ->
        what = if price = Map.get(facts, :price), do: "#{price} chip-in", else: "chip-in"

        row(
          "approvals",
          "coins",
          if(n == 1, do: "1 person is waiting on their #{what}", else: "#{n} people are waiting on their #{what}"),
          "Check your Venmo, Cash App or PayPal and let them in once it arrives",
          %{"kind" => "approvals"},
          "Review",
          urgent: true
        )

      1 -> row("approvals", "user-check", "1 person wants in", approvals_detail(more, more_line), %{"kind" => "approvals"}, "Review", urgent: true)
      n -> row("approvals", "user-check", "#{n} people want in", approvals_detail(more, more_line), %{"kind" => "approvals"}, "Review", urgent: true)
    end
  end

  # UX-AUDIT-6 M3 – MONEY TO GIVE BACK, one row per person (newest first),
  # each with the host's "Paid back" tick. Every phase, the called-off desk
  # included – that is when it matters most. More than five folds into one
  # line that says how many, so twelve transfers do not bury the desk.
  @owed_shown 5

  defp owed_rows(facts) do
    owed = Map.get(facts, :owed_back, []) || []
    price = Map.get(facts, :price)
    detail = if price, do: "#{price} to pay back – tick it once it's done", else: "Tick it once you've paid them back"

    rows =
      for p <- Enum.take(owed, @owed_shown) do
        row("paid_back:" <> p["key"], "coins", owed_title(p),
          if(p["why"] == "no_room", do: detail <> " – or raise the spots in Who to let them in", else: detail),
          %{"kind" => "paid_back", "member_key" => p["key"], "name" => p["name"]}, "Paid back", urgent: true)
      end

    case length(owed) - @owed_shown do
      more when more > 0 ->
        rows ++
          [
            row("paid_back:more", "coins", "#{more} more who paid are owed it back",
              "They're marked \"to pay back\" in the downloaded guest list", %{"kind" => "guest_list"}, "Download", [])
          ]

      _ ->
        rows
    end
  rescue
    _ -> []
  end

  defp owed_title(%{"name" => name, "why" => why}) do
    case why do
      "called_off" -> "#{name} paid – it's called off"
      "removed" -> "#{name} paid – you took them off"
      "declined" -> "#{name} paid – you turned them down"
      # WALK-LOG Journey 32: raising the spots lets them in instead.
      "no_room" -> "#{name} paid – the event filled first"
      "left" -> "#{name} paid and left the event"
      _ -> "#{name} paid and can't come"
    end
  end

  defp approvals_detail(0, _line), do: "Waiting for your approval"
  defp approvals_detail(_more, line), do: "Waiting for your approval · #{line}"

  # "N PEOPLE CAME BY THE LINK – KEEP THEM?" (Sep 17 2026), for whoever made
  # the event invite-only through a door that could not ask — or closed the
  # sheet that did. They are shut out until a host decides, which is somebody
  # waiting on a reply, so it sits beside the approvals and is urgent like
  # them. It opens the same sheet every door opens, and it goes away the moment
  # nobody is left to decide about (or the link opens again).
  defp link_review_row(facts) do
    case Map.get(facts, :link_participants, 0) do
      n when is_integer(n) and n > 0 ->
        title = if n == 1, do: "1 person came by the link – keep them?", else: "#{n} people came by the link – keep them?"

        row("link_review", "user-check", title, "It's invite-only now, so they can't get back in until you keep them",
          %{"kind" => "link_review", "count" => n}, "Review", urgent: true)

      _ ->
        nil
    end
  end

  # AI-DOOR-PLAN — "YOUR EDITS AREN'T LIVE YET". The floating "unpublished
  # changes" bar over the page is gone (owner, Sep 22 2026: "its not a snackbar
  # its literally a request for input"); this row is where the same request
  # lives. It FIRST, because it is the one row about the page guests are
  # reading – every other row assumes that page is the one the host sees. One
  # tap, Look, opens the edits where Save and Discard already are. When ideas
  # the host accepted are among them it names them, because "waiting in your
  # edits" is the whole reason those did not appear for guests.
  defp unpublished_row(facts) do
    case Map.get(facts, :unpublished) do
      %{waiting: waiting} = u ->
        since = if is_binary(u[:since]), do: "From #{relative_since(u[:since])} – ", else: ""

        # The desk counts "From 4 minutes ago" itself, off `since`, so it keeps
        # time while the desk stays open (WALK-LOG journey 7); `after_since` is
        # the rest of the line. The digest and anything else read `detail`.
        action = fn rest ->
          if is_binary(u[:since]),
            do: %{"kind" => "draft", "since" => u[:since], "after_since" => rest},
            else: %{"kind" => "draft"}
        end

        # WALK-LOG journey 6: "A day-of schedule is waiting in your edits"
        # the day after. Once the event is over the edit is no longer urgent,
        # and the row says what is true – it never went live – rather than
        # going, because the host's own page still shows it until it is
        # saved or thrown away.
        # EVERYTHING WAITING IS NAMED (UX-AUDIT-11 H1): an idea Mimi added, a
        # new cover style, a saved look, new artwork – every change made
        # outside edit mode records its label here, so the host knows what a
        # Save would publish and what Discard would throw away.
        names = named(waiting)

        if Autogenesis.Watchers.over?(facts) do
          title =
            case waiting do
              [] -> "Your edits never went live"
              _ -> "#{names} never went live"
            end

          rest = "the event is over. Look, then save or throw them away."
          row("unpublished", "edit", title, since <> rest, action.(rest), "Look", urgent: false)
        else
          title =
            case waiting do
              [_] -> "#{names} is waiting in your edits"
              [_ | _] -> "#{names} are waiting in your edits"
              [] -> "Your edits aren't live yet"
            end

          rest = "guests still see the event as it was. Look, then save or discard."
          row("unpublished", "edit", title, since <> rest, action.(rest), "Look", urgent: true)
        end

      _ ->
        nil
    end
  end

  # "A day-of schedule", "A day-of schedule and new artwork", "A day-of
  # schedule, new artwork and 2 more" – the first keeps its capital, the rest
  # read mid-sentence.
  @doc false
  def named(labels) when is_list(labels) do
    case Enum.map(labels, &to_string/1) do
      [] -> ""
      [one] -> one
      [a, b] -> a <> " and " <> lower_first(b)
      [a, b | rest] -> a <> ", " <> lower_first(b) <> " and #{length(rest)} more"
    end
  end


  # WALK (Sep 23 2026) — THE EVENT'S WORDS STILL NAME THE OLD DAY. Taco Night
  # moved to Wednesday and its pitch still said "Saturday October 10", above
  # the new date. The save offered the rewrite; this is where it waits if the
  # host closed that without deciding. The lines ride the row, so the host
  # sees exactly what changes before the one tap.
  defp words_row(facts) do
    case Map.get(facts, :stale_words) do
      [%{"was" => was} | _] = lines ->
        quote_ = was |> String.slice(0, 60) |> then(&if(String.length(was) > 60, do: &1 <> "…", else: &1))

        row(
          "words",
          "edit",
          "Your event's words still name the old #{if length(lines) == 1, do: "details", else: "details in #{length(lines)} places"}",
          "“#{quote_}” – guests read it beside the new ones.",
          %{"kind" => "words", "lines" => lines},
          "Look",
          urgent: true
        )

      _ ->
        nil
    end
  end

  defp relative_since(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _} ->
        mins = max(div(DateTime.diff(DateTime.utc_now(), at), 60), 0)

        cond do
          mins < 2 -> "just now"
          mins < 60 -> "#{mins} minutes ago"
          mins < 60 * 24 -> "#{div(mins, 60)} #{if div(mins, 60) == 1, do: "hour", else: "hours"} ago"
          true -> "#{div(mins, 1440)} #{if div(mins, 1440) == 1, do: "day", else: "days"} ago"
        end

      _ ->
        "earlier"
    end
  end

  # The owner's draft, when it holds something to save – and only for the
  # owner reading their own desk.
  defp unpublished_for(%{owner_id: owner_id, id: id}, viewer) when is_integer(owner_id) and viewer == owner_id do
    draft = Autogenesis.Builds.Draft.get(id)

    if Autogenesis.Builds.Draft.has_changes?(draft),
      do: %{since: Autogenesis.Builds.Draft.touched_at(draft), waiting: Autogenesis.Builds.Draft.waiting(draft)}
  rescue
    _ -> nil
  end

  defp unpublished_for(_build, _viewer), do: nil

  # UX-AUDIT-4 M2 — "2 INVITATIONS BOUNCED". ONE row however many: each is an
  # address somebody mistyped, nothing reaches that person until it is fixed,
  # and the fix is ten seconds once the host knows – so it is urgent and sits
  # beside the other people-waiting rows. The tap opens People, where every
  # bounced address has its own field. "Invitations" when every one was an
  # invitation nobody opened; "emails" once a guest's own address is among
  # them, because that was never an invitation.
  defp bounced_row(facts) do
    case Map.get(facts, :bounced) do
      %{total: n, invited: invited} when is_integer(n) and n > 0 ->
        noun = if invited == n, do: "invitation", else: "email"
        title = if n == 1, do: "1 #{noun} bounced", else: "#{n} #{noun}s bounced"

        detail =
          if n == 1,
            do: "The address looks mistyped – fix it in People and it goes again",
            else: "The addresses look mistyped – fix them in People and they go again"

        row("bounced", "mail", title, detail, %{"kind" => "people", "focus" => "bounced", "count" => n}, "Fix", urgent: true)

      _ ->
        nil
    end
  end

  # `%{total, invited}` – how many guest records hold a bounced address, and
  # how many of those are invitations nobody has opened.
  defp bounced_counts(build_id) do
    rows = Autogenesis.Participants.bounced(build_id)
    %{total: length(rows), invited: Enum.count(rows, &String.starts_with?(to_string(&1.token), "pending:"))}
  rescue
    _ -> %{total: 0, invited: 0}
  end

  # UX-AUDIT-5 M1 — "PRIYA CAN'T MAKE IT – DESSERT IS OPEN AGAIN". A no or a
  # leave freed a bring-list item (`ClaimRelease`), and it is still open: one
  # row per act, in every phase while the event is still ahead, with the same
  # Ask the group the unclaimed row carries. The words are the owner's rule
  # (Sep 19 2026), decided in `ClaimRelease.title/2`: a Can't may be named, a
  # leave never is. Gone the moment somebody takes the item again.
  defp freed_rows(_facts, phase) when phase in ["after", "cancelled"], do: []

  defp freed_rows(facts, _phase) do
    unclaimed = Map.get(facts, :unclaimed, [])
    open = Enum.flat_map(unclaimed, fn {_list, items} -> items end)

    for r <- Autogenesis.ClaimRelease.desk_rows(Map.get(facts, :claims_freed, []), open) do
      list = Enum.find_value(unclaimed, "list", fn {l, items} -> if Enum.any?(r.items, &(&1 in items)), do: l end)

      row(r.id, "hand", r.title, r.detail,
        %{"kind" => "nudge", "audience" => "everyone", "topic" => "unclaimed", "items" => Enum.take(r.items, 6), "list" => list},
        "Ask the group", urgent: true)
    end
  rescue
    _ -> []
  end

  # The phase's own "Dessert is unclaimed" says the same thing a second time
  # when every open item on that list is one a freed row already names.
  defp freed_covers?(%{"id" => "unclaimed:" <> list}, [_ | _] = freed, facts) do
    named = freed |> Enum.flat_map(&get_in(&1, ["action", "items"])) |> MapSet.new()

    case List.keyfind(Map.get(facts, :unclaimed, []), list, 0) do
      {_, items} -> items != [] and Enum.all?(items, &MapSet.member?(named, &1))
      _ -> false
    end
  end

  defp freed_covers?(_row, _freed, _facts), do: false

  defp row(id, icon, title, detail, action, label, opts) do
    %{
      "id" => id,
      "icon" => icon,
      "title" => title,
      "detail" => detail,
      "action" => action,
      "label" => label,
      "urgent" => Keyword.get(opts, :urgent, false),
      "primary" => false
    }
  end

  # The first urgent row is the primary (dark pill); everything else outlined.
  defp mark_primary(rows) do
    case Enum.find_index(rows, &(&1["urgent"] == true)) do
      nil -> rows
      i -> List.update_at(rows, i, &Map.put(&1, "primary", true))
    end
  end

  defp stalled?(nil, _today, _days), do: true

  defp stalled?(%{at: %DateTime{} = at}, today, days),
    do: Date.diff(today, DateTime.to_date(at)) >= days

  defp stalled?(_, _, _), do: true

  # "Quiet since Tuesday" when something was last added; with nothing added at
  # all it said "Quiet since a while" (walk, Sep 28 2026), which is not a day
  # and not English. A "Message" button is the row's way to get it going.
  defp quiet_line(%{at: %DateTime{} = at}), do: "Quiet since #{Calendar.strftime(at, "%A")}"
  defp quiet_line(_), do: "Nobody has added anything yet"

  # ── platform reads for the desk ──────────────────────────────────────────

  defp last_activity(build_id) do
    since = DateTime.add(DateTime.utc_now(), -30 * 86_400, :second)

    # `build/2` and `desk/2` both ask; one read per request under a ReadScope.
    events =
      Autogenesis.ReadScope.fetch({:brief_last_activity, build_id}, fn ->
        Sandbox.list_dispatch_events(build_id, limit: 200, since: since)
      end)

    case events do
      [%{inserted_at: at} | _] -> %{at: to_dt(at), count: length(events)}
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp to_dt(%DateTime{} = dt), do: dt
  defp to_dt(%NaiveDateTime{} = n), do: DateTime.from_naive!(n, "Etc/UTC")
  defp to_dt(_), do: nil

  @doc """
  ASKING-PLAN: whether Mimi is asking the people who haven't answered on this
  event, and the schedule the "When she asks" sheet shows –
  `%{"on", "sheet" => AskSchedule.sheet/3 | nil}`.
  """
  def asking(build, today) do
    on? = Autogenesis.AutoChase.on?(build.id)
    %{"on" => on?, "sheet" => Autogenesis.AskSchedule.sheet(build, today)}
  rescue
    _ -> %{"on" => false}
  end

  # The next ask still to go, as a Date – nil when Mimi is not asking or has
  # nothing left to ask.
  defp next_ask(%{"on" => true, "sheet" => %{"moments" => moments}}, today) do
    moments
    |> Enum.filter(&(&1["on"] == true and is_binary(&1["date"])))
    |> Enum.map(&Date.from_iso8601!(&1["date"]))
    |> Enum.filter(&(Date.compare(&1, today) != :lt))
    |> Enum.min_by(&Date.to_gregorian_days/1, fn -> nil end)
  rescue
    _ -> nil
  end

  defp next_ask(_, _), do: nil

  defp asking_detail(facts, otherwise) do
    case facts[:asking_next] do
      %Date{} = d -> "Mimi asks them next on #{Autogenesis.Announce.long_date(d)}"
      _ -> otherwise
    end
  end

  # ── pure assembly ──────────────────────────────────────────────────────────

  @doc """
  Assemble the facts map from already-loaded pieces. Pure.

  Returns keys: :lifecycle, :days_to_go, :when_line, :details_line,
  :counts (Rsvps.counts), :not_responded, :capacity, :spots_left,
  :rsvp_open, :rsvp_deadline, :unclaimed ([{list_name, [item names]}]),
  :expenses, :unsettled, :photos, :pending_photos, :messages, :last_blast,
  :reminders.
  """
  def assemble(build, ast, state, rsvp_rows, roster_size, today, extra \\ []) do
    counts = Rsvps.counts(rsvp_rows)
    ast = ast || %{}
    state = if is_map(state), do: state, else: %{}

    {next_date, days} = next_and_days(build, today)

    # THE DESK ENDS WHEN THE PAGE DOES (walk Oct 10 2026, F22). A one-day event
    # past its end time is on its Memories page (`PagePhase`, Oct 9), but the
    # desk read only the date: at 1 AM the kitchen's desk still said "It's
    # today" and chased RSVPs, with an unpaid order waiting. Same reading as
    # the page, so the two cannot disagree.
    finished_today = days == 0 and Autogenesis.PagePhase.for_build(build, today: today) == "after"

    # SERIES-END: "is the one coming up the LAST one", answered by comparing
    # two projections rather than by counting forward. Occurrence.next/2 is
    # already clamped to the declared end, so a nil next on a series that
    # declared one IS the definition of over, and an equal pair is the
    # definition of last. Nothing in Occurrence counts occurrences forward and
    # nothing needs to.
    last_date = Autogenesis.Occurrence.last_occurrence(build)
    final_round? = match?(%Date{}, next_date) and next_date == last_date

    # SKELETON §1: the declared bring list, when the page has one. Every read
    # below prefers it and falls back to the holder-field heuristic, which
    # missed potluck entirely (its rows carry "name", not a holder word) and
    # mis-read gift-exchange (it picked "owner_name" over "claimed_by_name",
    # so an unclaimed wishlist reported nothing open).
    pay_buttons = active_pay_buttons(ast, state)
    claims = Autogenesis.Claims.items_from(ast, state, Map.get(build, :id))
    # DAYS-AND-SLOTS-PLAN §C: what is left to sell, read off the checkout's
    # own declaration. nil when the page counts no stock.
    stock = Autogenesis.Stock.summary(ast, state, Map.get(build, :id))

    %{
      title: Map.get(build, :title) || "Your event",
      # UX-AUDIT-5 M2: the day moved, and who said yes or maybe before it and
      # not since (`DayMove.summary/3` – pure, over the rows in hand). nil when
      # it never moved or everybody has answered again.
      moved: Autogenesis.DayMove.summary(build, rsvp_rows, today),
      lifecycle: Map.get(build, :lifecycle),
      next_date: next_date,
      days_to_go: days,
      # ROUND-DAY-PLAN: a day that is not fixed, in the facts for the reason
      # the ending is (the watchers see a synthetic build on two paths).
      # `day_tba` "week" | "month" | "date" | nil; `round_ends` the open
      # round's last day; `round_vote` its vote's leader, when guests vote.
      day_by: Sandbox.Build.day_by(build),
      day_tba: Autogenesis.Occurrence.day_tba(build, today),
      round_ends:
        (case Autogenesis.Occurrence.tba_window(build, today) do
           {_first, last} -> last
           _ -> nil
         end),
      round_vote: Keyword.get(extra, :round_vote),
      # The place vote's standings while the place is open (`PlaceVote`), for
      # `Watchers.place_vote/3` and the assistant's brief.
      place_vote: Keyword.get(extra, :place_vote),
      # MULTIDAY-PLAN §2: the span, in the facts for the same reason the
      # ending is (below) – the watchers see a synthetic build on two paths.
      # `days_to_go` still counts to the FIRST day; `days_to_end` counts to
      # the LAST, and is the same number on a one-day event, so every
      # day-after reader can ask it with no branch. `span_day` is `{2, 3}` on
      # the Saturday of a Friday-to-Sunday event, nil otherwise.
      last_day: Autogenesis.Occurrence.last_day(build),
      days_to_end: span_days_to_end(build, today, days),
      # F22: over earlier today – read as over everywhere `over?` is asked.
      finished_today: finished_today,
      span_day: Autogenesis.Occurrence.day_of_span(build, today),
      span_days: Autogenesis.Occurrence.span_days(build, today),
      # SERIES-END: the ending travels in the FACTS, never on the build.
      # `prompt_block/1` hands the watchers a synthetic build carrying four
      # keys, so a watcher reaching for `build.lifecycle_end` there is
      # silently inert — the same trap that put `archetype` and `lifecycle`
      # in this map, paid for twice already.
      ends_on: Autogenesis.Occurrence.ends_on(build),
      ended: Autogenesis.Occurrence.ended?(build, today),
      last_date: last_date,
      final_round: final_round?,
      when_line: if(finished_today, do: "It ended earlier today", else: when_line(build, next_date, days, today)),
      details_line: ShareCopy.details_line(build),
      counts: counts,
      # UX-AUDIT-3 M7: who has paid, on an event with a price (nil without).
      payments: Rsvps.payments(build, rsvp_rows),
      # UX-AUDIT-6 M3: who paid and is owed it back (no longer coming, taken
      # off, or it was called off), with the price per head to say so.
      owed_back: Autogenesis.PaidBack.owed(build, rsvp_rows),
      price: Autogenesis.PaidBack.price(build),
      pending: Map.get(counts, :pending, 0),
      # SETTINGS-PLAN §5: of those, the ones only their chip-in is holding –
      # the desk says what to look for in the host's Venmo instead of "wants in".
      chip_in_waiting:
        if(Autogenesis.GuestPrivacy.approval?(build),
          do: 0,
          else: Enum.count(rsvp_rows, &Autogenesis.Payment.waiting_on_it?(build, &1))
        ),
      privacy: Map.get(build, :guest_privacy) || "open",
      # UX-AUDIT-6 L2: the list gate in force, so putting an event on the
      # public page can keep the names to people who answered.
      list_level: Autogenesis.GuestPrivacy.list_level(build),
      share_with: Map.get(build, :share_with) || "none",
      # SETTINGS ON THE DESK (owner, Sep 27 2026): two Settings choices the
      # desk had no reading of. Who may invite (`Watchers.invites/3` suggests
      # letting guests invite while there's room), and whether an in-person
      # event says how to find it once you're there (`Watchers.arrival/3`).
      # In the facts, not read off the build, for the moduledoc's reason: the
      # watchers see a synthetic build on two paths.
      invite_policy: Map.get(build, :invite_policy) || "members",
      in_person: Autogenesis.Channel.in_person?(build),
      arrival_note_set: String.trim(to_string(Map.get(build, :arrival_note) || "")) != "",
      # The guest list's own reveal: the instant, and how long ago it passed in
      # hours (nil before it, or with none set) – `Watchers.list_revealed/3`
      # offers to tell people once, in the day after.
      list_reveal_at: Map.get(build, :list_reveal_at),
      list_revealed_hours:
        case Autogenesis.GuestPrivacy.list_reveal_at(build) do
          %DateTime{} = at ->
            case DateTime.diff(DateTime.utc_now(), at, :second) do
              s when s >= 0 -> div(s, 3600)
              _ -> nil
            end

          _ ->
            nil
        end,
      # PUBLIC-PAGE-PLAN: what the desk's "Put it on your public page" row
      # reads – who can get in, and whether the host already has OTHER events
      # on their page (the row is for a host who uses one, never a first ask).
      visibility: Map.get(build, :visibility),
      public_page_others: public_page_others(build, counts, days),
      pending_names: rsvp_rows |> Enum.filter(&(Map.get(&1, :approval) == "pending")) |> Enum.map(&Map.get(&1, :member_key)),
      # UX-AUDIT-5 M3: %{voted, not_voted} on a tbd event with a DatePoll or
      # availability grid; nil otherwise (the desk keeps its RSVP reading).
      voting: Keyword.get(extra, :voting),
      # UX-AUDIT-5 L4: people already let in who asked to bring more.
      asks_more: Enum.count(rsvp_rows, &(Map.get(&1, :approval) == "approved" and is_integer(Map.get(&1, :plus_ones_asked)))),
      # THE COUNT IS THE LENGTH OF THE LIST UNDER IT (audit review, Sep 19
      # 2026). It was arithmetic over the roster while the list beside it and
      # the Nudge under it spoke for a wider population, so the three
      # disagreed; now one list answers all three. The arithmetic stays as the
      # fallback for a caller that assembles without reading the people (the
      # rail's own guest-safe count is `Rsvps.outstanding/2`, untouched).
      # UX-AUDIT-8 H1: what this event is still short of, read ONCE here.
      #
      # It goes in the facts rather than being read from the build by each
      # reader, for the reason the moduledoc gives: a watcher is a pure
      # function FROM THE FACTS. `push_body/1` and `prompt_block/1` call the
      # watchers with a synthetic build, and `SetupFacts.missing/1` over an
      # empty map cannot tell "nothing is set" from "nothing is known" - it
      # answers "everything", which had `setup/3` announcing that a fixture
      # with no fields had no day and no place. A missing key here is the
      # absence of information, and the watcher stays quiet on it.
      setup_missing: Autogenesis.SetupFacts.missing(build),
      # UX-AUDIT-8 M3: has the person reading this desk answered their own
      # event? nil when there is no viewer (the sweeper, a pure assemble).
      viewer_answered:
        case Keyword.get(extra, :viewer) do
          key when is_integer(key) or is_binary(key) ->
            Enum.any?(rsvp_rows, &(to_string(Map.get(&1, :member_key)) == to_string(key)))

          _ ->
            nil
        end,
      not_responded:
        case Keyword.fetch(extra, :outstanding) do
          {:ok, people} when is_list(people) -> length(people)
          _ -> max(roster_size - counts.responded - Keyword.get(extra, :hosts_unanswered, 0), 0)
        end,
      unopened: Keyword.get(extra, :unopened, 0),
      capacity: Map.get(build, :capacity),
      # A seat a chip-in is holding is taken, as the guest card counts it
      # (walk, Journey 35: the desk said "2 spots open" while the card said
      # "1 spot left", and offered the waitlist a seat somebody was paying for).
      spots_left: spots_left(Map.get(build, :capacity), counts.headcount + Rsvps.held_in(build, rsvp_rows)),
      rsvp_open: rsvp_open?(build, today),
      rsvp_deadline: Map.get(build, :rsvp_deadline),
      unclaimed: if(claims == [], do: unclaimed(state), else: unclaimed_declared(claims)),
      # CARE-PLAN §1: what the guests coming need — counts (the page's
      # signal) and the people behind them (hosts only; this brief is the
      # host's). Going/maybe, admitted answers only.
      # MANAGER-PLAN: days since anyone did anything on the page (nil = never).
      quiet_days:
        case Keyword.get(extra, :activity) do
          %{at: %DateTime{} = at} -> Date.diff(today, DateTime.to_date(at))
          _ -> nil
        end,
      # ROUNDS-PLAN §2: the round the series is on and what rolls it over.
      epochs: Autogenesis.Epochs.declared(ast) != nil,
      round: round_number(build),
      round_label: Autogenesis.Epochs.label(ast),
      # PHASE-PLAN §2: how everyone is getting there, when the page asks.
      # Counts here; the names ride alongside for the host's desk only.
      transport_asked: Autogenesis.Transport.asked?(ast),
      transport: Autogenesis.Transport.summary(attending_rows(rsvp_rows)),
      transport_people: Autogenesis.Transport.people(attending_rows(rsvp_rows), Keyword.get(extra, :names, %{})),
      # ASSISTANT-BLUEPRINT (desk-drafts): WHO a message goes to, by name –
      # "To Priya, Jon, Ama and Lee", and "See who" on a planned send. Going
      # and maybe, as the host's own desk already names them. Hosts only, like
      # every name in this module.
      people_by_answer: people_by_answer(rsvp_rows, Keyword.get(extra, :names, %{})),
      # WHO, BY NAME on a desk row sent to named people (`Plan.who/3` reads
      # it): member key -> name. It rode in only as `extra`, so every row
      # aimed at exactly the people who owe an answer read "To Guest and
      # Guest" (walk, Journey 35). Hosts only, like every name here.
      names: Keyword.get(extra, :names, %{}),
      # VIRTUAL-PLAN §M4: the hybrid split. Asked by the CHANNEL, not by the
      # page — so unlike transport there is no `_asked` fact read off the AST;
      # `Cohort.asked?/1` reads the build. Every row goes in: the population
      # rule (admitted, going) belongs to Cohort so there is one definition of
      # what a seat is.
      # MULTIDAY-PLAN §4: who is coming which day, when the RSVP asks.
      days_line:
        if(Autogenesis.RsvpDays.asked?(build, ast || %{}),
          do: Autogenesis.RsvpDays.line(Autogenesis.RsvpDays.headcount(build, rsvp_rows))
        ),
      # DAYS-AND-SLOTS-PLAN §A2: the days with their own limit, and where each
      # stands (counts only). [] when no day limit is in force.
      day_limits: Autogenesis.DayCapacity.status(build, ast || %{}, rsvp_rows),
      cohort_asked: Autogenesis.Cohort.asked?(build),
      cohort: Autogenesis.Cohort.summary(rsvp_rows),
      cohort_people: Autogenesis.Cohort.people(rsvp_rows, Keyword.get(extra, :names, %{})),
      # ASKS-PLAN §1: the host's own questions — the declaration, and who
      # among the people coming still owes an answer to each. The names ride
      # alongside for the desk only, exactly like transport's.
      asks: Autogenesis.Asks.visible(Autogenesis.Asks.questions(ast)),
      asks_owing: asks_owing(rsvp_rows, ast, Keyword.get(extra, :names, %{})),
      # Owner, Sep 30 2026: the host-set questions (race numbers, tables) and
      # how many people coming the host has not filled in yet.
      asks_to_set: asks_to_set(rsvp_rows, ast),
      # DESK-PLAN §2: everyone coming against their answers — the same read
      # the RSVP block's host list is drawn from (`Asks.people/3`), so the
      # desk's widget and the page cannot come to say different things about
      # one question. HOSTS ONLY, like every other `_people` key here.
      asks_people:
        Autogenesis.Asks.people(
          attending_rows(rsvp_rows),
          Autogenesis.Asks.visible(Autogenesis.Asks.questions(ast)),
          Keyword.get(extra, :names, %{})
        ),
      # DESK-PLAN §2: who has not answered at all. [] on the pure path — it is
      # a roster read, and a synthetic build has no roster.
      outstanding: Keyword.get(extra, :outstanding, []),
      # THE CHAT'S REPORTS (Watchers.reported_messages/3). [] on the pure path.
      reported_messages: Keyword.get(extra, :reported_messages, []),
      reported_items: Keyword.get(extra, :reported_items, []),
      # WHAT MIMI FLAGGED (Watchers.screened/3). [] on the pure path.
      screen_flags: Keyword.get(extra, :screen_flags, []),
      # PEOPLE ASKING TO JOIN (Watchers.join_requests/3). [] on the pure path.
      join_requests: Keyword.get(extra, :join_requests, []),
      # Came by the link, shut out by invite-only, not yet kept or removed
      # (`link_review_row/1`). 0 on the pure path.
      link_participants: Keyword.get(extra, :link_participants, 0),
      # AI-DOOR-PLAN: the owner's unpublished edits (`unpublished_row/1`).
      # None on the pure path.
      unpublished: Keyword.get(extra, :unpublished),
      # WALK (Sep 23 2026): `words_row/1`. None on the pure path.
      stale_words: Keyword.get(extra, :stale_words),
      # UX-AUDIT-4 M2: bounced guest addresses (`bounced_row/1`). None on the
      # pure path.
      bounced: Keyword.get(extra, :bounced, %{total: 0, invited: 0}),
      # UX-AUDIT-5 M1: what a no or a leave freed (`freed_rows/1`). None on
      # the pure path.
      claims_freed: Keyword.get(extra, :claims_freed, []),
      # GUESTS §1: whether the page asks for the names of the people being
      # brought, how many of those heads have one, and who still owes. Names
      # for the desk only, exactly like transport's and asks'.
      guest_names: Autogenesis.Guests.mode(ast),
      guests: Autogenesis.Guests.summary(attending_rows(rsvp_rows), Autogenesis.Guests.mode(ast)),
      guests_owing: Autogenesis.Guests.owing(attending_rows(rsvp_rows), Keyword.get(extra, :names, %{})),
      # ROUNDS-PLAN §3: only the groups the page's Rsvp asks for.
      needs: needs_counts(narrow_rows(rsvp_rows, ast)),
      needs_people: needs_people(narrow_rows(rsvp_rows, ast), Keyword.get(extra, :names, %{})),
      # CARE-PLAN §2: the world around the day (cached readers) + where it
      # happens; `condition_lines` are the host-facing sentences.
      # HOST-CHECK: money is collected through somebody else's payment link and
      # NOTHING on the page records who paid, so the platform can see that
      # money is owed and can never see whether it came. Both halves matter:
      #
      #   * `PayButton` carries `link amount note label currency` and no write
      #     path (component_reference.ex) — a page can only send you to it.
      #   * `Settlement` declares a `settle_action`, so its transfers ARE on
      #     the page. A page carrying one is already covered by the `split`
      #     desk row below, which reads `unsettled` from that node's sources.
      #
      # Excluding Settlement HERE rather than in the watcher is what makes the
      # two rows mutually exclusive by construction: there is no page shape
      # that can raise both, so nobody has to remember not to.
      pay_button: pay_buttons != [] and not MapSet.member?(Autogenesis.PagePhase.types_in(ast), "Settlement"),
      # A Pay button that cannot send anybody anywhere: no link of its own and
      # no payment handle on the host's account (`Watchers.pay_nowhere/3`).
      pay_nowhere: pay_nowhere?(pay_buttons, state, build),
      # WALKS-37-40-PLAN §4: the orders the host has not ticked paid, on a
      # shop whose orders carry a "paid" field – nil on every other page
      # (`Watchers.orders_unpaid/3`).
      orders_unpaid: Autogenesis.Orders.unpaid(ast, state, Map.get(build, :id)),
      # Where the host ticks them – the screen holding the order list, on
      # rsvp_list's shape. MANUAL-LIFECYCLE-AUDIT F29: the row had no button,
      # so the desk (which shows only rows that ask something) dropped it.
      orders_list: orders_list_location(ast),
      # UX-AUDIT-7 M1: is there A WAY TO PAY on the page at all – which is a
      # different question from `pay_button` above, and the one a drafted
      # message needs before it tells anybody where to find one. A page with a
      # PayButton AND a Settlement has a link; it just is not link-ONLY.
      # SETTINGS-PLAN §4: chip-in is a way to pay on the event too – the
      # RSVP's own button – so a draft may point at it.
      pay_link: pay_buttons != [] or Autogenesis.Payment.chip_in?(build),
      # UX-AUDIT-7 M4: what is not drawing, for the people it is not drawing for.
      render_faults: Keyword.get(extra, :render_faults, []),
      setting: Map.get(build, :setting) || "unknown",
      # SKELETON §4: every declared vote's standings, in the page's order
      # (COMPONENT-CONTRACT-PLAN §3b). Read-only — nothing here promotes a
      # winner; that is a host action.
      polls: Autogenesis.Poll.standings_from(ast, state, Map.get(build, :id)),
      # SKELETON §3: the headline stat the rail shows. A drive's desk is
      # measured against its target, and this is the number the platform
      # already resolves — the desk must not invent a second one.
      pulse:
        case Autogenesis.Pulse.spec(ast) do
          t when is_binary(t) ->
            # Same money formatting the rail gets, from the same two
            # declarations — the desk and the rail quoting one number two ways
            # is the drift this whole contract exists to remove.
            Autogenesis.Pulse.resolve(t, state,
              money: Autogenesis.Pulse.money_keys(ast),
              currency: Map.get(build, :cost_currency)
            )

          _ ->
            nil
        end,
      # The page's own running number for an amount outcome, from the key it
      # DECLARED — so the outcome stops being parsed out of the pulse sentence.
      amount_at:
        case Autogenesis.Outcome.amount_source(ast) do
          key when is_binary(key) -> Map.get(state, key)
          _ -> nil
        end,
      # SKELETON §2: the occasion's shape, carried in the FACTS rather than
      # read off the build — prompt_block/1 and push_body/1 hand the watchers
      # a synthetic build (%{title:, setting:} and %{}), so a watcher reading
      # build.archetype would be right on the desk and nil everywhere else.
      archetype: Autogenesis.Archetype.for_build(build),
      # ANNOUNCE-PLAN §1: the gap between what the event is and what its
      # guests were last told. The caller passes the counted version; the
      # fallback keeps the pure path honest (a synthetic build has no
      # watermark, so it is simply nil).
      announce: Keyword.get(extra, :announce) || Autogenesis.Announce.diff(build),
      # RUNNING-PLAN §3: the host's own fired alerts, rendered as concerns by
      # Watchers.own_alert/3 so the desk is one list with two authors.
      own_alerts: Keyword.get(extra, :own_alerts, []),
      stuck_edits: Keyword.get(extra, :stuck_edits, []),
      # How many came (`Attendance.count/2`), or nil when the door was not used.
      came: Keyword.get(extra, :came),
      no_shows: Keyword.get(extra, :no_shows, 0),
      # ANNOUNCE-PLAN §3: called off. Every reader that decides whether the
      # event still needs organising asks this one question.
      cancelled: Autogenesis.Announce.cancelled?(build),
      cancelled_reason: Map.get(build, :cancelled_reason),
      conditions: Keyword.get(extra, :conditions, %{}),
      condition_lines: Autogenesis.Conditions.lines(Keyword.get(extra, :conditions, %{}), build),
      # CARE-PLAN §3 (watcher inputs): every claim-shaped row's item text
      # (claimed or not — coverage asks "is a veggie dish on the list", not
      # "is it still open"), the page's own prose, and the group chat.
      claim_items: if(claims == [], do: claim_items(state), else: Enum.map(claims, & &1.text)),
      # The declared rows themselves, so coverage can reason by category
      # before it falls back to matching diet words against row text.
      claims: claims,
      stock: stock,
      page_text: page_text(ast),
      chat_count: get_in(Keyword.get(extra, :chat, %{}), [:count]) || 0,
      # FACTS-HANDOFF §3: BOTH places a guest can ask the host something — the
      # group chat and the page's own QABox — in one list, each row carrying
      # the `source` that decides how the desk words it and where the answer
      # goes back to. PAGE FIRST: a chat question at least surfaces in a
      # conversation the host is part of, while a page question is invisible to
      # everyone until it is answered (the box shows guests only answered
      # rows), so it is the one that has been starved.
      # UX-AUDIT-2 M5: PRIVATE FIRST. Nobody but the hosts can see those at
      # all, so nobody else can answer them either.
      #
      # THE GROUP CHAT'S QUESTIONS LEFT THIS LIST (owner, Sep 21 2026). The
      # host already reads them where they were asked, "a question" there was
      # any guest message with a "?" and no host message after it – a guest
      # answering it did not count, any host line cleared it – and in a group
      # chat it is often not the host's to answer at all. Mimi still answers
      # one from the host's saved answers when the questions job is on Handle
      # it (`Workers.AnswerMatch.chat_posted/3`); the desk keeps the two
      # places only the host can see.
      open_questions:
        Keyword.get(extra, :private_questions, []) ++
          Keyword.get(extra, :page_questions, []),
      # Still counted for Shape's "a Q&A box would catch them" (it is a fact
      # about the chat, not a row).
      chat_questions: get_in(Keyword.get(extra, :chat, %{}), [:open_questions]) || [],
      # ASSISTANT-BLUEPRINT §3.4: the saved answer each open question was
      # matched to, as the words a guest would get (question key → text).
      answer_matches: Keyword.get(extra, :answer_matches, %{}),
      # Where the page LISTS who's coming (an Rsvp node with show_list) —
      # nil when it doesn't, so the desk never offers a "See who" that has
      # nowhere to land. %{screen: id | nil} (nil = single-root "ui").
      rsvp_list: rsvp_list_location(ast),
      # Whether the page has an RSVP at all – a shop asks nobody to answer.
      asks_rsvp: is_map(Rsvps.event_rsvp_node(ast)),
      # Where the page holds the group's date/slot vote – the DatePoll or
      # AvailabilityGrid "See votes" lands on. Same shape and same rule as
      # rsvp_list: nil when there is nothing to land on.
      group_pick: group_pick_location(ast),
      # People on the waitlist (the page's own or the platform's).
      waiting: Rsvps.waiting_count(Map.get(build, :id), ast),
      # DAYS-AND-SLOTS-PLAN §A2: a day with its own limit that has room again
      # while somebody waits for it – `Watchers.seat_opened/3`'s other half.
      day_openings: Autogenesis.DayCapacity.openings(build, ast),
      expenses: expenses(ast, state),
      unsettled: Autogenesis.SettleUp.open_transfers(build, ast, state),
      # FACTS-HANDOFF §1.5 — THE POINTER, not a list of component names.
      #
      # This counted rows under a `PhotoGallery`/`PhotoWall`/`Collage` while
      # `Archive` read the `memories` pointer, so the two disagreed in both
      # directions: a page declaring the pointer over a collection it drew with
      # a List was invisible here, and a page with a PhotoGallery and no
      # declaration counted here and had no archive tile. `Memories`' own
      # moduledoc already named `count_component_rows/3` as the guess the
      # pointer was written to replace; the brief never moved over.
      #
      # The number comes from the caller (one read, shared with `pending`); the
      # pure fallback is the declaration read over the state it was handed.
      photos:
        case Keyword.fetch(extra, :photos) do
          {:ok, n} when is_integer(n) -> n
          _ -> Autogenesis.Memories.count_from(ast, state)
        end,
      # How many of those are waiting for the host to let them through. The
      # gate being off means none, which is what off MEANS — not "unknown".
      pending_photos: Keyword.get(extra, :pending_photos, 0),
      messages: count_component_rows(ast, state, ~w(Guestbook ChatThread CommentThread)),
      last_blast: Keyword.get(extra, :last_blast),
      reminders: Keyword.get(extra, :reminders, []),
      # The itinerary is the Agenda: the page's declared schedule, parsed
      # (Autogenesis.Agenda). [] when none is declared.
      agenda: Keyword.get(extra, :agenda, []),
      schedule_change: Keyword.get(extra, :schedule_change),
      # The weekdays the page's OWN words tie the event to ("every Thursday"),
      # for `Watchers.page_day/3` – the bound when-line follows the host, the
      # words around it do not (Autogenesis.PageDays).
      page_days: Autogenesis.PageDays.scheduled(ast, state),
      # WORDS-PLAN: the host's own words for what Mimi sends, carried as a
      # fact so the watchers draft in them and stay pure functions of facts.
      words: Keyword.get(extra, :words, %{}),
      today: today
    }
    # SKELETON §6: what done looks like and how far off it is. Added AFTER
    # the map is built because it reads the other facts — the counts, what is
    # unclaimed, the pulse, the poll, how long it has been quiet.
    |> then(fn facts -> Map.put(facts, :outcome, Autogenesis.Outcome.progress(build, facts)) end)
  end

  @doc """
  The ranked lines. Urgency order: the date itself · not-responded (the
  chase) · capacity pressure · unclaimed items · the split · headcount ·
  content counts · last blast. Empty facts produce no line.
  """
  def lines(facts) when facts == %{}, do: []

  def lines(facts) do
    c = facts.counts

    # Once it has happened, the lines that organise ARRIVING are noise: the
    # wrap push read "That's a wrap on X – 1 person hasn't answered". The desk
    # was already phase-aware (`phase/4` → "after"); the lines it shares with
    # the push, the digest and the assistant's brief were not.
    before =
      if over?(facts),
        do: [],
        else: [
          pending_line(facts),
          chase_line(facts),
          agenda_line(facts),
          poll_lines(facts),
          spots_line(facts),
          unclaimed_line(facts.unclaimed),
          Autogenesis.Stock.line(Map.get(facts, :stock)),
          needs_line(facts),
          conditions_line(facts)
        ]

    ([facts.when_line] ++
       before ++
       [
         split_line(facts),
         outcome_line(facts),
         # §C: how much went – once there is anything to say.
         Autogenesis.Stock.sold_line(Map.get(facts, :stock)),
         headcount_line(c, facts),
         content_line(facts),
         blast_line(facts.last_blast)
       ])
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
  end

  # The same test `phase/4` makes for "after": a finished run, or a date
  # behind us on anything but a repeat (whose next occurrence is still ahead).
  defp over?(facts) do
    days = end_days(facts)

    Map.get(facts, :ended) == true or Map.get(facts, :finished_today) == true or
      (is_integer(days) and days < 0 and Map.get(facts, :lifecycle) != "recurring")
  end

  # MULTIDAY-PLAN §2: days to the LAST day – what "is it over?" measures. A
  # facts map without the key (a hand-built one) reads `days_to_go`, which is
  # the same number on a one-day event.
  defp end_days(facts) do
    case Map.fetch(facts, :days_to_end) do
      {:ok, n} when is_integer(n) -> n
      _ -> Map.get(facts, :days_to_go)
    end
  end

  @doc "The push body: the top three lines joined with · (nil when nothing to say)."
  def push_body(facts), do: push_body(facts, %{})

  @doc "Same, with the watchers' concerns leading (build for the watchers)."
  def push_body(facts, build) do
    concern_titles =
      facts
      |> Autogenesis.Watchers.concerns(build)
      |> Enum.filter(&(Autogenesis.Watchers.rank(&1.severity) >= 1))
      |> Enum.map(& &1.title)

    rest = lines(facts) |> Enum.reject(&(&1 == facts[:when_line]))

    case (concern_titles ++ rest) |> Enum.uniq() |> Enum.take(3) do
      [] -> nil
      ls -> Enum.join(ls, " · ")
    end
  end

  @doc "A plain-text block for the assistant's system prompt (owners only)."
  def prompt_block(facts) when facts == %{}, do: ""

  def prompt_block(facts) do
    c = facts.counts

    concern_lines =
      facts
      |> Autogenesis.Watchers.concerns(%{
        title: facts[:title],
        setting: facts[:setting],
        archetype: facts[:archetype],
        lifecycle: facts[:lifecycle]
      })
      # What asks nothing of the host is not the model's to write about either
      # (owner, Sep 25 2026 – the desk's "Good to know" went for the same reason).
      |> Enum.reject(&only_to_know?(&1, facts))
      |> Enum.map(fn c ->
        "- [#{c.severity}] #{c.title} – #{c.detail}" <>
          case c.proposal do
            %{kind: :blast, audience: a} -> " → propose a blast to #{a || "everyone"}"
            %{kind: :chat} -> " → propose a message in the chat"
            %{kind: :details} -> " → something for the host to confirm or add to the details"
            _ -> ""
          end
      end)

    detail_lines =
      [
        "When: #{facts.when_line || "no date set"}",
        facts.details_line && "Details: #{facts.details_line}",
        # UX-AUDIT-8 M3: the model reads this and writes the host's catering and
        # booking lines off it, so it has to say who is NOT in the number.
        "RSVPs: #{c.going} going (#{c.headcount} with plus-ones" <>
          if(Map.get(facts, :viewer_answered) == false, do: ", NOT counting the host – they have not answered", else: "") <>
          ") · #{c.maybe} maybe · #{c.no} no · #{facts.not_responded} not responded" <>
          if(facts.rsvp_open, do: "", else: " · RSVPs CLOSED") <>
          if(facts.rsvp_deadline, do: " · deadline #{facts.rsvp_deadline}", else: ""),
        who_line(facts),
        # UX-AUDIT-5 M2: the manager's read knows a yes may be to the old day.
        match?(%{unconfirmed: _}, Map.get(facts, :moved)) &&
          "Date moved: #{facts.moved.unconfirmed} said going or maybe before the move and haven't said since (still counted)",
        facts.capacity && "Capacity: #{facts.capacity} (#{facts.spots_left} spots left)",
        privacy_detail(facts),
        unclaimed_detail(facts.unclaimed),
        needs_detail(facts),
        conditions_detail(facts),
        facts.expenses > 0 && "Split: #{facts.expenses} expenses logged, #{facts.unsettled} transfers still open",
        facts.photos > 0 && "Photos: #{facts.photos}",
        facts.messages > 0 && "Messages: #{facts.messages}",
        facts.last_blast && "Last blast: \"#{facts.last_blast.message}\" (#{facts.last_blast.ago})",
        reminders_detail(facts.reminders),
        place_vote_detail(facts),
  poll_detail(facts),
      agenda_detail(facts)
      ]
      |> List.flatten()
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&("- " <> &1))
      |> Enum.join("\n")

    urgent =
      case lines(facts) |> Enum.reject(&(&1 == facts.when_line)) |> Enum.take(3) do
        [] -> "Nothing is outstanding."
        ls -> Enum.join(ls, " · ")
      end

    concerns_block =
      case concern_lines do
        [] -> ""
        ls -> "\nCONCERNS (what the watchers see – lead with the most urgent; propose at most two):\n" <> Enum.join(ls, "\n")
      end

    """
    ── EVENT BRIEF (platform facts — the manager's view) ──
    Most urgent: #{urgent}
    #{detail_lines}#{concerns_block}
    """
  end

  # ── line builders ──────────────────────────────────────────────────────────

  # MULTIDAY-PLAN §2: a several-day event reads its span. Before it, the
  # countdown still counts to the first day and says when it ends; on each of
  # its days it says which day ("Day 2 of 3 – ends Sunday"), with "It's
  # today" on the first; after, it counts from the LAST day. A one-day event
  # has no last day and meets exactly the clauses it always did.
  defp when_line(build, next_date, days, today) do
    last = Autogenesis.Occurrence.last_day(build)

    case {Map.get(build, :lifecycle), next_date, days} do
      {"tbd", _, _} ->
        "The date is still being picked"

      {_, %Date{}, n} when is_integer(n) and n <= 0 and not is_nil(last) ->
        span_when(build, today, last)

      {_, %Date{}, 0} -> "It's today" <> time_suffix(build)
      {_, %Date{}, 1} -> "It's tomorrow" <> time_suffix(build) <> through(last)
      {_, %Date{}, -1} -> "It was yesterday"
      {_, %Date{}, n} when n < -1 -> "It happened #{-n} days ago"
      {_, %Date{} = d, n} -> "#{n} days to go (#{range_or_day(build, d, today)})"
      _ -> nil
    end
  end

  # On or after the first day of a several-day event.
  defp span_when(build, today, %Date{} = last) do
    case {Autogenesis.Occurrence.day_of_span(build, today), Date.diff(last, today)} do
      {{1, of}, _} -> "It's today" <> time_suffix(build) <> " – day 1 of #{of}, ends #{weekday(last)}"
      {{n, n}, _} -> "Day #{n} of #{n} – ends today"
      {{n, of}, _} -> "Day #{n} of #{of} – ends #{weekday(last)}"
      {nil, -1} -> "It ended yesterday"
      {nil, e} when e < -1 -> "It ended #{-e} days ago"
      _ -> nil
    end
  end

  defp through(%Date{} = last), do: " – through #{weekday(last)}"
  defp through(_), do: ""

  # "Fri, Oct 3" – or "Fri, Oct 3 – Sun, Oct 5" for a span (the same house
  # long date `Occurrence.range_words/2` writes).
  defp range_or_day(build, %Date{} = d, today) do
    case Autogenesis.Occurrence.last_day(build) do
      %Date{} -> Autogenesis.Occurrence.range_words(build, today) || Calendar.strftime(d, "%a, %b %-d")
      _ -> Calendar.strftime(d, "%a, %b %-d")
    end
  end

  defp weekday(%Date{} = d), do: Calendar.strftime(d, "%A")

  defp span_days_to_end(build, today, days) when is_integer(days) do
    case Autogenesis.Occurrence.last_day(build) do
      %Date{} = last -> Date.diff(last, today)
      _ -> days
    end
  end

  defp span_days_to_end(_build, _today, days), do: days

  defp time_suffix(build) do
    case ShareCopy.time_phrase(Map.get(build, :start_time), Map.get(build, :end_time)) do
      nil -> ""
      # A span is not a moment: "It's today, 7–11:30 PM", never "at 7–11:30".
      t -> if String.contains?(t, "–"), do: ", #{t}", else: " at #{t}"
    end
  end

  # THE NIGHT ITSELF (WALK-LOG Journey 39, Found broken 8): at 8:52 PM, during
  # the party, the desk said "It's today at 7–11:30 PM", the same as at
  # breakfast. Between its start and its end (three hours when it has no end)
  # it is on now. Nil outside that, or when there is no time.
  defp on_now(build) do
    with s when is_integer(s) <- minute_of(Map.get(build, :start_time)),
         %NaiveDateTime{} = now <- Autogenesis.EventFacts.local_now(build) do
      e = minute_of(Map.get(build, :end_time))
      m = now.hour * 60 + now.minute
      stop = if is_integer(e) and e > s, do: e, else: s + 180

      if m >= s and m < stop do
        if is_integer(e) and e > s,
          do: "It's on now – until #{Autogenesis.MessageTimes.clock(e)}",
          else: "It's on now – it started at #{Autogenesis.MessageTimes.clock(s)}"
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp minute_of(t) when is_binary(t) do
    case Regex.run(~r/^\s*(\d{1,2}):(\d{2})/, t) do
      [_, h, m] -> String.to_integer(h) * 60 + String.to_integer(m)
      _ -> nil
    end
  end

  defp minute_of(_), do: nil

  defp privacy_detail(facts) do
    who =
      case Map.get(facts, :privacy) do
        "rsvp" -> "guests see the address and who's going after they RSVP"
        "approval" -> "the host approves each RSVP before guests see the address or who's going (#{Map.get(facts, :pending, 0)} waiting)"
        _ -> nil
      end

    shown =
      case Map.get(facts, :share_with) do
        "friends" -> "shown on the host's friends' home"
        "mutuals" -> "shown on the home of friends and friends of friends"
        "everyone" -> "on the host's public page, and on friends' and friends of friends' home"
        _ -> nil
      end

    case Enum.reject([who, shown], &is_nil/1) do
      [] -> nil
      parts -> "Privacy: " <> Enum.join(parts, "; ")
    end
  end

  # How many OTHER events this host has on their public page right now.
  #
  # Asked ONLY when this event is one the desk could offer it for – anyone
  # with the link, not already there, not called off, a day ahead and
  # somebody answered – because it is a read of the builds table, and the
  # daily care sweep is held to reading none (care_sweep_cost_test). Every
  # other event answers 0 for free, which is what the watcher would have made
  # of it anyway.
  defp public_page_others(%{owner_id: owner_id, id: id} = build, counts, days) when is_integer(owner_id) do
    import Ecto.Query, only: [from: 2]

    answered = Map.get(counts || %{}, :going, 0) + Map.get(counts || %{}, :maybe, 0)

    # The page switched on (Sep 27 2026) is asked last, inside the same narrow
    # case: a host whose page is off is never offered to put an event on it.
    if Map.get(build, :visibility) == "link" and Map.get(build, :share_with) in ["none", "friends", "mutuals", nil] and
         is_nil(Map.get(build, :cancelled_at)) and answered > 0 and is_integer(days) and days >= 0 and
         Autogenesis.PublicPages.on?(Autogenesis.Teams.host_id(build)) do
      # TEAMS-PLAN §2: the HOST's page – the team's, on a team event.
      Autogenesis.Repo.aggregate(
        from(b in Autogenesis.Sandbox.Build,
          where:
            b.id != ^id and b.visibility == "link" and
              b.share_with == "everyone" and is_nil(b.cancelled_at)
        )
        |> Autogenesis.Teams.hosted_by(Autogenesis.Teams.host_id(build) || owner_id),
        :count
      )
    else
      0
    end
  rescue
    _ -> 0
  end

  defp public_page_others(_, _, _), do: 0

  defp pending_line(%{pending: 1}), do: "1 person is waiting for your approval"
  defp pending_line(%{pending: n}) when is_integer(n) and n > 1, do: "#{n} people are waiting for your approval"
  defp pending_line(_), do: nil

  defp chase_line(%{not_responded: 0}), do: nil
  defp chase_line(%{not_responded: 1}), do: "1 person hasn't answered"
  defp chase_line(%{not_responded: n}), do: "#{n} haven't answered"

  defp spots_line(%{capacity: cap, spots_left: left}) when is_integer(cap) and cap > 0 do
    cond do
      left == 0 -> "Full (#{cap})"
      left <= max(2, div(cap, 5)) -> "#{left} spots left of #{cap}"
      true -> nil
    end
  end

  defp spots_line(_), do: nil

  defp unclaimed_line([]), do: nil

  defp unclaimed_line(unclaimed) do
    names = unclaimed |> Enum.flat_map(fn {_list, items} -> items end)

    case names do
      [] -> nil
      [one] -> "#{one} unclaimed"
      [a, b] -> "#{a} and #{b} unclaimed"
      [a | rest] -> "#{a} and #{length(rest)} more unclaimed"
    end
  end

  defp unclaimed_detail([]), do: nil

  defp unclaimed_detail(unclaimed) do
    unclaimed
    |> Enum.map(fn {list, items} -> "#{list}: #{Enum.join(Enum.take(items, 8), ", ")}" end)
    |> Enum.join("; ")
    |> then(&"Unclaimed: #{&1}")
  end

  defp split_line(%{unsettled: n}) when n > 0, do: "#{n} transfer#{plural(n)} still to settle"
  defp split_line(_), do: nil

  # The outcome line already said this, and said it against the target.
  defp headcount_line(c, facts) do
    case Map.get(facts, :outcome) do
      %{kind: "headcount", of: of} when not is_nil(of) -> nil
      _ -> headcount_line(c)
    end
  end

  defp headcount_line(%{going: 0, maybe: 0}), do: nil

  defp headcount_line(%{headcount: h, maybe: m}) do
    going = "#{h} going"
    if m > 0, do: "#{going} · #{m} maybe", else: going
  end

  defp content_line(%{photos: p, messages: m}) do
    [
      p > 0 && "#{p} photo#{plural(p)}",
      m > 0 && "#{m} message#{plural(m)}"
    ]
    |> Enum.filter(&is_binary/1)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, " · ")
    end
  end

  defp blast_line(nil), do: nil
  defp blast_line(%{ago: ago}), do: "Last blast #{ago}"

  defp reminders_detail([]), do: nil

  defp reminders_detail(list) when is_list(list),
    do: "Reminders scheduled: " <> Enum.join(Enum.take(list, 5), "; ")

  defp plural(1), do: ""
  defp plural(_), do: "s"

  # ── watcher inputs (CARE-PLAN §3) ──────────────────────────────────────────

  # Every claim-shaped row's item text, claimed or not.
  defp claim_items(state) when is_map(state) do
    state
    |> Enum.flat_map(fn
      {_key, rows} when is_list(rows) and rows != [] ->
        maps = Enum.filter(rows, &is_map/1)

        case holder_field(maps) do
          nil -> []
          _ -> maps |> Enum.map(&row_text/1) |> Enum.reject(&(&1 == ""))
        end

      _ ->
        []
    end)
  end

  defp claim_items(_), do: []

  # Everything a row says about itself (name, dish, note, tags…), one string.
  defp row_text(row) when is_map(row) do
    row
    |> Enum.flat_map(fn
      {_k, v} when is_binary(v) -> [v]
      {_k, l} when is_list(l) -> Enum.filter(l, &is_binary/1)
      _ -> []
    end)
    |> Enum.join(" ")
    |> String.slice(0, 300)
  end

  defp row_text(_), do: ""

  # The page's own prose: every string under the UI tree (titles, copy,
  # labels) — what a host "wrote" about the place and the plan.
  defp page_text(ast) when is_map(ast) do
    [ast["screens"], ast["ui"]]
    |> Enum.reject(&is_nil/1)
    |> Enum.flat_map(&strings/1)
    |> Enum.reject(&String.starts_with?(&1, "$"))
    |> Enum.join(" ")
    |> String.slice(0, 20_000)
  end

  defp page_text(_), do: ""

  defp strings(s) when is_binary(s), do: [s]
  defp strings(%{} = m), do: Enum.flat_map(m, fn {_k, v} -> strings(v) end)
  defp strings(l) when is_list(l), do: Enum.flat_map(l, &strings/1)
  defp strings(_), do: []

  # The group chat: how many messages, and questions from non-hosts that no
  # host has answered after (older than an hour, newer than three days).
  defp chat_facts(build) do
    hosts = MapSet.new([build.owner_id | Autogenesis.Sandbox.cohost_user_ids(build.id)] |> Enum.filter(&is_integer/1))
    %{messages: newest_first} = Autogenesis.BuildMessages.list(build.id, limit: 60)
    msgs = Enum.reverse(newest_first)
    now = DateTime.utc_now()

    open =
      msgs
      |> Enum.with_index()
      |> Enum.filter(fn {m, i} ->
        from_host? = is_integer(m.user_id) and MapSet.member?(hosts, m.user_id)
        age_s = DateTime.diff(now, to_utc(m.inserted_at), :second)

        not from_host? and String.contains?(m.body || "", "?") and age_s > 3600 and age_s < 3 * 86_400 and
          not Enum.any?(Enum.drop(msgs, i + 1), fn later -> is_integer(later.user_id) and MapSet.member?(hosts, later.user_id) end)
      end)
      |> Enum.map(fn {m, _} ->
        %{id: m.id, from: m.actor_name || member_name(m.user_id), body: m.body, source: :chat}
      end)

    %{count: length(msgs), open_questions: open}
  rescue
    _ -> %{count: 0, open_questions: []}
  end

  defp to_utc(%DateTime{} = d), do: d
  defp to_utc(%NaiveDateTime{} = n), do: DateTime.from_naive!(n, "Etc/UTC")
  defp to_utc(_), do: DateTime.utc_now()

  defp member_name(uid) when is_integer(uid) do
    case Autogenesis.Repo.get(Autogenesis.Accounts.User, uid) do
      %Autogenesis.Accounts.User{} = u -> Autogenesis.Accounts.User.signature_name(u)
      _ -> "Someone"
    end
  end

  defp member_name(_), do: "Someone"

  # ── conditions (CARE-PLAN §2) ──────────────────────────────────────────────
  # The cache when it is today's; a refresh when the desk opens on a day the
  # sweeper hasn't reached yet (one provider round-trip, then cached).
  # MULTIDAY-PLAN §2: the window is the SPAN overlapping the next week (the
  # sweeper's refresh gate), so a weekend keeps its forecast on its Saturday.
  defp conditions_for(build, today) do
    cond do
      not Autogenesis.Occurrence.span_overlaps?(build, today, 7) -> %{}
      Autogenesis.Conditions.fresh?(build, today) -> Autogenesis.Conditions.for_build(build)
      true -> Autogenesis.Conditions.refresh(build, today)
    end
  rescue
    _ -> %{}
  end

  defp conditions_line(facts) do
    case Map.get(facts, :condition_lines, []) do
      [first | _] -> first
      _ -> nil
    end
  end

  defp conditions_detail(facts) do
    setting =
      case Map.get(facts, :setting) do
        s when s in ["outdoor", "indoor", "mixed"] -> "Setting: #{s}"
        _ -> nil
      end

    lines = Map.get(facts, :condition_lines, [])

    case {setting, lines} do
      {nil, []} -> nil
      {s, []} -> s
      {nil, ls} -> "Conditions: " <> Enum.join(ls, " · ")
      {s, ls} -> s <> " · Conditions: " <> Enum.join(ls, " · ")
    end
  end

  # ── rounds (ROUNDS-PLAN §2) ────────────────────────────────────────────────
  defp round_number(build) do
    length(Autogenesis.Epochs.list_snapshots(build.id, "internal")) + 1
  rescue
    _ -> 1
  end

  # ── needs (CARE-PLAN §1) ───────────────────────────────────────────────────
  # Everyone actually coming — no needs filter. `coming_rows/1` below narrows
  # further to the ones who declared a need, which is right for the needs
  # readers and wrong for anything else.
  defp attending_rows(rsvp_rows) when is_list(rsvp_rows) do
    Enum.filter(rsvp_rows, fn r ->
      Map.get(r, :status) in ["going", "maybe"] and Map.get(r, :approval) in [nil, "approved"] and
        (Map.get(r, :item_key) || "") == ""
    end)
  end

  defp attending_rows(_), do: []

  defp people_by_answer(rsvp_rows, names) when is_list(rsvp_rows) do
    rows = attending_rows(rsvp_rows)

    for status <- ["going", "maybe"], into: %{} do
      {status,
       rows
       |> Enum.filter(&(Map.get(&1, :status) == status))
       |> Enum.map(&Map.get(names || %{}, Map.get(&1, :member_key), "Guest"))}
    end
  end

  defp people_by_answer(_, _), do: %{"going" => [], "maybe" => []}

  defp coming_rows(rsvp_rows) do
    Enum.filter(rsvp_rows, fn r ->
      Map.get(r, :status) in ["going", "maybe"] and Map.get(r, :approval) in [nil, "approved"] and
        Autogenesis.Needs.any?(Map.get(r, :needs))
    end)
  end

  # The page decides what it asked for (Rsvp "needs"); a group the page did
  # not ask about never reaches the brief, the desk or the watchers.
  defp narrow_rows(rsvp_rows, ast) when is_list(rsvp_rows) do
    case Autogenesis.Rsvps.needs_mode(ast) do
      "both" ->
        rsvp_rows

      "none" ->
        Enum.map(rsvp_rows, &Map.put(&1, :needs, %{}))

      group ->
        Enum.map(rsvp_rows, fn r ->
          n = Autogenesis.Needs.normalize(Map.get(r, :needs)) |> Map.take([group, "note"])
          Map.put(r, :needs, if(n[group] in [nil, []], do: %{}, else: n))
        end)
    end
  end

  defp narrow_rows(rows, _ast), do: rows

  defp needs_counts(rsvp_rows) when is_list(rsvp_rows),
    do: rsvp_rows |> coming_rows() |> Enum.map(&Map.get(&1, :needs)) |> Autogenesis.Needs.aggregate()

  defp needs_counts(_), do: %{}

  defp needs_people(rsvp_rows, names) when is_list(rsvp_rows) do
    rsvp_rows
    |> coming_rows()
    |> Enum.map(fn r ->
      n = Autogenesis.Needs.normalize(Map.get(r, :needs))
      key = Map.get(r, :member_key)

      %{
        key: key,
        name: Map.get(names, to_string(key), "Guest"),
        status: Map.get(r, :status),
        dietary: n["dietary"] || [],
        access: n["access"] || [],
        note: n["note"]
      }
    end)
  end

  defp needs_people(_, _), do: []

  # member key → display name for the rows the brief names (hosts only).
  # ONE implementation, on Rsvps — this was a second copy of the same two
  # queries, and two copies of a lookup is how one surface starts calling
  # somebody "Guest" while another knows their name.
  defp names_for(build_id, keys), do: Autogenesis.Rsvps.member_names(build_id, keys)

  defp needs_line(facts) do
    case Autogenesis.Needs.summary(Map.get(facts, :needs, %{})) do
      nil -> nil
      s -> "Needs: #{s}"
    end
  end

  defp needs_detail(facts) do
    case Map.get(facts, :needs_people, []) do
      [] ->
        nil

      people ->
        lines =
          Enum.map(people, fn p ->
            keys = Enum.map(p.dietary ++ p.access, &Autogenesis.Needs.label/1) |> Enum.join(", ")
            note = if p.note, do: " (#{p.note})", else: ""
            "#{p.name}: #{keys}#{note}"
          end)

        "Needs (hosts only – never repeat a name with a need to the group): " <> Enum.join(lines, "; ")
    end
  end

  # ── facts from state (structural, never prose) ─────────────────────────────

  @doc false
  def unclaimed(state) when is_map(state) do
    state
    |> Enum.flat_map(fn
      {key, rows} when is_list(rows) and rows != [] ->
        maps = Enum.filter(rows, &is_map/1)

        case holder_field(maps) do
          nil ->
            []

          field ->
            open =
              maps
              |> Enum.filter(fn r -> blank?(Map.get(r, field)) and not truthy?(Map.get(r, "claimed")) end)
              |> Enum.map(&item_name/1)
              |> Enum.reject(&is_nil/1)

            if open == [], do: [], else: [{humanize(key), open}]
        end

      _ ->
        []
    end)
    |> Enum.sort_by(fn {_k, items} -> -length(items) end)
  end

  def unclaimed(_), do: []

  # SKELETON §1: the same shape as unclaimed/1 — [{list name, [item names]}]
  # — read off the declared pointer instead of guessed at. A quota row that
  # is short (2 needed, 1 in) counts as open, which the heuristic could not
  # express at all.
  # One entry per LIST (DAYS-AND-SLOTS-PLAN §B7: shifts and a bring list are
  # two rows on the desk, each named for its own list), in the page's order.
  # Each list under the name the host gave it (`Claims.list_names/2` – the
  # section that shows it), not its storage key (owner, Sep 30 2026).
  defp unclaimed_declared(claims) do
    claims
    |> Autogenesis.Claims.open()
    |> Enum.group_by(&(Map.get(&1, :list) || "list"), & &1.item)
    |> then(fn by_list ->
      claims
      |> Enum.uniq_by(&(Map.get(&1, :list) || "list"))
      |> Enum.flat_map(fn c ->
        list = Map.get(c, :list) || "list"

        case Map.get(by_list, list) do
          [_ | _] = open -> [{Map.get(c, :list_name) || humanize(list), open}]
          _ -> []
        end
      end)
    end)
  end

  defp holder_field(rows) when rows == [], do: nil

  defp holder_field(rows) do
    keys = rows |> Enum.flat_map(&Map.keys/1) |> Enum.uniq()
    Enum.find(@holder_fields, &(&1 in keys))
  end

  defp item_name(row) do
    Enum.find_value(~w(name title item label dish slot task), fn k ->
      case Map.get(row, k) do
        v when is_binary(v) and v != "" -> String.slice(v, 0, 40)
        _ -> nil
      end
    end)
  end

  defp expenses(ast, state) do
    case settlement_node(ast) do
      %{"expenses_source" => src} -> length(list_at(state, src))
      _ -> 0
    end
  end

  # WHO HAS NOT SEEN THE LAST CHANGE. nil when there has been no change to see
  # or everybody has looked — the watcher keys off that rather than on a count,
  # so "nobody outstanding" and "no change" are the same silence.
  #
  # `at` rides along because the concern's id is built from it: a NEW change
  # stamps a new watermark, which makes a new concern, which fires again. Same
  # discipline as the announce watcher's diff fingerprint.
  #
  # WHO HAS LOOKED IS NOT THE HOST'S (owner, Sep 19 2026). `unseen_change_for/3`
  # and `regulars_for/1` were read here and are gone, with the two desk rows
  # they fed (`Watchers.unseen_change/3`, `Watchers.drifted_regulars/3`) - see
  # the note in `watchers.ex` for the rule and what survives it. Nothing about
  # what a guest did with a MESSAGE reaches a host; what they ANSWERED still
  # does, which is why every chase fact below is untouched.

  # See the `pay_button` fact above: money collected through a link nothing on
  # the page records. Both halves, in one place, so the check row and the
  # `split` row cannot both raise on one page.
  defp active_pay_buttons(ast, state) do
    ast |> ui_nodes() |> Enum.filter(fn
      %{"type" => "PayButton", "visible_when" => "$state." <> key, "amount" => amount}
          when amount == "$state." <> key ->
        Autogenesis.ActionExecutor.condition_true?(amount, state)

      %{"type" => "PayButton"} -> true
      _ -> false
    end)
  end

  defp pay_nowhere?(buttons, state, build) do
    buttons != [] and Enum.all?(buttons, &(pay_link_of(&1, state) == "")) and
      Autogenesis.Payment.handles(build) == %{}
  rescue
    _ -> false
  end

  # The renderer's own read: the button's "link", else `$state.payment_link`.
  defp pay_link_of(node, state) do
    case Map.get(node, "link") || "$state.payment_link" do
      "$state." <> key -> state |> Map.get(key) |> then(&if(is_binary(&1), do: String.trim(&1), else: ""))
      link when is_binary(link) -> String.trim(link)
      _ -> ""
    end
  end

  defp settlement_node(ast) do
    ast
    |> ui_nodes()
    |> Enum.find(fn n -> n["type"] == "Settlement" end)
  end

  defp count_component_rows(ast, state, types) do
    ast
    |> ui_nodes()
    |> Enum.filter(fn n -> n["type"] in types end)
    |> Enum.map(fn n ->
      src = n["data_source"] || (n["collection"] && "$state." <> n["collection"])
      length(list_at(state, src))
    end)
    |> Enum.sum()
  end

  defp list_at(_state, nil), do: []

  defp list_at(state, path) when is_binary(path) do
    key = path |> String.trim() |> String.replace_prefix("$state.", "")

    case get_in_path(state, String.split(key, ".")) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp list_at(_, _), do: []

  defp get_in_path(v, []), do: v
  defp get_in_path(%{} = m, [h | t]), do: get_in_path(Map.get(m, h), t)
  defp get_in_path(_, _), do: nil

  defp ui_nodes(ast) do
    roots = [ast["screens"], ast["ui"]] |> Enum.reject(&is_nil/1)
    Enum.flat_map(roots, &walk/1)
  end

  defp walk(%{} = m) do
    here = if is_binary(m["type"]), do: [m], else: []
    here ++ Enum.flat_map(Map.values(m), &walk/1)
  end

  defp walk(list) when is_list(list), do: Enum.flat_map(list, &walk/1)
  defp walk(_), do: []

  # ── time ───────────────────────────────────────────────────────────────────

  defp next_and_days(build, today) do
    param = Map.get(build, :lifecycle_param)

    date =
      case Map.get(build, :lifecycle) do
        "dated" -> date_of(param)
        "recurring" -> is_binary(param) && Autogenesis.Occurrence.next(build, today)
        _ -> nil
      end

    case date do
      %Date{} = d -> {d, Date.diff(d, today)}
      _ -> {nil, nil}
    end
  end

  defp date_of(p) when is_binary(p) do
    case Date.from_iso8601(String.slice(p, 0, 10)) do
      {:ok, d} -> d
      _ -> nil
    end
  end

  defp date_of(_), do: nil

  # A REAL build gets the one answer (`Rsvps.close_reason/2`), which is where
  # cancelled, a finished series and an event that has simply happened all
  # live — this fact rides the `event` topic, so a host alert asking about
  # RSVPs closing must mean the same thing the page means. A SYNTHETIC build
  # (prompt_block and push_body hand the watchers a four-key map) keeps the
  # cheap reading it has always had: the fields it does carry.
  defp rsvp_open?(%Sandbox.Build{} = build, today), do: Rsvps.open?(build, today)

  defp rsvp_open?(build, today) do
    not (Map.get(build, :rsvp_closed) == true or Rsvps.deadline_passed?(Map.get(build, :rsvp_deadline), today))
  end

  defp spots_left(cap, headcount) when is_integer(cap) and cap > 0, do: max(cap - headcount, 0)
  defp spots_left(_, _), do: nil

  # ── platform reads ─────────────────────────────────────────────────────────

  # ONE DEFINITION (SHELL-PLAN §2). The home rail subtracts answers from this
  # same number to say "3 to answer", so it moved to Rsvps where the answers
  # live. The desk chasing three people while a card says two is the kind of
  # disagreement nobody ever tracks down.
  defp roster_size(build_id), do: Autogenesis.Rsvps.roster_size(build_id)

  # UX-AUDIT-5 M3: how a date-to-be-picked event's vote stands – who has
  # picked (`Scheduling.voters/1`, the home screen's own count) and the guest
  # list that hasn't (`Rsvps.not_voted_keys/2`, the Nudge's audience). Nil on
  # any other event, or a tbd page with neither instrument.
  defp voting_facts(%{lifecycle: "tbd"} = build) do
    case Autogenesis.Scheduling.voters(build) do
      {nil, _} -> nil
      {_instrument, voters} -> %{voted: MapSet.size(voters), not_voted: length(Rsvps.not_voted_keys(build.id, voters))}
    end
  end

  defp voting_facts(_build), do: nil

  # The day leading this round's vote: `%{date: Date, votes: n, next: n,
  # voters: n}` (`next` is the runner-up's count), or nil – no vote, nobody
  # has voted, or the round already has its day. Only the days still ahead
  # count; a day that passed while the vote was open is nobody's choice now.
  defp round_vote_facts(build, today) do
    with true <- Autogenesis.GroupPicks.round_vote?(build),
         {_first, _last} <- Autogenesis.Occurrence.tba_window(build, today),
         {:ok, ast} when is_map(ast) <- Jason.decode(build.raw_code || ""),
         %{collections: [collection | _]} <- Autogenesis.Scheduling.sources_for(ast),
         rows when is_list(rows) <- Autogenesis.Collections.list(build.id, collection) do
      ahead =
        Enum.filter(rows, fn r ->
          case Autogenesis.Occurrence.date_of(to_string(r["date"] || "")) do
            %Date{} = d -> Date.compare(d, today) != :lt
            _ -> false
          end
        end)

      voters = ahead |> Enum.map(&Autogenesis.Scheduling.voter_of/1) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()

      case ahead |> Enum.frequencies_by(& &1["date"]) |> Enum.sort_by(fn {d, n} -> {-n, d} end) do
        [{d, n} | rest] ->
          %{date: Autogenesis.Occurrence.date_of(d), votes: n, next: (match?([{_, _} | _], rest) && elem(hd(rest), 1)) || 0, voters: voters}

        [] ->
          nil
      end
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # Hosts on the roster who have not answered: the desk's "hasn't answered"
  # is about guests (UX-AUDIT-2 H3).
  # The row in hand, never re-read (CareSweepCostTest pins that).
  defp hosts_unanswered(build, rsvp_rows) do
    answered = MapSet.new(rsvp_rows, &to_string(Map.get(&1, :member_key)))
    build |> Autogenesis.Rsvps.host_keys() |> Enum.count(&(not MapSet.member?(answered, &1)))
  rescue
    _ -> 0
  end

  # DESK-PLAN §2: everybody on the roster who has not answered AT ALL, by name.
  #
  # MOVED TO `Rsvps.outstanding_people/2` (UX-AUDIT-8 M1). It was right here and
  # nowhere else, so `Rsvps.payload/5` – the RSVP block, the composer, the
  # chase sheet and the chat's audience picker – kept its own arithmetic over
  # the roster and disagreed with this list on every event with a host in it or
  # an invitation nobody had opened. One reader now answers all of them; this
  # stays as the name the desk calls it by.
  # WALK-LOG journey 4: the brief said "1 not responded" with no name, and the
  # one name near it was a guest's note – so Mimi told the host the wrong
  # person still owed an answer. A short list is named outright (hosts only,
  # like every name here); a long one stays a count and the look-up.
  @who_line_max 10

  defp who_line(facts) do
    unanswered = facts |> Map.get(:outstanding, []) |> Enum.map(&(Map.get(&1, :name) || "Guest"))
    maybe = facts |> Map.get(:people_by_answer, %{}) |> Map.get("maybe", [])

    parts =
      [
        unanswered != [] and length(unanswered) <= @who_line_max && "not responded – #{Enum.join(unanswered, ", ")}",
        maybe != [] and length(maybe) <= @who_line_max && "maybe – #{Enum.join(maybe, ", ")}"
      ]
      |> Enum.filter(&is_binary/1)

    if parts == [], do: nil, else: "Who: " <> Enum.join(parts, " · ")
  end

  defp outstanding_people(build, rsvp_rows, ast) do
    # F79 (Journey 65): somebody who answered a SESSION (one run, one class)
    # has answered the series – the desk offered "2 haven't answered" and a
    # Nudge for the two runners who had just said yes to the Wednesday run.
    # Read only on a page that takes session answers: every other event's
    # sweep stays one RSVP read.
    sessions =
      if Autogenesis.Rsvps.sessions?(ast),
        do: build.id |> Autogenesis.Rsvps.list_items() |> Enum.map(&to_string(&1.member_key)),
        else: []

    answered = MapSet.new(rsvp_rows, &to_string(Map.get(&1, :member_key))) |> MapSet.union(MapSet.new(sessions))
    Autogenesis.Rsvps.outstanding_people(build, answered)
  end

  defp last_blast(build) do
    case Autogenesis.AutomationLog.list_broadcasts(build.id, build.owner_id, 1) do
      [%{"detail" => %{"message" => msg}, "sent_at" => at} | _] ->
        %{message: String.slice(to_string(msg), 0, 80), ago: ago(at)}

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  defp ago(%DateTime{} = at) do
    mins = div(DateTime.diff(DateTime.utc_now(), at, :second), 60)

    cond do
      mins < 60 -> "#{max(mins, 1)} min ago"
      mins < 60 * 24 -> "#{div(mins, 60)}h ago"
      true -> "#{div(mins, 60 * 24)}d ago"
    end
  end

  defp ago(%NaiveDateTime{} = at), do: ago(DateTime.from_naive!(at, "Etc/UTC"))
  defp ago(_), do: "earlier"

  defp reminders(build_id) do
    auto = Autogenesis.Automations.list(build_id)

    (Map.get(auto, "reminders", []) ++ Map.get(auto, "scheduled", []) ++ Map.get(auto, "once", []))
    |> Enum.map(fn r -> r["label"] || r["summary"] || r["description"] || r["message"] end)
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.take(5)
  rescue
    _ -> []
  end

  # ── small helpers ──────────────────────────────────────────────────────────

  defp decode(json) when is_binary(json) and json != "" do
    case Jason.decode(json) do
      {:ok, %{} = ast} -> ast
      _ -> %{}
    end
  end

  defp decode(_), do: %{}

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(false), do: true
  defp blank?(s) when is_binary(s), do: String.trim(s) == ""
  defp blank?([]), do: true
  defp blank?(_), do: false

  defp truthy?(true), do: true
  defp truthy?(v) when is_binary(v), do: v in ~w(true yes 1)
  defp truthy?(n) when is_number(n), do: n != 0
  defp truthy?(_), do: false

  defp humanize(key) do
    key |> to_string() |> String.replace(~r/[_\-]+/, " ") |> String.trim()
  end
end
