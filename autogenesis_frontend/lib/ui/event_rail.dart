import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../models/build.dart';
import '../models/rail_occasion.dart';
import '../widgets/centered_content.dart';
import '../widgets/event_artwork.dart';
import '../widgets/mimi_ui.dart';
import 'event_lines.dart';
import 'memories_grid.dart';
import '../widgets/house_palette.dart';

/// EVENTS PIVOT — the home rail: the platform home as a date-spined agenda
/// ("river") instead of an app grid. Placement is decided entirely by
/// server-projected platform data (Build.lifecycleNext / lifecycle — the
/// client never does cadence math):
///
///   * pages with a next date (dated, recurring, goal-with-deadline) are
///     river rows under a date rail — TODAY first, then forward in time;
///   * STANDING pages (`_isStanding`: goal-without-deadline and the pre-pivot
///     shapeless) DOCK beneath the Today block, rendered once — never repeated
///     down the rail — and collapse past three. `ongoing` was the third and
///     the shape is gone (AFTER-PLAN, Sep 17 2026); its rows migrated to
///     `recurring` with no cadence, which has no next date and so reads as
///     NO DATE YET below — correctly, because a repeat with no rhythm is an
///     event waiting on a fact its host has to supply;
///   * every other dateless page — "tbd", and any shape whose parameter is
///     still missing — falls to the NO DATE YET section at the foot, off the
///     spine. (SHELL-PLAN §1 still says tbd pins above Today; §5 later in the
///     same doc moved it to the end and gave the reason.)
///   * dated pages whose day has passed fold into one "Past events" row.
///
/// The right-side chip is down to ONE state — see `_chip`, which records
/// where the other five went. Everything else (pulse, cadence, ownership)
/// lives in the card's own named lines, built from platform-known data plus
/// the page's one declared pulse line.
class EventRail extends StatefulWidget {
  final List<Build> builds;
  final bool hasBuildList;

  /// COLD-START-PLAN §1 — the occasions this person's rail was prefilled
  /// with. They are NOT builds and are never turned into one here: each is a
  /// real date and a template, and [onStartOccasion] is what opens it.
  /// Empty for a country the server's table cannot speak to, which is the
  /// correct answer there and leaves the rail exactly as it was.
  final List<RailOccasion> occasions;

  /// Tapping an occasion. Clones its template with the day already set —
  /// after that it is an ordinary event, so the rail hands it back to the
  /// host and does nothing else.
  final void Function(RailOccasion)? onStartOccasion;

  /// Deleting one, per person, like any other row on the rail.
  final void Function(RailOccasion)? onDismissOccasion;

  final void Function(Build) onOpen;
  final void Function(Build)? onShareInvite;
  final VoidCallback onCreate;

  /// SHELL-PLAN §3 — answering from the card. `status` is going | maybe | no
  /// | clear and nothing else: plus-ones, the event's own questions, needs
  /// and transport all stay on the page, because a rail row is an ANSWER and
  /// the Going step is a conversation.
  ///
  /// Only ever called for a row the viewer is a MEMBER of. A friend's event
  /// rides this rail too, and answering one is JOINING it — which means the
  /// approval copy, the capacity and the questions the host wants asked, none
  /// of which belong on a row. Those cards open the event instead.
  final void Function(Build, String)? onAnswer;

  final void Function(Build)? onAnswerQuestion;
  final void Function(Build)? onDelete;

  /// Owner edit (title + emoji sheet). Shown as the hover pencil / a
  /// long-press menu entry on rows the person owns.
  final void Function(Build)? onEdit;

  /// Per-page unread count (alerts + chat) for the row badge — the same
  /// signal the old launcher tiles carried. null = no badges.
  final int Function(Build)? unreadFor;

  /// HOME NEEDS (owner, Sep 27 2026) – THE EVENT'S GAP, on its own card: what
  /// the event is still missing ("No time yet", "Still no place"), the desk's
  /// own words. Never "nobody invited": a link handed round a group chat is an
  /// invite the platform cannot see. A fact about the event, so it is drawn with the
  /// event at every width rather than as a Waiting on you row. Null = none.
  final String? Function(Build)? gapFor;

  /// Tapping the gap: the host goes straight to where it is filled.
  final void Function(Build)? onGap;

  /// Something on this event is waiting on the host – a red dot on its
  /// picture. The DEVICE home's signal only: there is no side column there,
  /// and the card is the thing you tap. A dot, never a number (owner, Sep 24
  /// 2026: no counts on cards). The wide home passes null – its Waiting on
  /// you column says it.
  final bool Function(Build)? needsYouFor;

  /// How long a still-building page has been building ("0:42"), from the host,
  /// which owns the clock and the one-second tick. A wait with no clock reads
  /// as a wait with no end. Empty string = nothing to show.
  final String Function(Build)? elapsedFor;

  /// ARCHIVE-PLAN §1: one past event's tile — `card` (an SVG), or `photo` (a
  /// URL), plus the occasion's own colours. Null while it is still on its way,
  /// and for an event with no artwork, which the wall draws as its emoji.
  final Map<String, dynamic>? Function(Build)? archiveArtFor;


  /// Asks the host to fetch the tiles for these ids. Called when somebody
  /// opens the past-events fold and not before — the wall is images, and the
  /// river is text.
  final void Function(List<int>)? onNeedArchiveArt;

  /// DOES THE RAIL DRAW THE CREATE PILL?
  ///
  /// False on desktop, where the host puts the action in the top row beside
  /// the avatar instead. A floating pill is a device idiom — it exists
  /// because the top of a device is a reach away and the bottom is not, and
  /// on a desktop it buys nothing while floating over the cards it is meant
  /// to sit beside. The rail keeps drawing it below that width, where it is
  /// the right thing.
  final bool showCreate;

  /// Host-owned scroll controller so the shell's wordmark tap-to-top works.
  final ScrollController? controller;

  /// WIDE mode (desktop): the river keeps the left column and the always-on
  /// (docked) pages move to a right sidebar — the rail fills the real estate
  /// instead of floating in it, and standing pages stop costing the river
  /// vertical space.
  final bool wide;

  const EventRail({
    super.key,
    required this.builds,
    this.hasBuildList = true,
    this.occasions = const [],
    this.onStartOccasion,
    this.onDismissOccasion,
    required this.onOpen,
    this.onShareInvite,
    required this.onCreate,
    this.showCreate = true,
    this.onAnswer,
    this.onAnswerQuestion,
    this.onDelete,
    this.onEdit,
    this.unreadFor,
    this.gapFor,
    this.onGap,
    this.needsYouFor,
    this.elapsedFor,
    this.archiveArtFor,
    this.onNeedArchiveArt,
    this.controller,
    this.wide = false,
    this.header,
    this.title,
    this.titleSize,
  });

  /// Drawn above the river and scrolled with it.
  final Widget? header;

  /// "Your events", with the count of what is coming beside it. The rail
  /// draws it so the count comes from the same rules that place the rows.
  final String? title;
  final double? titleSize;

  @override
  State<EventRail> createState() => _EventRailState();
}

class _EventRailState extends State<EventRail> {
  bool _dockExpanded = false;

  /// The device create button, hidden while the rail scrolls down.
  bool _createShown = true;

  /// WHICH ROW WEARS THE COVER, decided once per paint and read by every row
  /// builder so the answer cannot differ between the three places rows are
  /// made (today, the docked block, the forward river).
  ///
  /// Imminence, with a fallback: the soonest DATED row, else the first row
  /// the rail will draw at all. An undated event is often the most ACTIVE
  /// thing on the rail, but it is not the most imminent — it has no day yet
  /// — so it only takes the cover when nothing dated exists. The
  /// fallback matters more than it looks: it is the p10 rail, one standing
  /// event and nothing else, which is exactly the case a rail of tiles turns
  /// into a to-do list.
  int? _coverId;

  static const _dows = EventLines.dows;
  static const _months = [
    'JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN',
    'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC',
  ];

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// THE RAIL ASKS FOR ITS OWN ARTWORK, once per set of rows.
  ///
  /// It used to ask only when somebody opened the past-events fold, because
  /// the artwork was the memories wall's and the wall was the only thing that
  /// drew it. Now every card wears it, so the rail asks on the way in — the
  /// same shape `MemoriesScreen` uses, post-frame and by id, and the host
  /// caches by id so a rail that repaints for any other reason is free.
  ///
  /// DELIBERATELY NOT ON THE LIST PAYLOAD. Composing an event's artwork means
  /// decoding its AST and rendering an SVG per row, and `list_builds` is on
  /// the path of every rail paint in the product. The rail's first paint must
  /// never wait on that: the cards draw their fallback mark immediately and
  /// the artwork arrives underneath them.
  Set<int> _askedArt = {};

