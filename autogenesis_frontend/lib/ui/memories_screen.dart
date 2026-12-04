import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../models/build.dart';
import '../adaptive_modal.dart';
import '../widgets/event_panel.dart';
import '../widgets/mimi_ui.dart';
import 'album_screen.dart';
import 'memories_grid.dart';
import '../widgets/house_palette.dart';

/// MEMORIES — the browsing surface, MEMORIES-PLAN §4.
///
/// Its OWN top-level entry rather than a room inside the profile. The rule this
/// replaces put the grid behind the avatar, on the argument that a profile is
/// somewhere you go rather than something you scroll past the present to reach.
/// That is right about a profile and wrong about this: the everyday reason to
/// open Mimi is the events themselves, past and present. So the rail runs
/// backwards, and this is the dense view of the same stretch — same events,
/// same reads, no second projection.
///
/// UNDIVIDED, and that is load-bearing: hosted and attended in one grid with no
/// marker. The moment it splits, the guest's half is a lesser shelf, and the
/// guest is the person this most needs to bring back.
class MemoriesScreen extends StatefulWidget {
  const MemoriesScreen({
    super.key,
    required this.events,
    required this.artFor,
    required this.onNeedArt,
    required this.onOpen,
    this.newFor,
    this.refresh,
    this.loadAlbum,
    this.onOpenEventById,
    this.eventsOf,
    this.onAddPast,
    this.onLikeMedia,
    this.onPinMedia,
    this.downloadUrl,
    this.onSetHidden,
    this.onOpenHidden,
    this.profileMemories,
    this.onSetOnProfile,
    this.loadFiles,
  });

  /// ONE MEMORY'S FILES (owner, Sep 29 2026) – every photo, clip and file,
  /// for the preview a tile turns into under a mouse and a long press opens
  /// on a device. Null: no preview; the long press opens the settings.
  final Future<List<Map<String, dynamic>>> Function(Build)? loadFiles;

  /// MEMORIES ON YOUR PROFILE (owner, Sep 27 2026: a memories setting, moved
  /// here from Profile settings). The person's own list – which memories may
  /// be on their profile and which are – read when a tile is held. Null: the
  /// hold sheet has no profile switch.
  final Future<List<Map<String, dynamic>>?> Function()? profileMemories;

  /// One memory on or off the profile; answers the list again, throws the
  /// server's words on a refusal.
  final Future<List<Map<String, dynamic>>> Function(Build, bool shown)? onSetOnProfile;

  /// HIDDEN MEMORIES' door, handed to Photos & files, where it is an
  /// icon-only button (owner, Sep 27 2026). Null: no button.
  final void Function(BuildContext context)? onOpenHidden;

  /// Everything this person has been to, newest first. Bucketed by the caller
  /// with `Build.inMemories` — the rail's own rule, plus a running series with
  /// a closed round, which is on both (MEMORIES-PLAN §5).
  final List<Build> events;

  /// The same rows, READ LIVE on every [refresh]. Set by a host that can add
  /// to the wall from here ([onAddPast]): a snapshot taken at the door would
  /// come back from the new event without the night just added. Null keeps
  /// [events] as it always was.
  final List<Build> Function()? eventsOf;

  /// ADD PAST EVENT — the door beside Photos & files. Null on a surface that
  /// cannot create, and then there is no button.
  final VoidCallback? onAddPast;

  final Map<String, dynamic>? Function(Build) artFor;

  /// The pictures arrive on their own round trip, exactly as they do for the
  /// rail's fold: the tiles are there instantly and the artwork fills in.
  final void Function(List<int>) onNeedArt;

  final void Function(Build) onOpen;

  /// HIDE FROM MY MEMORIES (owner, Sep 25 2026): the act that hides one
  /// (and, from its Undo, brings it straight back) – null on success, else a
  /// line to show. Null: no hiding on this surface. What is hidden is listed
  /// behind the icon in Photos & files ([onOpenHidden]) – never as a door on
  /// the wall itself: the owner ruled the wall's own "Hidden" door out.
  final Future<String?> Function(Build, bool hidden)? onSetHidden;

  /// SHELL-PLAN §4 — which nights have photographs on them that arrived since
  /// this person last opened the grid. Drawn as a dot on the tile; the door
  /// that opens this screen carries the count.
  final bool Function(Build)? newFor;

  /// The channel service, so the grid repaints when the artwork lands.
  final Listenable? refresh;

