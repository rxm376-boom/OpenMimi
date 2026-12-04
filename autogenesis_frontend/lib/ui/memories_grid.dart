import 'dart:async';

import 'package:flutter/material.dart';

import '../models/build.dart';
import '../services/photo_urls.dart';
import '../widgets/photo_pager.dart';
import '../widgets/event_artwork.dart';
import '../widgets/mimi_wordmark.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/house_palette.dart';

/// MEMORIES — the DENSE view of what the rail already shows (MEMORIES-PLAN §4).
///
/// The rail is the reading surface and this is the browsing one. They render
/// the same events from the same reads, so there is no second projection and
/// nothing for them to disagree about: the rail runs backwards down its date
/// spine, and this is the same stretch of river seen from above.
///
/// SQUARE, 3-UP, REVERSE-CHRONOLOGICAL, WITH A YEAR SPINE. The square is what
/// separates a keepsake from a gallery — 4:3 in a wrap reads as a shelf of
/// cards. And NO COUNT anywhere: a number at the top of your own memories is a
/// scoreboard on a thing that is not a game, and a wall that runs back three
/// years is legible as three years without being told.
///
/// UNDIVIDED. Hosted and attended in one grid with no marker. The moment it
/// splits, the guest's half is a lesser shelf — and the guest is the person
/// this most needs to bring back.
class MemoriesGrid extends StatelessWidget {
  const MemoriesGrid({
    super.key,
    required this.events,
    required this.artFor,
    required this.whenLine,
    required this.dateOf,
    required this.onOpen,
    this.onHold,
    this.onMenu,
    this.onPreview,
    this.filesFor,
    this.newFor,
    this.columns = 3,
    this.padding = EdgeInsets.zero,
    this.yearSpine = true,
    this.gallery = false,
  });

  /// THE FULL GALLERY'S LOOK (2026-09-13). Columns follow the width instead
  /// of a fixed [columns] — a fixed three made 600pt tiles on a desktop, with
  /// a dead third column beside two events — and each tile is a framed
  /// picture with its name ON it ([_GalleryTile]) rather than a thumbnail
  /// with a caption under it. The home shelf and the rail fold keep the
  /// compact tile.
  final bool gallery;

  /// The widest a gallery tile gets before another column is added.
  static const double _galleryTileMax = 280;

  /// Year headings between years. Turn OFF where a row budget is fixed: a
  /// heading also breaks the row, so three tiles across three years become
  /// three rows and three labels. Put the year in the caption instead.
  final bool yearSpine;

  /// Newest first. The caller sorts, because the caller is also the surface
  /// that decides what counts as past.
  final List<Build> events;

  final Map<String, dynamic>? Function(Build) artFor;
  final String Function(Build) whenLine;

  /// Which day places this event on the spine — its own day, or the day a
  /// finished series last met. Only the YEAR is read here.
  final DateTime Function(Build) dateOf;

  final void Function(Build) onOpen;

  /// A long press (a right-click with a mouse) on a gallery tile – the
  /// gallery's one other act, hiding it from this viewer's memories
  /// (Sep 25 2026). Null: the tile only opens.
  final void Function(Build)? onHold;

  /// THE MEMORY'S MENU, AS A BUTTON (owner, Sep 29 2026): on the web a round
  /// button in each gallery tile's top corner opens the same two settings the
  /// long press does, anchored to it ([BuildContext] is the button's) – the
  /// long press was a menu nobody found with a mouse. Null (every other
  /// platform – the screen decides): no button.
  final void Function(Build, BuildContext anchor)? onMenu;

  /// A LONG PRESS PREVIEWS THE MEMORY (owner, Sep 29 2026) – its files,
  /// swiped through without going in. Null: the long press is [onHold]'s.
  final void Function(Build)? onPreview;

  /// One memory's files, for the gallery tile's preview under a mouse
  /// ([MemoryFilesPager]). Null: the tile keeps its cover.
  final Future<List<Map<String, dynamic>>> Function(Build)? filesFor;

