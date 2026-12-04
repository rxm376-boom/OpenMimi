import 'package:flutter/material.dart';

import '../services/accessibility.dart';
import '../services/open_external_url.dart';
import '../services/photo_urls.dart';
import '../widgets/adder_avatar.dart';
import '../widgets/hover_builder.dart';
import '../widgets/media_actions.dart';
import '../widgets/media_page.dart';
import '../widgets/mimi_ui.dart';
import '../widgets/photo_pager.dart';
import 'memories_grid.dart';
import '../widgets/house_palette.dart';

/// ALL PHOTOS — every picture from every event, newest first.
///
/// THE WALL'S QUESTION TURNED ROUND. The memories grid asks which nights you
/// have; this asks where a photograph is when you cannot remember whose night
/// it was. Same rows, same gate, same reads — pivoted from events to pictures,
/// which is the whole feature and the reason it is not a second archive.
///
/// NEWEST FIRST, which is the opposite of every per-event read in the product,
/// and deliberately: a tile takes the first picture because a face that changes
/// on every upload is not a face, while this surface exists to find the thing
/// you just took. The server's own docstring carries the rule.
///
/// DENSE ON PURPOSE. A wall tile is a picture of an occasion and gets room to
/// be one; these are a contact sheet you scan, so they are small, square and
/// two pixels apart. The month heading is the only chrome, because the only
/// thing anybody brings to this screen is a rough sense of when.
///
/// HEARTS, THE COVER AND SAVE, as everywhere a picture opens (Sep 16 2026 —
/// this used to leave them to the memory, and a picture with a heart in one
/// place and none in another reads as broken). The server reads the likes for
/// the page it hands over, not per event.
class AlbumScreen extends StatefulWidget {
  const AlbumScreen({
    super.key,
    required this.load,
    required this.onOpenEvent,
    this.onLike,
    this.onPin,
    this.downloadUrl,
    this.onOpenHidden,
  });

  /// HIDDEN MEMORIES (owner, Sep 27 2026): the way back to the nights taken
  /// off the wall, as an icon-only button in the top row. Null: no button.
  final VoidCallback? onOpenHidden;

  /// One page of the album: `(offset, limit)`. The server recomposes the
  /// merged list per request, so paging is an offset rather than a cursor —
  /// a camera roll goes up in one batch and a dozen rows share a second.
  final Future<Map<String, dynamic>?> Function(int offset, int limit) load;

  /// Into the event a picture came from. The album knows which one; the
  /// caller knows how to open it.
  final void Function(int buildId) onOpenEvent;

  /// Like one picture on its event: `{likes, liked}` from the server, or null.
  final Future<Map<String, dynamic>?> Function(int buildId, String ref, bool liked)? onLike;

  /// Pin one as its event's cover (hosts), '' to unpin: the pin that stuck.
  final Future<String?> Function(int buildId, String ref)? onPin;

  /// What to fetch to keep one picture or clip.
  final Future<Map<String, dynamic>?> Function(String url)? downloadUrl;

  @override
  State<AlbumScreen> createState() => _AlbumScreenState();
}

/// WHEN A PICTURE IS FROM: the platform's own stamp when it has one, the
/// event's day when it does not. Never the page-named `at` — that is a field
/// the page chose in a format the page writes, so it is right to show and
/// wrong to compute on.
///
/// File-level rather than a static on the grid's state, because the VIEWER
/// needs it too and a state class reaching into another state class for a
/// pure function is a coupling that only looks free.
DateTime? albumDayOf(
  Map<String, dynamic> item,
  Map<String, Map<String, dynamic>> events,
) {
  final on = item['on']?.toString();
  final parsed = on == null ? null : DateTime.tryParse(on);
  if (parsed != null) return parsed.toLocal();

  final ev = events['${item['build_id']}'];
  final when = ev?['when']?.toString();
  return when == null ? null : DateTime.tryParse(when);
}

/// The page size this screen asks for. Four short strings a picture, so a
/// screenful is cheap; the server caps what it will hand over.
const int kAlbumPage = 120;

class _AlbumScreenState extends State<AlbumScreen> {
  final ScrollController _scroll = ScrollController();
  final List<Map<String, dynamic>> _items = <Map<String, dynamic>>[];
  final Map<String, Map<String, dynamic>> _events = <String, Map<String, dynamic>>{};