  void _askForArt() {
    // A building event is asked for too (MEDIA-AUDIT U1): its drawing is
    // chosen seconds into the build, and the row shows it the moment it is
    // there. One that has none yet comes back empty, and the `build_artwork`
    // push asks again when it lands.
    final ids = widget.builds
        .where((b) => !b.failed)
        .map((b) => b.id)
        .toSet();

    final fresh = ids.difference(_askedArt);
    if (fresh.isEmpty) return;
    // ACCUMULATE rather than replace: an id that left the rail and came back
    // is already cached on the host, and re-asking for it is a round trip
    // that can only return what the client is holding.
    _askedArt = {..._askedArt, ...fresh};

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onNeedArchiveArt?.call(fresh.toList());
    });
  }

  @override
  void initState() {
    super.initState();
    _askForArt();
  }

  @override
  void didUpdateWidget(covariant EventRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A NEW ROW, not a new count. An event replaced by another with the same
    // list length is the case a length check misses, and it is exactly what a
    // fork or a delete-then-create looks like from here.
    _askForArt();
  }

  @override
  Widget build(BuildContext context) {
    final today = _today;

    // In-flight builds (generating / awaiting the one-tap answer) surface at
    // the very top — they are what the user just did. FAILED builds never
    // render: a failure is a snackbar at the moment it happens (the host
    // also filters and prunes them; the skip here is defense in depth).
    final inFlight = <Build>[];
    // NO DATE YET — an event whose shape orbits a time it has not got yet.
    // See `_isStanding` for the line between this and the dock, and the
    // section at the foot of the rail for how it is drawn.
    final undated = <Build>[];
    final river = <Build>[]; // has a next date >= today
    final docked = <Build>[]; // STANDING pages — see `_isStanding`
    // ROUND-DAY-PLAN: a series whose day changes, and this round has none
    // yet. It IS happening this week, so it belongs on the spine rather than
    // in NO DATE YET – at the end of the round's days, under the round's
    // name ("THIS WEEK"), because it is not on any one of them yet.
    final openRounds = <Build>[];

    for (final b in widget.builds) {
      if (b.failed) continue;
      if (b.isGenerating) {
        inFlight.add(b);
        continue;
      }
      // MEMORIES-PLAN §5: an event you were at and are no longer on is PAST by
      // definition, whatever its dates say. Bucketed before the date rules
      // because a standing page you were removed from has no next date and
      // would otherwise dock under Today as if you could still open it.
      // `Build.hasHappened` is the rule the branches below read, in one
      // place, so the copy on a confirm dialog cannot read the rail
      // differently.
      if (b.memoryOnly) continue;
      final next = b.nextDate;
      // A DECLARED "not settled yet" outranks any date still projected onto
      // the row. The host has said the day is open; the rail must not place
      // it on the spine because a stale projection outlived the declaration.
      if (b.lifecycle == 'tbd') {
        undated.add(b);
      } else if (next == null && b.roundEndsDate != null && !b.ended) {
        openRounds.add(b);
      } else if (next != null && !b.hasHappened(today)) {
        // MULTIDAY-PLAN §2: on the river until the platform says it is OVER,
        // not until its first day passes – a Fri–Sun trip is still coming
        // (it is happening) on Saturday. `isOnToday` puts it under TODAY.
        river.add(b);
      } else if (next != null) {
        // A dated page whose day has passed: behind the memories door.
      } else if (b.ended) {
        // SERIES-END: a repeat that has run its course. It has no next date,
        // so without this it would fall through to the DOCK below and sit
        // under Today beside the standing pages — the opposite of what
        // finishing means. The server decides `ended`; the client never asks
        // whether a cadence has run out.
      } else if (_isStanding(b)) {
        docked.add(b);
      } else {
        // A SHAPE THAT WANTS A DATE AND HAS NOT GOT ONE. This was the `else`
        // above, and being the catch-all is what made it wrong: everything
        // the four tests above did not claim landed on the standing shelf,
        // where the first row is labelled TODAY — a true sentence about a
        // planner ("in effect scheduled for today, every day") and a false
        // one about a band practice with no night picked yet. The test is
        // positive now and this is the remainder, which is the honest place
        // for a dated event with no day and a series with no cadence.
        undated.add(b);
      }
    }

    final suggestions = widget.occasions.where((o) => o.day != null && !o.day!.isBefore(today)).toList()
      ..sort((a, b) => a.day!.compareTo(b.day!));

    river.sort((a, b) => a.nextDate!.compareTo(b.nextDate!));
    // Standing pages: most-recently-touched first — the same recency order
    // the old launcher led with, so the pages someone actually lives in
    // float to the top of the dock instead of arbitrary insertion order.
    docked.sort((a, b) => (b.updatedAt ?? '').compareTo(a.updatedAt ?? ''));

    // TODAY is every row that is ON today: its own day, or any day of a
    // several-day event's span (`Build.isOnToday`). The rest run forward.
    final todayRows = river.where((b) => b.isOnToday(today)).toList();
    final laterRows = river.where((b) => !b.isOnToday(today)).toList();

    final dockVisible = _dockExpanded ? docked : docked.take(3).toList();

    // In RENDER order, which changed when the undated rows moved to the end:
    // today, then the river, then the standing rows inside today, and only
    // then anything with no date yet.
    _coverId = (todayRows.isNotEmpty
            ? todayRows.first
            : laterRows.isNotEmpty
                ? laterRows.first
                : dockVisible.isNotEmpty
                    ? dockVisible.first
                    : undated.isNotEmpty
                        ? undated.first
                        : null)
        ?.id;

    // The next real event leads. Remaining events keep their date order,
    // with open rounds after that day's events and undated events last.
    final later = <_LaterRow>[];
    Widget todayBlock(BuildContext c) => _dateBlockText(c, 'TODAY', null);
    for (final b in todayRows) {
      if (b.id != _coverId) later.add(_LaterRow(block: todayBlock, row: (c) => _pageRow(c, b, flat: true)));
    }
    for (final b in dockVisible) {
      if (b.id != _coverId) later.add(_LaterRow(block: todayBlock, row: (c) => _pageRow(c, b, flat: true)));
    }
    if (docked.length > 3) {
      later.add(_LaterRow(
        row: (c) => _expanderRow(
          c,
          _dockExpanded ? 'Show fewer' : '+${docked.length - 3} more',
          () => setState(() => _dockExpanded = !_dockExpanded),
        ),
      ));
    }
    for (final e in _riverEntries(laterRows, openRounds)) {
      if (e.buildId != null && e.buildId == _coverId) continue;
      final noun = e.roundNoun;
      later.add(_LaterRow(
        block: noun != null ? (c) => _roundLabel(c, noun, e.date, today) : (c) => _dateLabel(c, e.date, today),
        row: e.row,
      ));
    }
    for (final b in undated) {
      if (b.id != _coverId) later.add(_LaterRow(block: (c) => _undatedBlock(c), row: (c) => _pageRow(c, b, flat: true)));
    }

    Build? lead;
    for (final b in [...todayRows, ...laterRows, ...dockVisible, ...undated]) {
      if (b.id == _coverId) {
        lead = b;
        break;
      }
    }
    final coming = todayRows.length + laterRows.length + docked.length + openRounds.length + undated.length;

    final children = <Widget>[
      if (widget.header != null) widget.header!,
      if (widget.title != null)
        Padding(
          padding: EdgeInsets.fromLTRB(6, 0, 6, widget.wide ? 6 : 12),
          // WIDE: the house column title (MimiColumnTitle), the same line as
          // the column beside it (owner, Sep 27 2026). A device has one
          // column and keeps its own heading.
          child: widget.wide
              ? MimiColumnTitle(widget.title!, hint: coming > 0 ? '$coming coming up' : null)
              : MimiHeading(
                  widget.title!,
                  size: widget.titleSize,
                  hint: coming > 0 ? '$coming coming up' : null,
                ),
        ),
      for (final b in inFlight) _inFlightRow(context, b),
      if (inFlight.isNotEmpty) _railGap(),
      if (lead != null) _pageRow(context, lead),
      if (widget.hasBuildList && widget.builds.isEmpty) _FirstEventCard(onCreate: widget.onCreate),
      if (later.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.fromLTRB(6, 22, 6, 10),
          child: MimiHeading('Later'),
        ),
        _laterCard(context, later),
      ],
      if (suggestions.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.fromLTRB(6, 22, 6, 10),
          child: MimiHeading('Try a template'),
        ),
        _laterCard(context, [
          for (final o in suggestions)
            _LaterRow(block: (c) => _dateLabel(c, o.day!, today), row: (c) => _occasionRow(c, o, flat: true)),
        ]),
      ],
      // Clearance for the floating create pill, where there is one. It floats
      // precisely so it does NOT take this height off the agenda on a device
      // — the last card scrolls out from under it instead.
      SizedBox(height: widget.showCreate ? 96 : 24),
    ];

    // The SPINE lives inside each row's date gutter now (see _railRow):
    // every row paints its own segment, and a row that carries a date label
    // starts its segment BELOW the label — the line stops to respect the
    // date, then flows on through the rows beneath, like the mock.
    final riverColumn = ListView(
      controller: widget.controller,
      physics: const AlwaysScrollableScrollPhysics(),
      // 6 on top: the title's first line sits where the side column's first
      // title does (measured in the running app, Sep 24 2026).
      padding: const EdgeInsets.fromLTRB(12, 6, 16, 12),
      children: children,
    );

    // One river at every width — the always-on sidebar is retired (its
    // builders stay below as plumbing). Wide simply gets the wider column
    // the host provides.
    // The scroll direction drives the create button: down hides it, up or the
    // top brings it back.
    final Widget body = !widget.showCreate
        ? riverColumn
        : NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n.depth != 0) return false;
              bool? show;
              if (n is UserScrollNotification) {
                if (n.direction == ScrollDirection.reverse) show = false;
                if (n.direction == ScrollDirection.forward) show = true;
              }
              if (n.metrics.pixels <= n.metrics.minScrollExtent) show = true;
              if (show != null && show != _createShown) {
                setState(() => _createShown = show!);
              }
              return false;
            },
            child: riverColumn,
          );

    // THE COLUMN CAPS ITSELF, at every width (a no-op on a device, where the
    // window is narrower than the cap). Capping HERE rather than per card is
    // what keeps the floating create pill with the cards: it is positioned
    // against this Stack, so a card cap alone would leave it stranded out at
    // the column's right edge with nothing under it.
    //
    // Left-aligned, never centred — the top row above shares this column's
    // left edge, and that alignment is the frame.
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kRailColumnMax),
        child: Stack(
          children: [
            body,
        // CREATE, FLOATING — SHELL-PLAN §1 puts it at the bottom, and it
        // stays FLOATING rather than becoming a bar in its own band.
        //
        // The mock draws a full-width pill inside a twenty-pixel strip at the
        // foot of the screen. That strip is real height taken off the agenda
        // on every phone, and this rail's whole budget is about four cards —
        // so the bar would cost most of a card, permanently, to say what a
        // pill already says. It is also the one element in that design that
        // reaches into the frame instead of sitting on top of it, and the
        // frame is not this pass's to move.
        //
        // So: the button keeps its corner while the list scrolls out from
        // under it (see the 96px of clearance at the end of `children`).
        //
        // JUST THE PLUS, IN THE TOP-ROW BUTTON'S COLOURS (owner, Sep 25
        // 2026): the grey ground and blue ink of the wide home's Create event,
        // so it is one button at every width, and the "+" alone is enough
        // context on a device. It gets out of the way while you scroll down
        // the rail and comes back when you scroll up or reach the top.
            if (widget.showCreate)
              Positioned(
              right: 16,
              bottom: 24,
              child: IgnorePointer(
                ignoring: !_createShown,
                child: AnimatedSlide(
                  offset: _createShown ? Offset.zero : const Offset(0, 1.6),
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  child: AnimatedOpacity(
                    opacity: _createShown ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Tooltip(
                      message: 'Create event',
                      // The home's one main action: the sky fill (owner,
                      // Sep 28 2026), as Create event in the wide top row.
                      child: Material(
                        color: context.house.sky,
                        shape: const CircleBorder(),
                        elevation: 6,
                        shadowColor: Colors.black.withValues(alpha: 0.35),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: widget.onCreate,
                          child: SizedBox.square(
                            dimension: 56,
                            child: Icon(Icons.add, size: 26, color: context.house.onSky),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }


  // ---- river assembly ------------------------------------------------------

  /// THE LATER CARD: one white card, a row per event, split by hairlines,
  /// each row led by its date block. The house card (DESIGN-SYSTEM rule 6):
  /// one card per group, rows inside it never separately bordered.
  Widget _laterCard(BuildContext context, List<_LaterRow> rows) {
    final hairline = context.house.divider;
    return Container(
      decoration: context.house.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: hairline),
            Builder(builder: (c) {
              final block = rows[i].block;
              if (block == null) return rows[i].row(c);
              return Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: SizedBox(width: 48, child: block(c)),
                  ),
                  Expanded(child: rows[i].row(c)),
                ],
              );
            }),
          ],
        ],
      ),
    );
  }

  /// A date block's two lines ("TODAY" alone, or "SEP" over "29").
  Widget _dateBlockText(BuildContext context, String top, String? day) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          top,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: MimiType.label,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
            color: day == null ? cs.onSurface : cs.onSurfaceVariant,
          ),
        ),
        if (day != null)
          Text(day, style: mimiHeaderStyle(TextStyle(fontSize: MimiType.heading, fontWeight: FontWeight.w800, color: cs.onSurface, height: 1.1))),
      ],
    );
  }

  /// No date yet, said in the date's own place – the row's line then says
  /// whose move it is ("Picking a day", "Date to be announced").
  Widget _undatedBlock(BuildContext context) => _dateBlockText(context, 'NO\nDATE', null);

  /// THIS WEEK / THIS MONTH, in the gutter where a day would go – two short
  /// lines, so it fits the date column the way "THU / 3" does. The round is
  /// named by its OWN window, not the calendar's (walk, Journey 16: November's
  /// round read "THIS MONTH" on Oct 30): NEXT MONTH, or IN / DEC further out;
  /// NEXT WEEK for a week that hasn't started.
  Widget _roundLabel(BuildContext context, String noun, DateTime ends, DateTime today) {
    final String top;
    final String bottom;
    if (noun == 'month') {
      final ahead = (ends.year - today.year) * 12 + ends.month - today.month;
      top = ahead <= 0 ? 'THIS' : (ahead == 1 ? 'NEXT' : 'IN');
      bottom = ahead <= 1 ? 'MONTH' : _months[ends.month - 1];
    } else {
      final day = DateTime(today.year, today.month, today.day);
      top = DateTime(ends.year, ends.month, ends.day).difference(day).inDays < 7 ? 'THIS' : 'NEXT';
      bottom = 'WEEK';
    }
    final cs = Theme.of(context).colorScheme;
    final style = TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.6,
      color: cs.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(top, style: style),
          Text(bottom, style: style),
        ],
      ),
    );
  }

  List<_RiverEntry> _riverEntries(
    List<Build> builds,
    List<Build> openRounds,
  ) {
    final entries = <_RiverEntry>[
      for (final b in builds)
        _RiverEntry(
          date: b.nextDate!,
          buildId: b.id,
          row: (context) => _pageRow(context, b, flat: true),
        ),
      for (final b in openRounds)
        _RiverEntry(
          date: b.roundEndsDate!,
          buildId: b.id,
          roundNoun: b.dayTba == 'month' ? 'month' : 'week',
          row: (context) => _pageRow(context, b, flat: true),
        ),
    ];

    // An open round follows the dated events on its final day.
    entries.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      return (a.roundNoun == null ? 0 : 1).compareTo(b.roundNoun == null ? 0 : 1);
    });

    return entries;
  }

  Widget _occasionRow(BuildContext context, RailOccasion o, {bool flat = false}) {
    return _RailOccasionRow(
      occasion: o,
      flat: flat,
      wide: widget.wide,
      onStart: widget.onStartOccasion == null
          ? null
          : () => widget.onStartOccasion!(o),
      onDismiss: widget.onDismissOccasion == null
          ? null
          : () => widget.onDismissOccasion!(o),
      // THE SAME GESTURE AS THE ROW ABOVE IT. A long press on an event row
      // opens a menu; on this row it used to delete the thing outright, with
      // no sheet and no undo - and on a touch device that WAS the only way to
      // remove it, because the close button only ever appeared on hover.
      onMenu: widget.onDismissOccasion == null
          ? null
          : () => _occasionMenu(context, o),
    );
  }

  // ---- rail chrome ---------------------------------------------------------

  Widget _railGap() => const SizedBox(height: 10);

  /// A STANDING page — one that never wanted a date — as against one that
  /// wants a date and has not got it yet. The dock under TODAY means the
  /// first and only the first: "a planner is in effect scheduled for today,
  /// every day" is the sentence that earns those rows their place, and it is
  /// only true of a page with no date in its future at all.
  ///
  /// Positive by construction. This was an `else` branch, and an else branch
  /// cannot tell the two apart — it just took everything the date tests left.
  bool _isStanding(Build b) {
    final l = b.lifecycle;
    // TWO TESTS HAVE LEFT THIS FUNCTION, one per retired shape: `ongoing`
    // (AFTER-PLAN, Sep 17 2026) and `goal` (UX-AUDIT-9, Sep 20 2026). Both
    // failed the same rule from opposite directions — an event with no
    // terminus never reaches `after`, and a deadline-less drive never reached
    // `before` — so neither ever had an afterlife, and the afterlife is half
    // of what an event is.
    //
    // THE DOCK ITSELF STAYS, for the one branch below: a pre-pivot build with
    // no shape at all. It is now the only thing that can be standing, which
    // is the right number for a product where every event has a day.
    // Pre-pivot builds carry no lifecycle at all. They are the standing tools
    // the dock was built for, and they are the only ones left with a null
    // shape: every creation door now writes one (Build.settle_declaration).
    if (l == null || l.isEmpty) return true;
    return false;
  }

  Widget _dateLabel(BuildContext context, DateTime d, DateTime today) {
    // ONE FORMAT: month over day ("SEP / 29", "OCT / 16"). It used to be the
    // weekday within the current month and the month past it, so two rows on
    // one screen read "TUE 29" and "OCT 16" and the spine looked like two
    // systems (owner, Sep 24 2026: the home had no hierarchy). The weekday
    // moved onto the card's own time line (`_whenLine`), where it reads as
    // a sentence. MEMORIES §4 – the river runs backwards and crosses years,
    // so a YEAR boundary still says the year: "OCT / 4" three screens down
    // with no year on it is the one label that can be read as the wrong day.
    final top = d.year == today.year
        ? _months[d.month - 1]
        : '${_months[d.month - 1]} ${d.year}';
    return _dateBlockText(context, top, '${d.day}');
  }

  // ---- rows ----------------------------------------------------------------

  Widget _pageRow(
    BuildContext context,
    Build b, {
    bool docked = false,
    // A row of the "Later" card rather than a card of its own.
    bool flat = false,
    // THE NEXT ONE WEARS ITS COVER; everything below wears the tile. From the
    // owner's own distribution — p10 has one event, the median four, p90
    // nine. Covers everywhere puts the ninth event three screens away; tiles
    // everywhere makes the only event a to-do item in somebody's first week.
    // Emphasis follows imminence, which is the rule the rail already runs on
    // position, so this is the same rule said twice rather than a new one.
    //
    // Decided by `_coverId` above rather than by the caller: rows are built
    // in three places and a per-call flag is three chances to disagree about
    // which event is next.
  }) {
    final isToday = b.isOnToday(_today);
    // Renaming is any host's (the server's update_title is host-gated).
    final canEdit = widget.onEdit != null && (b.role == 'owner' || b.isCohost);
    final cover = b.id == _coverId;

    return _RailPageRow(
      buildData: b,
      docked: docked,
      cover: cover,
      // Only a DATED cover is "next": the fallback cover (a standing or
      // undated row, when nothing dated exists) gets no label.
      //
      // RENDER-PLAN: and not "Today" either. A cover that is today sits under
      // the spine's own TODAY label, so the pill said the same word twice two
      // centimetres apart — the rail arguing with itself, which the state-chip
      // note below retired for exactly this reason. "Next up" still earns its
      // pill for a later date, where the gutter says a date, not a relation.
      // THE LEAD CARD SAYS ITS DATE, and only its date (owner, Sep 24 2026:
      // "don't include 'next up', just the date"). It has no date block
      // beside it, so this is where the day is said.
      coverLabel: cover && !flat ? _leadDate(b) : null,
      flat: flat,
      wide: widget.wide,
      art: widget.archiveArtFor?.call(b),
      isToday: isToday,
      fromLine: _fromLine(b),
      // THE FOUR FACTS, in the one order, at both sizes (SHELL-PLAN §1). A
      // card that drops a line is not comparable to the one above it, and
      // comparing is what a rail is for — so `where` renders even when it is
      // unset, and only a shape with nobody to put anywhere (a pledge drive,
      // a habit log) is allowed to leave it out. That judgement is the
      // server's: `place` is null for exactly those.
      // The lead card says its day above the title; a row says it in its
      // date block – so neither repeats it, and a row adds the weekday.
      whenLine: _whenLine(b, dayOnSpine: !docked, weekday: !(cover && !flat)),
      // WHERE, or the pulse where there is no where. `place` is null for
      // exactly the shapes that gather nobody — a pledge drive, a habit log,
      // a decision still being made — and those are the events whose one
      // declared headline stat IS their state ("Day 12 of 30", "$420 of
      // $1,000"). A gathering keeps its venue and puts its people on the line
      // below, where the platform's own counts say it better than a declared
      // restatement would.
      whereLine: b.cancelled ? null : (b.placeLine ?? b.pulse),
      // AND IT IS NOT A PLACE, so it does not get a map pin. Drawn, that read
      // as "this challenge is happening at Day 12 of 30" — the glyph is doing
      // as much of the talking as the words, and it was saying the wrong
      // thing. Caught by looking at it, by nothing else.
      whereIsPulse: b.placeLine == null && b.pulse != null,
      whoLine: _whoLine(b),
      answer: _answerControl(context, b),
      chip: _stateChip(context, b),
      unread: widget.unreadFor?.call(b) ?? 0,
      gap: b.cancelled ? null : widget.gapFor?.call(b),
      onGap: widget.onGap == null ? null : () => widget.onGap!(b),
      needsYou: !b.cancelled && (widget.needsYouFor?.call(b) ?? false),
      onOpen: () => widget.onOpen(b),
      onShareInvite: b.offerFirstInvite && b.role == 'owner' && !b.cancelled && widget.onShareInvite != null
          ? () => widget.onShareInvite!(b) : null,
      // Deleting and leaving are acts on an event this viewer is on, and the
      // viewer of a memory-only row is no longer on it. Same rule the grid
      // obeys. Nothing to offer, no menu.
      onMenu: _removable(b) ? () => _rowMenu(context, b) : null,
      onEdit: canEdit ? () => widget.onEdit!(b) : null,
      // THE OWNER DELETES, EVERYONE ELSE LEAVES (CLEANUP-PLAN §9 row 24). The
      // leave path was finished – the confirm, its copy and `leave_build` – and
      // unreachable, because this menu only ever showed on events you own, so a
      // guest had no way to take an event off their home. The same callback
      // decides which one it is.
      onDelete: _removable(b) ? () => widget.onDelete!(b) : null,
      removeLabel: b.role == 'owner' ? 'Delete' : 'Leave',
    );
  }

  /// THE STATE CHIP, and there is now exactly ONE state left in it.
  ///
  /// It used to carry six: needs-answer, the viewer's own RSVP, TODAY,
  /// picking-a-date, and a bare chevron. Every one of them found a better
  /// home in this pass rather than being deleted for tidiness —
  ///
  ///   the RSVP became the ANSWER CONTROL, which is a thing you can use
  ///     instead of a label you can only read;
  ///   TODAY and picking-a-date were always on the SPINE two centimetres to
  ///     the left, and a row that says its own date beside a date gutter is
  ///     the rail arguing with itself;
  ///   the chevron said "this is tappable" about a card that is entirely
  ///     tappable;
  ///   needs-answer never reached here at all — a build that is still
  ///     generating renders as an in-flight row, so that branch was dead.
  ///
  /// Called off is what survives, and it survives because it is the one
  /// thing about a row that nothing else on the card would say. It leads
  /// deliberately: an event that is not happening wants nothing from you, so
  /// it also takes the answer control's slot away (see `_answerControl`).
  Widget? _stateChip(BuildContext context, Build b) {
    if (b.cancelled) {
      return _pill(context, 'Called off', bg: _ansOffBg, fg: _ansOffFg);
    }
    return null;
  }

  /// WHEN — the card's second fact.
  ///
  /// [dayOnSpine] is the whole reason this is not just a date: a river row
  /// sits under a date gutter that has already said the day, so repeating it
  /// on the card spends the width twice and says nothing new. The docked
  /// rows under TODAY have no gutter of their own, so they carry their own
  /// shape instead.
  ///
  /// "Time not set" is deliberate rather than a gap. A dated event with no
  /// hour is a real state a host can fix, and the desk already says so; a
  /// card that silently drops the line stops being comparable to the one
  /// above it, which is the one thing every card here has to stay.
  /// The lead card's day: "Today", "Tomorrow", "Tue, Sep 29". A lead with
  /// no day says which kind it is where the date would be: a standing page
  /// is part of today ("Today"), an event waiting on its day says "No date
  /// yet" – the same two words its row would carry in the Later card.
  String? _leadDate(Build b) {
    final day = b.nextDate;
    if (b.lifecycle == 'tbd') return 'No date yet';
    if (day == null) return _isStanding(b) ? 'Today' : 'No date yet';
    final today = _today;
    final d = DateTime(day.year, day.month, day.day);
    if (b.isOnToday(today)) return 'Today';
    if (d.difference(today).inDays == 1) return 'Tomorrow';
    final dow = _dows[d.weekday - 1];
    return '${dow[0]}${dow.substring(1).toLowerCase()}, ${_shortDate(d)}';
  }

  String _whenLine(Build b, {required bool dayOnSpine, bool weekday = true}) =>
      EventLines.when(context, b, dayOnSpine: dayOnSpine, weekday: weekday);

  /// WHO — the card's fourth fact, in one shape: how many are coming, then
  /// the one true thing about it.
  ///
  /// NO FACES, and that is a departure from the mock worth stating. Every
  /// face on this line is either a NAME — which §2 keeps off the rail, since
  /// the rail has no viewer gate of its own — or a coloured disc that stands
  /// for nobody. The first is a leak and the second is furniture. The counts
  /// are what a guest can already read off the page under every gate, so the
  /// counts are what the line carries.
  ///
  /// `outstanding` NULL IS NOT ZERO. A single-build refresh (a rename, a
  /// visibility change) does not measure the roster, and a card that read
  /// that as "All set" would be announcing something nobody checked.
  String? _whoLine(Build b) {
    if (b.cancelled) return null;

    // COUNT, THEN THE ONE TRUE THING ABOUT IT — the shape from the plan.
    //
    // The count is bare ("6 · 3 to answer") rather than spelled ("6 going · 3
    // to answer") and that is not brevity for its own sake: DRAWN at 390px
    // inside this rail's frame, a tile's text column is about 200 logical
    // pixels and the spelled version pushes the widest pill — "Answer" —
    // straight through the ellipsis. The glyph beside it is what makes the
    // number mean people.
    //
    // It IS spelled where nothing follows it, because a lone "6" says
    // nothing at all.
    final going = b.going;
    final owing = b.outstanding;

    if (going > 0 && owing != null) {
      if (owing > 0) return '$going · $owing to answer';
      // A maybe is somebody still deciding. With nobody owing an answer the
      // line is just the count, spelled: "All set" claimed the event was
      // ready – on a potluck with 1 of 14 going and ten dishes unclaimed –
      // when all it knew was that nobody invited still owes an answer
      // (owner, Oct 1 2026).
      return b.maybe > 0 ? '$going · ${b.maybe} maybe' : '$going going';
    }
    if (going > 0) return '$going going';
    if (owing != null && owing > 0) return '$owing to answer';

    if (b.collaboratorCount > 1) return '${b.collaboratorCount} joined';
    // A shape with nobody to put anywhere has nobody to count either, and
    // the server already said which those are by leaving `place` null.
    if (b.placeLine == null) return null;
    if (b.fromSomeoneYouKnow) return null;
    return 'No one yet';
  }

  /// THE ANSWER CONTROL — same slot on every card, so changing your mind
  /// never costs a trip into the event.
  ///
  /// It sits on the WHO line rather than beside the title, which is where the
  /// mock drew it. Two reasons, and the second is the one that decided it:
  /// inside this rail's frame a tile's text column is about 200 logical
  /// pixels, so a pill beside the title leaves roughly twelve characters for
  /// the name of the event — and "am I coming" belongs next to "who is
  /// coming" anyway.
  ///
  /// Four states plus one the plan did not name:
  ///
  ///   Going / Maybe / Can't   your answer, and a menu to change it
  ///   Answer                  you have not, and the same menu
  ///   Waiting                 the host has not admitted you yet, so there is
  ///                           nothing for you to change
  ///   Hosting                 YOUR event. The plan lists four states; a host
  ///                           needs a fifth, because the slot has to be
  ///                           filled for the row to stay comparable and
  ///                           "Going" on your own party is not an answer
  ///                           anybody asked you for.
  ///
  /// A row the viewer is not a member of gets no menu at all: answering one
  /// is joining it, and joining belongs on the page.
  // THE ANSWER PALETTE, written out rather than taken from the ColorScheme.
  //
  // The platform's scheme is seeded from the wordmark's sky blue, so
  // `primary`, `secondaryContainer` and `tertiaryContainer` are all blues and
  // teals — which put brand colour on a card that is now wearing the event's
  // own artwork, in a slot where the colour is supposed to MEAN something.
  //
  // So these are semantic and fixed: green is yes, amber is maybe, ink is the
  // one thing left to do, and everything that asks nothing of you is grey.
  // None of them moves if somebody re-seeds the theme, which is the point —
  // "Going" must not turn orange because the shell did.
  //
  // Dark mode (HOUSE-PALETTE-PLAN) draws the same meanings from the house's
  // dark status pairs: a pale chip on a black card glares.
  bool get _dark => context.house.dark;
  Color get _ansGoingBg => _dark ? context.house.goodGround : const Color(0xFFE4F5E9);
  Color get _ansGoingFg => _dark ? context.house.good : const Color(0xFF14532D);
  Color get _ansMaybeBg => _dark ? context.house.headsUpGround : const Color(0xFFFBF0DC);
  Color get _ansMaybeFg => _dark ? context.house.headsUp : const Color(0xFF7A5310);
  Color get _ansQuietBg => _dark ? context.house.count : const Color(0xFFEFEFED);
  Color get _ansQuietFg => _dark ? context.house.countInk : const Color(0xFF55555A);
  Color get _ansDoBg => _dark ? context.house.text : const Color(0xFF1F2A44);
  Color get _ansDoFg => _dark ? context.house.card : Colors.white;
  Color get _ansOffBg => _dark ? context.house.dangerGround : const Color(0xFFFBE9E7);
  Color get _ansOffFg => _dark ? context.house.danger : const Color(0xFF8C2F23);

  Widget? _answerControl(BuildContext context, Build b) {
    if (b.cancelled) return null;

    // NOTHING TO ANSWER ON A THING NOBODY ATTENDS. A chore chart wearing
    // "Hosting" and a pledge drive offering Going / Maybe / Can't are the
    // same mistake, and the server has already marked which rows those are by
    // leaving `place` null — the same fact the who line reads, so the two
    // halves of this row can never disagree about whether it has a crowd.
    if (b.placeLine == null) return null;

    // Your own events say nothing here: "Hosting" on every card of a host's
    // home was true of all of them, so it told them nothing and cost a pill
    // each (owner, Sep 24 2026). A pill appears only where it says something.
    if (b.role == 'owner') return null;

    // Not a member: the card opens the event, and the whole card already
    // does that, so this is a label rather than a second tap target.
    if (b.fromSomeoneYouKnow || widget.onAnswer == null) {
      return _pill(context, 'Answer', bg: _ansDoBg, fg: _ansDoFg);
    }

    final mine = _myAnswer(b);
    if (mine == 'pending') {
      return _pill(context, 'Waiting', bg: _ansQuietBg, fg: _ansQuietFg);
    }

    final (label, bg, fg) = switch (mine) {
      'going' => ('Going', _ansGoingBg, _ansGoingFg),
      'maybe' => ('Maybe', _ansMaybeBg, _ansMaybeFg),
      'no' => ("Can't", _ansQuietBg, _ansQuietFg),
      _ => ('Answer', _ansDoBg, _ansDoFg),
    };

    return PopupMenuButton<String>(
      tooltip: 'Change your answer',
      position: PopupMenuPosition.under,
      padding: EdgeInsets.zero,
      onSelected: (v) => widget.onAnswer!(b, v),
      // UX-AUDIT-2 H5: once answers close, a new yes is refused by the
      // server – so the menu offers only what it still takes: "Can't" and
      // taking the answer back.
      itemBuilder: (_) => [
        if (!b.rsvpClosedNow()) ...const [
          PopupMenuItem(value: 'going', child: Text('Going')),
          PopupMenuItem(value: 'maybe', child: Text('Maybe')),
        ],
        const PopupMenuItem(value: 'no', child: Text("Can't")),
        if (mine != null)
          const PopupMenuItem(value: 'clear', child: Text('Clear my answer')),
      ],
      child: _pill(context, label, bg: bg, fg: fg, chevron: true),
    );
  }


  Widget _pill(
    BuildContext context,
    String label, {
    required Color bg,
    required Color fg,
    bool dot = false,
    bool chevron = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: Color(0xFF7EE787),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: MimiType.label,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
              color: fg,
            ),
          ),
          if (chevron) ...[
            const SizedBox(width: 2),
            Icon(Icons.expand_more, size: 13, color: fg),
          ],
        ],
      ),
    );
  }

  /// Subtitle from platform-known data + the page's one declared pulse line:
  /// ownership · pulse (or cadence/goal shape) · people count when notable.
  /// EVENTS FROM PEOPLE YOU KNOW: the eyebrow over the title that makes a
  /// friend's event unmistakably not yours — "From Priya", or, for a
  /// mutual's event, "From Priya · through Sam". null on your own rows.
  String? _fromLine(Build b) {
    if (!b.fromSomeoneYouKnow) return null;
    final who = b.authorSignatureName ?? 'someone you know';
    if (b.via == 'mutual' && b.through.isNotEmpty) {
      return 'From $who · through ${b.through.join(' & ')}';
    }
    return 'From $who';
  }

  // "19 Oct", off the same month table the date spine uses. The spine
  // shouts its months because it is a header; a subtitle should not. Shared
  // with the grid's tiles for the same reason as above.
  static String _shortDate(DateTime d) => MemoriesGrid.shortDay(d);

  /// The viewer's own answer as a status key: going | maybe | no | pending
  /// (approval still with the host); null when unanswered or on the owner's
  /// own row (their answer is noise there).
  String? _myAnswer(Build b) {
    final r = b.myRsvp;
    if (r == null || b.role == 'owner') return null;
    if (r['approval'] == 'pending') return 'pending';
    final status = '${r['status'] ?? ''}';
    return const {'going', 'maybe', 'no'}.contains(status) ? status : null;
  }


  Widget _expanderRow(BuildContext context, String label, VoidCallback onTap) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Text(
          label,
          style: TextStyle(
            fontSize: MimiType.rowLine,
            fontWeight: FontWeight.w600,
            color: cs.primary,
          ),
        ),
      ),
    );
  }


  Widget _inFlightRow(BuildContext context, Build b) {
    final cs = Theme.of(context).colorScheme;
    final art = widget.archiveArtFor?.call(b);

    // A still-building page's title is the placeholder — the person's own
    // words are the honest name until intake writes the real one.
    var title = (b.title ?? '').trim();
    if (title.isEmpty || title == 'Building…' || title == 'Building...') {
      final prompt = (b.prompt ?? '').trim().split('\n').first;
      title = prompt.isEmpty
          ? 'Building…'
          : (prompt.length > 44 ? '${prompt.substring(0, 44)}…' : prompt);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: context.house.card,
        borderRadius: BorderRadius.circular(18),
        elevation: context.house.dark ? 0 : 1.5,
        shadowColor: Colors.black26,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: b.needsAnswer && widget.onAnswerQuestion != null
              ? () => widget.onAnswerQuestion!(b)
              : () => widget.onOpen(b),
          onLongPress: _removable(b) ? () => _rowMenu(context, b) : null,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: cs.outlineVariant.withOpacity(0.6)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                // THE EVENT TAKING SHAPE (MEDIA-AUDIT U1, Sep 28 2026). The
                // drawing is chosen a few seconds into a build and the row used
                // to show a spinner for all of it. Now the drawing appears as
                // soon as it exists – the same picture the finished card will
                // wear – with the spinner over it until the event is ready.
                if (art != null)
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        EventArtwork(
                          event: b,
                          art: art,
                          labelled: false,
                          glyphSize: 22,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.85),
                              shape: BoxShape.circle,
                            ),
                            child: const Padding(
                              padding: EdgeInsets.all(5),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  ),
                SizedBox(width: art != null ? 14 : 12),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: MimiType.lead,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // The clock, on the row that is actually waiting. Suppressed
                // while the build is waiting on a PERSON — that pause is
                // theirs, not the build's, the same rule the grid tile keeps.
                if (!b.needsAnswer && widget.elapsedFor != null)
                  Builder(
                    builder: (_) {
                      final label = widget.elapsedFor!(b);
                      if (label.isEmpty) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: MimiType.rowLine,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: cs.outline,
                          ),
                        ),
                      );
                    },
                  ),
                if (b.needsAnswer)
                  _pill(context, 'Answer', bg: _ansDoBg, fg: _ansDoFg),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _rowMenu(BuildContext context, Build b) {
    // Renaming is any host's (the server's update_title is host-gated).
    final canEdit = widget.onEdit != null && (b.role == 'owner' || b.isCohost);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('Open'),
              onTap: () {
                Navigator.pop(sheetCtx);
                widget.onOpen(b);
              },
            ),
            // RENAMING AND THE EMOJI LEFT THIS MENU (owner, Sep 29 2026): the
            // name is changed on the event itself, and the emoji no longer
            // stands for an event anywhere. (`onEdit` stays plumbed.)
            if (widget.onDelete != null && b.role == 'owner' && b.cancelled)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title:
                    const Text('Delete', style: TextStyle(color: Colors.red)),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  widget.onDelete!(b);
                },
              )
            // Everyone who is on an event and does not own it can take it off
            // their home (row 24). A memory-only row has already been left.
            else if (widget.onDelete != null && b.role != 'owner' && !b.memoryOnly)
              ListTile(
                leading: const Icon(Icons.logout),
                title: const Text('Leave this event'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  widget.onDelete!(b);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// What this viewer can do to take [b] off their home: the OWNER deletes
  /// it, and only once it has been called off (owner, Sep 29 2026 – everyone
  /// on it has been told first; the server holds the same line); everyone
  /// else leaves it (CLEANUP-PLAN §9 row 24). A memory-only row has already
  /// been left.
  bool _removable(Build b) =>
      widget.onDelete != null && !b.memoryOnly && (b.role != 'owner' || b.cancelled);

  // The occasion row's long press, mirroring `_rowMenu` because the two rows
  // sit on the same spine and a gesture that means "menu" on one cannot mean
  // "delete, now, for ever" on the other. Removing is permanent - the set is
  // stamped once and a dismissal is the row not being in it any more - so it
  // is a named choice on a sheet rather than a press that lands.
  void _occasionMenu(BuildContext context, RailOccasion o) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.onStartOccasion != null)
              ListTile(
                leading: Text(o.icon, style: const TextStyle(fontSize: MimiType.heading)),
                title: Text(o.label),
                subtitle: const Text('Start one from a template'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  widget.onStartOccasion!(o);
                },
              ),
            if (widget.onDismissOccasion != null)
              ListTile(
                leading: const Icon(Icons.close),
                title: const Text('Remove from my rail'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  widget.onDismissOccasion!(o);
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// One rail row with the launcher tiles' original craft: hover lift
/// (scale + border + shadow, 140ms), the sky-blue-tinted card ground, the
/// red unread badge at the top-right corner (hidden while hovering), and
/// hover-only circular edit/delete actions in that same corner.
/// Mobile gets the same actions through the long-press sheet.
/// The device home's needs-you mark: red, because red is kept for what needs
/// you, and a dot, because a card never carries a count.
class _NeedsYouDot extends StatelessWidget {
  const _NeedsYouDot();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(
        color: kHouseDangerFill,
        shape: BoxShape.circle,
        border: Border.all(color: context.house.card, width: 2),
      ),
    );
  }
}

class _FirstEventCard extends StatelessWidget {
  const _FirstEventCard({required this.onCreate});

  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final house = context.house;
    final art = ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(house.sky.withValues(alpha: 0.16), house.card),
              Color.alphaBlend(house.sky.withValues(alpha: 0.42), house.card),
            ],
          ),
        ),
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(
            width: 278,
            height: 196,
            child: Stack(children: [
              _photo(house, 'game_night', left: 30, top: 25, angle: -0.15),
              _photo(house, 'summer_picnic', left: 121, top: 31, angle: 0.12),
            ]),
          ),
        ),
      ),
    );
    final details = Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const MimiHeading('Your first event'),
          const SizedBox(height: 8),
          Text('Create a plan or join a friend’s invite. Your events will show up here.',
              style: roleStyle(TextRole.body, house: house)),
          const SizedBox(height: 18),
          MimiPill(label: 'Create an event', onPressed: onCreate),
        ],
      ),
    );
    return Container(
      decoration: house.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 540) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(height: 148, child: art),
            details,
          ]);
        }
        final imageWidth = box.maxWidth * 0.41;
        return Stack(children: [
          Positioned(left: 0, top: 0, bottom: 0, width: imageWidth, child: art),
          Padding(
            padding: EdgeInsets.only(left: imageWidth),
            child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 210), child: details),
          ),
        ]);
      }),
    );
  }

  Widget _photo(HousePalette house, String scene, {required double left, required double top, required double angle}) =>
      Positioned(
        left: left,
        top: top,
        child: Transform.rotate(
          angle: angle,
          child: Container(
            width: 125,
            height: 142,
            padding: const EdgeInsets.fromLTRB(5, 5, 5, 13),
            decoration: BoxDecoration(
              color: house.card,
              borderRadius: BorderRadius.circular(4),
              boxShadow: house.cardShadow,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: Image.asset('assets/first_event/$scene.jpg', fit: BoxFit.cover),
            ),
          ),
        ),
      );
}