  /// ONE PAGE OF THE ALBUM — `(offset, limit)`. Null on a surface that has no
  /// channel to ask, and then there is simply no strip: this is an addition to
  /// the wall, never a thing the wall depends on.
  final Future<Map<String, dynamic>?> Function(int offset, int limit)?
      loadAlbum;

  /// Into an event BY ID, which is what a picture carries. The wall's own
  /// `onOpen` takes a Build because a tile IS one; a photograph knows only
  /// which event it came from.
  final void Function(int buildId)? onOpenEventById;

  /// The album's heart, cover and save (Sep 16 2026) — see `AlbumScreen`.
  final Future<Map<String, dynamic>?> Function(int buildId, String ref, bool liked)? onLikeMedia;
  final Future<String?> Function(int buildId, String ref)? onPinMedia;
  final Future<Map<String, dynamic>?> Function(String url)? downloadUrl;

  /// Whether each tile carries its menu as a corner button – the web's, where
  /// a long press is not how anyone opens anything (owner, Sep 29 2026).
  @visibleForTesting
  static bool menuButtons = kIsWeb;

  @override
  State<MemoriesScreen> createState() => _MemoriesScreenState();
}

class _MemoriesScreenState extends State<MemoriesScreen> {
  @override
  void initState() {
    super.initState();
    // Asked once, on the way in. The host caches by id, so coming back is free.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _artAsked.addAll(widget.events.map((b) => b.id));
      _wayInAsked = true;
      widget.onNeedArt(widget.events.map((b) => b.id).toList());
    });
  }

  /// Which ids the artwork has been asked for. The wall asks once on the way
  /// in; a night added from here arrives later and has to ask for its own.
  final Set<int> _artAsked = <int>{};
  bool _wayInAsked = false;

  /// Each memory's files, asked for once while the wall is open (a failure
  /// is asked again next time).
  final Map<int, Future<List<Map<String, dynamic>>>> _files = {};

  Future<List<Map<String, dynamic>>> _filesFor(Build b) => _files.putIfAbsent(b.id, () async {
        try {
          return await widget.loadFiles!(b);
        } catch (_) {
          _files.remove(b.id);
          return const <Map<String, dynamic>>[];
        }
      });

  void _askArtFor(List<Build> events) {
    final missing = [
      for (final b in events)
        if (!_artAsked.contains(b.id)) b.id,
    ];
    // Before the first frame the way-in request above has not stamped yet.
    if (missing.isEmpty || !_wayInAsked) return;
    _artAsked.addAll(missing);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onNeedArt(missing);
    });
  }

  // UX-AUDIT-7 L1: WHAT SOMEBODY ACTUALLY DOES ON THIS WALL.
  //
  // Memories are half the product's promise, and they are the half that grows
  // without bound: the longer somebody stays, the more valuable the archive
  // and the harder it is to reach into. The wall is deliberately one undivided
  // grid with no marker — which is right, and which makes scrolling the only
  // instrument there was. "The barbecue from two summers ago" was a scroll.
  //
  // The two keys were already in hand: every event has a title and a date, and
  // the rows are already on the client. So this is a filter over what is here,
  // not a query — nothing is fetched, nothing is paged, and the field costs
  // an empty string until somebody types in it.
  final TextEditingController _find = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  List<Build> _matching(List<Build> events) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return events;

    return [
      for (final b in events)
        if (_matches(b, q)) b,
    ];
  }

  // Title, place and year — the three things somebody remembers about a night
  // they are looking for. A year is matched as a plain substring of the date
  // so "2024" works without anybody learning a syntax.
  bool _matches(Build b, String q) {
    // `title` is nullable — an untitled memory matches on place/year instead
    // of throwing the whole search.
    if ((b.title ?? '').toLowerCase().contains(q)) return true;
    if ((b.placeLine ?? '').toLowerCase().contains(q)) return true;
    if ('${b.pastDay.year}'.contains(q)) return true;
    return MemoriesGrid.tileDay(b).toLowerCase().contains(q);
  }

  void _openAlbum() {
    final load = widget.loadAlbum;
    if (load == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HouseScope(child: AlbumScreen(
          load: load,
          onOpenEvent: widget.onOpenEventById ?? (_) {},
          onLike: widget.onLikeMedia,
          onPin: widget.onPinMedia,
          downloadUrl: widget.downloadUrl,
          onOpenHidden: widget.onOpenHidden == null ? null : () => widget.onOpenHidden!(context),
        )),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // THE HOUSE FRAME (widgets/mimi_ui.dart, DESIGN-SYSTEM.md). This screen is
    // what the house style was taken from, so it is built from the shared
    // pieces rather than holding its own copy of them.
    return MimiScreen(
      title: 'Memories',
      actions: [
        // FILL THE WALL BACKWARDS (2026-09-13, owner). This is where somebody
        // notices a night is missing, and a button on the wall is what tells
        // them the wall takes nights that already happened.
        if (widget.onAddPast != null)
          MimiPill(
            label: 'Add past event',
            icon: Icons.history_rounded,
            onPressed: widget.onAddPast,
          ),
        // THE DUMP, BEHIND ONE BUTTON. Every photo and file from every
        // event, for the person who knows a picture exists and not whose
        // night it was.
        if (widget.loadAlbum != null)
          MimiPill(
            label: 'Photos & files',
            icon: Icons.photo_library_outlined,
            onPressed: _openAlbum,
          ),
      ],
      body: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    // The listener sits ABOVE the empty check now: with live rows, the first
    // past event added from an empty wall has to replace the empty state.
    return ListenableBuilder(
      listenable: widget.refresh ?? _never,
      builder: (context, _) {
        final events = widget.eventsOf?.call() ?? widget.events;
        _askArtFor(events);
        // UX-AUDIT-7 L1: the wall is still the wall – the field narrows what
        // it draws and never replaces it, so an empty search is the grid
        // exactly as it was.
        final shown = _matching(events);
        return events.isEmpty
          ? _empty(context)
          : SingleChildScrollView(
              // A lifted tile's shadow runs past the column's edge; clipping
              // it at the scroll bounds cut the shadow off square.
              clipBehavior: Clip.none,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Only once there is enough on the wall for scrolling to
                    // be the problem. A search box over four nights is furniture.
                    if (events.length >= 8) _findField(context),
                    if (shown.isEmpty) _noMatches(context),
                    MemoriesGrid(
                      events: shown,
                      artFor: widget.artFor,
                      whenLine: (b) => b.cancelled
                          ? 'Called off'
                          // MULTIDAY-PLAN §2: a weekend away is "3–5 Oct".
                          : MemoriesGrid.tileDay(b),
                      dateOf: (b) => b.pastDay,
                      newFor: widget.newFor,
                      onOpen: widget.onOpen,
                      onHold: widget.onSetHidden == null ? null : _offerHide,
                      // On the web, the same two settings from a button in
                      // each tile's corner (owner, Sep 29 2026).
                      onMenu: widget.onSetHidden == null || !MemoriesScreen.menuButtons ? null : _openMenu,
                      // THE PREVIEW (owner, Sep 29 2026): under a mouse the
                      // tile swipes through its files; a long press opens
                      // them, with the memory's settings under them.
                      filesFor: widget.loadFiles == null ? null : _filesFor,
                      onPreview: widget.loadFiles == null ? null : _preview,
                      gallery: true,
                      // The screen's own gutter is outside the scroll view, so
                      // the grid carries none — its edges line up with the
                      // back button and the Photos & files pill above.
                      padding: const EdgeInsets.fromLTRB(0, 8, 0, 96),
                    ),
                  ],
                ),
            );
      },
    );
  }

  // ── hide from my memories (owner, Sep 25 2026) ──────────────────────────

  /// The gallery's one other act: a long press (or right-click) on a tile
  /// opens the memory's own settings – on my profile or not (Sep 27 2026),
  /// and hide it from this viewer's memories. Only this viewer's gallery
  /// changes. The way back is Undo, or Hidden memories in Photos & files.
  /// (Removing one for good is on that page, never here – owner, Sep 27.)
  Future<void> _offerHide(Build b) async {
    final go = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => MemoryHoldSheet(
        memory: b,
        profileMemories: widget.profileMemories,
        onSetOnProfile: widget.onSetOnProfile == null ? null : (shown) => widget.onSetOnProfile!(b, shown),
        onHide: () => Navigator.of(sheet).pop(true),
      ),
    );
    if (go != true || !mounted) return;
    await _hide(b);
  }

  /// A LONG PRESS PREVIEWS THE MEMORY (owner, Sep 29 2026): its files to
  /// swipe through, Open, and under them the two settings the long press
  /// used to open on their own (a right-click still opens those alone).
  Future<void> _preview(Build b) async {
    final go = await showAdaptiveSheet<bool>(
      context: context,
      maxWidth: 460,
      showDragHandle: true,
      backgroundColor: context.house.ground,
      builder: (sheet) => MemoryHoldSheet(
        memory: b,
        preview: MemoryFilesPager(
          files: _filesFor(b),
          empty: const Center(child: Text('Nothing in it yet.')),
        ),
        onOpen: () {
          Navigator.of(sheet).pop();
          widget.onOpen(b);
        },
        profileMemories: widget.profileMemories,
        onSetOnProfile: widget.onSetOnProfile == null ? null : (shown) => widget.onSetOnProfile!(b, shown),
        onHide: widget.onSetHidden == null ? null : () => Navigator.of(sheet).pop(true),
      ),
    );
    if (go != true || !mounted) return;
    await _hide(b);
  }

  /// Hide [b] from this viewer's memories, with its Undo.
  Future<void> _hide(Build b) async {
    final messenger = ScaffoldMessenger.of(context);
    final err = await widget.onSetHidden!(b, true);
    if (!mounted) return;
    // Its Undo is shown at once, never queued behind a note still up.
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(err ?? 'Hidden from your memories.'),
      action: err != null
          ? null
          : SnackBarAction(label: 'Undo', onPressed: () => widget.onSetHidden!(b, false)),
    ));
  }

  /// THE MEMORY'S MENU FROM ITS CORNER BUTTON (web, owner Sep 29 2026): the
  /// hold sheet's two settings as a menu under the button – on my profile
  /// (with the same line saying why it cannot be, when it cannot) and hide
  /// it. The long press still opens the sheet.
  Future<void> _openMenu(Build b, BuildContext anchor) async {
    final box = anchor.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    final position = RelativeRect.fromRect(
      Rect.fromPoints(
        box.localToGlobal(Offset(0, box.size.height), ancestor: overlay),
        box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
      ),
      Offset.zero & overlay.size,
    );

    // This person's own row for it – read as the sheet reads it.
    Map<String, dynamic>? row;
    final read = widget.profileMemories;
    if (read != null && widget.onSetOnProfile != null) {
      for (final m in await read() ?? const <Map<String, dynamic>>[]) {
        if ((m['id'] as num?)?.toInt() == b.id) row = m;
      }
    }
    if (!mounted) return;
    final shown = row?['shown'] == true;
    final pick = await showMenu<String>(
      context: context,
      position: position,
      items: [
        if (row != null)
          PopupMenuItem<String>(
            key: const ValueKey('memory-menu-profile'),
            value: 'profile',
            enabled: row['public'] == true,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.account_circle_outlined),
              title: const Text('On my profile'),
              subtitle: Text(memoryProfileLine(row)),
              trailing: shown ? const Icon(Icons.check_rounded) : null,
            ),
          ),
        const PopupMenuItem<String>(
          key: ValueKey('memory-menu-hide'),
          value: 'hide',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.visibility_off_outlined),
            title: Text('Hide from my memories'),
            subtitle: Text("Only you stop seeing it – nobody else's memories change."),
          ),
        ),
      ],
    );
    if (!mounted || pick == null) return;
    if (pick == 'hide') return _hide(b);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await widget.onSetOnProfile!(b, !shown);
      messenger.showSnackBar(SnackBar(content: Text(shown ? 'Off your profile.' : 'On your profile.')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))));
    }
  }

  Widget _findField(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
      child: TextField(
        controller: _find,
        key: const ValueKey('memories-find'),
        textInputAction: TextInputAction.search,
        onChanged: (v) => setState(() => _query = v),
        decoration: InputDecoration(
          isDense: true,
          hintText: 'Find a night – name, place or year',
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  tooltip: 'Clear',
                  onPressed: () {
                    _find.clear();
                    setState(() => _query = '');
                  },
                ),
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  // Said plainly, and with the wall still under it once they clear the field.
  Widget _noMatches(BuildContext context) => const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Text('Nothing on the wall matches that.', textAlign: TextAlign.center),
      );

  // NOT A FAILURE, and not an instruction to go and have a better life.
  //
  // It used to say "nothing here yet", which is true and worthless. This
  // surface stands open from the first day now, so the empty answer it owes
  // is what the room is FOR — see MemoriesEmpty, shared with the home's
  // shelf so the two cannot pitch it differently.
  Widget _empty(BuildContext context) => const MemoriesEmpty();

  // A Listenable that never fires, for the surface that was handed no host to
  // listen to. Restored here because replacing `_empty` above took the rest of
  // the class with it — the balance checks stayed at zero, because deleting a
  // whole trailing member is balanced.
  static final ValueNotifier<int> _never = ValueNotifier<int>(0);
}