  int _total = 0;
  bool _more = true;
  bool _loading = false;
  bool _failed = false;

  /// MEDIA or FILES — the WhatsApp media-section split. One dump underneath,
  /// two ways of looking at it: pictures and clips as a contact sheet, files
  /// as a list you read the names of.
  bool _filesTab = false;

  static bool _isFile(Map<String, dynamic> item) => item['kind']?.toString() == 'file';

  List<Map<String, dynamic>> get _visible =>
      _items.where((i) => _isFile(i) == _filesTab).toList();

  /// A tab that is short while the server still has more keeps asking, so the
  /// Files tab is not empty just because the first page happened to be all
  /// photographs. Bounded by the server's own `more`.
  static const int _fillTo = 60;

  void _topUp() {
    if (!_more || _loading || _visible.length >= _fillTo) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadMore();
    });
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  // A screen and a half of runway, so the next page is usually already there
  // by the time the thumb reaches it.
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels > pos.maxScrollExtent - 1200) _loadMore();
  }

  Future<void> _loadMore() async {
    if (_loading || !_more) return;
    setState(() {
      _loading = true;
      _failed = false;
    });

    final page = await widget.load(_items.length, kAlbumPage);
    if (!mounted) return;

    setState(() {
      _loading = false;
      if (page == null) {
        _failed = true;
        return;
      }

      final rows = page['items'];
      if (rows is List) {
        for (final r in rows) {
          if (r is Map) _items.add(Map<String, dynamic>.from(r));
        }
      }
      final events = page['events'];
      if (events is Map) {
        events.forEach((k, v) {
          if (v is Map) _events['$k'] = Map<String, dynamic>.from(v);
        });
      }
      _total = (page['total'] as num?)?.toInt() ?? _items.length;
      _more = page['more'] == true && rows is List && rows.isNotEmpty;
    });
    _topUp();
  }

  // ==================================================================
  // WHEN A PICTURE IS FROM
  // ==================================================================

  /// Sections in the order the server sorted them, so grouping never
  /// reorders anything. A picture the platform cannot date at all keeps the
  /// heading above it — it is already in the right place in the sequence, and
  /// a stray "Undated" band would say so in the middle of a month.
  List<_Section> _sections() {
    final out = <_Section>[];
    for (final item in _visible) {
      final d = albumDayOf(item, _events);
      final label = d == null
          ? (out.isEmpty ? '' : out.last.label)
          : MemoriesGrid.monthYear(d);
      if (out.isEmpty || out.last.label != label) {
        out.add(_Section(label, <Map<String, dynamic>>[]));
      }
      out.last.items.add(item);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sections = _sections();

    // THE HOUSE FRAME (widgets/mimi_ui.dart). The Media / Files switch sits
    // in the top row, and the count beside the title tells somebody whether
    // what they want is a scroll away or a hundred, before they start.
    return MimiScreen(
      title: mimiNarrow(context) ? 'Photos' : 'Photos & files',
      titleTrailing: _total > 0
          ? Text(
              '$_total',
              style: TextStyle(
                fontSize: MimiType.rowTitle,
                fontWeight: FontWeight.w600,
                color: cs.onSurface.withValues(alpha: 0.4),
              ),
            )
          : null,
      actions: [
        // Icon only, and quiet: what this person put away, one tap from
        // everything they kept.
        if (widget.onOpenHidden != null)
          MimiCircleButton(
            key: const ValueKey('album-hidden-memories'),
            icon: Icons.visibility_off_outlined,
            tooltip: 'Hidden memories',
            onPressed: widget.onOpenHidden,
          ),
        MimiSwitch<bool>(
          value: _filesTab,
          segments: const [
            MimiSegment(false, 'Media', icon: Icons.photo_library_outlined),
            MimiSegment(true, 'Files', icon: Icons.description_outlined),
          ],
          onChanged: (files) {
            setState(() => _filesTab = files);
            _topUp();
          },
        ),
      ],
      body: _visible.isEmpty ? _emptyOrLoading(cs) : _sheet(sections),
    );
  }

  Widget _emptyOrLoading(ColorScheme cs) {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    // The house empty state (MimiEmptyState): Files wears a document, not a
    // photo (walk, Sep 28 2026).
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MimiEmptyState(
              icon: _failed
                  ? Icons.cloud_off_outlined
                  : _filesTab
                      ? Icons.description_outlined
                      : Icons.photo_library_outlined,
              title: _failed
                  ? "Couldn't load them just now"
                  : _filesTab
                      ? 'No files yet'
                      : 'No photos yet',
              line: _failed
                  ? null
                  : _filesTab
                      ? 'Documents anyone adds to your events collect here, newest first.'
                      : 'Everything anyone adds to your events collects here, newest first – so a picture is findable even when the night it came from is not.',
              action: _failed ? MimiLink(label: 'Try again', onPressed: _loadMore) : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _sheet(List<_Section> sections) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        for (final section in sections) ...[
          SliverToBoxAdapter(child: _heading(section.label)),
          if (_filesTab)
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, i) => _fileRow(section.items[i]),
                childCount: section.items.length,
              ),
            )
          else
          SliverPadding(
            padding: EdgeInsets.zero,
            sliver: SliverGrid(
              // STILL A CONTACT SHEET — dense is right for a dump you scan —
              // but sized for the screen it is on: 132 made thumbnails too
              // small to recognise anything on a desktop. Small gaps and
              // rounded corners (see `_tile`) instead of 2pt slits.
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: narrow ? 128 : 190,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _tile(section.items[i]),
                childCount: section.items.length,
              ),
            ),
          ),
        ],
        SliverToBoxAdapter(
          child: SizedBox(
            height: _more ? 72 : 96,
            child: _more
                ? const Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : null,
          ),
        ),
      ],
    );
  }

  Widget _heading(String label) {
    if (label.isEmpty) return const SizedBox(height: 8);
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 22, 2, 12),
      child: Text(
        label,
        style: mimiHeaderStyle(
          TextStyle(
            fontSize: MimiType.section,
            fontWeight: FontWeight.w800,
            color: cs.onSurface,
          ),
        ),
      ),
    );
  }

  Widget _tile(Map<String, dynamic> item) {
    final cs = Theme.of(context).colorScheme;
    final url = item['url']?.toString() ?? '';
    final kind = item['kind']?.toString() ?? 'image';
    // Not every event leaves photographs. A study session leaves files, and
    // one that went through Image.network was a broken-image icon with no
    // explanation. Three kinds now, and only the image one is a picture.
    final stand = kind == 'file' || (kind == 'video' && '${item['poster'] ?? ''}'.isEmpty);
    final still = kind == 'video' ? '${item['poster'] ?? ''}' : thumbnailUrl(url);

    // UX-AUDIT-4 M6: what the picture is, when, its caption, and — because
    // the album spans every event — which event it came from.
    final day = albumDayOf(item, _events);
    final from = _events['${item['build_id']}']?['title']?.toString();
    final label = mediaSemanticLabel(
      {...item, 'on': day?.toIso8601String()},
      status: from,
    );

    // Who added it: a small face that opens their card (owner, Sep 19 2026).
    // UNDER A MOUSE IT ANSWERS (owner, Sep 29 2026), as an event's Photos
    // section does: the picture eases in and the frame takes an outline.
    return HoverBuilder(builder: (hover) => adderOverlay(context, item, Semantics(
      container: true,
      button: true,
      label: label,
      child: GestureDetector(
      onTap: () => _open(item),
      child: ExcludeSemantics(
      child: HoverTileFace(
        hover: hover,
        outline: context.house.ink,
        radius: 10,
        child: Container(
        color: cs.onSurface.withValues(alpha: 0.06),
        child: stand
            ? Center(
                child: Icon(
                  kind == 'video'
                      ? Icons.play_circle_outline
                      : Icons.description_outlined,
                  color: cs.onSurface.withValues(alpha: 0.45),
                ),
              )
            // A contact-sheet tile: the grid thumbnail, never the original
            // (services/photo_urls.dart). The viewer opens the original.
            : Stack(
                fit: StackFit.expand,
                children: [
                  Image.network(
                    still,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Icon(
                      Icons.broken_image_outlined,
                      size: 18,
                      color: cs.onSurface.withValues(alpha: 0.3),
                    ),
                  ),
                  // A clip's still wears a play mark, so it reads as a video.
                  if (kind == 'video')
                    const Center(
                      child: Icon(Icons.play_circle_fill_rounded, size: 26, color: Colors.white),
                    ),
                ],
              ),
        ),
      ),
      ),
      ),
    )));
  }

  /// A file's name as a person would say it: the last path segment, with the
  /// upload's uuid prefix taken off.
  static String _fileName(Map<String, dynamic> item) {
    final url = item['url']?.toString() ?? '';
    final seg = Uri.tryParse(url)?.pathSegments.lastOrNull ?? url;
    final name = Uri.decodeComponent(seg).replaceFirst(
      RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}-'),
      '',
    );
    return name.isEmpty ? 'File' : name;
  }

  Widget _fileRow(Map<String, dynamic> item) {
    final cs = Theme.of(context).colorScheme;
    final caption = item['caption']?.toString().trim() ?? '';
    final event = _events['${item['build_id']}'];
    final title = event?['title']?.toString() ?? 'An event';
    final day = albumDayOf(item, _events);
    final url = item['url']?.toString() ?? '';

    // Same row as the You sheet's: an icon in the toolbar's grey circle, a
    // bold name, a muted line saying where it came from.
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: context.house.circle,
          shape: BoxShape.circle,
        ),
        child: Icon(Icons.description_outlined, size: 19, color: context.house.circleInk),
      ),
      title: Text(
        caption.isNotEmpty ? caption : _fileName(item),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: MimiType.rowTitle, fontWeight: FontWeight.w700, color: cs.onSurface),
      ),
      subtitle: Text(
        day == null ? title : '$title · ${MemoriesGrid.shortDay(day)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: MimiType.rowLine, color: context.house.muted),
      ),
      onTap: url.isEmpty ? null : () => openExternalUrl(url),
    );
  }

  void _open(Map<String, dynamic> item) {
    final media = _items.where((i) => !_isFile(i)).toList();
    final index = media.indexOf(item);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AlbumViewer(
          items: media,
          // The SAME event maps, not a copy: a pin taken in the viewer is then
          // already true when the next picture from that night opens.
          events: _events,
          index: index < 0 ? 0 : index,
          onOpenEvent: widget.onOpenEvent,
          onLike: widget.onLike,
          onPin: widget.onPin,
          downloadUrl: widget.downloadUrl,
        ),
      ),
    );
  }
}

