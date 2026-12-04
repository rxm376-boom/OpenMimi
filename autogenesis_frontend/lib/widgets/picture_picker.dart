// CREATE-PLAN §16 — THE HOST'S PICTURE PICKER (owner, Sep 21 2026: "a host
// doing their own search for sure should be a feature… i like the way partiful
// does it").
//
// Partiful's poster picker, in Mimi's frame: a search box, mood chips, tabs
// (Photos · GIFs · a named thing), a grid you tap, and Upload at the top. It
// replaces the artwork section's one-shot "Or name something" row, which set
// the SINGLE top result and could not do GIFs; that row is hidden, not deleted,
// in `artwork_section.dart`.
//
// WHAT A TAP SENDS. Never a URL: each result carries a signed id the server
// handed out (`PicturePicker.search/3`), and `set_cover_image` turns only such
// an id back into a picture for this event — the same rule that keeps a
// host-typed address out of the share card's fetch.
//
// WHAT IT SHOWS. The chips come from the event itself (`picture_moods`: its own
// words, its shape, a few moods), not a fixed seasonal list. The grid OPENS
// on the first of them, already in the search box – a Secret Santa opens on
// Santa, not on the provider's curated lightning and skyscrapers (the walk,
// Sep 23 2026) – and on the provider's curated / trending page only when the
// event has no words to offer, so the grid is never blank. GIPHY's mark and each photographer's name are shown where their work
// is, which is the providers' condition for the free tier.
//
// ONE PICKER, BOTH DOORS: the "Make it yours" panel and the theme sheet both
// open it from `ArtworkSection`.

import 'dart:async';

import 'package:flutter/material.dart';

import '../services/build_channel_service.dart';
import '../services/funnel_client.dart';
import 'mimi_panel_theme.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// What the picker ended with.
enum PicturePickerResult { picked, upload }

/// Opens the picker full screen. Resolves to [PicturePickerResult.picked] once
/// a picture is on the event, [PicturePickerResult.upload] when the host chose
/// Upload (the caller runs its own upload flow — the one every image goes
/// through), or null when they backed out.
Future<PicturePickerResult?> showPicturePicker(
  BuildContext context, {
  required BuildChannelService svc,
  required String door,
  bool canUpload = true,
  ValueChanged<String>? onBackground,
  ValueChanged<String>? onGif,
  ValueChanged<String>? onPicture,
}) {
  FunnelClient.instance.track('picker_opened', buildId: svc.buildId, props: {'door': door});
  return Navigator.of(context).push<PicturePickerResult>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => PicturePicker(svc: svc, canUpload: canUpload, onBackground: onBackground, onGif: onGif, onPicture: onPicture),
    ),
  );
}

class PicturePicker extends StatefulWidget {
  const PicturePicker({super.key, required this.svc, this.canUpload = true, this.onBackground, this.onGif, this.onPicture});

  final BuildChannelService svc;
  final bool canUpload;

  /// THE PAGE'S BACKGROUND PHOTO (MEDIA-AUDIT U2, Sep 28 2026). Given, the
  /// picker finds a photo for the Background slot instead of the cover:
  /// Photos only (a GIF is never a background, `Ground` says why), and the
  /// tapped photo's address is handed here for the Look page to stage – the
  /// cover is not touched.
  final ValueChanged<String>? onBackground;

  /// A GIF TO PLACE ON THE PAGE (DECORATE-PLAN §3). Given, the picker finds
  /// GIFs only, and the tapped one's address is handed here for Make it
  /// yours to place – the cover is not touched.
  final ValueChanged<String>? onGif;

  /// A PICTURE FOR A BLOCK ON THE PAGE (Journey 17: only the cover could find
  /// one). Given, every tab is open – a photo, a GIF, an album – and the
  /// tapped picture's address is handed here for the block to keep; the
  /// cover is not touched. A Pexels photo is copied into the host's uploads
  /// on the way (`Cover.resolve_pick`).
  final ValueChanged<String>? onPicture;

  @override
  State<PicturePicker> createState() => _PicturePickerState();
}

enum _Tab { photos, gifs, named }

class _PicturePickerState extends State<PicturePicker> {
  final _query = TextEditingController();
  Timer? _debounce;

  _Tab _tab = _Tab.photos;
  String _kind = 'music';
  List<String> _moods = const [];

  List<Map<String, dynamic>> _results = const [];
  bool _more = false;
  int _page = 0;
  // True from the start: the first search waits for the event's words.
  bool _loading = true;

  // The search box holds a MOOD the picker chose, not a name the host typed.
  // A mood is a picture of a thing, never a title, so the Named tab starts
  // from an empty box rather than looking up an album called "potluck".
  bool _moodInBox = false;
  String? _error;
  String? _setting; // the id being put on the event

