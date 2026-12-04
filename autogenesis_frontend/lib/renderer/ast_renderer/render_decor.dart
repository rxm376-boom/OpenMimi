part of '../ast_renderer.dart';

// DECORATE-PLAN (owner, Sep 29 2026) – the host's stickers, photos, words,
// the event's own drawings and GIFs, drawn over the page's top-level blocks.
//
// Each block carries its own ("decor", `decor.dart`), placed as a share of
// the block's box, so a decoration stays on the part of the page it was put
// on at every width and whatever else changes on the page. In front of the
// page, where Look → Effect drifts behind it.
//
// FOR GUESTS: drawn, never in the way – no taps reach them (what is under a
// sticker still works), and a screen reader skips all but the words, which
// it reads after their block.
//
// IN EDIT MODE: tap to select (size, turn, the kind's own settings, remove),
// drag to move; dropped on another block, it is pinned there instead – one
// op (`move_decor`), so one undo. Every change is a draft edit: Save shows it
// to guests.

extension _DecorBuilders on _RenderNode {
  /// A top-level block with its decorations over it.
  Widget _withDecor(BuildContext context, Widget built, Map childNode, int index) {
    final items = decorOf(childNode);
    final nid = '${childNode['nid'] ?? ''}';
    final kids = (node['children'] as List?)?.whereType<Map>().length ?? 0;
    final editable = EditScope.of(context) &&
        jsonPath != null &&
        onNodeOp != null &&
        nid.isNotEmpty &&
        index < kids &&
        childNode['type'] != 'Spacer';
    if (items.isEmpty && !editable) return built;
    return _DecorLayer(
      key: ValueKey('decor-$nid-$index'),
      node: childNode,
      path: editable ? [...jsonPath!, 'children', index] : null,
      onNodeOp: editable ? onNodeOp : null,
      tokens: t(context),
      child: built,
    );
  }
}

class _DecorLayer extends StatefulWidget {
  const _DecorLayer({
    super.key,
    required this.node,
    required this.path,
    required this.onNodeOp,
    required this.tokens,
    required this.child,
  });

  final Map node;

  /// The block's path in the document – null when it cannot be edited here.
  final List<Object>? path;
  final void Function(String op, List<Object> path, String type, [Map<String, dynamic>? props])? onNodeOp;
  final DesignTokens tokens;
  final Widget child;

  @override
  State<_DecorLayer> createState() => _DecorLayerState();
}

class _DecorLayerState extends State<_DecorLayer> {
  // Where a piece is being dragged to, by id – held until the write comes
  // back, so a drop never jumps back for a moment.
  final Map<String, Offset> _drag = {};

  // The piece under the finger – held here, not in the build, because the
  // drag rebuilds this layer on every move.
  ({String id, bool wasSelected, Offset moved})? _grab;

  bool get _editing => widget.path != null && widget.onNodeOp != null;
  String get _nid => '${widget.node['nid'] ?? ''}';
  String get _type => '${widget.node['type'] ?? ''}';

  void _register() {
    if (_editing) {
      DecorBlocks.register(this, DecorTarget(nid: _nid, type: _type, path: widget.path!, node: widget.node, context: context));
    } else {
      DecorBlocks.unregister(this);
    }
  }

  @override
  void didUpdateWidget(covariant _DecorLayer old) {
    super.didUpdateWidget(old);
    // The write landed (or another did): the tree says where things are now.
    if (!identical(old.node['decor'], widget.node['decor'])) _drag.clear();
  }

  @override
  void dispose() {
    DecorBlocks.unregister(this);
    super.dispose();
  }

  void _write(List<Map<String, dynamic>> items) {
    widget.onNodeOp?.call('set_style', widget.path!, _type, {'decor': items, 'nid': _nid});
  }

  void _patch(String id, Map<String, dynamic> changes) {
    _write([
      for (final it in decorOf(widget.node))
        if (it['id'] == id) {...it, ...changes} else it,
    ]);
  }

  void _remove(String id) {
    DecorBlocks.selected.value = null;
    _write([for (final it in decorOf(widget.node)) if (it['id'] != id) it]);
  }