extension on _AlbumViewerState {
  /// The heart and, for a host, the cover — both keyed on the picture's own
  /// row id, so a picture the platform cannot identify gets neither.
  Widget? _actions() {
    final ref = mediaRef(_item);
    final id = _buildId;
    if (ref.isEmpty || id == null) return null;
    final onLike = widget.onLike;
    final canPin = _event['can_pin'] == true && widget.onPin != null;
    if (onLike == null && !canPin) return null;

    return Row(
      children: [
        if (onLike != null)
          MediaHeart(
            key: ValueKey('album-heart-$id-$ref'),
            item: _item,
            onLike: (item, liked) => onLike(id, ref, liked),
          ),
        const Spacer(),
        if (canPin)
          MediaCoverButton(
            pinned: (_event['pin']?.toString() ?? '') == ref,
            onTap: _togglePin,
          ),
      ],
    );
  }
}

class _Section {
  _Section(this.label, this.items);
  final String label;
  final List<Map<String, dynamic>> items;
}

/// ONE PICTURE, SWIPED — the album's viewer.
///
/// The memory view's frame (black, contained, dots) with the one difference
/// the album needs: the picture in front of you belongs to an event and the
/// person swiping does not necessarily know which, so the event's name is the
/// footer's first line rather than the screen's fixed title.
class AlbumViewer extends StatefulWidget {
  const AlbumViewer({
    super.key,
    required this.items,
    required this.events,
    required this.index,
    required this.onOpenEvent,
    this.onLike,
    this.onPin,
    this.downloadUrl,
    this.onOpenHidden,
  });

