class Build {
  final int id;
  // Owner user id (present on community payloads). Lets the client avoid
  // listing the viewer's own event among friends' ones.
  final int? ownerId;
  final String? title;
  final String? titleFont;
  final String? icon;
  final String? prompt;
  final String?
  rawCode; // Populated by build_detail (miniapp); null in launcher payloads.
  final String? updatedAt;
  final String role; // "owner" | "collaborator" | "viewer" (friend's page)
  final String? visibility;
  final bool offerFirstInvite;
  // Per-viewer pin (server-synced via the collaborator row). Floats an added
  // public app to the top of the Public tab.
  final bool pinned;
  // The viewer co-hosts this event (server list_builds): the rail offers them
  // the host tools the server lets them use.
  final bool isCohost;

  /// VIRTUAL-PLAN §1 — where the ATTENDEES are: 'in_person', 'virtual',
  /// 'hybrid', or null when the host has not said, which is every event that
  /// existed before the axis and behaves exactly as it did.
  final String? channel;

  /// The join link, already narrowed by the server for this viewer. Null when
  /// there is none AND when this viewer may not have it yet — [joinLocked]
  /// says which, and says what they can do about it ('rsvp' means answer,
  /// 'reveal' means wait).
  final String? joinUrl;
  final String? joinLocked;

  /// MEMORIES-PLAN §5 — this event reaches you as a MEMORY ONLY: you were on
  /// it when it happened and you are no longer, so the tile and the memory
  /// view are yours and the live page is not. Server-owned; false for
  /// everything the launcher lists.
  final bool memoryOnly;
  final int collaboratorCount;
  final String? status; // "generating" | "failed" | "ready" — from server

  /// UX-AUDIT-8 M2 — this failed build can be asked again, server-decided.
  /// Read by the deferred failure snackbar, which can fire long after the
  /// push that announced the failure, so it cannot rely on the in-memory
  /// flag that only ever described the most recent one.
  final bool retryable;
  // Declared multiplayer topology ("solo" | "shared_device" | "own_devices" |
  // "open_guests" | "roster_managed"); null until classified. Server-written.
  final String? subjectModel;
  // Paused-generation clarification (subject-model question). Non-null while
  // the server is waiting for the owner's one-tap answer:
  // {"kind": "subject_model", "options": [...], "best_guess": ..., "asked_at": ...}.
  final Map<String, dynamic>? pendingQuestion;
  // Subdomain slug + resolved public URL ("" until addressable) — drive the
  // page-visibility settings without an extra round-trip.
  final String? slug;
  final String? publicUrl;
  // Maker attribution. Present only when the payload carries an owner
  // public_user (the friends feed); null otherwise. Used to
  // sign Public-tab tiles instead of a (meaningless there) recency time.
  final String? authorSignatureName;
  final String? authorSignatureFont;
  final String? authorUsername;
  final String? authorHandle;
  // Maker/subject profile avatar (People cards). From the owner
  // public_user payload; null → the card renders a monogram.
  final String? authorIconEmoji;
  final String? authorIconUrl;
  // EVENTS PIVOT (time shapes) — all server-written, read-only here:
  //   lifecycle       "dated" | "recurring" | "tbd" |
  //                   null (unclassified)
  //   lifecycleParam  ISO date / cadence / target as a string
  //   lifecycleNext   ISO date the page counts toward (server-projected —
  //                   the rail never does cadence math); null = no river
  //                   position, the row docks instead
  //   lifecycleLabel  human cadence line ("Weekly · Thu"); recurring only
  //   pulse           the page's one declared headline stat, resolved
  //                   server-side against live state; null = platform data only
  final String? lifecycle;
  final String? lifecycleParam;
  final String? lifecycleNext;
  final String? lifecycleLabel;
  //   lifecycleEnd    SERIES-END: the declared last day of a repeat, or null
  //                   for one that runs until somebody calls it off
  //   ended           the platform's own answer to "is it over" — NOT the
  //                   same as today being past the end, because a weekly
  //                   ending on a Monday has no meeting left from the Friday
  //                   before. Server-projected, like lifecycleNext.
  final String? lifecycleEnd;
  final bool ended;
  final String? pulse;