  /// SHELL-PLAN §4 — does this night have PHOTOGRAPHS on it that arrived
  /// since the viewer last opened this grid? Drawn as a dot, never a number:
  /// the door in the chrome carries the count, and repeating it per tile
  /// would turn an inbox into a leaderboard of whose evening got the most
  /// pictures. Null when the surface has no answer, and the tile is plain.
  final bool Function(Build)? newFor;

  final int columns;
  final EdgeInsets padding;

  static const _months = [
    'JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN',
    'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC',
  ];

  /// "19 Oct" — the one short-date spelling the rail's subtitles and the grid's
  /// tiles share, so a day never reads two ways in the same product.
  static String shortDay(DateTime d) {
    final m = _months[d.month - 1];
    return '${d.day} ${m[0]}${m.substring(1).toLowerCase()}';
  }

  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  /// MULTIDAY-PLAN §2 — the short spelling of a span, built from [shortDay]
  /// so a range never reads a day differently from a single date: "3–5 Oct",
  /// or "30 Sep – 2 Oct" across a month. With [weekdays] (the rail, where a
  /// weekend is the point): "Fri 3 – Sun 5 Oct", "Tue 30 Sep – Thu 2 Oct".
  /// En dashes, as all product copy.
  static String shortRange(DateTime first, DateTime last, {bool weekdays = false}) {
    final sameMonth = first.year == last.year && first.month == last.month;
    if (!weekdays) {
      return sameMonth
          ? '${first.day}–${shortDay(last)}'
          : '${shortDay(first)} – ${shortDay(last)}';
    }
    final a = _weekdays[first.weekday - 1];
    final b = _weekdays[last.weekday - 1];
    return sameMonth
        ? '$a ${first.day} – $b ${shortDay(last)}'
        : '$a ${shortDay(first)} – $b ${shortDay(last)}';
  }

  /// The date a memory tile wears: the event's day, or its range when it ran
  /// several days. One place, so the wall and the gallery cannot differ.
  static String tileDay(Build b) {
    final last = b.lastDayDate;
    final first = b.nextDate;
    if (last != null && first != null) return shortRange(first, last);
    return shortDay(b.pastDay);
  }

  static const _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  /// "October 2026" — the album's section heading. Here rather than in the
  /// album so every date in this product is still spelled in one file.
  static String monthYear(DateTime d) => '${_monthNames[d.month - 1]} ${d.year}';

  /// "4 October 2026" — the long form, for a surface with room for it. The
  /// memory view's own footer already spells a day this way.
  static String longDay(DateTime d) =>
      '${d.day} ${_monthNames[d.month - 1]} ${d.year}';

  /// A SERIES LOOKS LIKE A STACK (owner, Sep 25 2026). One tile holds every
  /// round of a repeating event, and from two closed rounds on it is drawn as
  /// layered cards, so a club and a one-off read differently at a glance.
  /// The number of rounds when the tile is layered, else 0: a one-off, and a
  /// series with a single round so far, stay one card. `roundsClosed` is the
  /// server's count (`Epochs.closed_rounds_for`), running or ended alike.
  static int layeredRounds(Build b) {
    final n = b.roundsClosed ?? 0;
    return b.lifecycle == 'recurring' && n >= 2 ? n : 0;
  }

