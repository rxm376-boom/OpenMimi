import 'dart:async';

import 'package:flutter/material.dart';

import 'design_tokens.dart';

/// EDIT-MODE DRAG AND DROP — the geometry half of "move this block there".
///
/// The doctrine boundary: nothing in this file is application state. A drag in
/// flight is exactly the kind of ephemeral visual interaction the renderer
/// owns — it has no `$` namespace, it is never synced, and it leaves no trace
/// once the pointer lifts. What it PRODUCES is a single declarative op
/// (`move_node` or `insert`) addressed the same way every other node op is,
/// which the server validates and stages into the draft. The drag is device
/// local; the result is platform-authored.
///
/// The design turns on one decision: there is no `DragTarget` per insertion
/// slot. A page can hold hundreds of blocks and a slot between every pair of
/// them, and mounting a hit-test widget for each would cost more than the
/// whole edit mode. Instead every op-wrapped block already publishes its
/// mounted context to a registry (this is the same trick the capture-diagnosis
/// tool uses to map a lasso back to blocks), so one canvas-wide target can ask
/// pure geometry where the pointer is and resolve the slot arithmetically.
/// Blocks stay ignorant of dragging entirely.

/// A block that is currently on screen and eligible to be dragged, or to sit
/// next to something that was.
///
/// [jsonPath] is the server addressing — the same path a delete or a style
/// change would carry. Everything else is what the resolver needs to answer
/// "which gap is the pointer nearest?" without walking the AST again.
class BlockSlot {
  final List<Object> jsonPath;
  final String nid;
  final int index;

  /// Does this block's PARENT lay its children out left-to-right? Decides
  /// whether the drop line is drawn horizontally or vertically, and which
  /// half of a block means "before".
  final bool horizontal;

  /// May this block RECEIVE children? Mirrors the server's @host_types — the
  /// client's copy is an affordance, not a permission (the server refuses a
  /// bad host regardless).
  final bool hosts;

  final BuildContext Function() context;

  const BlockSlot({
    required this.jsonPath,
    required this.nid,
    required this.index,
    required this.horizontal,
    required this.hosts,
    required this.context,
  });

  /// Neighbours are indexed within ordinary lists. A named single node has
  /// virtual sibling positions 0 and 1 until the first adjacent edit.
  List<Object> get parentPath =>
      jsonPath.last is int ? jsonPath.sublist(0, jsonPath.length - 1) : jsonPath;

  /// The children array this block would receive INTO.
  List<Object> get ownChildrenPath => [...jsonPath, 'children'];
}

/// Where a release would land: a children array plus an index inside it.
///
/// [index] is expressed against the tree AS IT IS NOW, including the block
/// being moved. The server does the removal-shift arithmetic — see
/// `Draft.shift_for_removal/3` — precisely so the client never has to guess
/// whether its own indices are pre- or post-removal.
class DropSlot {
  final List<Object> parentPath;
  final int index;

  /// The nid of the sibling immediately above the slot, when there is one.
  /// Sent as the race guard: if the tree drifted under the drag, the server
  /// refuses rather than landing the block somewhere else.
  final String? afterNid;

  /// Where to paint the indicator, in global coordinates. A line between two
  /// siblings, or a filled rect when the target is an empty container.
  final Rect indicator;
  final bool isEmptyContainer;
  final bool horizontal;

  const DropSlot({
    required this.parentPath,
    required this.index,
    required this.indicator,
    this.afterNid,
    this.isEmptyContainer = false,
    this.horizontal = false,
  });

  bool sameAs(DropSlot? other) =>
      other != null &&
      other.index == index &&
      other.parentPath.length == parentPath.length &&
      _pathKey(other.parentPath) == _pathKey(parentPath);
}

String _pathKey(List<Object> path) => path.join('');

/// What a dragged block carries. The label is only for the ghost.
class BlockDragPayload {
  final List<Object> jsonPath;
  final String nid;
  final String type;

  const BlockDragPayload({
    required this.jsonPath,
    required this.nid,
    required this.type,
  });
}

/// What a dragged palette tile carries — a template id, never node JSON. The
/// server materializes the node from its own catalog; see
/// `Autogenesis.InsertTemplates`.
class PaletteDragPayload {
  final String templateId;
  final String label;

