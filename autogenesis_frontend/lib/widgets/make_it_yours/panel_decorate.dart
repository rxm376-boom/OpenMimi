// DECORATE-PLAN (owner, Sep 29 2026) – Make it yours → Decorate.
//
// Stickers, words, photos, GIFs and the event's own drawings, placed on the
// page. A new one lands on the part of the page the host is looking at (the
// block across the middle of the screen, `DecorBlocks.middle`), selected, to
// be dragged from there; it is pinned to that block from then on. Like every
// edit to what guests see, it waits for Save.
//
// Under the adds, everything on the page, block by block, each with its own
// remove – the one place to find a decoration that has become hard to reach.

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../renderer/ast_renderer.dart' show astActiveRoot, astRootInsertPath;
import '../../renderer/decor.dart';
import '../../renderer/design_tokens.dart';
import '../../renderer/state_resolver.dart';
import '../../services/build_channel_service.dart';
import '../../services/funnel_client.dart';
import '../event_panel.dart';
import '../house_palette.dart';
import '../motif_background.dart';
import '../picture_picker.dart';
import '../text_roles.dart';

class PanelDecorate extends StatefulWidget {
  const PanelDecorate({
    super.key,
    required this.svc,
    required this.tokens,
    this.pageState,
    this.onPickPhoto,
    this.opensAt,
  });

  final BuildChannelService svc;

  /// The EVENT's palette: the drawings are drawn in it.
  final DesignTokens tokens;

  /// The state the page is drawn with, so the blocks listed are the ones on
  /// screen (Plans or Memories).
  final Map<String, dynamic>? pageState;

  /// The host screen's own upload flow; returns the hosted address.
  final Future<String?> Function()? onPickPhoto;

  /// The part the page opens at – 'stickers', 'words' or 'pictures' – from
  /// the Design side's three tiles (owner, Sep 29 2026). Null: the top.
  final String? opensAt;

  /// How many decorations the event's pages carry – the row's summary.
  static int countOn(Map<String, dynamic>? ast) {
    var n = 0;
    void walk(Object? v) {
      if (v is Map) {
        final d = v['decor'];
        if (d is List) n += d.length;
        final kids = v['children'];
        if (kids is List) kids.forEach(walk);
      }
    }

    final screens = ast?['screens'];
    if (screens is Map) {
      screens.values.forEach(walk);
    } else {
      walk(ast?['ui']);
    }
    return n;
  }

  @override
  State<PanelDecorate> createState() => _PanelDecorateState();
}

/// A top-level block of the page being edited.
typedef _Block = ({List<Object> path, Map node, int index});

class _PanelDecorateState extends State<PanelDecorate> {
  final _words = TextEditingController();
  bool _busy = false;

  /// Each part's title, to open the page scrolled to it ([PanelDecorate.opensAt]).
  final _parts = {for (final p in const ['stickers', 'words', 'pictures']) p: GlobalKey()};

  // The event's own stickers (Journey 21), the everyday set until they come.
  late final Future<List<({String key, String label, List<String> stickers})>> _stickers = widget.svc.stickerGroups();