class _RailPageRow extends StatefulWidget {
  final Build buildData;
  final bool docked;
  final bool isToday;

  /// "From Priya" over the title on a friend's event; null on your own.
  final String? fromLine;

  /// THE FOUR FACTS (SHELL-PLAN §1), already worded by the rail. The card
  /// draws them and decides nothing: it does not know what a lifecycle is,
  /// whether a venue was set, or who has answered. That keeps ONE reading of
  /// each fact in the product, which is the only reason a cover and a tile
  /// can be trusted to be the same card at two sizes.
  final String whenLine;
  final String? whereLine;
  final String? whoLine;

  /// Going | Maybe | Can't | Answer | Waiting | Hosting. Null on a called-off
  /// row, which wants nothing from anybody.
  final Widget? answer;

  /// The where slot is carrying the event's declared pulse rather than a
  /// venue, so it wears the pulse's glyph.
  final bool whereIsPulse;

  /// "Called off", or nothing. See `_stateChip`.
  final Widget? chip;

  /// THE NEXT ONE WEARS ITS COVER. Everything below wears the tile: same
  /// facts, same order, same control, less weight.
  final bool cover;

  /// WHY THIS ROW IS BIG, said on it: "Today" or "Next up". Without it the
  /// cover read as arbitrary emphasis — one event drawn larger than the rest
  /// for no reason the card gave. Null on the fallback cover (nothing dated,
  /// so the first undated row takes it), where "next up" would not be true.
  final String? coverLabel;