  // A drop: inside this block (a little past its edges is fine) it moves here;
  // over another block it is pinned there; anywhere else it stays in reach.
  void _drop(Map<String, dynamic> it, Size box) {
    final id = '${it['id']}';
    final d = _drag[id] ?? Offset.zero;
    final cx = decorNum(it['x'], 0.5) * box.width + d.dx;
    final cy = decorNum(it['y'], 0.5) * box.height + d.dy;
    final nx = cx / box.width;
    final ny = cy / box.height;
    if (nx < -0.1 || nx > 1.1 || ny < -0.1 || ny > 1.1) {
      final me = context.findRenderObject();
      if (me is RenderBox && me.attached) {
        final global = me.localToGlobal(Offset(cx, cy));
        final target = DecorBlocks.at(global);
        final r = target?.rect;
        if (target != null && r != null && target.nid != _nid && r.width > 0 && r.height > 0) {
          widget.onNodeOp?.call('move_decor', widget.path!, _type, {
            'nid': _nid,
            'id': id,
            'to': target.path,
            'to_nid': target.nid,
            'x': double.parse(((global.dx - r.left) / r.width).toStringAsFixed(3)),
            'y': double.parse(((global.dy - r.top) / r.height).toStringAsFixed(3)),
          });
          return;
        }
      }
    }
    _patch(id, {
      'x': double.parse(nx.clamp(-0.1, 1.1).toStringAsFixed(3)),
      'y': double.parse(ny.clamp(-0.1, 1.1).toStringAsFixed(3)),
    });
  }

  @override
  Widget build(BuildContext context) {
    _register();
    final items = decorOf(widget.node);
    if (items.isEmpty) return widget.child;
    final still = (MediaQuery.maybeDisableAnimationsOf(context) ?? false) || widget.tokens.motion == 'off';
    final motif = MotifScope.of(context)?.motif;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        widget.child,
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, box) {
              final w = box.maxWidth;
              final h = box.maxHeight;
              // A block that draws nothing (hidden, or not for this viewer)
              // takes its decorations with it.
              if (!w.isFinite || !h.isFinite || w <= 0 || h <= 0) return const SizedBox.shrink();
              final unit = math.min(w, kDecorUnitMax);
              final layer = ValueListenableBuilder<String?>(
                valueListenable: DecorBlocks.selected,
                builder: (context, selected, _) => Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final it in items)
                      ..._placed(context, it, Size(w, h), unit, still, motif, _editing && selected == it['id']),
                  ],
                ),
              );
              return _editing ? layer : IgnorePointer(child: layer);
            },
          ),
        ),
      ],
    );
  }

  List<Widget> _placed(
    BuildContext context,
    Map<String, dynamic> it,
    Size box,
    double unit,
    bool still,
    Map? motif,
    bool selected,
  ) {
    final tok = widget.tokens;
    final id = '${it['id']}';
    final d = _drag[id] ?? Offset.zero;
    final cx = decorNum(it['x'], 0.5) * box.width + d.dx;
    final cy = decorNum(it['y'], 0.5) * box.height + d.dy;
    final kind = '${it['kind']}';
    final px = decorNum(it['size'], kDecorDefaultSize[kind] ?? 0.12) * unit;

    Widget piece = _DecorPiece(item: it, px: px, tokens: tok, still: still, motif: motif);
    piece = Transform.rotate(angle: decorNum(it['rot'], 0) * math.pi / 180, child: piece);
    if (selected) {
      piece = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border.all(color: tok.accent, width: 2),
          borderRadius: BorderRadius.circular(8),
        ),
        child: piece,
      );
    }
    if (_editing) {
      // THE PIECE TAKES THE FINGER AT ONCE: a drag that starts on it moves
      // it, in any direction – otherwise the page's own scroll wins every
      // up-or-down drag. A touch that barely moves is a tap: it selects, and
      // a second tap puts the toolbar away.
      piece = RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _EagerPan: GestureRecognizerFactoryWithHandlers<_EagerPan>(
            _EagerPan.new,
            (g) => g
              ..onStart = (_) {
                _grab = (id: id, wasSelected: selected, moved: Offset.zero);
                DecorBlocks.selected.value = id;
              }
              ..onUpdate = (e) {
                final g = _grab;
                if (g != null) _grab = (id: g.id, wasSelected: g.wasSelected, moved: g.moved + e.delta);
                setState(() => _drag[id] = (_drag[id] ?? Offset.zero) + e.delta);
              }
              ..onEnd = (_) {
                final g = _grab;
                _grab = null;
                if (g == null || g.moved.distance < 4) {
                  setState(() => _drag.remove(id));
                  if (g?.wasSelected ?? false) DecorBlocks.selected.value = null;
                  return;
                }
                _drop(it, box);
              },
          ),
        },
        child: MouseRegion(cursor: SystemMouseCursors.move, child: piece),
      );
    }

    final out = <Widget>[
      Positioned(
        left: cx,
        top: cy,
        child: FractionalTranslation(translation: const Offset(-0.5, -0.5), child: piece),
      ),
    ];
    if (selected) {
      // The toolbar under the piece: its reach, never over it.
      final half = kind == 'words' ? px * 0.9 : px / 2 + (kind == 'photo' || kind == 'gif' ? 12 : 0);
      out.add(
        Positioned(
          left: cx,
          top: cy + half + 8,
          child: FractionalTranslation(
            translation: const Offset(-0.5, 0),
            child: _DecorToolbar(
              item: it,
              tokens: tok,
              onPatch: (c) => _patch(id, c),
              onRemove: () => _remove(id),
              onEditWords: () => _editWords(context, it),
            ),
          ),
        ),
      );
    }
    return out;
  }

  // Words: what they say, their font and colour – on the event's own sheet.
  Future<void> _editWords(BuildContext context, Map<String, dynamic> it) async {
    final tok = widget.tokens;
    final text = TextEditingController(text: '${it['value'] ?? ''}');
    var font = '${it['font'] ?? 'display'}';
    var tone = '${it['tone'] ?? 'text'}';
    final saved = await showAdaptiveSheet<bool>(
      context: context,
      useRootNavigator: _ModalScope.useRootNavigator(context),
      showDragHandle: true,
      maxWidth: 440,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          Widget chips(List<(String, String)> options, String now, ValueChanged<String> pick) => Wrap(
                spacing: tok.space('tight'),
                runSpacing: tok.space('tight'),
                children: [
                  for (final (v, words) in options)
                    ChoiceChip(label: Text(words), selected: now == v, onSelected: (_) => setSheet(() => pick(v))),
                ],
              );
          return Padding(
            padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + MediaQuery.viewInsetsOf(ctx).bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Words', style: tok.headingStyle('h3')),
                SizedBox(height: tok.space('snug')),
                TextField(
                  controller: text,
                  autofocus: true,
                  maxLength: 80,
                  decoration: const InputDecoration(hintText: 'BYOB!', border: OutlineInputBorder()),
                ),
                SizedBox(height: tok.space('snug')),
                Text('Font', style: tok.bodyStyle('sm', color: tok.textMuted)),
                SizedBox(height: tok.space('xtight')),
                chips(kDecorFonts, font, (v) => font = v),
                SizedBox(height: tok.space('snug')),
                Text('Colour', style: tok.bodyStyle('sm', color: tok.textMuted)),
                SizedBox(height: tok.space('xtight')),
                chips(kDecorTones, tone, (v) => tone = v),
                SizedBox(height: tok.space('relaxed')),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Done')),
                ),
              ],
            ),
          );
        },
      ),
    );
    final words = text.text.trim();
    text.dispose();
    if (saved != true || !mounted) return;
    if (words.isEmpty) {
      _remove('${it['id']}');
      return;
    }
    _patch('${it['id']}', {'value': words, 'font': font, 'tone': tone});
  }
}