  @override
  Widget build(BuildContext context) {
    // A year heading only when there is more than one year to tell apart.
    // "2026" over a wall where everything happened in 2026 is a label for a
    // distinction nobody is making.
    final years = events.map((e) => dateOf(e).year).toSet();
    final spined = yearSpine && years.length > 1;

    return LayoutBuilder(
      builder: (context, c) {
        final gap = gallery ? 20.0 : 10.0;
        final width = c.maxWidth - padding.horizontal;
        final columns = gallery
            ? ((width + gap) / (_galleryTileMax + gap)).ceil().clamp(2, 6)
            : this.columns;
        final w = (width - gap * (columns - 1)) / columns;

        final children = <Widget>[];
        int? lastYear;
        var row = <Widget>[];

        void flush() {
          if (row.isEmpty) return;
          children.add(Padding(
            padding: EdgeInsets.only(bottom: gallery ? gap : 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < row.length; i++) ...[
                  if (i > 0) SizedBox(width: gap),
                  SizedBox(width: w, child: row[i]),
                ],
                // The last row keeps the grid's columns rather than stretching
                // to fill: two pictures in a three-up wall are two pictures.
                for (var i = row.length; i < columns; i++) ...[
                  SizedBox(width: gap),
                  SizedBox(width: w),
                ],
              ],
            ),
          ));
          row = <Widget>[];
        }

        for (final e in events) {
          final year = dateOf(e).year;
          if (spined && year != lastYear) {
            flush();
            children.add(_yearLabel(context, year, first: lastYear == null));
            lastYear = year;
          }
          row.add(gallery
              ? _GalleryTile(
                  event: e,
                  art: artFor(e),
                  whenLine: whenLine(e),
                  rounds: layeredRounds(e),
                  hasNew: newFor?.call(e) ?? false,
                  onTap: () => onOpen(e),
                  onHold: onHold == null ? null : () => onHold!(e),
                  onMenu: onMenu == null ? null : (anchor) => onMenu!(e, anchor),
                  onPreview: onPreview == null ? null : () => onPreview!(e),
                  files: filesFor == null ? null : () => filesFor!(e),
                )
              : MemoryTile(
                  event: e,
                  art: artFor(e),
                  whenLine: whenLine(e),
                  hasNew: newFor?.call(e) ?? false,
                  onTap: () => onOpen(e),
                ));
          if (row.length == columns) flush();
        }
        flush();

        return Padding(
          padding: padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        );
      },
    );
  }

  Widget _yearLabel(BuildContext context, int year, {bool first = false}) {
    final cs = Theme.of(context).colorScheme;
    // THE GALLERY'S YEAR IS A CHAPTER HEADING, not a label: large, in the
    // brand face, with air above it so a new year reads as a new section.
    if (gallery) {
      return Padding(
        padding: EdgeInsets.only(top: first ? 4 : 20, bottom: 14),
        child: Text(
          '$year',
          style: mimiHeaderStyle(
            TextStyle(
              fontSize: MimiType.title,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              color: cs.onSurface,
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        '$year',
        style: TextStyle(
          fontSize: MimiType.caption,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.8,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// THE MEMORY TILE'S COUNT (owner, Sep 29 2026): how many photos and files
/// the memory holds, bottom right of every tile, a media mark beside the
/// number. Said as well as drawn. Nothing when the list did not measure it.
class MemoryCount extends StatelessWidget {
  const MemoryCount({super.key, required this.count, required this.color, required this.style});

  final int count;
  final Color color;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: count == 1 ? '1 photo or file' : '$count photos and files',
      child: ExcludeSemantics(
        child: Row(
          key: const ValueKey('memory-count'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.photo_library_outlined, size: 14, color: color),
            const SizedBox(width: 4),
            Text('$count', style: style),
          ],
        ),
      ),
    );
  }
}

/// ONE EVENT'S TILE — the artwork, its name and its day.
///
/// Was `_ArchiveTile` inside the rail; it is public and shared now because the
/// rail's fold and the memories surface draw the same tile, and two copies is
/// how they would come to look different. SQUARE rather than 4:3 (§4).
///
/// NOBODY IS EXCLUDED: a tile is a way IN rather than a reward, so an event
/// with no artwork is a tile too, drawn as its emoji on its own colours.
class MemoryTile extends StatelessWidget {
  final Build event;
  final Map<String, dynamic>? art;
  final String whenLine;

  /// New photographs since this viewer last opened the grid. A DOT, because
  /// it answers "is there something here" and nothing more; the count lives
  /// on the door (SHELL-PLAN §4).
  final bool hasNew;

  final VoidCallback onTap;

  const MemoryTile({
    super.key,
    required this.event,
    required this.art,
    required this.whenLine,
    this.hasNew = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final title = (event.title ?? '').trim();

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            children: [
              // ONE DRAWING, shared with the home rail's cover and its row
              // thumbnails (widgets/event_artwork.dart). Two copies of the
              // photo-over-card precedence is how the grid and the rail come
              // to look different for the same event.
              AspectRatio(
                aspectRatio: 1,
                // The title is written under it (M6: said once, not twice).
                child: EventArtwork(event: event, art: art, labelled: false),
              ),
              if (hasNew)
                Positioned(
                  top: 9,
                  right: 9,
                  // The dot is drawn, so it is said.
                  child: Semantics(
                    label: 'New photos',
                    child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: Colors.red,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                  ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            title.isEmpty ? 'Untitled' : title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: MimiType.body,
              height: 1.2,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(
                child: Text(
                  whenLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: MimiType.caption, color: cs.outline),
                ),
              ),
              if (event.memoriesCount != null)
                MemoryCount(
                  count: event.memoriesCount!,
                  color: cs.outline,
                  style: TextStyle(fontSize: MimiType.caption, color: cs.outline),
                ),
            ],
          ),
        ],
      ),
    );
  }
}


/// ONE EVENT IN THE FULL GALLERY — a framed picture with its name on it.
///
/// Same artwork as every other tile (EventArtwork), a different frame: the
/// name and day sit ON the picture over a soft dark fade, the way a photo
/// album or a streaming shelf titles its covers, so the wall reads as a set of
/// keepsakes rather than a folder of thumbnails with filenames under them.
/// Slightly portrait (4:5) because a picture of a night wants height. On a
/// pointer the tile lifts on hover.
class _GalleryTile extends StatefulWidget {
  const _GalleryTile({
    required this.event,
    required this.art,
    required this.whenLine,
    required this.hasNew,
    required this.onTap,
    this.rounds = 0,
    this.onHold,
    this.onMenu,
    this.onPreview,
    this.files,
  });

  final Build event;
  final Map<String, dynamic>? art;
  final String whenLine;

  /// How many rounds a layered (series) tile holds – [MemoriesGrid.layeredRounds];
  /// 0 draws one card.
  final int rounds;
  final bool hasNew;
  final VoidCallback onTap;
  final VoidCallback? onHold;

  /// The memory's menu, from the corner button (web). Null: no button.
  final void Function(BuildContext anchor)? onMenu;

  /// The long press's preview (a device); null leaves it [onHold]'s.
  final VoidCallback? onPreview;

  /// The memory's files, for the preview under a mouse. Null: none.
  final Future<List<Map<String, dynamic>>> Function()? files;

  @override
  State<_GalleryTile> createState() => _GalleryTileState();
}

class _GalleryTileState extends State<_GalleryTile> {
  bool _hover = false;

  /// UNDER A MOUSE THE COVER BECOMES THE MEMORY (owner, Sep 29 2026): after a
  /// short rest – a pointer crossing the wall must not load every memory it
  /// passes – the tile swipes through its files in place.
  bool _previewing = false;
  Timer? _rest;

  void _enter() {
    setState(() => _hover = true);
    if (widget.files == null) return;
    _rest?.cancel();
    _rest = Timer(const Duration(milliseconds: 350), () {
      if (mounted && _hover) setState(() => _previewing = true);
    });
  }

  void _exit() {
    _rest?.cancel();
    setState(() {
      _hover = false;
      _previewing = false;
    });
  }

  @override
  void dispose() {
    _rest?.cancel();
    super.dispose();
  }

  static const _radius = BorderRadius.all(Radius.circular(18));

  /// Room above EVERY gallery tile for a series' layers, so a row that mixes
  /// a series and one-offs keeps its pictures level.
  static const double _rise = 16;

  /// One card behind the picture, peeking out above it – inset from the
  /// sides and lifted by [lift], the way a stack of prints looks. Each layer
  /// is the event's own picture, darker the further back it sits, so the
  /// stack reads as more nights of the same thing rather than as grey paper.
  Widget _layer({required int depth, required double inset, required double lift, required double shade}) {
    return Positioned(
      key: ValueKey('series-layer-${widget.event.id}-$depth'),
      left: inset,
      right: inset,
      top: _rise - lift,
      bottom: lift,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          borderRadius: _radius,
          boxShadow: [BoxShadow(color: Color(0x24000000), blurRadius: 8, offset: Offset(0, 2))],
        ),
        child: ClipRRect(
          borderRadius: _radius,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ExcludeSemantics(
                child: EventArtwork(event: widget.event, art: widget.art, glyphSize: 64, labelled: false),
              ),
              ColoredBox(color: Colors.black.withValues(alpha: shade)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layered = widget.rounds > 0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (layered) ...[
          _layer(depth: 2, inset: 24, lift: _rise, shade: 0.45),
          _layer(depth: 1, inset: 12, lift: _rise / 2, shade: 0.25),
        ],
        Padding(padding: const EdgeInsets.only(top: _rise), child: _card(context)),
      ],
    );
  }

  Widget _card(BuildContext context) {
    final title = (widget.event.title ?? '').trim();
    // A DRAWING (the generated card, no photo) wears its own ground and ink
    // under the title; a photo, or a tile whose artwork has not arrived yet,
    // keeps the dark fade and white words.
    final art = widget.art;
    final drawn = art != null && '${art['photo'] ?? ''}'.isEmpty && '${art['card'] ?? ''}'.isNotEmpty;
    final photo = !drawn;
    final drawnGround = EventArtwork.hex(art?['surface']) ?? Colors.white;
    final drawnInk = EventArtwork.hex(art?['ink']) ?? context.house.text;
    // The day line's words – and the count's, beside them.
    final lineStyle = TextStyle(
      fontSize: MimiType.rowLine,
      fontWeight: FontWeight.w500,
      color: photo ? Colors.white.withValues(alpha: 0.85) : drawnInk.withValues(alpha: 0.75),
    );
    final menu = widget.onMenu != null;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _enter(),
      onExit: (_) => _exit(),
      child: AnimatedScale(
        scale: _hover ? 1.02 : 1,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          decoration: BoxDecoration(
            borderRadius: _radius,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: _hover ? 0.16 : 0.08),
                blurRadius: _hover ? 22 : 12,
                offset: Offset(0, _hover ? 10 : 4),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: _radius,
            child: AspectRatio(
              aspectRatio: 4 / 5,
              // M6: the words, the dot and the tap are ONE thing to a screen
              // reader ("Sunday potluck, 14 September, new photos, button"),
              // not three loose pieces with an unnamed tap target on top.
              child: MergeSemantics(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  EventArtwork(
                    event: widget.event,
                    art: widget.art,
                    glyphSize: 64,
                    // The title is written on it.
                    labelled: false,
                  ),
                  // The tile's own tap, UNDER the preview and the words (they
                  // let taps through), so a tap on the cover opens it.
                  Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: widget.onTap,
                      onLongPress: widget.onPreview ?? widget.onHold,
                      onSecondaryTap: widget.onHold,
                    ),
                  ),
                  if (_previewing && widget.files != null)
                    MemoryFilesPager(files: widget.files!(), onTap: widget.onTap),
                  // The fade the words sit on. Only the bottom 45%, so the
                  // picture itself stays untouched. A PHOTO takes the dark
                  // fade and white words; a DRAWING fades into its own ground
                  // and wears its own ink (walk, Sep 28 2026: black over a pale
                  // drawing came out as a muddy grey band).
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 150,
                    child: IgnorePointer(
                      child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: photo
                              ? const [Color(0x00000000), Color(0x8C000000)]
                              : [drawnGround.withValues(alpha: 0), drawnGround.withValues(alpha: 0.94)],
                        ),
                      ),
                    ),
                    ),
                  ),
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 14,
                    child: IgnorePointer(
                      child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title.isEmpty ? 'Untitled' : title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: mimiAppTitleStyle(
                            TextStyle(
                              fontSize: MimiType.section,
                              height: 1.15,
                              color: photo ? Colors.white : drawnInk,
                              shadows: photo ? const [Shadow(color: Color(0x66000000), blurRadius: 6)] : null,
                            ),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                widget.whenLine,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: lineStyle,
                              ),
                            ),
                            // How many photos and files, bottom right.
                            if (widget.event.memoriesCount != null)
                              MemoryCount(count: widget.event.memoriesCount!, color: lineStyle.color!, style: lineStyle),
                          ],
                        ),
                      ],
                    ),
                    ),
                  ),
                  // The stack is drawn, so it is said: "Book club, 12 Sep,
                  // 6 rounds".
                  if (widget.rounds > 0)
                    Semantics(label: '${widget.rounds} rounds', child: const SizedBox.shrink()),
                  if (widget.hasNew)
                    Positioned(
                      top: 12,
                      right: menu && _hover ? 52 : 12,
                      child: Semantics(
                        label: 'New photos',
                        child: Container(
                        width: 11,
                        height: 11,
                        decoration: BoxDecoration(
                          color: Colors.red,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                      ),
                      ),
                    ),
                  // THE MENU, IN THE CORNER (web, owner Sep 29 2026) – only
                  // while the mouse is on the tile; on top of everything, its
                  // own button.
                  if (menu && _hover)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Builder(
                        builder: (anchor) => Material(
                          color: context.house.circle,
                          shape: const CircleBorder(),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: ValueKey('memory-menu-${widget.event.id}'),
                            onTap: () => widget.onMenu!(anchor),
                            child: Tooltip(
                              message: 'Memory settings',
                              child: SizedBox.square(
                                dimension: 34,
                                child: Icon(Icons.more_horiz_rounded, size: 20, color: context.house.circleInk),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// WHAT MEMORIES ARE, before this person has any.
///
/// The shelf and the full gallery BOTH stand open from day one, which is a
/// deliberate reversal: the earlier rule hid them until something had
/// happened, on the reasoning that an empty room teaches that the product is
/// empty. That reasoning was written about a chrome BUTTON that appears and
/// disappears — chrome somebody has to re-find — and it does not carry to a
/// section that is simply always there.
///
/// And it had the trade backwards. Memories are not a reward for using the
/// product, they are half of what it is for: the rail carries what has not
/// happened yet and this carries what has. Somebody on their first day is
/// exactly the person who has not been told that, and this is the one surface
/// with the room to tell them, sitting in space that would otherwise be
/// blank.
///
/// SO IT PITCHES RATHER THAN APOLOGISES. Not "nothing here yet" — that is the
/// truth and it is worthless. The ghost tiles carry the shape (a wall of
/// nights, not a list of files) and the words carry the promise: it fills
/// itself.
class MemoriesEmpty extends StatelessWidget {
  const MemoriesEmpty({super.key});

  static const String lead = 'Every event comes back here';
  static const String blurb =
      'When a night is over it leaves the rail and keeps what everyone '
      'added to it – the photographs, and who was there.';

  static Widget _ghost(ColorScheme cs, double? side, double alpha) {
    final box = DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: alpha),
        borderRadius: BorderRadius.circular(12),
      ),
    );
    return side == null ? box : SizedBox(width: side, height: side, child: box);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    // (The home shelf's compact strip of five ghosts had no caller left and
    // went: CLEANUP-PLAN §9 row 12. The gallery's three squares remain.)
    final ghosts = Row(
      children: [
        for (var i = 0; i < 3; i++) ...[
          if (i > 0) const SizedBox(width: 9),
          Expanded(
            child: AspectRatio(
              aspectRatio: 1,
              child: _ghost(cs, null, 0.45),
            ),
          ),
        ],
      ],
    );

    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          lead,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: MimiType.lead,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          blurb,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: MimiType.body,
            height: 1.35,
            color: cs.onSurfaceVariant,
          ),
        ),
      ],
    );

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Opacity(opacity: 0.7, child: ghosts),
              const SizedBox(height: 22),
              words,
            ],
          ),
        ),
      ),
    );
  }
}