  const PaletteDragPayload({required this.templateId, required this.label});
}

/// Live registry of on-screen blocks, keyed by nid.
///
/// Registration happens only where `_BlockEditControls` mounts, so outside
/// owner edit mode this stays empty and costs nothing — the same posture as
/// [NidGeometryRegistry], which it deliberately parallels rather than
/// extends: that registry answers "what did the owner circle?" from rects
/// alone, while this one needs the AST addressing too, and merging them would
/// make every capture-diagnosis caller carry fields it has no use for.
class BlockSlotRegistry {
  final Map<String, BlockSlot> _slots = {};

  void register(BlockSlot slot) {
    if (slot.nid.isEmpty) return;
    _slots[slot.nid] = slot;
  }

  void unregister(String nid, BuildContext Function() context) {
    final existing = _slots[nid];
    if (existing != null && identical(existing.context, context)) {
      _slots.remove(nid);
    }
  }

  /// Every registered block that is actually mounted and laid out, paired
  /// with its current global rect. Anything stale is dropped on the way past,
  /// which is what keeps a registry of long-lived closures honest.
  List<(BlockSlot, Rect)> _live() {
    final out = <(BlockSlot, Rect)>[];
    _slots.forEach((_, slot) {
      final ctx = slot.context();
      if (!ctx.mounted) return;
      final obj = ctx.findRenderObject();
      if (obj is! RenderBox || !obj.attached || !obj.hasSize) return;
      out.add((slot, obj.localToGlobal(Offset.zero) & obj.size));
    });
    return out;
  }

  /// Resolve a pointer position to the slot a release would land in.
  ///
  /// [excludeSubtree], when set, is the path of the block being dragged:
  /// anything strictly inside it is removed from consideration, because a
  /// node cannot become its own descendant. The dragged block ITSELF stays in
  /// the running — it is still a sibling in the current tree, and dropping
  /// "just below the block above me" has to be expressible.
  DropSlot? resolve(Offset pointer, {List<Object>? excludeSubtree}) {
    final live = <(BlockSlot, Rect)>[
      for (final entry in _live())
        if (!_isStrictlyInside(entry.$1.jsonPath, excludeSubtree)) entry,
    ];
    if (live.isEmpty) return null;

    // Group siblings by the children array they share. One pass, because
    // every question below is answered against a group.
    final groups = <String, List<(BlockSlot, Rect)>>{};
    for (final entry in live) {
      groups.putIfAbsent(_pathKey(entry.$1.parentPath), () => []).add(entry);
    }
    for (final group in groups.values) {
      group.sort((a, b) => a.$1.index.compareTo(b.$1.index));
    }

    // 1. The deepest CONTAINER under the pointer wins, so hovering over the
    //    inside of a Card offers a slot in the Card rather than beside it.
    //    Depth by path length: a nested container is always a longer path
    //    than the one holding it.
    (BlockSlot, Rect)? host;
    (BlockSlot, Rect)? over;
    for (final entry in live) {
      if (!entry.$2.contains(pointer)) continue;
      if (over == null || entry.$1.jsonPath.length > over.$1.jsonPath.length) {
        over = entry;
      }
      if (!entry.$1.hosts || _isSameOrInside(entry.$1.jsonPath, excludeSubtree)) continue;
      if (host == null || entry.$1.jsonPath.length > host.$1.jsonPath.length) {
        host = entry;
      }
    }

    // Named children can sit inside a conditional, tab or pane between
    // the enclosing layout container and the block under the pointer.
    if (over != null && (host == null || over.$1.jsonPath.length > host.$1.jsonPath.length)) {
      final group = groups[_pathKey(over.$1.parentPath)]!;
      return _slotWithin(group, over.$1.parentPath, pointer);
    }

    if (host != null) {
      final childrenPath = host.$1.ownChildrenPath;
      final group = groups[_pathKey(childrenPath)];
      if (group == null || group.isEmpty) {
        // An empty container: one slot, and the whole box is the target.
        return DropSlot(
          parentPath: childrenPath,
          index: 0,
          indicator: host.$2.deflate(6),
          isEmptyContainer: true,
        );
      }
      return _slotWithin(group, childrenPath, pointer);
    }

    // Nothing under the pointer at all — the gutter beside the content, or
    //    past the end of a short page. Fall back to the nearest group, which
    //    on a normal page is the top-level flow.
    String? nearestKey;
    var nearestDistance = double.infinity;
    groups.forEach((key, group) {
      final bounds = group
          .map((e) => e.$2)
          .reduce((a, b) => a.expandToInclude(b));
      final d = _distanceTo(bounds, pointer);
      // Ties go to the shallower group: the outer flow is the safer guess
      // when the pointer is off in the margin.
      if (d < nearestDistance ||
          (d == nearestDistance &&
              nearestKey != null &&
              group.first.$1.jsonPath.length <
                  groups[nearestKey]!.first.$1.jsonPath.length)) {
        nearestDistance = d;
        nearestKey = key;
      }
    });
    if (nearestKey == null) return null;
    final group = groups[nearestKey]!;
    return _slotWithin(group, group.first.$1.parentPath, pointer);
  }