  /// Desktop. Only the COVER reads it, and only to lay its band sideways —
  /// see `_coverBody`.
  final bool wide;

  /// THE EVENT'S OWN ARTWORK — the generated motif, or a photograph where the
  /// server's cover precedence says so. Null while the artwork call is on its
  /// way, and null for good on an event with nothing to draw; either way the
  /// drawing falls back to the event's mark on its resolved ground, which is
  /// what this rail showed before there was any artwork on it.
  final Map<String, dynamic>? art;

  final int unread;

  /// The event's gap, and where tapping it goes (EventRail.gapFor).
  final String? gap;
  final VoidCallback? onGap;

  /// The device home's red dot (EventRail.needsYouFor).
  final bool needsYou;

  final VoidCallback onOpen;
  final VoidCallback? onShareInvite;

  /// Null on a memory-only row: the long-press menu renames and deletes, and
  /// this viewer is no longer on the event.
  final VoidCallback? onMenu;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  /// What [onDelete] does for this viewer: 'Delete' for the owner, 'Leave'
  /// for everyone else.
  final String removeLabel;

  const _RailPageRow({
    required this.buildData,
    required this.docked,
    required this.isToday,
    this.fromLine,
    required this.whenLine,
    this.whereLine,
    this.whereIsPulse = false,
    this.whoLine,
    this.answer,
    this.chip,
    this.cover = false,
    this.coverLabel,
    this.wide = false,
    this.art,
    required this.unread,
    this.gap,
    this.onGap,
    this.needsYou = false,
    required this.onOpen,
    this.onShareInvite,
    this.onMenu,
    this.onEdit,
    this.onDelete,
    this.removeLabel = 'Delete',
    this.flat = false,
  });