/// ONE FILE OF A MEMORY, drawn to fill its frame – a photograph, a clip's
/// still with the play mark, or a document named (owner, Sep 29 2026: the
/// memory tile's preview).
class MemoryFileFace extends StatelessWidget {
  const MemoryFileFace({super.key, required this.item});

  final Map<String, dynamic> item;

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    final url = '${item['url'] ?? ''}';
    final kind = '${item['kind'] ?? 'image'}';
    final poster = '${item['poster'] ?? ''}';
    Widget blank(IconData icon) => ColoredBox(color: h.pill, child: Center(child: Icon(icon, size: 28, color: h.muted)));
    switch (kind) {
      case 'image':
        return Image.network(viewUrl(url), fit: BoxFit.cover, errorBuilder: (_, _, _) => blank(Icons.broken_image_outlined));
      case 'video':
        return Stack(
          fit: StackFit.expand,
          children: [
            if (poster.isNotEmpty)
              Image.network(poster, fit: BoxFit.cover, errorBuilder: (_, _, _) => blank(Icons.movie_outlined))
            else
              blank(Icons.movie_outlined),
            Center(
              child: DecoratedBox(
                decoration: BoxDecoration(color: h.circle, shape: BoxShape.circle),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Icon(Icons.play_arrow_rounded, size: 26, color: h.circleInk),
                ),
              ),
            ),
          ],
        );
      default:
        final name = '${item['caption'] ?? ''}'.trim();
        return ColoredBox(
          color: h.pill,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.description_outlined, size: 32, color: h.muted),
                if (name.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    name,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: MimiType.caption, color: h.text),
                  ),
                ],
              ],
            ),
          ),
        );
    }
  }
}