  /// Which gap inside one children array is the pointer nearest?
  DropSlot _slotWithin(
    List<(BlockSlot, Rect)> group,
    List<Object> parentPath,
    Offset pointer,
  ) {
    final horizontal = group.first.$1.horizontal;

    // The block the pointer is over, else the nearest one along the flow
    // axis. Both end in the same half-rule, which is what makes the line
    // track the pointer smoothly rather than snapping between extremes.
    var target = group.first;
    var bestDistance = double.infinity;
    for (final entry in group) {
      final d = entry.$2.contains(pointer)
          ? 0.0
          : _distanceTo(entry.$2, pointer);
      if (d < bestDistance) {
        bestDistance = d;
        target = entry;
      }
    }

    final rect = target.$2;
    final past = horizontal
        ? pointer.dx > rect.center.dx
        : pointer.dy > rect.center.dy;
    final index = past ? target.$1.index + 1 : target.$1.index;

    // The sibling above the slot, for the race guard. Index 0 has none, which
    // is exactly when the server skips the check.
    String? afterNid;
    for (final entry in group) {
      if (entry.$1.index == index - 1) afterNid = entry.$1.nid;
    }

    return DropSlot(
      parentPath: parentPath,
      index: index,
      afterNid: (afterNid?.isEmpty ?? true) ? null : afterNid,
      horizontal: horizontal,
      indicator: _lineFor(rect, past, horizontal),
    );
  }

  static Rect _lineFor(Rect rect, bool past, bool horizontal) {
    const thickness = 3.0;
    if (horizontal) {
      final x = past ? rect.right : rect.left;
      return Rect.fromLTWH(
        x - thickness / 2,
        rect.top,
        thickness,
        rect.height,
      );
    }
    final y = past ? rect.bottom : rect.top;
    return Rect.fromLTWH(rect.left, y - thickness / 2, rect.width, thickness);
  }

  static double _distanceTo(Rect rect, Offset p) {
    final dx = (p.dx < rect.left)
        ? rect.left - p.dx
        : (p.dx > rect.right ? p.dx - rect.right : 0.0);
    final dy = (p.dy < rect.top)
        ? rect.top - p.dy
        : (p.dy > rect.bottom ? p.dy - rect.bottom : 0.0);
    return dx * dx + dy * dy;
  }

  /// Strictly inside: same prefix AND longer. The subtree's own root is not
  /// "inside itself" — see [resolve] for why that distinction matters.
  static bool _isStrictlyInside(List<Object> path, List<Object>? ancestor) =>
      ancestor != null &&
      path.length > ancestor.length &&
      _hasPrefix(path, ancestor);

  static bool _isSameOrInside(List<Object> path, List<Object>? ancestor) =>
      ancestor != null &&
      path.length >= ancestor.length &&
      _hasPrefix(path, ancestor);

  static bool _hasPrefix(List<Object> path, List<Object> prefix) {
    for (var i = 0; i < prefix.length; i++) {
      if (path[i] != prefix[i]) return false;
    }
    return true;
  }
}

/// Exposes the active [BlockSlotRegistry] to the render tree, same pattern as
/// `NidGeometryScope`. A null scope means the surface doesn't offer dragging
/// (viewers, previews, chrome copies), and every registration site no-ops.
class BlockSlotScope extends InheritedWidget {
  final BlockSlotRegistry registry;

  const BlockSlotScope({
    super.key,
    required this.registry,
    required super.child,
  });

