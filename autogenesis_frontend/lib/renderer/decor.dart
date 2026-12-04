// DECORATE-PLAN (owner, Sep 29 2026) – what the event page's decorations
// share between the renderer that draws them and the Make it yours page that
// adds them.
//
// A decoration is PAGE DESIGN: placed in edit mode, waiting for Save, stored
// on the page's top-level block it was dropped on (that block's "decor" list,
// validated by the server's `Autogenesis.Decor`). Its x / y are its centre as
// a share of that block's box, so it stays on the part of the page it was put
// on – on a device and a wide window, when words wrap, when blocks are added
// or moved. Its size is a share of the page's column, capped at
// [kDecorUnitMax], so a sticker is the same size wherever it is pinned.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// ONE EMOJI SET (DECORATE-PLAN §6): the page's stickers, the Collage's and
/// Look → Effect's drifting emoji all pick from this – they had grown two
/// lists. The first is the Effect's default.
const List<String> kEventEmoji = [
  '🎉', '🎂', '🎈', '🥳', '✨', '⭐', '❤️', '🔥', '🌸', '🌈', '🍕', '🌮',
  '🍻', '🥂', '☕', '🍓', '🎃', '🎄', '❄️', '☀️', '🌙', '⚽', '🏀', '🎸',
  '🎧', '🎮', '📚', '🎨', '📷', '✈️', '🌊', '🏔️', '🐶', '🐱', '🦋', '🌻',
];

/// The column a size is a share of, at most: on a wide window a sticker grows
/// with the page, but never so far that it covers the words it sits beside.
const double kDecorUnitMax = 640;

/// A new decoration's size, by kind (the server's "medium").
const Map<String, double> kDecorDefaultSize = {
  'sticker': 0.12,
  'words': 0.06,
  'photo': 0.3,
  'gif': 0.3,
  'drawing': 0.2,
};

/// Words' fonts and colours, and a photo's frames, in the host's words.
const List<(String, String)> kDecorFonts = [('display', 'Poster'), ('heading', 'Heading'), ('body', 'Plain')];
const List<(String, String)> kDecorTones = [('text', 'Ink'), ('accent', 'Colour'), ('accent2', 'Second colour')];
const List<(String, String)> kDecorFrames = [('plain', 'Plain'), ('print', 'Photo print'), ('taped', 'Taped')];

/// The decorations a block carries, as the renderer reads them.
List<Map<String, dynamic>> decorOf(Map node) {
  final raw = node['decor'];
  if (raw is! List) return const [];
  return [
    for (final d in raw)
      if (d is Map && d['id'] is String && d['kind'] is String) Map<String, dynamic>.from(d),
  ];
}

double decorNum(Object? v, double fallback) => v is num ? v.toDouble() : fallback;

/// A fresh id – the server keeps any id of this shape.
String newDecorId() {
  final r = math.Random();
  const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  return 'd${List.generate(8, (_) => chars[r.nextInt(chars.length)]).join()}';
}

/// The event's own drawings a host can place: each figure of its artwork, and
/// the figure its effect draws, from `build['motif']`. A "drawing" item's
/// value is an index into this list; a new drawing redraws it.
List<String> decorDrawings(Map? motif) {
  final out = <String>[];
  final figures = motif?['figures'];
  if (figures is List) {
    for (final f in figures) {
      final svg = f is Map ? f['svg'] : null;
      if (svg is String && svg.isNotEmpty && !out.contains(svg)) out.add(svg);
    }
  }
  final effect = motif?['effect'];
  if (effect is String && effect.isNotEmpty && !out.contains(effect)) out.add(effect);
  return out.take(12).toList();
}

/// THE MOTION SWITCH (DECORATE-PLAN §6): a GIF stops, like the page's effect,
/// under Still and the device's reduce-motion – GIPHY's still frame of it.
String decorStillGif(String url) {
  final u = Uri.tryParse(url);
  if (u == null || !u.path.endsWith('.gif') || u.path.endsWith('_s.gif')) return url;
  return u.replace(path: '${u.path.substring(0, u.path.length - 4)}_s.gif').toString();
}

// ============================================================================
// THE BLOCKS ON SCREEN – so a decoration can be dropped onto another block,
// and Make it yours can land a new one on the block the host is looking at.
// Only the page being edited registers (edit mode, with a path to write to).
// ============================================================================

/// One top-level block that can take decorations.
class DecorTarget {
  DecorTarget({
    required this.nid,
    required this.type,
    required this.path,
    required this.node,
    required this.context,
  });

  final String nid;
  final String type;
  final List<Object> path;
  final Map node;
  final BuildContext context;

  /// Where it is on screen, or null when it is not laid out.
  Rect? get rect {
    if (!context.mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }
}

class DecorBlocks {
  DecorBlocks._();

  static final Map<Object, DecorTarget> _live = {};

  /// The decoration selected on the page (its id), one at a time.
  static final ValueNotifier<String?> selected = ValueNotifier<String?>(null);

  static void register(Object owner, DecorTarget target) => _live[owner] = target;
  static void unregister(Object owner) => _live.remove(owner);

  /// Every block on the page being edited, top to bottom.
  static List<DecorTarget> get all {
    final list = [for (final t in _live.values) if (t.rect != null) t];
    list.sort((a, b) => a.rect!.top.compareTo(b.rect!.top));
    return list;
  }

  /// The block under a point on screen.
  static DecorTarget? at(Offset global) {
    for (final t in all) {
      if (t.rect!.contains(global)) return t;
    }
    return null;
  }

  /// The block the host is looking at: the one across the middle of the
  /// screen, else the nearest to it.
  static DecorTarget? middle(Size screen) {
    final y = screen.height / 2;
    DecorTarget? best;
    var gap = double.infinity;
    for (final t in all) {
      final r = t.rect!;
      final d = y < r.top ? r.top - y : (y > r.bottom ? y - r.bottom : 0.0);
      if (d < gap) {
        gap = d;
        best = t;
      }
    }
    return best;
  }

  /// Where on [t] the middle of the screen falls, as a share of its box –
  /// where a new decoration lands, so it appears where the host is looking.
  static Offset landing(DecorTarget t, Size screen, int nth) {
    final r = t.rect;
    if (r == null || r.height <= 0) return const Offset(0.5, 0.5);
    // IN A CORNER OF WHAT IS SHOWING, never its middle: the middle of the
    // opening is the event's name, and every sticker and every word landed
    // on it and had to be dragged off (WALK-LOG Journey 39, Part 1 #6).
    // Stacked adds take the next corner, so they do not hide one another.
    final top = ((0 - r.top) / r.height).clamp(0.0, 1.0).toDouble();
    final bottom = ((screen.height - r.top) / r.height).clamp(0.0, 1.0).toDouble();
    final span = (bottom - top) <= 0 ? 1.0 : bottom - top;
    const corners = [Offset(0.86, 0.14), Offset(0.14, 0.86), Offset(0.14, 0.14), Offset(0.86, 0.86)];
    final c = corners[nth % corners.length];
    final nudge = (nth ~/ corners.length) * 0.06;
    final x = (c.dx < 0.5 ? c.dx + nudge : c.dx - nudge).clamp(0.08, 0.92).toDouble();
    final y = (top + span * c.dy).clamp(0.08, 0.92).toDouble();
    return Offset(x, y);
  }
}