/// One decoration, drawn.
class _DecorPiece extends StatelessWidget {
  const _DecorPiece({
    required this.item,
    required this.px,
    required this.tokens,
    required this.still,
    required this.motif,
  });

  final Map<String, dynamic> item;

  /// Its size in pixels (a sticker's side, a photo's width, words' font size).
  final double px;
  final DesignTokens tokens;
  final bool still;
  final Map? motif;

  @override
  Widget build(BuildContext context) {
    final value = '${item['value'] ?? ''}';
    switch ('${item['kind']}') {
      case 'sticker':
        return ExcludeSemantics(
          child: SizedBox(
            width: px,
            height: px,
            child: FittedBox(child: Text(value, style: const TextStyle(fontSize: 64, height: 1))),
          ),
        );
      case 'words':
        return _words(value);
      case 'photo':
        return ExcludeSemantics(child: _framed(Image(image: CachedNetworkImageProvider(value), fit: BoxFit.cover, errorBuilder: (_, __, ___) => ColoredBox(color: tokens.surfaceInset))));
      case 'gif':
        final url = still ? decorStillGif(value) : value;
        return ExcludeSemantics(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              _framed(Image(image: CachedNetworkImageProvider(url), fit: BoxFit.cover, errorBuilder: (_, __, ___) => ColoredBox(color: tokens.surfaceInset))),
              // GIPHY's mark wherever their picture shows (`Cover.attribution/1`).
              const Positioned(right: 4, bottom: 4, child: GiphyMark()),
            ],
          ),
        );
      case 'drawing':
        final drawings = decorDrawings(motif);
        final i = int.tryParse(value) ?? 0;
        if (drawings.isEmpty) return const SizedBox.shrink();
        final painted = MotifPaint.paint(drawings[i.clamp(0, drawings.length - 1)], tokens, motif: motif);
        if (painted == null) return const SizedBox.shrink();
        return ExcludeSemantics(
          child: SizedBox(width: px, height: px, child: SvgPicture.string(painted, fit: BoxFit.contain)),
        );
    }
    return const SizedBox.shrink();
  }

  // THE READABILITY FLOOR (DECORATE-PLAN §4): words wear a soft halo in the
  // page colour, so they read over a photo or a drawing.
  Widget _words(String value) {
    final font = '${item['font'] ?? 'display'}';
    final color = switch ('${item['tone'] ?? 'text'}') {
      'accent' => tokens.accent,
      'accent2' => tokens.accentSecondary,
      _ => tokens.textStrong,
    };
    final halo = [
      for (final r in const [3.0, 8.0]) Shadow(color: tokens.bg.withValues(alpha: 0.9), blurRadius: r),
    ];
    final base = font == 'body'
        ? tokens.bodyStyle('md', color: color)
        : tokens.headingStyle(font == 'heading' ? 'h3' : 'h1', color: color);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: px * 14),
      child: Text(
        value,
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: base.copyWith(fontSize: px, height: 1.1, shadows: halo),
      ),
    );
  }

  // A photo or a GIF in its frame: plain, a photo print, or taped on.
  Widget _framed(Widget picture) {
    final frame = '${item['frame'] ?? 'plain'}';
    final square = SizedBox(width: px, height: px, child: picture);
    switch (frame) {
      case 'print':
        return Container(
          padding: EdgeInsets.fromLTRB(px * 0.05, px * 0.05, px * 0.05, px * 0.16),
          decoration: BoxDecoration(color: tokens.surface, boxShadow: tokens.elevation(2)),
          child: square,
        );
      case 'taped':
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              padding: EdgeInsets.all(px * 0.03),
              decoration: BoxDecoration(color: tokens.surface, boxShadow: tokens.elevation(1)),
              child: square,
            ),
            Positioned(
              top: -px * 0.05,
              left: px * 0.3,
              child: Transform.rotate(
                angle: -0.08,
                child: Container(width: px * 0.4, height: px * 0.1, color: tokens.accent.withValues(alpha: 0.35)),
              ),
            ),
          ],
        );
    }
    return ClipRRect(borderRadius: BorderRadius.circular(px * 0.06), child: square);
  }
}