  /// A row of the "Later" card: no card of its own, the date block beside it
  /// is the rail's (`_laterCard`).
  final bool flat;

  @override
  State<_RailPageRow> createState() => _RailPageRowState();
}

class _RailPageRowState extends State<_RailPageRow> {
  bool _hovered = false;

  bool get _hasActions => widget.onDelete != null;

  /// The "…" menu is open. The pointer leaves the card to reach the menu,
  /// and a control that vanished with the hover would take its answer with
  /// it (a PopupMenuButton that is no longer mounted drops the selection).
  bool _menuOpen = false;

  bool get _showActions => (_hovered || _menuOpen) && _hasActions;

  // ONE QUIET CONTROL ON HOVER (owner, Sep 24 2026), and since Sep 29 ONE
  // ACT: the owner's trash, on an event that has been called off, or
  // everyone else's leave. It was a "…" with "Edit name & icon" beside
  // delete – the name is changed on the event itself now, the emoji stands
  // for nothing, and deleting waits for calling it off. Still confirms
  // (`onDelete` is the home's confirm-then-delete).
  Widget _hoverActions(BuildContext context) {
    final delete = widget.removeLabel == 'Delete';
    return Tooltip(
      message: delete ? 'Delete' : 'Leave this event',
      child: Material(
        color: context.house.circle,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('rail-remove-${widget.buildData.id}'),
          onTap: () async {
            setState(() => _menuOpen = true);
            await Future<void>.sync(() => widget.onDelete?.call());
            if (mounted) setState(() => _menuOpen = false);
          },
          child: SizedBox.square(
            dimension: 32,
            child: Icon(
              delete ? Icons.delete_outline_rounded : Icons.logout_rounded,
              size: 18,
              color: delete ? context.house.danger : context.house.circleInk,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.buildData;

    // NO BRAND ON THE CARD. The ground was a sky-blue wash and the border was
    // sky-blue at 48%, both seeded from the wordmark — which was defensible
    // when a row was type on a tinted rectangle, and stopped being the moment
    // every card started wearing the EVENT's own artwork. Two palettes on one
    // card is one too many, and the one that has to win is the occasion's.
    //
    // It is also the owner's own standing rule, written before this pass:
    // #87CEEB is the wordmark and the create button and nothing else.
    //
    // What is left is structure — a hairline that darkens on hover, and the
    // lift. Colour on a card now comes from the artwork, or from an answer
    // that means something.
    final h = context.house;
    final borderColor = h.dark
        ? (_hovered ? Colors.white.withValues(alpha: 0.16) : h.hairline)
        : Colors.black.withValues(alpha: _hovered ? 0.16 : 0.08);
    if (widget.flat) return _flatRow(context);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 1.012 : 1,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onOpen,
          onLongPress: widget.onMenu,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              color: h.card,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: borderColor,
              ),
              // Dark mode lifts a card by its step off the page, not a shadow.
              boxShadow: h.dark
                  ? const []
                  : [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: _hovered ? 0.15 : 0.07,
                        ),
                        blurRadius: _hovered ? 18 : 12,
                        offset: Offset(0, _hovered ? 6 : 3),
                      ),
                    ],
            ),
            padding: widget.cover
                ? EdgeInsets.zero
                : EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: widget.docked ? 9 : 13,
                  ),
            child: Stack(
              clipBehavior: Clip.none,
              // Passthrough hands the body the card's real width instead of
              // the loose constraints a Stack gives by default. It is a
              // no-op in practice today — every body under it is a Row or a
              // stretched Column that expands to the maximum anyway — but it
              // states the intent, and it stops the next child added here
              // from silently shrink-wrapping.
              //
              // It was NOT what put the answer pill in the middle of the
              // card; that was two flex children splitting the row's free
              // space, and the fix is in `_whoRow`.
              fit: StackFit.passthrough,
              children: [
                widget.cover ? _coverBody(context) : _tileBody(context),
                // Unread badge — top-right corner, hidden while hovering so
                // the hover actions read cleanly (the old tiles' rule).
                if (_showUnread && !(widget.cover && widget.onShareInvite != null))
                  Positioned(
                    top: widget.cover ? 8 : (widget.docked ? -14 : -18),
                    right: widget.cover ? 8 : -19,
                    child: _unreadBadge(context),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── THE TWO SIZES ────────────────────────────────────────────────────────
  //
  // One card, two weights. Every fact below appears in both, in the same
  // order, drawn by the same three helpers — the cover differs in the room it
  // gives them and in wearing a band, and in nothing else. That is the whole
  // discipline: a rail is for comparing, and two cards that answer different
  // questions cannot be compared however good each looks alone.

  /// A ROW OF THE LATER CARD (draft A): the event's picture, its name, one
  /// line of when and where, who is coming when anybody is – and on the
  /// right the one thing that asks something (an answer, "Called off"), or
  /// the quiet "…" under the pointer.
  Widget _flatRow(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final b = widget.buildData;
    // ONE REGISTER (walk, Sep 28 2026): "Sat · time not set · Place not set"
    // – an unset fact after the first reads lower-case, as the time's does.
    // And the date block already says NO DATE, so the line need not say "Date
    // not set" under it (the lead card, which has no block, still does).
    String lowerUnset(String s) =>
        s.endsWith(' not set') && s.isNotEmpty ? '${s[0].toLowerCase()}${s.substring(1)}' : s;
    final facts = [
      if (widget.whenLine != 'Date not set') widget.whenLine,
      if (widget.whereLine != null) widget.whereLine!,
    ];
    final line = [
      for (var i = 0; i < facts.length; i++) i == 0 ? facts[i] : lowerUnset(facts[i]),
    ].join(' · ');
    final thumb = widget.wide ? 56.0 : 48.0;
    final trailing = _showActions ? _hoverActions(context) : (widget.chip ?? widget.answer);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: InkWell(
        onTap: widget.onOpen,
        onLongPress: widget.onMenu,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          color: _hovered ? context.house.hover : Colors.transparent,
          padding: const EdgeInsets.fromLTRB(4, 12, 14, 12),
          child: Row(
            children: [
              SizedBox(
                width: thumb,
                height: thumb,
                child: Stack(
                  clipBehavior: Clip.none,
                  fit: StackFit.expand,
                  children: [
                    EventArtwork(
                      event: b,
                      art: widget.art,
                      labelled: false,
                      glyphSize: widget.wide ? 26 : 22,
                      borderRadius: BorderRadius.circular(widget.wide ? 14 : 12),
                    ),
                    if (widget.needsYou) const Positioned(top: -3, right: -3, child: _NeedsYouDot()),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.fromLine != null) _from(context, 11),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            b.title ?? 'Untitled',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: mimiAppTitleStyle(TextStyle(fontSize: widget.wide ? MimiType.section : MimiType.lead, color: cs.onSurface)),
                          ),
                        ),
                        if (widget.onShareInvite != null) ...[
                          const SizedBox(width: 8),
                          _shareButton(),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: MimiType.body, color: cs.onSurfaceVariant),
                    ),
                    // Who is coming, when anybody is – "No one yet" on
                    // every row said the same nothing four times.
                    if (widget.whoLine != null && widget.whoLine != 'No one yet')
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          widget.whoLine!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: MimiType.rowLine, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant),
                        ),
                      ),
                    if (widget.gap != null) _gapLine(MimiType.rowLine),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 10), trailing],
            ],
          ),
        ),
      ),
    );
  }

  bool get _showUnread => widget.unread > 0 && !_hovered;

  Widget _unreadBadge(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 6,
        vertical: 2,
      ),
      constraints: const BoxConstraints(
        minWidth: 20,
        minHeight: 20,
      ),
      decoration: BoxDecoration(
        color: kHouseDangerFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.house.card, width: 2),
      ),
      alignment: Alignment.center,
      child: Text(
        widget.unread > 9 ? '9+' : '${widget.unread}',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.bold,
          height: 1.0,
        ),
      ),
    );

  Widget _coverShare(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (_showUnread) ...[_unreadBadge(context), const SizedBox(width: 6)],
      _shareButton(),
    ],
  );

  Widget _shareButton() => MimiPill(
    label: 'Share',
    icon: Icons.person_add_alt_outlined,
    onPressed: widget.onShareInvite,
  );

  Widget _coverBody(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final b = widget.buildData;

    // The band carries the event's own mark rather than a photograph: the rail
    // has no artwork for an event that has not happened yet — `archiveArtFor`
    // belongs to the memories wall, is fetched on a tap and is only ever the
    // past. A tinted ground and the mark at size is what this surface holds,
    // so it is what it draws.
    //
    // SIDEWAYS ON DESKTOP. Drawn at 1440 the stacked band is a 1,100-pixel
    // pale stripe with one emoji in the corner of it — the plan's own words
    // for what to do about that are "laid out sideways so the width is used
    // rather than filled", and looking at it is what settled that it meant
    // this. The frame is untouched either way: this is the card arranging
    // itself inside a column whose width was decided elsewhere.
    final artwork = EventArtwork(
      event: b,
      art: widget.art,
      // The card writes the title right under it (UX-AUDIT-4 M6): not twice.
      labelled: false,
      glyphSize: 46,
      borderRadius: widget.wide
          ? const BorderRadius.horizontal(left: Radius.circular(17))
          : const BorderRadius.vertical(top: Radius.circular(17)),
    );

    // The chip and the hover actions float ON the artwork rather than beside
    // it — there is nowhere beside it any more, which is the point of the
    // cover. Same corner the unread badge uses.
    final band = Stack(
      fit: StackFit.expand,
      children: [
        artwork,
        if (widget.needsYou) const Positioned(top: 10, left: 10, child: _NeedsYouDot()),
        if (!widget.wide)
          Positioned(
            top: 10,
            right: 12,
            child: widget.onShareInvite != null
                ? _coverShare(context)
                : (_showActions ? _hoverActions(context) : (widget.chip ?? const SizedBox.shrink())),
          ),
      ],
    );

    final head = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.wide && widget.onShareInvite != null)
          Row(
            children: [
              Expanded(child: widget.coverLabel == null ? const SizedBox.shrink() : _coverEyebrow(widget.coverLabel!)),
              const SizedBox(width: 8),
              _coverShare(context),
            ],
          )
        else if (widget.coverLabel != null)
          _coverEyebrow(widget.coverLabel!),
        if (widget.fromLine != null) _from(context, 11.5),
        Row(
          children: [
            Expanded(
              // TWO LINES, THEN THE ELLIPSIS (owner, Sep 27 2026): "Pickup
              // Baske..." with half the card empty beside it. The lead card's
              // 240 holds a second title line and the gap line with room.
              child: Text(
                b.title ?? 'Untitled',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: mimiAppTitleStyle(
                  TextStyle(fontSize: widget.wide ? 28 : 23, color: cs.onSurface),
                ),
              ),
            ),
            // On desktop the band has no room beside the mark, so the state
            // chip and the hover actions ride the title row instead — the
            // same two things in the same reading order, moved to where
            // this layout has space for them.
            if (widget.wide) ...[
              if (_showActions) ...[
                const SizedBox(width: 8),
                _hoverActions(context),
              ] else if (widget.chip != null) ...[
                const SizedBox(width: 8),
                widget.chip!,
              ],
            ],
          ],
        ),
        const SizedBox(height: 8),
        _fact(context, Icons.schedule, widget.whenLine, widget.wide ? 14 : 13.5),
        if (widget.whereLine != null)
          _fact(context, _whereIcon, widget.whereLine!, widget.wide ? 14 : 13.5),
        if (widget.gap != null) _gapLine(widget.wide ? MimiType.body : MimiType.rowLine),
      ],
    );

    // SIDEWAYS, THE ANSWER SITS IN THE CARD'S BOTTOM CORNER — facts anchored
    // to the top of the band, the people line and the control anchored to the
    // bottom, so the cover's pill lines up with the pills on the tiles below
    // it instead of floating at whatever height a centred block happens to
    // end at. It was centred as one block before, which kept it off both
    // edges and read as unaligned beside the rows.
    //
    // Stacked, the column is under the band and sized to its own content, so
    // there is nothing to anchor against and the facts simply run on.
    final body = Padding(
      padding: widget.wide ? const EdgeInsets.fromLTRB(28, 24, 24, 22) : const EdgeInsets.fromLTRB(18, 16, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: widget.wide ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: widget.wide
            ? MainAxisAlignment.spaceBetween
            : MainAxisAlignment.start,
        children: [
          head,
          if (!widget.wide) const SizedBox(height: 10),
          _whoRow(context, 13.5),
        ],
      ),
    );

    // A PHOTO AT ITS ONE SHAPE (owner, Sep 27 2026): the same photo was whole
    // here, a slice on the opening screen and a sliver on the event page. The
    // event's photo shape (`art['aspect']`) sizes the band; a drawing keeps
    // the box it is composed for.
    final photo = '${widget.art?['photo'] ?? ''}'.isNotEmpty;
    final rawAspect = widget.art?['aspect'];
    final aspect = photo && rawAspect is num && rawAspect > 0 ? rawAspect.toDouble() : null;

    if (widget.wide) {
      // A FIXED HEIGHT, not IntrinsicHeight.
      //
      // Intrinsic asks the tallest child how tall it wants to be, and the
      // tallest child here is a picture — so the card's height came out of
      // whatever aspect the generated artwork happened to have. On the real
      // rail that made a 240pt card holding 100pt of content and 140pt of
      // nothing: the artwork was setting the card's proportions instead of
      // the facts on it.
      //
      // 172 is the content's own ceiling with room to spare — an eyebrow, a
      // title, two facts, the people line and the padding come to about 137
      // — so nothing can overflow it and the band simply fills whatever is
      // left beside them.
      // 240 x 300 since draft A (owner, Sep 24 2026): the lead card is the
      // one thing on the home meant to lead, so it takes the room to.
      // A photo's band is the card's height times its shape, never more than
      // three fifths of the card, so the facts beside it keep their room.
      //
      // 240 IS THE FLOOR, NOT THE CEILING (Sep 27 2026). A two-line title
      // and the event's gap line ("Nobody's been invited yet") came to 197
      // of the 194 inside the padding, and the card overflowed. The FACTS
      // decide the height now – measured on their own, the picture never
      // asked – and the band fills whatever height that is, beside them.
      return LayoutBuilder(
        builder: (context, box) {
          final bandWidth = aspect == null
              ? 300.0
              : (240 * aspect).clamp(0.0, box.hasBoundedWidth ? box.maxWidth * 0.6 : 240 * aspect).toDouble();
          return Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned(left: 0, top: 0, bottom: 0, width: bandWidth, child: band),
              Padding(
                padding: EdgeInsets.only(left: bandWidth),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 240),
                  child: IntrinsicHeight(child: body),
                ),
              ),
            ],
          );
        },
      );
    }

    // 160 IS THE DENSITY BUDGET, spent deliberately. A phone screen holds
    // about 675 logical pixels of rail below the chrome, and the owner's rule
    // is FOUR events on it — this cover and three tiles. That leaves the
    // cover about 290, and the artwork takes as much of it as the four facts
    // underneath can spare. Grow this and the fourth card leaves the screen.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (aspect == null)
          SizedBox(height: 168, child: band)
        else
          AspectRatio(aspectRatio: aspect, child: band),
        body,
      ],
    );
  }

  Widget _tileBody(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final b = widget.buildData;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The row's own artwork rather than its emoji. The emoji is still
        // what gets drawn inside it for an event with no motif and for every
        // row before the artwork call comes back — same fallback, one drawing
        // (widgets/event_artwork.dart).
        SizedBox(
          width: widget.docked ? 40 : 48,
          height: widget.docked ? 40 : 48,
          child: EventArtwork(
            event: b,
            art: widget.art,
            // The title is the row's text beside it (UX-AUDIT-4 M6).
            labelled: false,
            glyphSize: widget.docked ? 18 : 24,
            borderRadius: BorderRadius.circular(widget.docked ? 11 : 13),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.fromLine != null) _from(context, 11),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      b.title ?? 'Untitled',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: mimiAppTitleStyle(
                        TextStyle(
                          fontSize: widget.docked ? MimiType.rowTitle : MimiType.lead,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                  ),
                  if (_showActions) ...[
                    const SizedBox(width: 8),
                    _hoverActions(context),
                  ] else if (widget.chip != null) ...[
                    const SizedBox(width: 8),
                    widget.chip!,
                  ],
                ],
              ),
              const SizedBox(height: 2),
              _fact(context, Icons.schedule, widget.whenLine, 11.5),
              if (widget.whereLine != null)
                _fact(context, _whereIcon, widget.whereLine!, 11.5),
              const SizedBox(height: 6),
              _whoRow(context, 11.5),
            ],
          ),
        ),
      ],
    );
  }

  /// "From Priya" — the eyebrow that makes a friend's event unmistakably not
  /// yours. Above the title on both sizes, because it changes what the title
  /// means.
  /// "NEXT UP" / "TODAY" — a small brand-tinted pill above the cover's title.
  /// A darker ink than the sky blue itself, which is too pale to read as text
  /// on white; the same ink the alerts feed uses for its event links.
  // Words, not a pill in small caps: the house never uses small grey caps
  // for a heading (DESIGN-SYSTEM.md), and a tinted capsule was one more
  // shape competing on the one card that is meant to lead.
  Widget _coverEyebrow(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        label,
        style: mimiHeaderStyle(
          TextStyle(
            fontSize: MimiType.body,
            fontWeight: FontWeight.w700,
            color: context.house.ink,
          ),
        ),
      ),
    );
  }

  Widget _from(BuildContext context, double size) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        children: [
          // Ink, not the brand primary. This eyebrow has to stand out from
          // the four facts under it, and weight does that without putting a
          // second blue on a card that is now wearing a picture.
          Icon(Icons.person_outline, size: size + 1, color: cs.onSurface),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              widget.fromLine!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: size,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
                color: cs.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  IconData get _whereIcon =>
      widget.whereIsPulse ? Icons.bolt_outlined : Icons.place_outlined;

  /// One meta line: a quiet glyph and the fact. The glyph is what lets when
  /// and where be told apart at a glance without either wearing a label.
  /// THE GAP, the way Luma says "Location Missing": the heads-up amber, a
  /// warning mark, the desk's own words. Its own tap – straight to where it
  /// is filled – rather than the card's.
  Widget _gapLine(double size) {
    final line = Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.warning_amber_rounded, size: size + 2, color: context.house.headsUp),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              widget.gap!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: size, fontWeight: FontWeight.w600, color: context.house.headsUp),
            ),
          ),
        ],
      ),
    );
    if (widget.onGap == null) return line;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: widget.onGap, child: line),
    );
  }

  Widget _fact(BuildContext context, IconData icon, String text, double size) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Icon(icon, size: size + 1, color: cs.onSurfaceVariant),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: size, color: cs.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  /// WHO, and the answer beside it. They share a row on purpose: "who is
  /// coming" and "am I coming" are the same question asked twice, and the
  /// control needs a slot wide enough to hold a word — which, inside this
  /// rail's frame, the title row does not have to spare.
  Widget _whoRow(BuildContext context, double size) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        // THE GLYPH IS BACK, and the room came from the line itself.
        //
        // It came off in the same pass that shortened the line from "11 going
        // · 4 to answer" to "11 · 4 to answer" — measured then, the icon was
        // the last twenty pixels before an ellipsis, and that was true of the
        // LONG line. Re-measured against the short one at the device's own
        // 218pt text column, the worst case on record ("128 · 99 to answer"
        // beside the widest pill) needs 99 of it. The width was there; the
        // note in this comment had simply gone stale.
        //
        // And it earns the space: a bare "11 · 4 to answer" is a number with
        // no subject, and the line now reads in the same hand as the two
        // facts above it, each led by its own quiet mark.
        if (widget.whoLine != null) ...[
          Icon(
            Icons.people_outline,
            size: size + 1,
            color: cs.onSurfaceVariant,
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              widget.whoLine!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: size,
                fontWeight: FontWeight.w700,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
        // NO SPACER HERE, and that is the whole fix.
        //
        // A `Spacer` is a flex child, and so is the `Flexible` around the
        // text — both at flex 1. A Row hands its free space to flex children
        // BY FLEX FACTOR, so the two of them took half each: the text used
        // only what it needed out of its half and gave the rest back, and the
        // Spacer filled exactly half. That is why every answer pill sat in
        // the middle-right of its card, at a position set by the pill's own
        // width rather than by the card's edge.
        //
        // `Expanded` on the text (tight fit, all the free space) leaves
        // nothing for a Spacer to take, so the pill lands hard against the
        // right edge. The text still ellipsizes; it just left-aligns inside a
        // box that now reaches the control.
        if (widget.whoLine == null) const Spacer(),
        if (widget.answer != null) ...[
          const SizedBox(width: 8),
          widget.answer!,
        ],
      ],
    );
  }
}