  // A named thing has one right picture, so these are chips, not a grid.
  static const _kinds = [
    ('music', 'Album'),
    ('movie', 'Film'),
    ('tv', 'Show'),
    ('book', 'Book'),
    ('logo', 'Logo'),
  ];

  String get _tabKey => switch (_tab) {
        _Tab.photos => 'photos',
        _Tab.gifs => 'gifs',
        _Tab.named => _kind,
      };

  // The slot a pick fills: the cover, the page's background or a decoration.
  ValueChanged<String>? get _handOff => widget.onBackground ?? widget.onGif ?? widget.onPicture;

  @override
  void initState() {
    super.initState();
    if (widget.onGif != null) _tab = _Tab.gifs;
    widget.svc.pictureMoods().then((m) {
      if (!mounted) return;
      setState(() => _moods = m);
      // Only if nothing has searched yet – a host who typed while the words
      // were on their way keeps their own search.
      if (_seq != 0) return;
      if (m.isNotEmpty && _query.text.trim().isEmpty) {
        _query.text = m.first;
        _moodInBox = true;
      }
      _search(how: 'open');
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  // A search REPLACES the grid; "Load more" appends. Each answer is checked
  // against the request that asked for it, so a slow first page can never land
  // on top of a later search.
  int _seq = 0;

  Future<void> _search({required String how, bool more = false}) async {
    final seq = ++_seq;
    final page = more ? _page + 1 : 0;
    final query = _query.text.trim();
    setState(() {
      _loading = true;
      _error = null;
      if (!more) {
        _results = const [];
        _more = false;
      }
    });
    if (!more) {
      FunnelClient.instance.track('picker_searched', buildId: widget.svc.buildId, props: {
        'tab': _tabKey,
        'how': how,
      });
    }
    final r = await widget.svc.searchPictures(tab: _tabKey, query: query, page: page);
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      _error = r.error;
      _page = page;
      _more = r.more;
      _results = more ? [..._results, ...r.results] : r.results;
    });
  }

  void _typed(String _) {
    _moodInBox = false;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () => _search(how: 'typed'));
  }

  void _chip(String mood) {
    _query.text = mood;
    _moodInBox = true;
    // Moods are pictures of things, so a chip always searches photos or GIFs.
    if (_tab == _Tab.named) _tab = _Tab.photos;
    _search(how: 'chip');
  }