  // ROUND-DAY-PLAN — a day that is not fixed, projected by the server:
  //   dayBy      'guests' (a vote) | 'host' (announced) where a day is still
  //              open; null where it is fixed
  //   dayTba     'week' | 'month' (a series' open round with no day yet) |
  //              'date' (a one-off its host will announce) | null
  //   roundEnds  ISO last day of that open round – where the rail puts the
  //              row, since it has no day of its own to sit on
  final String? dayBy;
  final String? dayTba;
  final String? roundEnds;

  // MULTIDAY-PLAN §2 — the span, projected by the server like lifecycleNext
  // so the app never works out for itself whether an event is still on:
  //   lastDay     ISO last day of an event that runs several days; null = one
  //               day. NOT lifecycleEnd, which is also a series' end.
  //   spanDay     [n, of] on a day inside a several-day event ("Day 2 of 3"),
  //               measured on the server's day at fetch; null outside it
  //   rangeLabel  "Fri, Oct 3 – Sun, Oct 5"; null on a one-day event
  //   over        the platform's "has it happened" (PagePhase `after`), which
  //               knows a trip is not over on day two. null = a payload that
  //               predates the field, read the old way (see [hasHappened]).
  final String? lastDay;
  final List<int>? spanDay;
  final String? rangeLabel;
  final bool? over;

  //   roundsClosed  MEMORIES-PLAN §5 (owner, Sep 16 2026): how many rounds of
  //                 a recurring series have CLOSED. null on anything that is
  //                 not recurring, and when the payload did not measure it.
  //   lastRoundOn   ISO day the latest closed round closed on — what dates a
  //                 running series' tile in the memories grid.
  final int? roundsClosed;
  final String? lastRoundOn;

  // ANNOUNCE-PLAN §3: called off. The row stays on the rail — the page, the
  // answers and the guest list are all still there — but nothing about it
  // counts down any more.
  final bool cancelled;

  // EVENTS FROM PEOPLE YOU KNOW (Sep 2026): a friend's (or a mutual's)
  // upcoming event the viewer has NOT joined, shown on the home rail as if
  // it were theirs with an obvious "from <name>" hint. Server-written by
  // list_friends_events:
  //   via          "friend" | "mutual"; null on the viewer's own/joined pages
  //   through      the mutual friend(s) the event reaches the viewer through
  //   shareToken   the token that IS the invite on a link event; null when
  //                the event is public (the id alone opens it)
  final String? via;
  final List<String> through;
  final String? shareToken;

  // HOST-PLAN §1: the viewer's OWN answer on this event, shipped on the
  // list_builds summary (server-read from the rsvps table, never page
  // state). null = not answered. Keys: status (going|maybe|no), plus_ones,
  // approval (null|pending|approved|declined).
  final Map<String, dynamic>? myRsvp;

  // UX-AUDIT-2 H4: the viewer told this event "no" (and was not checked in
  // at the door) – server-read by `Attendance.declined_many`. null on a
  // single-build refresh, which then falls back to the answer itself.
  final bool? declined;

  /// HIDE FROM MY MEMORIES (owner, Sep 25 2026): this viewer took the event
  /// out of their own memories gallery. Only theirs.
  final bool memoryHidden;

  /// REMOVE FOR GOOD (owner, Sep 27 2026): hidden, and never coming back –
  /// the Hidden memories page leaves it out too. Always beside [memoryHidden].
  final bool memoryRemoved;

  // UX-AUDIT-2 H5: the columns that close answers (the host's switch and the
  // deadline). After close the server takes only "no" and a withdrawal from a
  // guest, so the rail's menu offers only those.
  final bool rsvpClosed;
  final String? rsvpDeadline;