/// One dated event or open round in the Later list.
class _RiverEntry {
  final DateTime date;
  final Widget Function(BuildContext) row;

  /// ROUND-DAY-PLAN: 'week' | 'month' for a series' open round with no day
  /// yet, which the gutter labels by its round rather than by [date].
  final String? roundNoun;

  /// The event this row is, so the lead card is not drawn twice.
  final int? buildId;

  const _RiverEntry({
    required this.date,
    required this.row,
    this.roundNoun,
    this.buildId,
  });
}

/// One row of the "Later" card: its date block (null = none) and the row.
class _LaterRow {
  final Widget Function(BuildContext)? block;
  final Widget Function(BuildContext) row;
  const _LaterRow({this.block, required this.row});
}

/// COLD-START-PLAN §1 — an occasion on the rail.
///
/// Deliberately the QUIETER sibling of [_RailPageRow]: no fill, no shadow, a
/// muted outline. It has to read as a suggestion rather than as something
/// already happening, because the difference between "you have a Friendsgiving
/// on the 21st" and "the 21st is when people have one" is the whole honesty of
/// the mechanism — nothing is seeded (§0.3), and this row is a pointer at a
/// template until somebody taps it.
///
/// The hover treatment mirrors the page row's on purpose: the same lift, the
/// same corner radius, the same delete affordance. It behaves like a row on
/// this rail because it is one.
class _RailOccasionRow extends StatefulWidget {
  final RailOccasion occasion;
  final VoidCallback? onStart;
  // The hover-only close button. On touch there is no hover, which is why
  // `onMenu` exists: the long press opens a sheet with the same act named.
  final VoidCallback? onDismiss;
  final VoidCallback? onMenu;