/// What "On my profile" says under it for this person's row – the sheet's
/// switch and the corner menu say the same thing.
String memoryProfileLine(Map<String, dynamic> row) {
  final public = row['public'] == true;
  final hosting = row['hosting'] == true;
  final shown = row['shown'] == true;
  if (!public) {
    return hosting ? "Private – change it in the event's settings, under Photos." : 'The host keeps this one private.';
  }
  return shown ? 'Friends see it on your profile, with the photos in it.' : 'Only the people who went see it.';
}

/// A HELD MEMORY'S SETTINGS (Sep 27 2026) – everything that is this person's
/// own about one past event: on their profile or not, and hide it. Public so
/// a device test draws the real sheet.
class MemoryHoldSheet extends StatefulWidget {
  const MemoryHoldSheet({
    super.key,
    required this.memory,
    required this.onHide,
    this.profileMemories,
    this.onSetOnProfile,
    this.preview,
    this.onOpen,
  });

  final Build memory;

  /// Hide it from my memories. Null: no hiding here.
  final VoidCallback? onHide;

  /// THE PREVIEW (owner, Sep 29 2026): the memory's files, over its
  /// settings, with [onOpen] – go in – under them. Null: the settings alone.
  final Widget? preview;
  final VoidCallback? onOpen;
  final Future<List<Map<String, dynamic>>?> Function()? profileMemories;
  final Future<List<Map<String, dynamic>>> Function(bool shown)? onSetOnProfile;