  /// Are new "going"/"maybe" answers closed? The deadline is inclusive: it
  /// closes the day AFTER (the server's `deadline_passed?`).
  bool rsvpClosedNow([DateTime? today]) {
    if (rsvpClosed) return true;
    final raw = rsvpDeadline;
    if (raw == null || raw.length < 10) return false;
    final d = DateTime.tryParse(raw.substring(0, 10));
    if (d == null) return false;
    final t = today ?? DateTime.now();
    return DateTime(t.year, t.month, t.day).isAfter(DateTime(d.year, d.month, d.day));
  }

  // SHELL-PLAN §5: how far along a "tbd" event's OWN scheduling decision is,
  // server-projected like everything else on this payload. null on every
  // event that is not deciding a date, and null on a single-build refresh
  // (a rename, a visibility change) which measures no aggregates at all —
  // the card falls back to its shape line rather than claiming a zero.
  //
  //   instrument  "date_poll" | "slot_grid" | null — WHICH thing settles it,
  //               or null when the page carries neither, which is the state
  //               where nobody can answer even if they wanted to.
  //   answered    distinct PEOPLE who have answered, never rows: both
  //               instruments store one row per (person, option).
  //   roster      how many there are to answer, so the card can compare.
  //               Not `outstanding` — that is the RSVP's subtraction, a
  //               different question whose number would silently pass for
  //               this one.
  final Map<String, dynamic>? scheduling;

  // SHELL-PLAN §2 — THE CARD'S OTHER THREE FACTS. Every one of these is
  // server-projected: the client never reads a location, never does the
  // arithmetic and never sees a name behind the numbers.
  //
  //   placeLine    the venue NAME, "Online", or "Place not set" — see
  //                Autogenesis.Place. Never a street, never coordinates and
  //                never the join link. null when the event's shape has no
  //                attendees to put anywhere (a pledge drive, a habit log),
  //                and the card then says nothing about a place.
  //   startTime    "HH:MM" in the ORGANIZER's day, exactly as the .ics reads
  //                it. Rendered in the viewer's own clock format.
  //   going        how many are coming, and
  //   outstanding  how many have not answered at all. null means the payload
  //                did not measure it (a single-build refresh — a rename, a
  //                visibility change), which is not the same as zero, and the
  //                card leaves the line alone rather than claiming everybody
  //                has answered.
  //   memoriesAt   when this event's album last changed (SHELL-PLAN §4). The
  //                viewer's own "last looked" lives on their profile; the
  //                badge is the comparison.
  final String? placeLine;
  final String? startTime;
  final int going;

  /// How many said maybe – so the rail never calls an event with people still
  /// deciding "All set" (WALK-LOG journey 3).
  final int maybe;
  final int? outstanding;
  final String? memoriesAt;

  /// THE MEMORY TILE'S COUNT (owner, Sep 29 2026): how many photos and files
  /// the album everybody sees holds – the album stamp the list already reads,
  /// so it trails a new photo by a few minutes. Null where the payload did not
  /// measure it (a single-event payload).
  final int? memoriesCount;

  /// True for a row that reached the rail through the people graph rather
  /// than membership — the viewer can open it, not manage it.
  bool get fromSomeoneYouKnow => via != null;