  @override
  void initState() {
    super.initState();
    final at = _parts[widget.opensAt];
    if (at != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = at.currentContext;
        if (mounted && c != null) Scrollable.ensureVisible(c);
      });
    }
  }

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _state => widget.pageState ?? widget.svc.state;

  // The page's blocks, read from the tree (not from the screen), so the list
  // is right the moment a write lands.
  List<_Block> _blocks() {
    final ast = widget.svc.ast;
    final end = astRootInsertPath(ast, _state);
    final root = astActiveRoot(ast, _state);
    if (end == null || root is! Map) return const [];
    final kids = (root['children'] as List?)?.whereType<Map>().toList() ?? const <Map>[];
    if (end.last != kids.length) return const [];
    final base = end.sublist(0, end.length - 1);
    return [
      for (var i = 0; i < kids.length; i++)
        if ('${kids[i]['nid'] ?? ''}'.isNotEmpty && kids[i]['type'] != 'Spacer')
          (path: [...base, i], node: kids[i], index: i),
    ];
  }

  // The block the host is looking at – else the first.
  _Block? _target() {
    final blocks = _blocks();
    if (blocks.isEmpty) return null;
    final seen = DecorBlocks.middle(MediaQuery.sizeOf(context));
    if (seen != null) {
      for (final b in blocks) {
        if ('${b.node['nid']}' == seen.nid) return b;
      }
    }
    return blocks.first;
  }

  Future<void> _add(String kind, String value, [Map<String, dynamic> extra = const {}]) async {
    if (_busy) return;
    final b = _target();
    if (b == null) {
      _say('Add a block to the page first – decorations sit on the page\'s blocks.');
      return;
    }
    final existing = decorOf(b.node);
    if (existing.length >= 12) {
      _say('That part of the page has 12 already – remove one to add another.');
      return;
    }
    final seen = DecorBlocks.middle(MediaQuery.sizeOf(context));
    final at = seen != null && seen.nid == '${b.node['nid']}'
        ? DecorBlocks.landing(seen, MediaQuery.sizeOf(context), existing.length)
        : const [Offset(0.86, 0.14), Offset(0.14, 0.86), Offset(0.14, 0.14), Offset(0.86, 0.86)][existing.length % 4];
    final item = <String, dynamic>{
      'id': newDecorId(),
      'kind': kind,
      'value': value,
      'x': double.parse(at.dx.toStringAsFixed(3)),
      'y': double.parse(at.dy.toStringAsFixed(3)),
      'size': kDecorDefaultSize[kind] ?? 0.12,
      'rot': kind == 'sticker' || kind == 'photo' ? ((existing.length * 7) % 17) - 8 : 0,
      ...extra,
    };
    setState(() => _busy = true);
    final ok = await widget.svc.draftNodeOp('set_style', b.path, '${b.node['type']}', {
      'decor': [...existing, item],
      'nid': '${b.node['nid']}',
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) DecorBlocks.selected.value = item['id'] as String;
  }

  Future<void> _remove(_Block b, String id) async {
    if (_busy) return;
    setState(() => _busy = true);
    await widget.svc.draftNodeOp('set_style', b.path, '${b.node['type']}', {
      'decor': [for (final d in decorOf(b.node)) if (d['id'] != id) d],
      'nid': '${b.node['nid']}',
    });
    if (mounted) setState(() => _busy = false);
  }

  void _say(String words) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(words)));

  Future<void> _photo() async {
    final pick = widget.onPickPhoto;
    if (pick == null || _busy) return;
    // A photo is found or uploaded through the one picture door (Journey 17:
    // Decorate searched GIFs and never photos).
    String? picked;
    final result = await showPicturePicker(context, svc: widget.svc, door: 'decorate_photo', onPicture: (url) => picked = url);
    if (!mounted) return;
    final url = switch (result) {
      PicturePickerResult.picked => picked,
      PicturePickerResult.upload => await pick(),
      null => null,
    };
    if (url == null || url.isEmpty || !mounted) return;
    await _add('photo', url, {'frame': 'print'});
  }

  Future<void> _gif() async {
    String? picked;
    await showPicturePicker(
      context,
      svc: widget.svc,
      door: 'decorate',
      canUpload: false,
      onGif: (url) => picked = url,
    );
    if (picked == null || !mounted) return;
    await _add('gif', picked!);
  }

  void _addWords() {
    final w = _words.text.trim();
    if (w.isEmpty) return;
    _words.clear();
    _add('words', w, {'font': 'display', 'tone': 'text'});
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final house = context.house;
    final muted = roleStyle(TextRole.rowLine, tokens: t, house: house).copyWith(color: t.textMuted);
    final drawings = decorDrawings(widget.svc.motif);

    Widget pill(IconData icon, String label, VoidCallback? onTap, String key) => FilledButton.icon(
          key: ValueKey('decorate-$key'),
          style: eventPanelPillStyle(t, compact: true, house: house),
          onPressed: _busy ? null : onTap,
          icon: Icon(icon, size: 18),
          label: Text(label),
        );

    return ListenableBuilder(
      listenable: widget.svc,
      builder: (context, _) {
        final blocks = _blocks();
        final placed = [for (final b in blocks) for (final d in decorOf(b.node)) (block: b, item: d)];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Stickers, words and pictures on your page. Each one stays on the part of the page it is on, '
              'on every screen. Drag it to move it; tap it to size, turn or remove it.',
              style: muted,
            ),
            EventPanelSection('Stickers', key: _parts['stickers']),
            FutureBuilder<List<({String key, String label, List<String> stickers})>>(
              future: _stickers,
              builder: (context, snap) {
                final served = snap.data ?? const [];
                final groups = served.isNotEmpty ? served : [(key: 'everyday', label: '', stickers: kEventEmoji)];
                Widget grid(String group, List<String> stickers) => Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        for (final e in stickers)
                          InkWell(
                            key: ValueKey('decorate-sticker-$e'),
                            borderRadius: BorderRadius.circular(10),
                            onTap: _busy
                                ? null
                                : () {
                                    FunnelClient.instance.track('sticker_picked', buildId: widget.svc.buildId, props: {'group': group});
                                    _add('sticker', e);
                                  },
                            child: Padding(
                              padding: const EdgeInsets.all(6),
                              child: Text(e, style: const TextStyle(fontSize: MimiType.section)),
                            ),
                          ),
                      ],
                    );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final g in groups) ...[
                      if (groups.length > 1 && g.label.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6, bottom: 2),
                          child: Text(g.label, style: muted),
                        ),
                      grid(g.key, g.stickers),
                    ],
                  ],
                );
              },
            ),
            EventPanelSection('Words', key: _parts['words']),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('decorate-words-field'),
                    controller: _words,
                    maxLength: 80,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _addWords(),
                    decoration: const InputDecoration(
                      hintText: 'BYOB!',
                      isDense: true,
                      counterText: '',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                pill(Icons.add, 'Add', _addWords, 'words-add'),
              ],
            ),
            const SizedBox(height: 4),
            Text('For a flourish. Anything guests must read belongs in the page itself.', style: muted),
            EventPanelSection('Pictures', key: _parts['pictures']),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.onPickPhoto != null) pill(Icons.add_photo_alternate_outlined, 'Add a photo', _photo, 'photo'),
                pill(Icons.gif_box_outlined, 'Find a GIF', _gif, 'gif'),
              ],
            ),
            if (drawings.isNotEmpty) ...[
              const EventPanelSection("The event's drawing"),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var i = 0; i < drawings.length; i++)
                    _DrawingTile(
                      key: ValueKey('decorate-drawing-$i'),
                      svg: MotifPaint.paint(drawings[i], t, motif: widget.svc.motif),
                      tokens: t,
                      onTap: _busy ? null : () => _add('drawing', '$i'),
                    ),
                ],
              ),
            ],
            EventPanelSection(placed.isEmpty ? 'On the page' : 'On the page (${placed.length})'),
            if (placed.isEmpty)
              Text('Nothing yet.', style: muted)
            else
              EventPanelCard(
                indent: 16,
                children: [
                  for (final p in placed)
                    EventPanelRow(
                      key: ValueKey('decorate-placed-${p.item['id']}'),
                      tokens: t,
                      title: _what(p.item),
                      subtitle: 'On ${_where(p.block)}',
                      onTap: () => DecorBlocks.selected.value = '${p.item['id']}',
                      trailing: IconButton(
                        tooltip: 'Remove',
                        onPressed: _busy ? null : () => _remove(p.block, '${p.item['id']}'),
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }

  String _what(Map<String, dynamic> d) => switch ('${d['kind']}') {
        'sticker' => '${d['value']}  Sticker',
        'words' => '“${d['value']}”',
        'photo' => 'A photo',
        'gif' => 'A GIF',
        'drawing' => 'The drawing',
        _ => 'A decoration',
      };

  // The block, as the host reads it: the banner, or its first words.
  String _where(_Block b) {
    if (b.index == 0 && b.node['type'] == 'Band') return 'the banner';
    String? first(Object? n) {
      if (n is! Map) return null;
      for (final k in const ['content', 'title', 'label', 'value']) {
        final v = n[k];
        if (v is String && v.trim().isNotEmpty) {
          final s = StateResolver.resolveString(v, _state).trim();
          if (s.isNotEmpty && !s.startsWith(r'$')) return s;
        }
      }
      final kids = n['children'];
      if (kids is List) {
        for (final c in kids) {
          final s = first(c);
          if (s != null) return s;
        }
      }
      return null;
    }

    final words = first(b.node);
    if (words == null) return 'block ${b.index + 1}';
    return '“${words.length > 30 ? '${words.substring(0, 30)}…' : words}”';
  }
}

class _DrawingTile extends StatelessWidget {
  const _DrawingTile({super.key, required this.svg, required this.tokens, required this.onTap});

  final String? svg;
  final DesignTokens tokens;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        width: 72,
        height: 72,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: tokens.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: tokens.border),
        ),
        child: svg == null ? const SizedBox.shrink() : SvgPicture.string(svg!, fit: BoxFit.contain),
      ),
    );
  }
}