  @override
  State<MemoryHoldSheet> createState() => _MemoryHoldSheetState();
}

class _MemoryHoldSheetState extends State<MemoryHoldSheet> {
  Map<String, dynamic>? _row;
  bool _loading = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.profileMemories != null && widget.onSetOnProfile != null) {
      _loading = true;
      _read();
    }
  }

  Map<String, dynamic>? _mine(List<Map<String, dynamic>>? rows) {
    for (final m in rows ?? const <Map<String, dynamic>>[]) {
      if ((m['id'] as num?)?.toInt() == widget.memory.id) return m;
    }
    return null;
  }

  Future<void> _read() async {
    final rows = await widget.profileMemories!();
    if (!mounted) return;
    setState(() {
      _row = _mine(rows);
      _loading = false;
    });
  }

  Future<void> _set(bool shown) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rows = await widget.onSetOnProfile!(shown);
      if (mounted) setState(() => _row = _mine(rows) ?? _row);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceAll('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget? _profileRow() {
    if (widget.onSetOnProfile == null) return null;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: Center(child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final row = _row;
    // Not one the server lists (still going on, say): no switch to offer.
    if (row == null) return null;
    final public = row['public'] == true;
    final shown = row['shown'] == true;
    final line = memoryProfileLine(row);
    return EventPanelSwitchRow(
      key: const ValueKey('memory-on-profile'),
      platform: true,
      icon: Icons.account_circle_outlined,
      title: 'On my profile',
      subtitle: _error ?? line,
      subtitleColor: _error == null ? null : context.house.danger,
      value: shown,
      onChanged: !public || _busy ? null : _set,
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = (widget.memory.title ?? '').trim();
    final profile = _profileRow();
    // It scrolls: a bottom sheet gets about half the screen, and at the
    // largest text size the two rows are taller than that.
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MimiHeading(title.isEmpty ? 'This memory' : title),
            const SizedBox(height: 12),
            if (widget.preview != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: AspectRatio(aspectRatio: 1, child: widget.preview),
              ),
              const SizedBox(height: 12),
            ],
            if (widget.onOpen != null) ...[
              MimiPrimaryButton(key: const ValueKey('memory-open'), label: 'Open this memory', onPressed: widget.onOpen),
              const SizedBox(height: 16),
            ],
            if (profile != null || widget.onHide != null)
              EventPanelCard(
                platform: true,
                children: [
                  ?profile,
                  if (widget.onHide != null)
                    EventPanelRow(
                      key: const ValueKey('memory-hide'),
                      platform: true,
                      icon: Icons.visibility_off_outlined,
                      title: 'Hide from my memories',
                      subtitle: "Only you stop seeing it – nobody else's memories change. "
                          'Bring it back from Hidden memories, in Photos & files.',
                      onTap: widget.onHide,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