  Build({
    required this.id,
    this.ownerId,
    this.title,
    this.titleFont,
    this.icon,
    this.prompt,
    this.rawCode,
    this.updatedAt,
    this.role = 'owner',
    this.visibility = 'private',
    this.offerFirstInvite = false,
    this.pinned = false,
    this.isCohost = false,
    this.memoryOnly = false,
    this.channel,
    this.joinUrl,
    this.joinLocked,
    this.collaboratorCount = 0,
    this.status,
    this.retryable = false,
    this.subjectModel,
    this.pendingQuestion,
    this.slug,
    this.publicUrl,
    this.authorSignatureName,
    this.authorSignatureFont,
    this.authorUsername,
    this.authorHandle,
    this.authorIconEmoji,
    this.authorIconUrl,
    this.lifecycle,
    this.lifecycleParam,
    this.lifecycleNext,
    this.lifecycleLabel,
    this.lifecycleEnd,
    this.ended = false,
    this.pulse,
    this.dayBy,
    this.dayTba,
    this.roundEnds,
    this.lastDay,
    this.spanDay,
    this.rangeLabel,
    this.over,
    this.roundsClosed,
    this.lastRoundOn,
    this.cancelled = false,
    this.via,
    this.through = const [],
    this.shareToken,
    this.myRsvp,
    this.declined,
    this.memoryHidden = false,
    this.memoryRemoved = false,
    this.rsvpClosed = false,
    this.rsvpDeadline,
    this.placeLine,
    this.startTime,
    this.going = 0,
    this.maybe = 0,
    this.outstanding,
    this.memoriesAt,
    this.memoriesCount,
    this.scheduling,
  });

  // Read status first. Fall back to rawCode-based inference for any
  // payload that hasn't been updated yet — defensive, will never fire
  // once server + client are both on the new code.
  bool get isGenerating {
    if (status != null) return status == 'generating';
    return rawCode == null || rawCode!.isEmpty;
  }

  bool get failed {
    if (status != null) return status == 'failed';
    return rawCode == 'bad_code';
  }

  /// Generation is paused on a one-tap question ("who will use this app?").
  /// The tile shows a "needs your answer" state instead of the build spinner.
  bool get needsAnswer => isGenerating && pendingQuestion != null;

  factory Build.fromJson(Map<String, dynamic> json) {
    // Optional maker payload (public_user) on friends cards.
    final owner = json['owner'] as Map?;
    return Build(
      id: json['id'] as int,
      ownerId: json['owner_id'] as int?,
      title: json['title'] as String?,
      titleFont: json['title_font'] as String?,
      icon: json['icon'] as String?,
      prompt: json['prompt'] as String?,
      // rawCode is only populated when the server sends it (build_detail).
      // For launcher payloads (build_summary), it's absent.
      rawCode: json['raw_code'] as String?,
      updatedAt: json['updated_at']?.toString(),
      role: (json['role'] as String?) ?? 'owner',
      visibility: json['visibility'] as String? ?? 'private',
      offerFirstInvite: json['offer_first_invite'] == true,
      pinned: json['pinned'] as bool? ?? false,
      isCohost: json['is_cohost'] as bool? ?? false,
      memoryOnly: json['memory_only'] as bool? ?? false,
      channel: json['channel'] as String?,
      joinUrl: json['join_url'] as String?,
      joinLocked: json['join_locked'] as String?,
      collaboratorCount: json['collaborator_count'] as int? ?? 0,
      status: json['status'] as String?,
      retryable: json['retryable'] == true,
      subjectModel: json['subject_model'] as String?,
      pendingQuestion: json['pending_question'] is Map
          ? Map<String, dynamic>.from(json['pending_question'] as Map)
          : null,
      slug: json['slug'] as String?,
      publicUrl: json['public_url'] as String?,
      authorSignatureName: owner?['signature_name'] as String?,
      authorSignatureFont: owner?['signature_font'] as String?,
      authorUsername: owner?['username'] as String?,
      authorHandle: owner?['display_handle'] as String?,
      authorIconEmoji: owner?['profile_icon_emoji'] as String?,
      authorIconUrl: owner?['profile_icon_url'] as String?,
      lifecycle: json['lifecycle'] as String?,
      lifecycleParam: json['lifecycle_param'] as String?,
      lifecycleNext: json['lifecycle_next'] as String?,
      lifecycleLabel: json['lifecycle_label'] as String?,
      lifecycleEnd: json['lifecycle_end'] as String?,
      ended: json['ended'] == true,
      pulse: json['pulse'] as String?,
      dayBy: json['day_by'] as String?,
      dayTba: json['day_tba'] as String?,
      roundEnds: json['round_ends'] as String?,
      lastDay: json['last_day'] as String?,
      spanDay: _spanDayOf(json['span_day']),
      rangeLabel: json['range_label'] as String?,
      over: json['over'] is bool ? json['over'] as bool : null,
      roundsClosed: (json['rounds_closed'] as num?)?.toInt(),
      lastRoundOn: json['last_round_on'] as String?,
      cancelled: json['cancelled'] == true,
      via: json['via'] as String?,
      through: json['through'] is List
          ? (json['through'] as List).map((e) => e.toString()).toList()
          : const [],
      shareToken: json['share_token'] as String?,
      placeLine: json['place'] as String?,
      startTime: json['start_time'] as String?,
      // HEADS, as the event's own RSVP card counts them: a +1 is coming too.
      // The card said "4 going" while home said 3 (WALK-LOG Journey 37,
      // Found broken 5).
      going: (((json['rsvp_counts'] as Map?)?['headcount'] ?? (json['rsvp_counts'] as Map?)?['going']) as num?)?.toInt() ?? 0,
      maybe: ((json['rsvp_counts'] as Map?)?['maybe'] as num?)?.toInt() ?? 0,
      outstanding: (json['outstanding'] as num?)?.toInt(),
      memoriesAt: json['memories_at'] as String?,
      memoriesCount: (json['memories_count'] as num?)?.toInt(),
      myRsvp: json['my_rsvp'] is Map
          ? Map<String, dynamic>.from(json['my_rsvp'] as Map)
          : null,
      declined: json['declined'] is bool ? json['declined'] as bool : null,
      memoryHidden: json['memory_hidden'] == true,
      memoryRemoved: json['memory_removed'] == true,
      rsvpClosed: json['rsvp_closed'] == true,
      rsvpDeadline: json['rsvp_deadline']?.toString(),
      scheduling: json['scheduling'] is Map
          ? Map<String, dynamic>.from(json['scheduling'] as Map)
          : null,
    );
  }