  static BlockSlotRegistry? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BlockSlotScope>()?.registry;

  @override
  bool updateShouldNotify(BlockSlotScope oldWidget) =>
      oldWidget.registry != registry;
}

/// The one drop target for the whole canvas.
///
/// Wraps the rendered surface, accepts both payload kinds, and does the only
/// hit-testing in the system. Everything it needs to answer "where would this
/// land?" comes from [BlockSlotRegistry] — it never reads the AST.
class DragCanvas extends StatefulWidget {
  final Widget child;
  final BlockSlotRegistry registry;
  final DesignTokens tokens;

  /// The host's page scroll controller, for edge auto-scroll. Null disables
  /// it — the drag still works, it just can't reach past the viewport.
  final ScrollController? scrollController;

  /// Where the scrollable starts on screen, so the app's top chrome isn't
  /// mistaken for the scroll edge.
  final double topInset;

  final void Function(BlockDragPayload payload, DropSlot slot) onMoveBlock;
  final void Function(PaletteDragPayload payload, DropSlot slot) onInsert;

  const DragCanvas({
    super.key,
    required this.child,
    required this.registry,
    required this.tokens,
    required this.onMoveBlock,
    required this.onInsert,
    this.scrollController,
    this.topInset = 0,
  });

  @override
  State<DragCanvas> createState() => _DragCanvasState();
}

class _DragCanvasState extends State<DragCanvas> {
  DropSlot? _slot;
  late final DragAutoScroller _scroller = DragAutoScroller(
    widget.scrollController,
  );

  @override
  void dispose() {
    _scroller.stop();
    super.dispose();
  }

  /// Every draggable in this system uses `pointerDragAnchorStrategy`, which
  /// makes `DragTargetDetails.offset` the pointer itself rather than the
  /// top-left corner of the ghost. Without that the resolved slot lags the
  /// finger by half a card and the whole thing feels broken.
  void _track(Offset pointer) {
    _scroller.update(pointer, MediaQuery.of(context).size, widget.topInset);
    final next = widget.registry.resolve(
      pointer,
      excludeSubtree: _dragging?.jsonPath,
    );
    if (next == null && _slot == null) return;
    if (next != null && next.sameAs(_slot)) return;
    setState(() => _slot = next);
  }

  BlockDragPayload? _dragging;

  void _end() {
    _scroller.stop();
    _dragging = null;
    if (_slot != null) setState(() => _slot = null);
  }

  @override
  Widget build(BuildContext context) {
    return DragTarget<Object>(
      onWillAcceptWithDetails: (details) {
        final data = details.data;
        if (data is BlockDragPayload) _dragging = data;
        return data is BlockDragPayload || data is PaletteDragPayload;
      },
      onMove: (details) => _track(details.offset),
      onLeave: (_) => _end(),
      onAcceptWithDetails: (details) {
        final slot = _slot ?? widget.registry.resolve(details.offset);
        final data = details.data;
        _end();
        if (slot == null) return;
        if (data is BlockDragPayload) {
          widget.onMoveBlock(data, slot);
        } else if (data is PaletteDragPayload) {
          widget.onInsert(data, slot);
        }
      },
      builder: (context, candidate, rejected) => Stack(
        children: [
          widget.child,
          if (_slot != null)
            Positioned.fill(
              child: DropIndicator(
                slot: _slot,
                tokens: widget.tokens,
                surface: context.findRenderObject() as RenderBox?,
              ),
            ),
        ],
      ),
    );
  }
}

/// The ghost that follows the pointer.
///
/// Feedback mounts in the app's ROOT overlay, outside the miniapp subtree, so
/// `TokenScope` is not an ancestor of it and any token read inside would
/// assert. The Kanban card drag learned this the hard way; every feedback
/// widget in the codebase re-provides the scope explicitly, and so does this.
class DragGhost extends StatelessWidget {
  final String label;
  final IconData icon;
  final DesignTokens tokens;

  const DragGhost({
    super.key,
    required this.label,
    required this.icon,
    required this.tokens,
  });