  Future<void> _pick(Map<String, dynamic> r, int position) async {
    final id = '${r['id'] ?? ''}';
    if (id.isEmpty || _setting != null) return;
    setState(() => _setting = id);
    final background = _handOff;
    String? error;
    if (background != null) {
      final r = await widget.svc.resolvePicturePick(id);
      error = r.error;
      if (r.url != null) background(r.url!);
    } else {
      error = await widget.svc.setCoverImage(pick: id);
    }
    if (!mounted) return;
    setState(() => _setting = null);
    if (error != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    FunnelClient.instance.track('picker_picked', buildId: widget.svc.buildId, props: {
      'tab': _tabKey,
      'position': position,
      'slot': widget.onGif != null ? 'decoration' : (widget.onPicture != null ? 'block' : (background != null ? 'background' : 'cover')),
    });
    Navigator.of(context).pop(PicturePickerResult.picked);
  }

  @override
  Widget build(BuildContext context) {
    return MimiPanelTheme(
      child: MimiScreen(
        title: widget.onGif != null ? 'Find a GIF' : (widget.onBackground != null ? 'Find a background' : 'Find a picture'),
        backTooltip: 'Close',
        actions: [
          if (widget.canUpload)
            MimiPill(
              icon: Icons.upload_outlined,
              label: 'Upload',
              onPressed: () => Navigator.of(context).pop(PicturePickerResult.upload),
            ),
        ],
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _query,
              textInputAction: TextInputAction.search,
              onChanged: _typed,
              onSubmitted: (_) {
                _debounce?.cancel();
                _search(how: 'typed');
              },
              decoration: InputDecoration(
                hintText: _tab == _Tab.named ? 'Name it – an album, a film, a book…' : 'Search pictures',
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: context.house.hairline),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: context.house.hairline),
                ),
              ),
            ),
            if (_moods.isNotEmpty) ...[
              const SizedBox(height: 10),
              // One scrolling row: at 3.1x text a wrap of eight chips would
              // push the grid off the screen.
              SizedBox(
                height: 40,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _moods.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 6),
                  itemBuilder: (_, i) => ActionChip(
                    label: Text(_moods[i], style: const TextStyle(fontSize: MimiType.rowLine)),
                    visualDensity: VisualDensity.compact,
                    backgroundColor: Colors.white,
                    side: BorderSide(color: context.house.hairline),
                    onPressed: () => _chip(_moods[i]),
                  ),
                ),
              ),
            ],
            // A background is a photo: no GIFs, no named album (U2); a GIF
            // to place is a GIF.
            if (widget.onBackground == null && widget.onGif == null) ...[
            const SizedBox(height: 10),
            // Scrolls sideways rather than squeezing: at 3.1x text the three
            // segments are wider than a device, and a clipped "Pho…" reads worse
            // than a switch you can slide.
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: MimiSwitch<_Tab>(
                value: _tab,
                segments: const [
                  MimiSegment(_Tab.photos, 'Photos', icon: Icons.photo_outlined),
                  MimiSegment(_Tab.gifs, 'GIFs', icon: Icons.gif_box_outlined),
                  MimiSegment(_Tab.named, 'Named', icon: Icons.album_outlined),
                ],
                onChanged: (t) {
                  if (t == _tab) return;
                  setState(() {
                    _tab = t;
                    if (t == _Tab.named && _moodInBox) {
                      _query.clear();
                      _moodInBox = false;
                    }
                  });
                  _search(how: 'tab');
                },
              ),
            ),
            ],
            if (_tab == _Tab.named) ...[
              const SizedBox(height: 8),
              // One scrolling row, like the moods above: at 3.1x text a wrap
              // of five kinds took three lines and pushed the grid – and its
              // "type the name" line – off the bottom of the screen.
              SizedBox(
                height: 40,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _kinds.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 6),
                  itemBuilder: (_, i) {
                    final (k, label) = _kinds[i];
                    return ChoiceChip(
                      label: Text(label, style: const TextStyle(fontSize: MimiType.rowLine)),
                      selected: _kind == k,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        setState(() => _kind = k);
                        if (_query.text.trim().isNotEmpty) _search(how: 'tab');
                      },
                    );
                  },
                ),
              ),
            ],
            const SizedBox(height: 10),
            Expanded(child: _grid(context)),
            // Pexels' condition for unlimited free use is that the app
            // credits them where their photos are chosen (MEDIA-AUDIT S3,
            // Sep 28 2026) – the same footer GIPHY's mark has always had.
            if (_tab == _Tab.photos)
              Padding(
                padding: EdgeInsets.only(top: 6, bottom: 4),
                child: Text(
                  'Photos provided by Pexels',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: MimiType.label, fontWeight: FontWeight.w700, color: context.house.muted),
                ),
              ),
            if (_tab == _Tab.gifs)
              Padding(
                padding: EdgeInsets.only(top: 6, bottom: 4),
                child: Text(
                  'Powered by GIPHY',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: MimiType.label, fontWeight: FontWeight.w800, letterSpacing: 0.6, color: context.house.muted),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _grid(BuildContext context) {
    if (_results.isEmpty) {
      final String line;
      if (_loading) {
        return const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)));
      } else if (_error != null) {
        line = _error!;
      } else if (_tab == _Tab.named && _query.text.trim().isEmpty) {
        line = 'Type the name and pick what it is – Mimi finds its real cover.';
      } else {
        line = 'Nothing for that – try another word.';
      }
      // Scrolls when the grid's share of a short, large-text screen is less
      // than the line needs.
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(line, textAlign: TextAlign.center, style: TextStyle(color: context.house.muted, fontSize: MimiType.body)),
              if (_error != null) ...[
                const SizedBox(height: 8),
                MimiLink(label: 'Try again', onPressed: () => _search(how: 'retry')),
              ],
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        final columns = (c.maxWidth / 170).floor().clamp(2, 5);
        return CustomScrollView(
          slivers: [
            SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _tile(_results[i], i),
                childCount: _results.length,
              ),
            ),
            if (_more || _loading)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Center(
                    child: _loading
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : MimiLink(label: 'Show more', onPressed: () => _search(how: 'more', more: true)),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _tile(Map<String, dynamic> r, int i) {
    final thumb = '${r['thumb'] ?? ''}';
    final credit = '${r['credit'] ?? ''}'.trim();
    final provider = '${r['provider'] ?? ''}';
    final setting = _setting == r['id'];
    return Semantics(
      button: true,
      label: credit.isEmpty ? 'Use this picture' : 'Use this picture by $credit',
      child: Material(
        color: context.house.circle,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _setting == null ? () => _pick(r, i) : null,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (thumb.isNotEmpty)
                Image.network(
                  thumb,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              // The photographer's name where their photo is (Pexels asks for
              // the credit where it can be given).
              if (credit.isNotEmpty && provider == 'pexels')
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(6, 10, 6, 4),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0x99000000)],
                      ),
                    ),
                    child: Text(
                      credit,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: MimiType.micro, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              if (setting)
                const ColoredBox(
                  color: Color(0x66FFFFFF),
                  child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