  /// Which instrument settles this event's date, or null when it carries
  /// neither — and null when nothing was measured, which is why every reader
  /// must check [scheduling] itself before reading this as "carries neither".
  String? get schedulingInstrument => scheduling?['instrument'] as String?;

  /// Distinct PEOPLE who have answered the scheduling question.
  int get schedulingAnswered =>
      (scheduling?['answered'] as num?)?.toInt() ?? 0;

  /// How many there are to answer it.
  int get schedulingRoster => (scheduling?['roster'] as num?)?.toInt() ?? 0;

  /// The rail's placement rule (events pivot): a row with a server-projected
  /// next date lives in the river at that date; a STANDING page (ongoing,
  /// goal-without-deadline, and the pre-pivot shapeless) docks under Today;
  /// everything else with no date falls to the NO DATE YET section at the
  /// foot of the rail, off the spine. See `EventRail._isStanding`.
  DateTime? get nextDate =>
      lifecycleNext == null ? null : DateTime.tryParse(lifecycleNext!);

  /// ROUND-DAY-PLAN: the last day of a series' open round that has no day
  /// yet ("this week – day to be announced"), or null. The rail places the
  /// row there, labelled with the round rather than a day.
  DateTime? get roundEndsDate =>
      roundEnds == null ? null : DateTime.tryParse(roundEnds!);

  /// Does the host announce this event's date (rather than guests voting)?
  bool get dateAnnounced => dayTba == 'date';

  /// The declared last day of a repeat. A finished series has no nextDate,
  /// so this is what places it in time.
  DateTime? get endDate =>
      lifecycleEnd == null ? null : DateTime.tryParse(lifecycleEnd!);