/// A selected decoration's controls: smaller, bigger, turn, its kind's own,
/// remove.
class _DecorToolbar extends StatelessWidget {
  const _DecorToolbar({
    required this.item,
    required this.tokens,
    required this.onPatch,
    required this.onRemove,
    required this.onEditWords,
  });

  final Map<String, dynamic> item;
  final DesignTokens tokens;
  final ValueChanged<Map<String, dynamic>> onPatch;
  final VoidCallback onRemove;
  final VoidCallback onEditWords;

  @override
  Widget build(BuildContext context) {
    final kind = '${item['kind']}';
    final size = decorNum(item['size'], kDecorDefaultSize[kind] ?? 0.12);
    double round(double v) => double.parse(v.clamp(0.03, 0.8).toStringAsFixed(3));

    Widget button(IconData icon, String tip, VoidCallback onTap, String key) => IconButton(
          key: ValueKey('decor-$key'),
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          color: tokens.text,
          onPressed: onTap,
          icon: Icon(icon),
        );

    final frames = [for (final (v, _) in kDecorFrames) v];
    return Material(
      color: tokens.surface,
      elevation: 3,
      shape: StadiumBorder(side: BorderSide(color: tokens.border)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            button(Icons.remove, 'Smaller', () => onPatch({'size': round(size * 0.85)}), 'smaller'),
            button(Icons.add, 'Bigger', () => onPatch({'size': round(size * 1.18)}), 'bigger'),
            // WALK-LOG Journey 29: 15° one way only – too coarse for a jaunty
            // angle, and no way back but round the clock. 5° each way.
            button(Icons.rotate_left, 'Turn left', () {
              final r = decorNum(item['rot'], 0).round() - 5;
              onPatch({'rot': r < -180 ? r + 360 : r});
            }, 'turn_left'),
            button(Icons.rotate_right, 'Turn right', () {
              final r = decorNum(item['rot'], 0).round() + 5;
              onPatch({'rot': r > 180 ? r - 360 : r});
            }, 'turn'),
            if (kind == 'words') button(Icons.edit_outlined, 'Change the words', onEditWords, 'words'),
            if (kind == 'photo' || kind == 'gif')
              button(Icons.filter_frames_outlined, 'Frame', () {
                final now = frames.indexOf('${item['frame'] ?? 'plain'}');
                onPatch({'frame': frames[(now + 1) % frames.length]});
              }, 'frame'),
            button(Icons.delete_outline, 'Remove', onRemove, 'remove'),
          ],
        ),
      ),
    );
  }
}

/// A pan that wins the moment the finger lands (see `_placed`).
class _EagerPan extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}