  /// HIDDEN MEMORIES (owner, Sep 27 2026): the way back to the nights taken
  /// off the wall, as an icon-only button in the top row. Null: no button.
  final VoidCallback? onOpenHidden;

  final List<Map<String, dynamic>> items;
  final Map<String, Map<String, dynamic>> events;
  final int index;
  final void Function(int buildId) onOpenEvent;
  final Future<Map<String, dynamic>?> Function(int buildId, String ref, bool liked)? onLike;
  final Future<String?> Function(int buildId, String ref)? onPin;
  final Future<Map<String, dynamic>?> Function(String url)? downloadUrl;

  @override
  State<AlbumViewer> createState() => _AlbumViewerState();
}

class _AlbumViewerState extends State<AlbumViewer> {
  late final PageController _pages = PageController(initialPage: widget.index);
  late int _index = widget.index;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _item => widget.items[_index];

  Map<String, dynamic> get _event =>
      widget.events['${_item['build_id']}'] ?? const <String, dynamic>{};

  int? get _buildId => (_item['build_id'] as num?)?.toInt();

  bool _pinning = false;

  // THE COVER IS THE EVENT'S, so the new pin is written onto the event's map
  // — every other picture from that night then knows it is not the cover.
  Future<void> _togglePin() async {
    final onPin = widget.onPin;
    final id = _buildId;
    final ref = mediaRef(_item);
    if (onPin == null || id == null || ref.isEmpty || _pinning) return;
    final current = _event['pin']?.toString() ?? '';
    setState(() => _pinning = true);
    final result = await onPin(id, current == ref ? '' : ref);
    if (!mounted) return;
    setState(() {
      _pinning = false;
      final ev = widget.events['$id'];
      if (result != null && ev != null) ev['pin'] = result;
    });
    if (result == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("That didn't stick. Try again in a moment.")),
      );
    }
  }

  MediaHooks get _hooks => MediaHooks(
        downloadUrl: widget.downloadUrl,
        album: _event['title']?.toString(),
        buildId: _buildId,
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          '${_index + 1} of ${widget.items.length}',
          style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w500),
        ),
        actions: [
          // One at a time here: the album spans every event, and "save all" of
          // a night lives on that night — its memory and its photos.
          if ('${_item['kind'] ?? 'image'}' != 'file')
            MediaSaveMenu(onSaveOne: () => saveMedia(context, _item, _hooks)),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: PhotoPager(
                controller: _pages,
                itemCount: widget.items.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (context, i) => _page(widget.items[i]),
              ),
            ),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _page(Map<String, dynamic> item) {
    final kind = item['kind']?.toString() ?? 'image';

    // A file is not a picture: it opens as itself from the event.
    if (kind == 'file') {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.description_outlined, color: Colors.white38, size: 44),
            const SizedBox(height: 12),
            Text(
              'Open the event to get this one.',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: MimiType.body),
            ),
          ],
        ),
      );
    }

    return MediaPage(item: item);
  }

  // WHICH NIGHT WAS THIS. The line the whole surface exists to answer, so it
  // is the first thing under the picture and not a chip in a corner.
  Widget _footer() {
    final title = _event['title']?.toString() ?? 'An event';
    final icon = _event['icon']?.toString() ?? '';
    final caption = _item['caption']?.toString() ?? '';
    final day = albumDayOf(_item, widget.events);
    final buildId = (_item['build_id'] as num?)?.toInt();
    final canOpen = _event['can_open'] == true && buildId != null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (caption.isNotEmpty) ...[
            // TWO LINES AND NO MORE. The footer is intrinsic and the picture
            // takes what is left, so an unbounded caption is a caption that
            // eats the photograph it describes.
            Text(
              caption,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: MimiType.body, height: 1.35),
            ),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              Expanded(
                child: Text(
                  icon.isEmpty ? title : '$icon  $title',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: MimiType.lead,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (canOpen)
                TextButton(
                  onPressed: () => widget.onOpenEvent(buildId),
                  style: TextButton.styleFrom(foregroundColor: Colors.white70),
                  child: const Text('Open the event'),
                ),
            ],
          ),
          if (day != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                MemoriesGrid.longDay(day),
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.55),
                  fontSize: MimiType.body,
                ),
              ),
            ),
          if (_actions() case final Widget row) ...[
            const SizedBox(height: 8),
            row,
          ],
        ],
      ),
    );
  }
}