  /// MULTIDAY-PLAN §2 — the last day of an event that runs several days, or
  /// null for one day. The server's `last_day`, never `lifecycleEnd` read
  /// directly: that column is a series' end too.
  DateTime? get lastDayDate =>
      lastDay == null ? null : DateTime.tryParse(lastDay!);

  bool get isMultiDay => lastDayDate != null;

  /// "Day 2 of 3" as its two numbers, or null. The server's count, so the
  /// app never does the span arithmetic.
  int? get spanDayNumber => spanDay?[0];
  int? get spanDayCount => spanDay?[1];

  static List<int>? _spanDayOf(dynamic raw) {
    if (raw is! List || raw.length != 2) return null;
    final n = raw[0], of = raw[1];
    if (n is! num || of is! num) return null;
    return [n.toInt(), of.toInt()];
  }

  /// There is a link to be at: virtual or hybrid. The one client-side reading
  /// of the question, mirroring `Autogenesis.Channel.online?/1`.
  bool get isOnline => channel == 'virtual' || channel == 'hybrid';

  /// There is a place to be at. Unsaid counts, which is what keeps every
  /// event built before the channel axis behaving exactly as it did.
  bool get isInPerson =>
      channel == null || channel == 'in_person' || channel == 'hybrid';

  /// WHICH DAY PLACES THIS EVENT IN THE PAST — its own day, or the day a
  /// finished series last met. One rule, because the rail's backwards half and
  /// the memories grid both order by it and must not disagree (MEMORIES §4).
  /// The epoch is the honest answer for a memory whose event never had a date:
  /// it sorts to the end rather than pretending to a day.
  ///
  /// A RUNNING series is dated by its most recent CLOSED round: its next date
  /// is still ahead, and a memory tile dated in the future would sort above
  /// every night that actually happened.
  DateTime get pastDay {
    final lastRound = isRunningSeries ? lastRoundDate : null;
    return lastRound ??
        nextDate ??
        endDate ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// The day the latest closed round of a series closed on, or null.
  DateTime? get lastRoundDate =>
      lastRoundOn == null ? null : DateTime.tryParse(lastRoundOn!);

  /// A recurring series that has not run its course. The server decides
  /// `ended`; this never asks whether a cadence has run out.
  bool get isRunningSeries => lifecycle == 'recurring' && !ended;

  /// HAS THIS ALREADY HAPPENED.
  ///
  /// One definition, used by the rail's past bucket, the memories wall and
  /// any copy that changes either side of the event, because two readings of
  /// "past" in the client is how a row lands on the archive wall under a
  /// sentence written for something that has not happened yet.
  ///
  /// MULTIDAY-PLAN §2: it reads the SERVER's answer (`over`, PagePhase's
  /// `after`) rather than comparing the start date with today. The old
  /// reading had a Fri–Sun trip "happened" on Saturday: off the river and
  /// onto the memories wall while everybody was still at the lake. `over`
  /// knows the shape — a declared last day, a trip's guessed end, a drive's
  /// deadline — and the app does not have to.
  ///
  /// The one thing the server cannot know is the viewer's own calendar day
  /// (it counts in UTC). So a row the server calls over stays on while its
  /// LAST day is still today or later on this device: west of Greenwich the
  /// server's day turns over in the evening, and tonight's dinner must not
  /// leave the river at 5 PM. That compares a server-given day with the
  /// device's day; it never works out a span.
  ///
  /// A payload without `over` (one that predates it) reads the old way.
  bool hasHappened([DateTime? today]) {
    return dayIsOver(
      memoryOnly: memoryOnly,
      over: over,
      first: nextDate,
      last: lastDayDate,
      ended: ended,
      today: today,
    );
  }

  /// [hasHappened] for a surface holding the build as a MAP rather than a
  /// [Build] (the guest screen, the event's own chrome) — the same rule, so
  /// the two cannot disagree about one event.
  static bool dayIsOver({
    bool memoryOnly = false,
    required bool? over,
    required DateTime? first,
    DateTime? last,
    bool ended = false,
    DateTime? today,
  }) {
    if (memoryOnly) return true;
    final now = today ?? DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    if (first == null) return ended;
    final o = over;
    if (o == null) return first.isBefore(day);
    // THE PLATFORM'S ANSWER, EXCEPT ABOUT THIS VIEWER'S OWN DAY. `over` is
    // measured in the EVENT's day (`Occurrence.event_today`) and knows what a
    // date comparison cannot – a trip is not over on day one, a series ends
    // when its clamp runs out, a drive is measured against its target. What it
    // cannot know is where the person reading it is standing, and a day is a
    // place: the same instant is two dates either side of midnight.
    final end = last ?? first;
    final endDay = DateTime(end.year, end.month, end.day);
    // Behind this viewer: it has happened for them, whatever the flag says.
    // (`over: false` used to return false out of hand here, which kept
    // yesterday's event under TODAY all morning east of Greenwich.)
    if (endDay.isBefore(day)) return true;
    // Still ahead of them: the platform's word, which may be over for a
    // reason no date carries.
    if (endDay.isAfter(day)) return o;
    // It is TODAY where they are – not over yet, whatever the server's day
    // has already turned to. This is the evening west of the event's zone.
    return false;
  }

  /// IS THIS ON TODAY — the rail's TODAY block. A dated row sits there on its
  /// own day and, for an event that runs several days, on EVERY day of the
  /// span: it has started (its first day is today or earlier) and the
  /// platform does not call it over. One-day rows read exactly as before:
  /// their first day is their only day.
  bool isOnToday([DateTime? today]) {
    final next = nextDate;
    if (next == null) return false;
    final now = today ?? DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    if (DateTime(next.year, next.month, next.day).isAfter(day)) return false;
    return !hasHappened(today);
  }

  /// IS THIS IN THE MEMORIES GRID — [hasHappened], plus ONE shape it cannot
  /// see: a recurring series that is still running and has at least one
  /// closed round (MEMORIES-PLAN §5, owner Sep 16 2026).
  ///
  /// THE RAIL AND THE GRID DELIBERATELY DIFFER ON THAT ONE SHAPE, and nowhere
  /// else. A running series has a next date ahead, so by the rail's rule
  /// ([hasHappened]) it is coming — and it is: it stays in the river as the
  /// live event. Its closed rounds are nights that already happened, so the
  /// grid holds them too, as ONE tile with the rounds inside it rather than a
  /// tile per round. When the series ends it leaves the rail and the tile
  /// simply stays; when a host extends an ended series it comes back to the
  /// rail and the tile is unchanged. Everything else still reads one rule, so
  /// the rail and the grid cannot disagree about a dated event.
  ///
  /// The grid (and anything asking "is it in memories") calls this; the rail
  /// buckets by [hasHappened]'s rule and never by this.
  ///
  /// UX-AUDIT L5: A CALLED-OFF EVENT IS NOT A MEMORY — for a guest. It sat on
  /// everyone's wall as a "Called off" tile beside the nights that happened,
  /// while the server's own memory lists (`Memberships`, `PublicMemories`)
  /// already left it out. It stays on the wall for its HOSTS only: once its
  /// day passes it leaves the rail too, and this is where they find it to put
  /// it back on or run it again.
  ///
  /// UX-AUDIT-2 H4: A "NO" IS NOT A NIGHT YOU HAD. An event this person
  /// declined (and was not checked in at) is not on their wall – the same
  /// rule the server's public memories and friends' alerts follow.
  bool inMemories([DateTime? today]) {
    final host = role == 'owner' || isCohost;
    if (cancelled && !host) return false;
    if (!host && (declined ?? myRsvp?['status'] == 'no')) return false;
    return hasHappened(today) || (isRunningSeries && (roundsClosed ?? 0) > 0);
  }
}