  @override
  Widget build(BuildContext context) {
    return TokenScope(
      tokens: tokens,
      child: Material(
        color: Colors.transparent,
        child: Opacity(
          opacity: 0.92,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.toneColor('accent'), width: 1.5),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 14,
                  offset: Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: tokens.toneInk('accent')),
                const SizedBox(width: 7),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: tokens.text,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The drop-line overlay. Painted above the canvas, never hit-testable.
class DropIndicator extends StatelessWidget {
  final DropSlot? slot;
  final DesignTokens tokens;

  /// The overlay's own render box, so global rects can be converted into its
  /// local space. Passed rather than looked up because the painter rebuilds
  /// on every pointer move and a lookup per frame is wasted work.
  final RenderBox? surface;

  const DropIndicator({
    super.key,
    required this.slot,
    required this.tokens,
    required this.surface,
  });

  @override
  Widget build(BuildContext context) {
    final s = slot;
    final box = surface;
    if (s == null || box == null || !box.attached) {
      return const SizedBox.shrink();
    }
    final origin = box.localToGlobal(Offset.zero);
    final local = s.indicator.shift(-origin);
    return IgnorePointer(
      child: CustomPaint(
        painter: _DropPainter(
          rect: local,
          color: tokens.toneColor('accent'),
          filled: s.isEmptyContainer,
          horizontal: s.horizontal,
        ),
      ),
    );
  }
}

class _DropPainter extends CustomPainter {
  final Rect rect;
  final Color color;
  final bool filled;

  /// Passed rather than inferred from the rect's aspect: a drop line between
  /// two cards in a wide row is short and wide, and guessing from the shape
  /// puts the cap on the wrong end of it.
  final bool horizontal;

  const _DropPainter({
    required this.rect,
    required this.color,
    required this.filled,
    required this.horizontal,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(filled ? 10 : 2),
    );
    if (filled) {
      // An empty container reads as a destination, not an edge, so it gets a
      // tinted fill plus its outline rather than a line nobody can aim at.
      canvas.drawRRect(rrect, Paint()..color = color.withValues(alpha: 0.12));
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      return;
    }
    canvas.drawRRect(rrect, Paint()..color = color);
    // A dot on the leading end, so a 3px line still reads as an insertion
    // point on a busy page rather than as a border someone drew.
    canvas.drawCircle(
      horizontal
          ? Offset(rect.center.dx, rect.top)
          : Offset(rect.left, rect.center.dy),
      4,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_DropPainter old) =>
      old.rect != rect ||
      old.color != color ||
      old.filled != filled ||
      old.horizontal != horizontal;
}

/// Edge auto-scroll while a drag is in flight.
///
/// Without it a drag can only reach what is already on screen, which on a real
/// page means most moves are simply not performable. It runs on its own timer
/// rather than off the drag's move callbacks, because the case that matters
/// most is the pointer held STILL at the bottom edge — a callback-driven
/// scroller stops dead exactly when the owner is waiting for the page to come
/// to them. The timer exists only between [update] and [stop], so there is
/// nothing running when nothing is being dragged.
class DragAutoScroller {
  final ScrollController? controller;

  /// How close to an edge starts the scroll, and how fast it goes there.
  static const double _zone = 90;
  static const double _maxStep = 14;
  static const Duration _tick = Duration(milliseconds: 16);

  DragAutoScroller(this.controller);

  Timer? _timer;
  double _delta = 0;

  /// Recompute the scroll velocity for the pointer's current position.
  /// [topInset] is where the scrollable actually starts on screen, so the
  /// app's own top chrome doesn't read as "near the top edge".
  void update(Offset globalPointer, Size viewport, double topInset) {
    final c = controller;
    if (c == null || !c.hasClients) return;

    final fromTop = globalPointer.dy - topInset;
    final fromBottom = viewport.height - globalPointer.dy;

    if (fromTop < _zone) {
      _delta = -_maxStep * (1 - (fromTop / _zone).clamp(0.0, 1.0));
    } else if (fromBottom < _zone) {
      _delta = _maxStep * (1 - (fromBottom / _zone).clamp(0.0, 1.0));
    } else {
      _delta = 0;
    }

    if (_delta == 0) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(_tick, (_) => _step());
  }

  void _step() {
    final c = controller;
    if (c == null || !c.hasClients || _delta == 0) return;
    final target = (c.offset + _delta).clamp(
      c.position.minScrollExtent,
      c.position.maxScrollExtent,
    );
    if (target == c.offset) return;
    c.jumpTo(target);
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _delta = 0;
  }
}