/// A MEMORY'S FILES, SWIPED THROUGH IN PLACE (owner, Sep 29 2026): the
/// preview a gallery tile turns into under a mouse, and the one a long press
/// opens on a device – every photo, clip and file, without going into the
/// memory. The one pager every photo in the product goes through
/// ([PhotoPager]: swipe, a mouse drag, ‹ › at the edges, the arrow keys), with
/// "2 / 9" in its corner. A tap on a file is [onTap]. While the files are on
/// their way, and for a memory with none, it draws nothing (or [empty]), so
/// the cover underneath shows.
class MemoryFilesPager extends StatefulWidget {
  const MemoryFilesPager({super.key, required this.files, this.onTap, this.empty});

  final Future<List<Map<String, dynamic>>> files;
  final VoidCallback? onTap;

  /// Drawn when the memory holds nothing (and while it loads). Null: nothing.
  final Widget? empty;

  @override
  State<MemoryFilesPager> createState() => _MemoryFilesPagerState();
}

class _MemoryFilesPagerState extends State<MemoryFilesPager> {
  int _at = 0;

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: widget.files,
      builder: (context, snap) {
        final items = snap.data ?? const <Map<String, dynamic>>[];
        if (items.isEmpty) return widget.empty ?? const SizedBox.shrink();
        return Stack(
          key: const ValueKey('memory-files-pager'),
          fit: StackFit.expand,
          children: [
            PhotoPager(
              inPlace: true,
              itemCount: items.length,
              onPageChanged: (i) => setState(() => _at = i),
              itemBuilder: (context, i) => GestureDetector(
                onTap: widget.onTap,
                child: MemoryFileFace(item: items[i]),
              ),
            ),
            if (items.length > 1)
              Positioned(
                top: 10,
                left: 10,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: h.circle, borderRadius: BorderRadius.circular(999)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                      child: Text(
                        '${_at + 1} / ${items.length}',
                        key: const ValueKey('memory-files-at'),
                        style: TextStyle(fontSize: MimiType.caption, fontWeight: FontWeight.w700, color: h.circleInk),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