  const _RailOccasionRow({
    required this.occasion,
    this.onStart,
    this.onDismiss,
    this.onMenu,
    this.flat = false,
    this.wide = false,
  });

  /// A row of the "Later" card (draft A): no outline of its own.
  final bool flat;

  /// Desktop: the event rows' wide sizes.
  final bool wide;

  @override
  State<_RailOccasionRow> createState() => _RailOccasionRowState();
}

class _RailOccasionRowState extends State<_RailOccasionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final o = widget.occasion;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered && !widget.flat ? 1.012 : 1,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onStart,
          onLongPress: widget.onMenu,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: widget.flat
                ? BoxDecoration(color: _hovered ? context.house.hover : Colors.transparent)
                : BoxDecoration(
                    color: cs.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(
                        alpha: _hovered ? 0.95 : 0.55,
                      ),
                    ),
                  ),
            padding: widget.flat
                ? const EdgeInsets.fromLTRB(4, 12, 14, 12)
                : const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            // THE EVENT ROWS' OWN SHAPE (walk, Sep 28 2026): a tile the size of
            // their pictures, the name at their size, the line at theirs. It
            // sat among them as a loose emoji and smaller type; the muted ink
            // alone now says "a suggestion, not yours yet".
            child: Row(
              children: [
                Container(
                  width: widget.wide ? 56 : 48,
                  height: widget.wide ? 56 : 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.house.circle,
                    borderRadius: BorderRadius.circular(widget.wide ? 14 : 12),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: o.photo == null
                      ? Text(o.icon, style: const TextStyle(fontSize: MimiType.panelTitle))
                      : Image.network(
                          o.photo!,
                          fit: BoxFit.cover,
                          width: double.infinity,
                          height: double.infinity,
                          excludeFromSemantics: true,
                          errorBuilder: (_, _, _) => Text(o.icon),
                        ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        o.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        // Upright, like every event name now; the muted ink
                        // is what says "a suggestion, not yours yet".
                        style: mimiAppTitleStyle(
                          TextStyle(
                            fontSize: widget.wide ? MimiType.section : MimiType.lead,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                      // Says what tapping DOES, which is the row's whole job:
                      // a dated occasion on a date is the answer to "what is
                      // this for", and it arrives without a tour (§1.1).
                      Text(
                        'Start one from a template',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: MimiType.body, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (_hovered && widget.onDismiss != null)
                  Tooltip(
                    message: 'Remove',
                    child: Material(
                      color: cs.surfaceContainerHighest,
                      shape: const CircleBorder(),
                      child: InkWell(
                        onTap: widget.onDismiss,
                        customBorder: const CircleBorder(),
                        child: SizedBox(
                          width: 32,
                          height: 32,
                          child: Icon(
                            Icons.close,
                            size: 16,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  Icon(Icons.add, size: 18, color: cs.outline),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
