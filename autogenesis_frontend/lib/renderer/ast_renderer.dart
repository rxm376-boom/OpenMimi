import 'dart:async';
import 'dart:convert' show base64Encode, jsonEncode;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PanGestureRecognizer, GestureDisposition;
// Low-level render types for _EqualHeightRow — material.dart does not re-export
// these. Scoped to avoid any symbol clash with the material import above.
import 'package:flutter/rendering.dart'
    show
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin,
        BoxHitTestResult;
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/foundation.dart' show kIsWeb, listEquals, mapEquals, setEquals;
// Key-event types for the game boards' physical-keyboard input (WordGuess,
// SlideMergeGrid): widgets re-exports Focus/KeyEventResult but not these.
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        HapticFeedback,
        KeyDownEvent,
        KeyRepeatEvent,
        LogicalKeyboardKey;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:flutter_map/flutter_map.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:table_calendar/table_calendar.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:signature/signature.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:record/record.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;
// Reads recorded audio back as bytes: dart:io File on native, a blob-URL fetch
// on web (the `record` package returns a path on native, a blob: URL on web).
import 'recorded_bytes_io.dart'
    if (dart.library.js_interop) 'recorded_bytes_web.dart';

import '../adaptive_modal.dart';
import '../widgets/centered_content.dart';
import '../widgets/word_fit.dart';
import '../widgets/wheel_color_picker.dart';
import '../widgets/font_picker.dart';
// The pieces an event page draws the same way as the host tools beside it:
// the yes/no switch and a list row's two lines (DESIGN-SYSTEM.md, "The event
// page").
import '../widgets/mimi_ui.dart' show MimiSegment, MimiSwitch, MimiToggle, mimiCheckboxTheme, mimiRadioTheme;
import '../widgets/event_panel.dart'
    show eventPanelDangerStyle, eventPanelLinkStyle, eventPanelPrimaryStyle, EventPanelCard, EventPanelRow, EventPanelSwitchRow, EventPanelChoice, PanelOption, pickPanelOption;
import '../widgets/text_roles.dart' show TextRole, roleStyle;
import '../config.dart';
import '../services/open_external_url.dart';
import '../services/accessibility.dart';
import '../services/funnel_client.dart';
import 'state_resolver.dart';
import 'renderer_clock.dart';
import 'design_tokens.dart';
import 'drag_drop.dart';
import 'variants.dart';
import 'part_looks.dart';
import 'decor.dart';
import 'font_blocks.dart';
import 'embed_urls.dart';
import 'pdf_view_stub.dart'
    if (dart.library.js_interop) 'pdf_view_web.dart'
    as pdf_view;
import 'media_embed_stub.dart'
    if (dart.library.js_interop) 'media_embed_web.dart'
    as media_embed;
import '../snackbar_ext.dart';
import '../widgets/asks_editor.dart';
import '../widgets/memory_drop.dart';
import '../widgets/photo_pager.dart';
import '../widgets/motif_background.dart';

part 'ast_renderer/block_edit_controls.dart';
part 'ast_renderer/edit_sheets.dart';
part 'ast_renderer/views_media_social.dart';
part 'ast_renderer/views_event.dart';
part 'ast_renderer/views_inputs.dart';
part 'ast_renderer/views_motion_games.dart';
part 'ast_renderer/render_layout.dart';
part 'ast_renderer/render_decor.dart';
part 'ast_renderer/render_text_media.dart';
part 'ast_renderer/render_inputs.dart';
part 'ast_renderer/render_data_display.dart';
part 'ast_renderer/render_media_profile.dart';
part 'ast_renderer/render_primitives_table.dart';
part 'ast_renderer/render_navigation.dart';
part 'ast_renderer/render_quiz_pay_games.dart';
part 'ast_renderer/render_board_games.dart';
part 'ast_renderer/render_social_cards.dart';
part 'ast_renderer/render_host_menus.dart';
part 'ast_renderer/render_forms.dart';
part 'ast_renderer/render_charts_lists.dart';
part 'ast_renderer/render_booking_nav.dart';
part 'ast_renderer/render_names_lines.dart';

/// ============================================================================
/// AST RENDERER  (enterprise rewrite)
/// ============================================================================
///
/// Walks the declarative UI tree and emits Flutter widgets. The tree is PURELY
/// declarative: it contains no control flow, no logic, no expressions. All
/// semantics live in the Action layer (dispatched via [onAction]); the renderer
/// only paints and forwards intents.
///
/// THREE STATE TIERS, enforced structurally:
///   1. $state  — synced, server-authoritative (read via the merged map)
///   2. $local  — per-client, meaningful, observable (read via the merged map)
///   3. EPHEMERAL — hover/focus/press, uncontrolled accordion/tab visuals.
///                  Lives ONLY in [_EphemeralStore] below, keyed by node path.
///                  It is UNADDRESSABLE from the AST — there is no resolver path
///                  to reach it. That is the mechanical guarantee that anything
///                  the AST can observe is synced/meaningful, never ephemeral.
///
/// RESPONSIVE: one tree reflows. A breakpoint (`isWide`) flips Grid column
/// counts, Page max-width, and Band insets. No device branches in the AST.
/// ============================================================================

/// Width at/above which we treat the surface as "web/tablet" rather than phone.
const double kWideBreakpoint = 760;

/// The narrowest a CARD is drawn before a reflowed list drops a column.
///
/// 300, was 360 (2026-09-13, owner). The shared desktop frame (`FrameSplit`)
/// gives an event page exactly 710, and at 360 every card list on a desktop
/// event page fell to ONE column where the old 846 column held two. 300 puts
/// two across back inside the frame and changes little elsewhere: a device is
/// still one column, a full-width page is still capped at three.
const double kCardMinCell = 300;

/// Comfortable reading/entry measure. Text-heavy and INPUT-bearing content caps
/// to this width even inside a wider desktop frame, so forms and prose stay
/// legible instead of stretching across the whole viewport (a yard-long email
/// field reads as amateur). Collections (List/Grid) are NOT capped by this —
/// they fill the frame and reflow into columns. ~66-char line at body size.
const double kReadingMeasure = 720;

/// THE EVENT'S COLUMN ON A WIDE WINDOW (Journey 17, Oct 2 2026). The opening
/// sat in a centred column about 800 wide while every section under it ran
/// the platform's full 1,202 – the "Where" label at the far left and its
/// value at the far right, three RSVP buttons each 370 wide. An event page
/// reads as one centred column, the width a medium cover photo is on a
/// laptop. A coloured section's ground and a full-width picture still run
/// edge to edge; only their words and blocks keep to the column. Every event
/// gets it: a renderer rule, not a template's. The platform's own screens and
/// the event's chrome keep [kChromeInnerWidth].
const double kEventColumnWidth = 800;


/// CRUD-PLAN §4B — is the viewer on the HOSTING TEAM (owner or co-host)?
/// Every level-2 control the renderer draws on the normal page asks this, the
/// same predicate the server's `host?/2` answers, so a co-host is never
/// refused a control they were shown, nor denied one they are allowed.
/// Edit mode asks it too (owner, Sep 26 2026, UX-AUDIT-12 H3: every host
/// edits the page; Oct 2 2026: the renderer's edit tools followed). What
/// still asks `is_owner` is the OWNER's own: their socials, brand and logo.
/// CRUD-PLAN §4D — the columns a host may edit on each list component, as
/// (prop that names the column, default column, kind, label). MIRRORS
/// `Autogenesis.HostEditors` @policies; `host_editors_test.exs` reads this
/// table and fails when the two disagree.
const Map<String, List<(String?, String, String, String)>> kHostListColumns = {
  'Agenda': [('title', 'title', 'text', 'Title'), ('date_field', 'date', 'datetime', 'When'), ('subtitle', 'subtitle', 'text', 'Details')],
  'Checklist': [(null, 'label', 'text', 'Item')],
  // DAYS-AND-SLOTS-PLAN §B8: an optional When beside each slot.
  'SlotBoard': [('label_key', 'label', 'text', 'Slot'), ('at_key', 'at', 'datetime', 'When')],
  'DatePoll': [(null, 'value', 'date', 'Date')],
  // A seating plan's tables, by name and seats (WALK-LOG Journey 37).
  'SeatingChart': [('label_field', 'name', 'text', 'Table'), ('capacity_field', 'seats', 'number', 'Seats')],
};

bool _hostViewer(Map<String, dynamic> state) =>
    StateResolver.resolveBool(r'$context.is_host', state) ||
    StateResolver.resolveBool(r'$context.is_owner', state);

/// UX-AUDIT-9 H2 — is this event called off, for somebody who is not running
/// it? The renderer asks before drawing a control that COMMITS something.
///
/// Everything that dispatches is already refused by the server and short-
/// circuited in [BuildChannelService.dispatchAction]. This is for the one
/// control that does neither: PayButton opens the host's own payment link
/// straight from the device, so a page taking money for a cancelled event
/// could only ever be stopped here.
bool _calledOffForViewer(Map<String, dynamic> state) =>
    StateResolver.resolveBool(r'$context.called_off', state) &&
    !_hostViewer(state);

/// Holds truly ephemeral per-client view state for the lifetime of a mounted
/// miniapp. Keyed by a stable node path (see [_RenderNode.path]). This store is
/// intentionally NOT part of the resolver's merged map — the AST cannot read it.
/// Renderer-local, per-client visual state that is NEVER synced and NEVER
/// addressable from the AST — expand/collapse, hover, focus, transient UI.
///
/// CAPABILITY LAYER (Phase 7 — the device/accessibility boundary): this is also
/// where personal PRESENTATION lives. Device capabilities (camera, location
/// permission, notifications, share, maps, payment-app, biometrics) drive
/// control-or-fallback at paint time from real device state; accessibility &
/// interaction preferences (reduced-motion, text-scale, contrast, screen-reader,
/// haptics, color-vision) come from the OS and are applied here. NONE of these is
/// an addressable `$context`/`$state`/`$local` value — syncing one person's
/// presentation to every client would be wrong (core doctrine). They are out of
/// the AST's reach by construction, exactly like the ephemeral UI state above.
class EphemeralStore extends ChangeNotifier {
  final Map<String, dynamic> _bag = {};

  T get<T>(String key, T fallback) {
    final v = _bag[key];
    // An absent key OR an explicitly-stored null must yield the fallback, never
    // null. For any nullable T (dynamic, String?, …) `null is T` is true, so the
    // old `v is T` test handed back that null and silently defeated the
    // fallback. Fields are cleared to null after a Form submit, so on the next
    // render an untouched edit-form field read back empty instead of its
    // prefill — a prefilled required field then validated as "Required", and a
    // prefilled Select/DatePicker lost its value. Coalescing null -> fallback
    // fixes both while leaving every non-null stored value untouched.
    if (v == null) return fallback;
    return v is T ? v : fallback;
  }

  void set(String key, dynamic value) {
    if (_bag[key] == value) return;
    _bag[key] = value;
    notifyListeners();
  }

  void toggle(String key, {bool fallback = false}) {
    set(key, !get<bool>(key, fallback));
  }

  /// Store without a rebuild: bookkeeping the next paint reads, written on
  /// every keystroke, where a notify per letter would redraw the page.
  void setQuiet(String key, dynamic value) => _bag[key] = value;

  /// Drop every slot under a subtree path.
  ///
  /// A form that resets after a successful add clears its field DRAFTS, but the
  /// per-input `#touched` flags used to survive — so the next frame painted a
  /// red "Required" under every empty required field of a form the user had
  /// just successfully submitted, and greyed out the submit button. Clearing
  /// the children's slots wholesale avoids restating `_child`'s path formula
  /// here (which would rot the moment that formula changes).
  void clearPrefix(String prefix) {
    final doomed = _bag.keys.where((k) => k.startsWith(prefix)).toList();
    if (doomed.isEmpty) return;
    for (final k in doomed) {
      _bag.remove(k);
    }
    notifyListeners();
  }
}

/// One renderer-owned chip row on a List: the row field it narrows by, plus the
/// human label its reset chip uses when a list stacks several rows.
///
/// A list may declare `"filter": "store"`, `"filter": {"key":"store"}`, or
/// `"filter": [{"key":"store"},{"key":"category"}]`. The selection lives in the
/// EphemeralStore under '<path>#fv/<field>' — per client, per facet, and with
/// no path the AST can name. That unaddressability IS the contract: a filter
/// something else must READ (a detail pane, a scoped write, a heading that
/// echoes the choice) is not this, and stays an explicit $local key + picker.
class _FilterFacet {
  final String key;
  final String? _label;

  /// Optional preferred chip ORDER for an enum-ish field (Mon…Sun, low/normal/
  /// urgent, a pipeline's stages). Values still come from the DATA — this only
  /// sorts the ones that are there, and anything unlisted keeps first-seen
  /// order at the end. So it fixes weekday/priority ordering WITHOUT
  /// reintroducing the dead-option mismatch that data-derived chips exist to
  /// prevent: a day nobody works still gets no chip.
  final List<String>? order;

  const _FilterFacet(this.key, this._label, [this.order]);

  /// "pickup_window" -> "pickup windows", "category" -> "categories",
  /// "day" -> "days", "status" -> "statuses". Only used for the reset chip on a
  /// multi-facet list, so a crude plural beats making every author write one;
  /// `"label"` on the facet overrides it whenever the crude one reads wrong.
  String get label {
    final given = _label;
    if (given != null && given.isNotEmpty) return given;
    final words = key.replaceAll(RegExp(r'[_\-]+'), ' ').trim();
    if (words.isEmpty) return 'items';
    if (words.endsWith('s') ||
        words.endsWith('x') ||
        words.endsWith('z') ||
        words.endsWith('ch') ||
        words.endsWith('sh')) {
      return '${words}es';
    }
    // 'y' after a consonant pluralises to 'ies' (category -> categories); after
    // a vowel it is just 's' (day -> days, not "daies").
    if (words.length > 1 &&
        words.endsWith('y') &&
        !'aeiou'.contains(words[words.length - 2])) {
      return '${words.substring(0, words.length - 1)}ies';
    }
    return '${words}s';
  }
}

/// Minimal axis-less trend line for the Sparkline component.
class _SparklinePainter extends CustomPainter {
  final List<double> values;
  final Color color;
  _SparklinePainter(this.values, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final minV = values.reduce(math.min);
    final maxV = values.reduce(math.max);
    final range = (maxV - minV) == 0 ? 1.0 : (maxV - minV);
    final dx = size.width / (values.length - 1);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = dx * i;
      final y = size.height - ((values[i] - minV) / range) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_SparklinePainter old) =>
      old.values != values || old.color != color;
}

/// Paints a dashed rounded-rectangle outline (Flutter has no native dashed
/// border). Backs the Button "dashed" variant — the "add / create new" slot.
class _DashedBorderPainter extends CustomPainter {
  final Color color;
  final double radius;
  final double dash;
  final double gap;
  final double strokeWidth;
  _DashedBorderPainter({
    required this.color,
    this.radius = 10,
    this.dash = 6,
    this.gap = 4,
    this.strokeWidth = 1.5,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;
    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(
        strokeWidth / 2,
        strokeWidth / 2,
        size.width - strokeWidth,
        size.height - strokeWidth,
      ),
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    for (final metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final len = math.min(dash, metric.length - dist);
        canvas.drawPath(metric.extractPath(dist, dist + len), paint);
        dist += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter old) =>
      old.color != color ||
      old.radius != radius ||
      old.dash != dash ||
      old.gap != gap ||
      old.strokeWidth != strokeWidth;
}

/// A horizontal row of EQUAL-HEIGHT cells that never touches the intrinsic
/// sizing protocol.
///
/// [IntrinsicHeight] equalizes children by asking each for its intrinsic height;
/// a [LayoutBuilder] descendant refuses that ("LayoutBuilder does not support
/// returning intrinsic dimensions") and crashes the whole screen. Reflowed cards
/// routinely contain a LayoutBuilder (nested List, Chart, ListRow, even a nested
/// reflow grid), so IntrinsicHeight is unusable for the desktop grid.
///
/// This lays every cell out TWICE with real layout instead: once with a loose
/// height to discover the tallest, then once tight to that height so every card
/// fills the row. LayoutBuilder handles ordinary (re)layout fine, so this is
/// crash-safe. Cells share the tallest one's height; a short final row keeps
/// full-column cell widths (via [columns]) and is left-aligned.
class _EqualHeightRow extends MultiChildRenderObjectWidget {
  final double spacing;
  final int columns;

  const _EqualHeightRow({
    required this.spacing,
    required this.columns,
    required super.children,
  });

  @override
  _RenderEqualHeightRow createRenderObject(BuildContext context) =>
      _RenderEqualHeightRow(spacing: spacing, columns: columns);

  @override
  void updateRenderObject(BuildContext context, _RenderEqualHeightRow ro) {
    ro
      ..spacing = spacing
      ..columns = columns;
  }
}

class _EqualHeightParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderEqualHeightRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _EqualHeightParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _EqualHeightParentData> {
  _RenderEqualHeightRow({required double spacing, required int columns})
    : _spacing = spacing,
      _columns = columns;

  double _spacing;
  double get spacing => _spacing;
  set spacing(double v) {
    if (_spacing != v) {
      _spacing = v;
      markNeedsLayout();
    }
  }

  int _columns;
  int get columns => _columns;
  set columns(int v) {
    if (_columns != v) {
      _columns = v;
      markNeedsLayout();
    }
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _EqualHeightParentData) {
      child.parentData = _EqualHeightParentData();
    }
  }

  // Non-recursive dry layout: never queries children (a LayoutBuilder child
  // would throw). Only used if some ancestor asks for a dry size, which our
  // placement inside a Column never does — a safe estimate is enough.
  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      Size(constraints.hasBoundedWidth ? constraints.maxWidth : 0, 0);

  @override
  void performLayout() {
    final cols = _columns < 1 ? 1 : _columns;
    final maxW = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
    final rawCellW = (maxW - _spacing * (cols - 1)) / cols;
    final cellW = rawCellW.isFinite && rawCellW > 0 ? rawCellW : 0.0;

    // Pass 1 — loose height, exact column width: find the tallest cell.
    double maxH = 0;
    var child = firstChild;
    while (child != null) {
      child.layout(
        BoxConstraints(
          minWidth: cellW,
          maxWidth: cellW,
          maxHeight: double.infinity,
        ),
        parentUsesSize: true,
      );
      if (child.size.height > maxH) maxH = child.size.height;
      child = childAfter(child);
    }

    // Pass 2 — stretch every cell to the tallest one's height with a MINIMUM
    // (not a tight) height: shorter cards grow to match (equal-height look), but
    // a cell whose content measures a hair taller than `maxH` can still grow
    // instead of clipping. A tight height here caused "BOTTOM OVERFLOWED BY N
    // PIXELS" on rows whose content (multi-line subtitle + row actions) exceeded
    // the measured max by a few px. Track the real max so the row grows too.
    double dx = 0;
    double actualH = maxH;
    child = firstChild;
    while (child != null) {
      child.layout(
        BoxConstraints(minWidth: cellW, maxWidth: cellW, minHeight: maxH),
        parentUsesSize: true,
      );
      (child.parentData! as _EqualHeightParentData).offset = Offset(dx, 0);
      if (child.size.height > actualH) actualH = child.size.height;
      dx += cellW + _spacing;
      child = childAfter(child);
    }

    size = constraints.constrain(Size(maxW, actualH));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}


/// The plain fields a List's or Table's rows carry, for the host's Order and
/// Group by – never an identity, an id or the platform's own `_` fields.
List<String> _rowKeysOf(Map<String, dynamic> node, Map<String, dynamic> state) {
  final type = '${node['type'] ?? ''}';
  if (type != 'List' && type != 'Table' && type != 'Agenda') return const [];
  final keys = <String>{};
  for (final r in StateResolver.resolveList(node['data_source'], state).whereType<Map>().take(20)) {
    for (final e in r.entries) {
      final k = '${e.key}';
      if (k == 'id' || k == 'nid' || k.startsWith('_') || k.endsWith('_id') || k.endsWith('_token') || k == 'created_by' || k == 'who') continue;
      final v = e.value;
      if (v is String || v is num || v is bool) keys.add(k);
    }
  }
  return keys.take(8).toList();
}

/// Tracks where each declared `anchor` name is currently mounted, so a
/// `scroll_to` effect can bring that section into view. The host screen owns one
/// of these and calls [contextFor] + `Scrollable.ensureVisible`.
///
/// Anchored nodes register a context PROVIDER (their marker's element context)
/// rather than a GlobalKey, so if the same anchor name is accidentally rendered
/// more than once (e.g. inside a list-row template) it simply overwrites — last
/// one mounted wins — instead of crashing on a duplicate GlobalKey.
class AnchorRegistry {
  final Map<String, BuildContext Function()> _providers = {};

  /// JUST ADDED (Sep 17 2026): the nid of the block an accepted addition put
  /// on the page, set by the owner's screen when the landing arrives. That
  /// node registers [kAddedAnchor] and glows once, so "Added … · Show" can
  /// scroll to it. Renderer-ephemeral, owner-only, never synced; left set
  /// until the next landing so the block does not remount when it clears.
  String? spotlightNid;

  /// Bumped to replay the glow when the host asks to be shown the block.
  final ValueNotifier<int> spotlightPulse = ValueNotifier(0);

  /// A block a desk row asked to be shown (MANUAL-LIFECYCLE-AUDIT F32: "See
  /// orders" landed on Manage's first tab, Listings, with the ledger behind
  /// another). It registers [kRevealAnchor], and a TabView holding it opens
  /// that tab ONCE per request ([revealedTabs] remembers which TabViews have),
  /// so the host can still switch tabs afterwards. Set through [reveal].
  String? revealNid;
  final Set<String> revealedTabs = {};

  void reveal(String nid) {
    revealNid = nid;
    revealedTabs.clear();
  }

  void register(String anchor, BuildContext Function() provider) {
    _providers[anchor] = provider;
  }

  void unregister(String anchor, BuildContext Function() provider) {
    if (identical(_providers[anchor], provider)) _providers.remove(anchor);
  }

  /// The live element context for an anchor, if one is currently mounted.
  BuildContext? contextFor(String anchor) {
    final provider = _providers[anchor];
    if (provider == null) return null;
    final ctx = provider();
    return ctx.mounted ? ctx : null;
  }
}

/// Exposes the active [AnchorRegistry] to the render tree so any `_RenderNode`
/// can register its anchor key without threading the registry through every
/// constructor.
/// The reserved anchor every Rsvp block registers, so platform surfaces (the
/// host desk's "See who") can scroll to it without the page declaring one.
/// Reserved names start with `__` and never collide with an authored `anchor`.
const kRsvpAnchor = '__rsvp__';

/// The reserved anchor the group's vote registers – a DatePoll or an
/// AvailabilityGrid – so the host desk's "See votes" lands on it the way
/// "See who" lands on the Rsvp block. (It used to close the desk and go
/// nowhere: CLEANUP-PLAN §9 live bug.)
const kGroupPickAnchor = '__group_pick__';

/// The reserved anchor the page's PlaceVote registers (Sep 25 2026), so the
/// desk's place-vote row lands on it ("See votes" with `anchor: place`).
const kPlaceVoteAnchor = '__place_vote__';

/// The reserved anchor the block an accepted addition just put on the page
/// registers ([AnchorRegistry.spotlightNid]), so the landing notice's "Show"
/// can scroll to it.
const kAddedAnchor = '__added__';

/// The reserved anchor [AnchorRegistry.revealNid]'s block registers.
const kRevealAnchor = '__reveal__';

/// Does [tree] hold the node whose nid is [nid]?
bool _holdsNid(dynamic tree, String nid) {
  if (tree is Map) {
    if (tree['nid'] == nid) return true;
    return tree.values.any((v) => _holdsNid(v, nid));
  }
  if (tree is List) return tree.any((v) => _holdsNid(v, nid));
  return false;
}

/// OCCASION-PLAN §1: the reserved anchor a roled section registers, so the
/// page's jump bar can scroll to it without the section declaring an
/// `anchor` of its own.
///
/// Keyed by the section's NID, not by its role. Two sections may hold the
/// same role and it happens in the corpus today (bake-sale's "Your bag" and
/// "Your orders" are both `money`); keying by role would make both chips
/// scroll to whichever mounted last. The role is what a section is ABOUT —
/// it was never an identity, and using it as one is how a page with two
/// money sections gets one broken chip.
String roleAnchor(String nid) => '__role_${nid}__';

/// OCCASION-PLAN §4: the reserved action a renderer-owned DOORWAY fires when
/// something needs an account. Photo uploads are deliberately account-only —
/// nobody wants anonymous strangers dropping pictures into their event — so
/// the affordance a guest sees must be an invitation to sign in, never a
/// greyed-out button that reads as broken.
///
/// A reserved id rather than a new callback threaded through the tree: the
/// renderer already carries `onAction` everywhere, and thirteen new
/// propagation sites for one button is the wrong trade.
const kSignInAction = '__sign_in__';

/// P2P-PLAN §1: the Settlement row's own "Pay". Reserved rather than an AST
/// action because the component already knows the payee and the amount, and
/// the PAYER is the server's to decide from the socket — never the client's.
const kPayMemberAction = '__pay_member__';

class AnchorScope extends InheritedWidget {
  final AnchorRegistry registry;

  const AnchorScope({super.key, required this.registry, required super.child});

  static AnchorRegistry? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AnchorScope>()?.registry;

  @override
  bool updateShouldNotify(AnchorScope oldWidget) =>
      oldWidget.registry != registry;
}

/// Set by a Section that draws its own title, around its children (owner,
/// Oct 1 2026): an RSVP card inside one does not title itself as well. 33
/// templates wrapped "Are you coming?" in a section called "Are you
/// coming?" (or "Can you make it?" over "Are you coming?").
class _TitledSectionScope extends InheritedWidget {
  const _TitledSectionScope({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TitledSectionScope>() != null;

  @override
  bool updateShouldNotify(_TitledSectionScope oldWidget) => false;
}

/// CAPTURE DIAGNOSIS (Edit Mode): live nid → context registry so the host can
/// map a screen-space selection rectangle back to the stamped blocks under it
/// ("what components did the owner circle?"). Pure renderer-ephemeral geometry
/// — never synced, never AST-addressable. Registration happens only where
/// _BlockEditControls mounts, so outside owner Edit Mode the registry stays
/// empty and costs nothing.
class NidGeometryRegistry {
  final Map<String, BuildContext Function()> _providers = {};

  void register(String nid, BuildContext Function() provider) {
    _providers[nid] = provider;
  }

  void unregister(String nid, BuildContext Function() provider) {
    if (identical(_providers[nid], provider)) _providers.remove(nid);
  }

  /// Global paint rects for every currently mounted stamped block. Unmounted
  /// or not-yet-laid-out entries are skipped — callers only ever see real
  /// on-screen geometry.
  Map<String, Rect> globalRects() {
    final out = <String, Rect>{};
    _providers.forEach((nid, provider) {
      final ctx = provider();
      if (!ctx.mounted) return;
      final obj = ctx.findRenderObject();
      if (obj is! RenderBox || !obj.attached || !obj.hasSize) return;
      out[nid] = obj.localToGlobal(Offset.zero) & obj.size;
    });
    return out;
  }
}

/// Exposes the active [NidGeometryRegistry] to the render tree (same pattern
/// as [AnchorScope]) so _BlockEditControls can register without threading the
/// registry through every constructor. Null scope = feature not offered here.
class NidGeometryScope extends InheritedWidget {
  final NidGeometryRegistry registry;

  const NidGeometryScope({
    super.key,
    required this.registry,
    required super.child,
  });

  static NidGeometryRegistry? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<NidGeometryScope>()
      ?.registry;

  @override
  bool updateShouldNotify(NidGeometryScope oldWidget) =>
      oldWidget.registry != registry;
}

/// RENDER TELEMETRY (Sep 18 2026). The error boundary and the unknown-type
/// fallback used to say what went wrong only to the debug console, so a
/// generated event that broke a section on somebody's device was invisible:
/// the tests render the templates, and nothing renders the pages the model
/// writes. Every problem now goes to the host screen's [AstRenderer.
/// onRenderProblem], which records it. NEVER content: the component type, the
/// kind of failure, the error's TYPE (not its message, which can quote the
/// page's own data) and the node path (indices only).
class RenderProblem {
  const RenderProblem({required this.component, required this.kind, required this.error, required this.path});

  /// The node's type, e.g. "Rsvp".
  final String component;

  /// "crash" – a builder threw and the section shows "hit a snag";
  /// "unknown_type" – no branch paints this type, so nothing shows.
  final String kind;

  /// The thrown object's runtime type ("TypeError"), or "" for unknown_type.
  final String error;

  /// Where in the tree, e.g. "ui/children/3/children/0".
  final String path;
}

/// Hands [RenderProblem]s up to the renderer that owns the tree. Read without
/// a dependency: reporting must never rebuild anything.
class RenderProblemScope extends InheritedWidget {
  const RenderProblemScope({super.key, required this.report, required super.child});

  final void Function(RenderProblem problem) report;

  static void reportOf(BuildContext context, RenderProblem problem) {
    try {
      context.getInheritedWidgetOfExactType<RenderProblemScope>()?.report(problem);
    } catch (_) {
      // Telemetry must never cost a frame.
    }
  }

  @override
  bool updateShouldNotify(RenderProblemScope oldWidget) => false;
}

/// Exposes whether the owner has EDIT MODE on, so any node can show its inline
/// edit affordance (replace image, edit text, change video) without threading a
/// flag through every _RenderNode. Ephemeral + per-viewer — never synced.
class EditScope extends InheritedWidget {
  final bool editing;

  /// Height of the HOST's own bottom edit chrome (the edit bar), in logical
  /// pixels. The compact ops toolbar docks directly on top of it, so it has to
  /// know how tall it is; nothing else reads this. 0 when the host has no
  /// bottom chrome (previews, viewers, the pinned-chrome copy below).
  final double bottomInset;

  /// BRAND (owner, Sep 22 2026): the OWNER's brand colours (`#RRGGBB`, main
  /// first), offered first when they colour one block. Edit-only, like
  /// everything else here: the renderer never reads the account itself, the
  /// host screen hands this down, and it is empty for anyone who is not the
  /// owner or has no brand.
  final List<String> brandColours;

  const EditScope({
    super.key,
    required this.editing,
    this.bottomInset = 0,
    this.brandColours = const [],
    required super.child,
  });

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EditScope>()?.editing ?? false;

  /// See [bottomInset]. Separate accessor so the ~30 `EditScope.of` call sites
  /// keep their bool contract.
  static double bottomInsetOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EditScope>()?.bottomInset ?? 0;

  /// See [brandColours].
  static List<String> brandColoursOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EditScope>()?.brandColours ?? const [];

  @override
  bool updateShouldNotify(EditScope oldWidget) =>
      oldWidget.editing != editing ||
      oldWidget.bottomInset != bottomInset ||
      !listEquals(oldWidget.brandColours, brandColours);
}

/// COMPONENT-CONTRACT-PLAN §1 — WHICH PAGE THE HOST IS EDITING.
///
/// Edit mode shows one tab per page (Plans, Memories). While one is selected
/// this scope names it: the renderer draws that page's own screen, at that
/// page's moment, as a guest would see it – the preview and the editor at
/// once. The screen itself is chosen from `$context.event.page`, which the
/// host screen sets to the tab.
///
/// Absent (or `''`) means the declared tree, as edit mode has always drawn it.
class PhaseViewScope extends InheritedWidget {
  /// 'before' | 'after', or '' for the declared tree.
  final String phase;

  const PhaseViewScope({
    super.key,
    required this.phase,
    required super.child,
  });

  static PhaseViewScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PhaseViewScope>();

  /// The phase being arranged, or '' when the host is on the declared tree.
  static String of(BuildContext context) => maybeOf(context)?.phase ?? '';

  /// Is a tab driving the page right now? When it is, the renderer applies the
  /// phase layer INSIDE edit mode, which it otherwise never does.
  static bool active(BuildContext context) => of(context).isNotEmpty;

  @override
  bool updateShouldNotify(PhaseViewScope old) => old.phase != phase;
}

/// Wraps each editable list ROW so a text/image inside it knows which $state
/// array + index to write back to (for per-row edit / the mutated array is
/// owner-written whole). Present only on rows of a top-level $state-array list.
class RowEditScope extends InheritedWidget {
  final String iterator;
  final String? arrayKey; // baked $state array (owner-write whole array)
  final String? collection; // collection-backed (collection ops)
  final int index; // array position (used when byId == false)
  final String rowId; // record id (collection ops, and array writes when byId)
  // When the list is a FILTERED/SORTED derived view of arrayKey, the view index
  // doesn't map to the source array position — so row writes match by rowId
  // against the source array instead of by index. See _list / DerivedScope.
  final bool byId;

  const RowEditScope({
    super.key,
    required this.iterator,
    this.arrayKey,
    this.collection,
    required this.index,
    required this.rowId,
    this.byId = false,
    required super.child,
  });

  static RowEditScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RowEditScope>();

  @override
  bool updateShouldNotify(RowEditScope old) =>
      old.arrayKey != arrayKey ||
      old.collection != collection ||
      old.index != index ||
      old.rowId != rowId ||
      old.byId != byId ||
      old.iterator != iterator;
}

/// Exposes which $state keys are collection-backed (state key -> collection
/// name), computed from the AST's collection_query targets, so an editable list
/// knows whether to route row edits through collection ops or array-writes.
class CollectionScope extends InheritedWidget {
  final Map<String, String> keys;

  const CollectionScope({super.key, required this.keys, required super.child});

  static Map<String, String> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CollectionScope>()?.keys ??
      const {};

  @override
  bool updateShouldNotify(CollectionScope old) => old.keys != keys;
}

/// WHO HAS TAKEN WHAT, on the page (Journey 20: a job card said "10 needed"
/// under two sign-ups, and a sign-up said "is on it" without the job). The
/// page's `claims` pointer names a list of things people take on (`source`,
/// with its `needed` field) and, for several people per thing, the list of
/// who took which (`via`). Any List drawing either list gets read-only fields
/// on each row, computed here and never written back:
///
///   * a thing: `_have` (how many are on it), `_left` (still needed, never
///     under 0), `_full`, `_taken` (anyone at all), `_fill` (0–1) and
///     `_names` ("Kwame, Priya");
///   * a sign-up: `_item` – the thing it is for, by its words.
///
/// The same reading the server's `Autogenesis.Claims` makes for the desk, so
/// the page and the desk count alike. A renderer rule: every event's claim
/// lists get it, no template has to wire it.
class QuotaSpec {
  const QuotaSpec({
    required this.source,
    required this.item,
    required this.needed,
    required this.fills,
    required this.key,
    required this.match,
    required this.who,
    this.at,
  });

  final String source;
  final String item;
  final String? needed;
  final String fills;
  final String key;
  final String match;
  final String who;

  /// The ITEM row's field holding when it happens (the pointer's optional
  /// `at`): what says which items fall on a called-off day.
  final String? at;

  /// Every quota claim the page declares (a map, or a list of them).
  static List<QuotaSpec> fromAst(Map? ast) {
    final raw = ast?['claims'];
    final list = raw is List ? raw : (raw is Map ? [raw] : const []);
    final out = <QuotaSpec>[];
    for (final c in list) {
      if (c is! Map) continue;
      final via = c['via'];
      final source = c['source'];
      if (via is! Map || source is! String || source.isEmpty) continue;
      final fills = via['source'], key = via['key'], who = via['who'];
      if (fills is! String || key is! String || who is! String) continue;
      out.add(QuotaSpec(
        source: source,
        item: c['item'] is String ? c['item'] as String : 'title',
        needed: c['needed'] is String ? c['needed'] as String : null,
        fills: fills,
        key: key,
        match: via['match'] is String ? via['match'] as String : 'id',
        who: who,
        at: c['at'] is String && (c['at'] as String).isNotEmpty ? c['at'] as String : null,
      ));
    }
    return out;
  }
}

class ClaimsScope extends InheritedWidget {
  final List<QuotaSpec> specs;

  /// Every list the page's `claims` pointer names – the lists people take
  /// things from – so a block's settings can offer what happens to them when
  /// somebody says they can't come.
  final Set<String> sources;

  const ClaimsScope({super.key, required this.specs, this.sources = const {}, required super.child});

  static List<QuotaSpec> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ClaimsScope>()?.specs ?? const [];

  static Set<String> sourcesOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ClaimsScope>()?.sources ?? const {};

  /// The `source` of every declared claim list (a map, or a list of them).
  static Set<String> sourcesFromAst(Map? ast) {
    final raw = ast?['claims'];
    final list = raw is List ? raw : (raw is Map ? [raw] : const []);
    return {
      for (final c in list)
        if (c is Map && c['source'] is String && (c['source'] as String).isNotEmpty) c['source'] as String,
    };
  }

  @override
  bool updateShouldNotify(ClaimsScope old) => old.specs != specs || old.sources.length != sources.length;
}

/// The rows of the list bound to state key [key], each with the claim fields
/// above when [key] is one of the page's claim lists; the rows as they are
/// otherwise. Pure, so a test can hold it.
///
/// A CALLED-OFF DAY (MANUAL-LIFECYCLE-AUDIT F91, Journey 69): with [event]
/// (`$context.event`) and a pointer that says when its items happen (`at`),
/// any row that IS such an item or points at one – a shift card, somebody's
/// own sign-up, through whatever list the page drew it from – carries `_off`
/// when its day is one the host called off, or the event is. The server
/// refuses the fill either way; this is what lets the card say so first.
List<dynamic> withClaimFields(List<dynamic> rows, String key, List<QuotaSpec> specs, Map<String, dynamic> state, {Map? event}) =>
    _withOffDays(_withClaimFields(rows, key, specs, state), specs, state, event);

List<dynamic> _withOffDays(List<dynamic> rows, List<QuotaSpec> specs, Map<String, dynamic> state, Map? event) {
  if (event == null) return rows;
  String text(dynamic v) => v == null ? '' : '$v'.trim();
  final skipped = event['skipped_dates'] is List ? {for (final d in event['skipped_dates'] as List) text(d)} : <String>{};
  final cancelled = event['cancelled'] == true;
  if (skipped.isEmpty && !cancelled) return rows;
  for (final s in specs) {
    final at = s.at;
    if (at == null) continue;
    final things = state[s.source] is List ? state[s.source] as List : const [];
    final off = <String>{
      for (final t in things)
        if (t is Map && text(t[s.match]).isNotEmpty)
          if (cancelled || (text(t[at]).length >= 10 && skipped.contains(text(t[at]).substring(0, 10)))) text(t[s.match]),
    };
    if (off.isEmpty) continue;
    return [
      for (final r in rows)
        if (r is Map && (off.contains(text(r[s.match])) || off.contains(text(r[s.key]))))
          <String, dynamic>{...Map<String, dynamic>.from(r), '_off': true}
        else
          r,
    ];
  }
  return rows;
}

/// How many an item needs, as the server's `Claims` reads it: a row that
/// says none – 0, or false (F99: a kit line needs somebody only while it is
/// running low) – needs nobody; a row that says nothing needs one.
int quotaNeeded(dynamic v) {
  if (v == true) return 1;
  if (v == false) return 0;
  if (v is num) return v < 0 ? 0 : v.toInt();
  final n = int.tryParse('${v ?? ''}'.trim());
  if (n == null) return 1;
  return n < 0 ? 0 : n;
}

List<dynamic> _withClaimFields(List<dynamic> rows, String key, List<QuotaSpec> specs, Map<String, dynamic> state) {
  String text(dynamic v) => v == null ? '' : '$v'.trim();
  for (final s in specs) {
    if (s.source == key) {
      final fills = state[s.fills] is List ? state[s.fills] as List : const [];
      final byItem = <String, List<Map>>{};
      for (final f in fills) {
        if (f is Map) (byItem[text(f[s.key])] ??= []).add(f);
      }
      return [
        for (final r in rows)
          if (r is Map)
            () {
              final mine = byItem[text(r[s.match])] ?? const <Map>[];
              final needed = quotaNeeded(s.needed == null ? null : r[s.needed]);
              final have = mine.length;
              final names = [for (final f in mine) text(f[s.who])].where((n) => n.isNotEmpty).toList();
              return <String, dynamic>{
                ...Map<String, dynamic>.from(r),
                '_have': have,
                '_left': needed - have > 0 ? needed - have : 0,
                '_full': have >= needed,
                '_taken': have > 0,
                '_fill': needed <= 0 ? 1.0 : (have / needed).clamp(0.0, 1.0),
                '_names': names.join(', '),
              };
            }()
          else
            r,
      ];
    }
    if (s.fills == key) {
      final things = state[s.source] is List ? state[s.source] as List : const [];
      final label = <String, String>{
        for (final t in things)
          if (t is Map) text(t[s.match]): text(t[s.item]),
      };
      return [
        for (final r in rows)
          if (r is Map) <String, dynamic>{...Map<String, dynamic>.from(r), '_item': label[text(r[s.key])] ?? ''} else r,
      ];
    }
  }
  return rows;
}

/// Maps each top-level DERIVED $state key (recomputed from `derived_keys` after
/// every action) to the source $state ARRAY its rows come from, or null.
///   - A FILTER/SORT/SLICE derivation (array_filter/array_sort/array_date_filter/
///     array_top_n/array_paginate) yields the SAME row objects as its source, so
///     an editable list over it edits/deletes THROUGH to the source array (by row
///     id) — the view stays fully customizable without the "writes vanish on the
///     next recompute" glitch.
///   - An AGGREGATION/TRANSFORM (group_by, count, sum, …) yields synthetic rows
///     with no source row to write, so it maps to null → read-only.
/// Computed once from the AST, like [CollectionScope].
/// CRUD-PLAN §4D: state keys a host-gated page action already writes — see
/// `_hostAuthoredKeys`. Read by the host list editor.
class HostAuthoredScope extends InheritedWidget {
  final Set<String> keys;

  const HostAuthoredScope({super.key, required this.keys, required super.child});

  static Set<String> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HostAuthoredScope>()?.keys ?? const {};

  @override
  bool updateShouldNotify(HostAuthoredScope old) => !setEquals(old.keys, keys);
}

class DerivedScope extends InheritedWidget {
  final Map<String, String?> sources;

  const DerivedScope({super.key, required this.sources, required super.child});

  static Map<String, String?> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DerivedScope>()?.sources ??
      const {};

  @override
  bool updateShouldNotify(DerivedScope old) => old.sources != sources;
}

/// Carries the enclosing Page's content width down to descendant Bands so a
/// band's inner content column aligns with the page's bare content (and with
/// every other screen) instead of defaulting to a different hardcoded width.
/// A band spans full-bleed for its background but centers content to this width.
class PageWidthScope extends InheritedWidget {
  final double width;

  const PageWidthScope({super.key, required this.width, required super.child});

  static double? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PageWidthScope>()?.width;

  @override
  bool updateShouldNotify(PageWidthScope old) => old.width != width;
}

/// Optional host-owned Page width. Hosts (the event panel, vibe tiles, modals)
/// pin a generated page to their own column; ordinary standalone apps continue
/// to honor their AST widths.
class HostPageWidthScope extends InheritedWidget {
  final double? width;

  const HostPageWidthScope({
    super.key,
    required this.width,
    required super.child,
  });

  static double? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HostPageWidthScope>()?.width;

  @override
  bool updateShouldNotify(HostPageWidthScope old) => old.width != width;
}

/// The host's picture door ([AstRenderer.onPickPicture]) for the picture
/// slots deep in the tree, so the hook is not threaded through every node.
class PicturePickScope extends InheritedWidget {
  final Future<String?> Function()? pick;

  const PicturePickScope({super.key, required this.pick, required super.child});

  static Future<String?> Function()? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PicturePickScope>()?.pick;

  @override
  bool updateShouldNotify(PicturePickScope old) => old.pick != pick;
}

/// Wraps an anchored node and keeps the [AnchorRegistry] pointed at this
/// widget's live element context while it's mounted, so `scroll_to` can find it.
class _AnchorMarker extends StatefulWidget {
  final String anchor;
  final AnchorRegistry registry;
  final Widget child;

  const _AnchorMarker({
    required this.anchor,
    required this.registry,
    required this.child,
  });

  @override
  State<_AnchorMarker> createState() => _AnchorMarkerState();
}

class _AnchorMarkerState extends State<_AnchorMarker> {
  late final BuildContext Function() _provider = () => context;

  @override
  void initState() {
    super.initState();
    widget.registry.register(widget.anchor, _provider);
  }

  @override
  void didUpdateWidget(_AnchorMarker old) {
    super.didUpdateWidget(old);
    // Anchor name changed, or this subtree moved to a different registry.
    if (old.anchor != widget.anchor || old.registry != widget.registry) {
      old.registry.unregister(old.anchor, _provider);
      widget.registry.register(widget.anchor, _provider);
    }
  }

  @override
  void dispose() {
    widget.registry.unregister(widget.anchor, _provider);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A soft ring in the event's accent that fades in and out once when the block
/// mounts, and again each time [pulse] changes (the host tapped "Show"). Paints
/// over the block, never around it, so nothing below it moves.
class _JustAddedGlow extends StatefulWidget {
  final ValueNotifier<int> pulse;
  final Widget child;

  const _JustAddedGlow({required this.pulse, required this.child});

  @override
  State<_JustAddedGlow> createState() => _JustAddedGlowState();
}

class _JustAddedGlowState extends State<_JustAddedGlow> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  void _play() {
    if (mounted) _c.forward(from: 0);
  }

  @override
  void initState() {
    super.initState();
    widget.pulse.addListener(_play);
    _play();
  }

  @override
  void didUpdateWidget(_JustAddedGlow old) {
    super.didUpdateWidget(old);
    if (old.pulse != widget.pulse) {
      old.pulse.removeListener(_play);
      widget.pulse.addListener(_play);
    }
  }

  @override
  void dispose() {
    widget.pulse.removeListener(_play);
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = context.dependOnInheritedWidgetOfExactType<TokenScope>()?.tokens.accent ?? const Color(0xFF2E7EA8);
    return Stack(
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) {
                // Up quickly, hold, then away: sin over the whole run.
                final a = math.sin(_c.value * math.pi);
                if (a <= 0.001) return const SizedBox.shrink();
                return DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: accent.withValues(alpha: 0.85 * a), width: 2.5),
                    color: accent.withValues(alpha: 0.07 * a),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class AstRenderer extends StatefulWidget {
  final Map<String, dynamic>? ast;
  final Map<String, dynamic> state;
  final DesignTokens tokens;
  final void Function(String actionId, dynamic payload)? onAction;

  /// A section crashed, or a component had nothing to draw it (see
  /// [RenderProblem]). Called once per problem per renderer, however often
  /// the page rebuilds. Like the upload hooks, kept OUT of the renderer: the
  /// host screen decides where it goes (the funnel).
  final void Function(RenderProblem problem)? onRenderProblem;

  /// AUDIENCE SURFACE override (Phase 2, editor only). The renderer normally
  /// selects the surface by `$context.viewer_tier` (see [astResolveSurface]);
  /// the owner's editor tabs pass 'private' | 'internal' | 'external' here to
  /// preview/edit a specific surface. Non-owners receive an already-resolved
  /// tree from the server, so both paths are no-ops for them.
  final String? audience;

  /// In-app upload hook (FileInput component). The host screen owns the
  /// pick→presign→upload flow and returns the hosted URL (or null on
  /// cancel/failure). Kept OUT of the renderer so the renderer stays free of
  /// channel/network concerns.
  final Future<String?> Function(String accept)? onPickFile;

  /// THE HOST'S PICTURE DOOR for every picture slot on the page (Image,
  /// Collage, Photo gallery, a list row's picture): search Photos, GIFs and
  /// named things, or Upload – the cover's picker, not the bare file picker
  /// (Journey 17: only the cover could find a photo). Null falls back to
  /// [onPickFile] with 'image'. Never used for a guest's FileInput.
  final Future<String?> Function()? onPickPicture;

  /// In-app audio upload hook (VoiceRecorder component). The host records→
  /// presigns→PUTs the bytes (build-scoped, for the per-app quota) and returns
  /// the hosted URL (or null on failure). Like [onPickFile], kept OUT of the
  /// renderer so it stays free of channel/network concerns.
  final Future<String?> Function(List<int> bytes, String mime, String ext)?
  onUploadAudio;

  /// In-app video upload hook (VideoEmbed component). The host picks a video from
  /// the device, uploads it to the managed video pipeline (Cloudflare Stream,
  /// which transcodes for cross-device playback + auto-poster), and returns
  /// {playback_url, thumbnail_url} (or null on cancel/failure). Kept OUT of the
  /// renderer like the other upload hooks.
  final Future<Map<String, String>?> Function()? onUploadVideo;

  /// In-app runtime CSV import hook (FileInput with "import_to"). The host sends
  /// the uploaded CSV url to the owner-only `ingest_csv` channel, which appends
  /// (or replaces) rows into the named collection. Returns true on success.
  final Future<bool> Function(String collection, String url, String mode)?
  onImportCsv;

  /// Member list hook (MemberPicker): the app's members.
  final Future<List<Map<String, dynamic>>> Function()? onListMembers;
  final Future<List<Map<String, dynamic>>?> Function(String)? onPlaceSearch;

  /// Optional shared registry the host uses to scroll to a named `anchor`.
  /// When provided, nodes that declare `"anchor":"<name>"` register a key here.
  final AnchorRegistry? anchors;

  /// CAPTURE DIAGNOSIS (Edit Mode): optional registry the host reads to map a
  /// capture-selection rectangle back to the stamped blocks under it. Only
  /// blocks that mount edit controls register, so this is inert outside owner
  /// Edit Mode. Renderer-ephemeral geometry — never synced.
  final NidGeometryRegistry? nidGeometry;

  /// LONG-PRESS QUICK EDIT (owner, VIEW mode, touch viewports): when set,
  /// long-pressing a block outside Edit Mode preselects it and invokes this
  /// callback — the host flips into Edit Mode and the block is already
  /// selected (the selection slot lives in this renderer's EphemeralStore,
  /// which survives the editing flip). The pressed block's `nid` is passed
  /// (null when the node carries none) so the host can pin the next edit-bar
  /// send to that component (the server's targeted prop-splice lane).
  /// Null = feature not offered (viewers, already editing, non-owner hosts).
  final void Function(String? nid)? onQuickEdit;

  /// Owner edit mode: when true, editable nodes show inline-edit affordances
  /// (replace image, tap-to-edit text, change video). Preview turns it back off.
  final bool editing;

  /// AFTER-PLAN §2 — the phase tab the host is standing in, and that phase's
  /// projection. Published as a [PhaseViewScope] beside [EditScope] below,
  /// which is the one way to reach it: an outer scope would be shadowed by
  /// the one this widget makes, exactly as an outer [EditScope] is.
  ///
  /// `''` (the default) is the declared tree — edit mode as it has always
  /// been. A phase name makes the page render as a VIEWER of that phase.
  final String phaseTab;

  /// Height of the host's bottom edit chrome. On non-wide the per-block ops
  /// toolbar docks in one fixed spot directly above it instead of chasing the
  /// selected block (which ran off-viewport). See [EditScope.bottomInset].
  final double editChromeInset;

  /// The owner's brand colours, for the block style sheet (see
  /// [EditScope.brandColours]).
  final List<String> brandColours;

  /// Host layout override for Page/Band content width. Used only when a
  /// generated surface is embedded in fixed platform chrome.
  final double? pageMaxWidthOverride;

  /// Render THIS screen instead of the one `$local.__screen__` names. Set when
  /// a screen is presented as an overlay sheet (present:"sheet") so the sheet
  /// shows its target while the parent surface behind it keeps its own active
  /// screen. Null (the default) = normal `__screen__`-driven selection.
  final String? screenOverride;

  /// Owner quick node ops (Edit Mode): delete a block or move it among its
  /// siblings. Called with the op ("delete" | "move_up" | "move_down"), the
  /// node's JSON path from the AST root, and its declared type (a fingerprint
  /// the server verifies before mutating the draft). Only BLOCK-level nodes —
  /// direct children of Page/Band — get the affordance; when null (viewers,
  /// preview, non-edit hosts) nothing renders.
  final void Function(
    String op,
    List<Object> path,
    String type, [
    Map<String, dynamic>? props,
  ])?
  onNodeOp;

  /// SCREEN-SCOPED EPHEMERAL STORE. Normally this widget owns its own, which is
  /// right while the whole screen renders in one subtree. It does not: [AstChrome]
  /// LIFTS `Fab` / `StickyBar` out of the page tree and re-renders them in the
  /// host's overlay Stack, as a SIBLING of this widget. With a store each, the
  /// two halves of one screen could not see each other's ephemeral state — and
  /// modal-open state lives in exactly that tier, so a Fab carrying
  /// `"opens_modal":"x"` wrote the flag into the chrome store while the `Modal`
  /// in the body read the body store. The Fab enabled itself (a modal trigger
  /// counts as behaviour), rippled on tap, and opened nothing.
  ///
  /// Hosts that render BOTH halves pass one store here and to [AstChrome] so
  /// the screen shares a single ephemeral tier. The host owns and disposes it;
  /// when null this widget falls back to a private one, so every other call
  /// site is unaffected. Same host-provides-or-fallback shape as [anchors] and
  /// [nidGeometry].
  final EphemeralStore? ephemeral;

  /// EDIT-MODE DRAG AND DROP: the live block→geometry registry the canvas-wide
  /// drop target resolves against. Host-provided so the palette dock — which
  /// lives in the host's chrome, OUTSIDE this subtree — can drag a new block
  /// into the same canvas. Null falls back to a private one, exactly like
  /// [nidGeometry]: dragging still works within the canvas, it just isn't
  /// shared with anything the host renders beside it.
  final BlockSlotRegistry? blockSlots;

  /// The host's page scroll controller, so a drag held at the top or bottom
  /// edge scrolls the page under it. Without one a drag can only reach blocks
  /// that were already on screen when it started, which on a real page means
  /// most moves are unperformable.
  final ScrollController? pageScrollController;

  /// Where the host's scrollable actually begins on screen, so its own top
  /// chrome isn't mistaken for the scroll edge by the auto-scroller.
  final double dragTopInset;

  const AstRenderer({
    this.onRenderProblem,
    super.key,
    required this.ast,
    required this.state,
    required this.tokens,
    this.onAction,
    this.audience,
    this.onPickFile,
    this.onPickPicture,
    this.onUploadAudio,
    this.onUploadVideo,
    this.onImportCsv,
    this.onListMembers,
    this.onPlaceSearch,
    this.anchors,
    this.nidGeometry,
    this.editing = false,
    this.phaseTab = '',
    this.editChromeInset = 0,
    this.brandColours = const [],
    this.pageMaxWidthOverride,
    this.screenOverride,
    this.onNodeOp,
    this.onQuickEdit,
    this.ephemeral,
    this.blockSlots,
    this.pageScrollController,
    this.dragTopInset = 0,
  });

  @override
  State<AstRenderer> createState() => _AstRendererState();
}

class _AstRendererState extends State<AstRenderer> {
  // One report per problem per renderer: a broken section rebuilds on every
  // state change, and the funnel wants the fact, not the frame count.
  final Set<String> _reportedProblems = {};

  void _reportProblem(RenderProblem problem) {
    final hook = widget.onRenderProblem;
    if (hook == null) return;
    if (!_reportedProblems.add('${problem.kind}|${problem.component}|${problem.path}')) return;
    hook(problem);
  }

  /// Private fallback, used only when the host supplies no shared store. Owned
  /// here, so disposed here — the injected one belongs to the host.
  final EphemeralStore _ownedEphemeral = EphemeralStore();

  @override
  void didUpdateWidget(AstRenderer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editing && !widget.editing) {
      _ephemeral.setQuiet(_inspectionKey, null);
      _ephemeral.setQuiet(_editingRowKey, null);
    }
  }

  /// The store this screen actually reads and writes. See [AstRenderer.ephemeral].
  EphemeralStore get _ephemeral => widget.ephemeral ?? _ownedEphemeral;
  // Fallback registry so anchor wrapping is harmless even when the host didn't
  // pass one (the keys just go unused).
  final AnchorRegistry _fallbackAnchors = AnchorRegistry();
  // Same fallback pattern for capture geometry: hosts that don't offer the
  // capture-diagnosis tool still get a (permanently empty) registry, so the
  // scope below never flips the tree shape.
  final NidGeometryRegistry _fallbackNidGeometry = NidGeometryRegistry();
  // And again for drag geometry. Registration only happens where edit
  // controls mount, so for every viewer this stays permanently empty.
  final BlockSlotRegistry _fallbackBlockSlots = BlockSlotRegistry();

  /// The audience SURFACE this renderer draws (Phase 2). For non-owners the
  /// server already resolved it (no "audiences" key ever reaches them), so
  /// this returns the ast unchanged; for the owner's full document it selects
  /// by the editor override / $context.viewer_tier with the linked chain.
  Map<String, dynamic>? get _surface => astResolveSurface(
        widget.ast,
        widget.state,
        audienceOverride: widget.audience,
      );

  @override
  void dispose() {
    // ONLY the private fallback. A host-injected store outlives this widget
    // (the chrome layer shares it, and the host rebuilds either half
    // independently), so disposing it here would tear it out from under the
    // other half on the first rebuild.
    _ownedEphemeral.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rawRoot = _activeRoot();
    if (rawRoot is! Map) return const SizedBox.shrink();
    // SCREEN-ROOT NORMALIZATION: a screen's root is the element that frames its
    // content under the platform chrome — the fixed top gap below the tool row,
    // full-bleed bands vs. width-capped bare content, and the shared content
    // column. Only `Page` (`_page`) does that framing; a bare `Container`
    // (`_container`) just pads and stacks, so a screen rooted in one bypasses
    // the top gap entirely and its first band rides flush against the floating
    // tools. Templates should root screens in Page (all do bar none now), but a
    // generated app can still emit a Container root — coerce it to Page here so
    // EVERY app sits consistently under the chrome regardless of which stacking
    // primitive the root happens to be. Only the render copy is retyped; the
    // canonical AST (and edit-mode node ops) are untouched, and Page/Container
    // read the same `children`/`gap`, so child indices and edits stay aligned.
    final screenName = _activeScreenName(); // keys the screen-change transition
    final Map root = withPastRoundsDoor(
      rawRoot['type'] == 'Container' ? {...rawRoot, 'type': 'Page'} : rawRoot,
      screenName,
      widget.state,
      editing: widget.editing,
    );

    return AnchorScope(
      registry: widget.anchors ?? _fallbackAnchors,
      child: NidGeometryScope(
        registry: widget.nidGeometry ?? _fallbackNidGeometry,
        child: BlockSlotScope(
        registry: widget.blockSlots ?? _fallbackBlockSlots,
        child: EditScope(
        editing: widget.editing,
        bottomInset: widget.editChromeInset,
        brandColours: widget.brandColours,
          // AFTER-PLAN §2: INSIDE EditScope, so the phase layer's "edit mode
          // shows the declared tree, unless a tab is driving" test reads both
          // in one place. Inert while the host is on the declared tree, which
          // is where every page that is not being arranged sits.
          child: PhaseViewScope(
          phase: widget.phaseTab,
          child: CollectionScope(
          keys: _collectionKeys(),
          child: ClaimsScope(
          specs: QuotaSpec.fromAst(_surface),
          sources: ClaimsScope.sourcesFromAst(_surface),
          child: DerivedScope(
            sources: _derivedSources(),
            child: TokenScope(
              tokens: widget.tokens,
              child: HostPageWidthScope(
                width: widget.pageMaxWidthOverride,
                child: PicturePickScope(
                pick: widget.onPickPicture,
                child: AnimatedBuilder(
                  animation: _ephemeral,
                  builder: (context, _) {
                  Widget node = HostAuthoredScope(
                    keys: _hostAuthoredKeys(),
                    child: _RenderNode(
                    node: Map<String, dynamic>.from(root),
                    state: widget.state,
                    onAction: widget.onAction,
                    onPickFile: widget.onPickFile,
                    onUploadAudio: widget.onUploadAudio,
                    onUploadVideo: widget.onUploadVideo,
                    onImportCsv: widget.onImportCsv,
                    onListMembers: widget.onListMembers,
                    onPlaceSearch: widget.onPlaceSearch,
                    ephemeral: _ephemeral,
                    path: 'ui',
                    onNodeOp: widget.onNodeOp,
                    jsonPath: _rootJsonPath(screenName),
                    onQuickEdit: widget.onQuickEdit,
                  ));
                  // DRAG AND DROP (owner Edit Mode only). ONE drop target for
                  // the whole canvas rather than one per insertion slot: a
                  // page can hold hundreds of blocks and a gap between every
                  // pair, and mounting a hit-test widget for each would cost
                  // more than the rest of edit mode put together. The target
                  // resolves the slot from the block registry's geometry
                  // instead, so blocks stay ignorant of dragging entirely.
                  // Inside a page tab too: each page is its own screen, drawn
                  // in the tree's order (COMPONENT-CONTRACT-PLAN §1).
                  if (widget.editing && widget.onNodeOp != null) {
                    node = DragCanvas(
                      registry: widget.blockSlots ?? _fallbackBlockSlots,
                      tokens: widget.tokens,
                      scrollController: widget.pageScrollController,
                      topInset: widget.dragTopInset,
                      onMoveBlock: (payload, slot) => widget.onNodeOp!(
                        'move_node',
                        payload.jsonPath,
                        payload.type,
                        {
                          'nid': payload.nid,
                          // The destination SLOT, not just the parent: the
                          // server's grammar terminates every path in a
                          // ["children", int] pair.
                          'to': [...slot.parentPath, slot.index],
                          if (slot.afterNid != null) 'after_nid': slot.afterNid,
                        },
                      ),
                      onInsert: (payload, slot) => widget.onNodeOp!(
                        'insert',
                        [...slot.parentPath, slot.index],
                        payload.templateId,
                        {
                          if (slot.afterNid != null) 'after_nid': slot.afterNid,
                        },
                      ),
                      child: node,
                    );
                  }
                  // Problems anywhere below report to this renderer, on every
                  // path out of this builder.
                  node = RenderProblemScope(report: _reportProblem, child: node);
                  // SCREEN TRANSITION: cross-fade when the active screen changes,
                  // so navigation reads as a real app, not a teleport. Instant in
                  // Edit Mode (stable canvas) and under OS reduce-motion. Keyed on
                  // the screen name so it only fires on a screen change — an
                  // ordinary ephemeral/data rebuild updates in place.
                  if (widget.editing ||
                      MediaQuery.of(context).disableAnimations) {
                    return node;
                  }
                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeIn,
                    transitionBuilder: (c, anim) =>
                        FadeTransition(opacity: anim, child: c),
                    child: KeyedSubtree(key: ValueKey(screenName), child: node),
                  );
                  },
                ),
                ),
              ),
            ),
          ),
        ),
      ),
      ),
      ),
      ),
      ),
      );
  }

  // Pick the UI tree to render. Multi-screen apps use a `screens` map keyed by
  // name; the active screen is $local.__screen__ (seeded from initial_screen).
  // Falls back to initial_screen, then the first screen.
  // state key -> collection name, from every collection_query in the AST, so an
  // editable list can tell a collection-backed source from a baked $state array.
  Map<String, String> _collectionKeys() {
    final actions = _surface?['actions'];
    if (actions is! Map) return const {};
    final out = <String, String>{};
    actions.forEach((_, a) {
      if (a is Map && a['type'] == 'collection_query') {
        final target = a['target']?.toString();
        final coll = a['collection']?.toString();
        if (target != null &&
            coll != null &&
            target.isNotEmpty &&
            coll.isNotEmpty) {
          out[target] = coll;
        }
      }
    });
    return out;
  }

  // Each derived key -> the source $state array its rows come from (for
  // filter/sort/slice derivations, whose rows ARE the source rows), or null for
  // aggregations/transforms (synthetic rows, read-only). See [DerivedScope].
  // A filter/sort source that is ITSELF derived (a chained derivation) maps to
  // null too — we only edit through to a real durable array.
  static const _passthroughDerivations = {
    'array_filter',
    'array_sort',
    'array_date_filter',
    'array_top_n',
    'array_paginate',
    // row_compute ADDS fields to each row and drops none, so a row here is
    // still the source row (plus computed columns) and edit-through resolves
    // by id exactly as it does for a filter. Leaving it out would silently make
    // every list bound to an enriched source read-only in Edit Mode — which is
    // the trap that pushes authors back to binding the raw array and losing the
    // computed fields.
    'row_compute',
  };

  /// CRUD-PLAN §4D: the state keys a host-gated page action already ADDS
  /// rows to. A list block over one of these keeps the page's own host
  /// controls, and the platform's host editor stays out of the way rather
  /// than offering a second, different way to do the same thing.
  ///
  /// Only an action that can add a row counts (MANUAL-LIFECYCLE-AUDIT F37):
  /// the inserted slot board's host "Free up" is an array_update, and
  /// counting it hid Edit list, so outside Make it yours the host could free
  /// a booking but never add or change a time.
  static const _rowAdders = {
    'array_push',
    'array_add',
    'array_upsert',
    'collection_insert',
    'collection_upsert',
  };

  Set<String> _hostAuthoredKeys() {
    final actions = _surface?['actions'];
    if (actions is! Map) return const {};
    final out = <String>{};
    void walk(dynamic a, bool gated) {
      if (a is Map) {
        final g = gated || a['host_only'] == true || a['owner_only'] == true;
        final t = a['target'] ?? a['collection'];
        final type = '${a['type'] ?? ''}';
        if (g && t is String && _rowAdders.contains(type)) {
          out.add(t.replaceFirst(r'$state.', '').split('.').first);
        }
        for (final v in a.values) {
          walk(v, g);
        }
      } else if (a is List) {
        for (final v in a) {
          walk(v, gated);
        }
      }
    }

    for (final a in actions.values) {
      walk(a, false);
    }
    return out;
  }

  Map<String, String?> _derivedSources() {
    final dk = _surface?['derived_keys'];
    if (dk is! Map) return const {};
    final names = dk.keys.map((k) => k.toString()).toSet();
    final out = <String, String?>{};
    dk.forEach((k, spec) {
      String? src;
      if (spec is Map && _passthroughDerivations.contains(spec['from'])) {
        final s = spec['source'];
        if (s is String && s.isNotEmpty) {
          final bare = s.replaceFirst(r'$state.', '');
          if (!names.contains(bare)) src = bare; // real array, not chained
        }
      }
      out[k.toString()] = src;
    });
    return out;
  }

  /// JSON path of the active root within the FULL AST document — the base
  /// every block-level node op path builds on. Mirrors _activeRoot's selection
  /// exactly, including the audiences prefix when the active surface is a fork
  /// (node ops must address the fork's nodes, never the base tree's).
  List<Object> _rootJsonPath(String screenName) {
    final prefix = astSurfacePathPrefix(
      widget.ast,
      widget.state,
      audienceOverride: widget.audience,
    );
    final screens = _surface?['screens'];
    if (screens is Map && screens.isNotEmpty) {
      return [...prefix, 'screens', screenName];
    }
    return [...prefix, 'ui'];
  }

  dynamic _activeRoot() {
    final ast = _surface;
    if (ast == null) return null;

    final screens = ast['screens'];
    if (screens is Map && screens.isNotEmpty) {
      // OVERLAY SHEET: a present:"sheet" screen mounted over its parent renders
      // its own target, independent of the parent's __screen__.
      final override = widget.screenOverride;
      if (override != null && screens[override] is Map) {
        return screens[override];
      }
      // COMPONENT-CONTRACT-PLAN §1: the Memories tab of an event with no
      // Memories page yet draws an empty one, so the first add starts it
      // there (the server makes the screen) instead of landing on Plans.
      if (_emptyMemoriesTab(ast, screens)) return kEmptyMemoriesPage;
      return screens[astActiveScreenName(ast, widget.state)] ?? screens.values.first;
    }

    // No screens — render the single ui tree (still supported).
    return ast['ui'];
  }

  // The active screen's NAME — same selection as _activeRoot, used to key the
  // screen-change cross-fade. 'ui' for single-tree apps (never changes → no
  // spurious transition).
  String _activeScreenName() {
    final ast = _surface;
    if (ast == null) return 'ui';
    final screens = ast['screens'];
    if (screens is Map && screens.isNotEmpty) {
      final override = widget.screenOverride;
      if (override != null && screens[override] is Map) return override;
      if (_emptyMemoriesTab(ast, screens)) return kMemoriesScreen;
      return astActiveScreenName(ast, widget.state) ?? screens.keys.first.toString();
    }
    return 'ui';
  }

  /// Edit mode, on the Memories tab, and the tree has no Memories page yet
  /// (an inner screen the host opened still wins).
  bool _emptyMemoriesTab(Map<String, dynamic> ast, Map screens) =>
      widget.editing &&
      astPageOf(widget.state) == 'after' &&
      screens[kMemoriesScreen] is! Map &&
      !_onInnerScreen(ast, screens, widget.state);
}

// ============================================================================
// PINNED-CHROME SUPPORT — shared screen resolution + the AstChrome overlay.
// StickyBar and Fab must stay fixed to the viewport while the app body scrolls.
// The renderer's output lives INSIDE the host's scroll view, so a pinned widget
// can't fix itself from there. Instead, [AstChrome] renders those nodes in the
// host's existing overlay Stack (the same slot the edit bar / assistant use),
// and the in-flow copies render nothing (see the `chrome` flag on _RenderNode).
// ============================================================================

/// AUDIENCE SURFACE selection (Phase 2 — SPEC_audience_tiers.md).
///
/// A build's base AST IS the internal surface; the optional top-level
/// "audiences" map may carry full forked trees for "private" (the owner's own
/// view) and "external" (link/public visitors). Selection follows the
/// linked-fallback chain:
///
///   private  -> audiences.private  ?? base
///   internal -> base
///   external -> audiences.external ?? base   (linked — the token/slug IS the
///                                             access; sorry pages are join
///                                             DENIALS, never a surface)
///
/// The tier comes from `$context.viewer_tier` unless the editor passes an
/// [audienceOverride] (the owner's surface tabs). Non-owner clients receive a
/// server-resolved tree with no "audiences" key, making this a pass-through —
/// the server, not this function, is the security boundary.
Map<String, dynamic>? astResolveSurface(
  Map<String, dynamic>? ast,
  Map<String, dynamic> state, {
  String? audienceOverride,
}) {
  if (ast == null) return null;
  final audiences = ast['audiences'];
  if (audiences is! Map || audiences.isEmpty) return ast;

  final tier = _astAudienceTier(state, audienceOverride);
  if (tier == 'private' || tier == 'external') {
    final fork = audiences[tier];
    if (fork is Map) {
      return fork.map((k, v) => MapEntry(k.toString(), v));
    }
  }
  final base = Map<String, dynamic>.from(ast);
  base.remove('audiences');
  return base;
}

/// The JSON-path prefix (within the FULL document) of the surface
/// [astResolveSurface] selects: `['audiences', <tier>]` when the active
/// surface is a fork, `[]` when it is the base tree. Node-op paths build on
/// this so quick ops address the fork being edited, not the base.
List<Object> astSurfacePathPrefix(
  Map<String, dynamic>? ast,
  Map<String, dynamic> state, {
  String? audienceOverride,
}) {
  if (ast == null) return const [];
  final audiences = ast['audiences'];
  if (audiences is! Map || audiences.isEmpty) return const [];
  final tier = _astAudienceTier(state, audienceOverride);
  if ((tier == 'private' || tier == 'external') && audiences[tier] is Map) {
    return ['audiences', tier];
  }
  return const [];
}

/// The append slot at the END of the active screen's root flow, as a full
/// node-op path: `<surface prefix> + (ui | screens/<name>) + children/<count>`.
///
/// Exists so the host can offer "add this at the end" without re-deriving
/// which surface and which screen are showing — that logic lives here, in one
/// place, and a second copy in the host would be a bug waiting for the first
/// app with audience forks and multiple screens. Null when there is no
/// addressable root (no AST, or a screen map that doesn't contain the active
/// root — neither of which should happen, and both of which should decline
/// rather than guess a path).
List<Object>? astRootInsertPath(
  Map<String, dynamic>? ast,
  Map<String, dynamic> state, {
  String? audience,
}) {
  final surface = astResolveSurface(ast, state, audienceOverride: audience);
  if (surface == null) return null;
  final prefix = astSurfacePathPrefix(ast, state, audienceOverride: audience);
  final screens = surface['screens'];
  // COMPONENT-CONTRACT-PLAN §1: the first add on the Memories tab of an event
  // with no Memories page yet – the server starts the screen.
  if (screens is Map &&
      screens.isNotEmpty &&
      astPageOf(state) == 'after' &&
      screens[kMemoriesScreen] is! Map &&
      !_onInnerScreen(surface, screens, state)) {
    return [...prefix, 'screens', kMemoriesScreen, 'children', 0];
  }
  final root = astActiveRoot(ast, state, audience: audience);
  if (root is! Map) return null;


  List<Object> base;
  if (screens is Map && screens.isNotEmpty) {
    // Identity, not another round of selection: astActiveRoot returned one of
    // these maps, so asking which one it was cannot disagree with itself.
    String? name;
    screens.forEach((k, v) {
      if (name == null && identical(v, root)) name = k.toString();
    });
    if (name == null) return null;
    base = [...prefix, 'screens', name!];
  } else {
    base = [...prefix, 'ui'];
  }

  // Map children only — the same count convention the renderer's own
  // jsonPath propagation uses, so the index means the same thing on both
  // sides of the channel.
  final kids = (root['children'] as List?)?.whereType<Map>().length ?? 0;
  return [...base, 'children', kids];
}

/// COVER-PLAN §4 – the page's OPENING BANNER as a node-op target: its full
/// path and the node, when the page being edited opens on a Band that can
/// wear the cover (one with no picture of its own – the same test as the
/// renderer's masthead, which in edit mode is the tree's first block). Null
/// when the page opens on anything else. Look → Artwork writes the banner's
/// cover settings through it.
({List<Object> path, Map node})? astOpeningBanner(
  Map<String, dynamic>? ast,
  Map<String, dynamic> state, {
  String? audience,
}) {
  final end = astRootInsertPath(ast, state, audience: audience);
  final root = astActiveRoot(ast, state, audience: audience);
  if (end == null || root is! Map) return null;
  final kids = (root['children'] as List?)?.whereType<Map>().toList() ?? const <Map>[];
  // The insert path must be this root's own (not a Memories page still to be
  // started), or the index would address a different screen.
  if (kids.isEmpty || end.last != kids.length) return null;
  final first = kids.first;
  if (first['type'] != 'Band') return null;
  if (StateResolver.resolveString(first['background_image'], state).isNotEmpty) return null;
  return (path: [...end.sublist(0, end.length - 1), 0], node: first);
}

String _astAudienceTier(Map<String, dynamic> state, String? override) {
  if (override != null && override.isNotEmpty) return override;
  final ctx = state[r'$context'];
  final tier = (ctx is Map) ? ctx['viewer_tier']?.toString() : null;
  return (tier == null || tier.isEmpty) ? 'internal' : tier;
}

/// Resolve the active screen root for [ast] given [state] — audience surface
/// first (Phase 2), then per-client $local.__screen__, then initial_screen. A standalone twin of
/// `_AstRendererState._activeRoot`, so the chrome layer and the body always
/// agree on which screen is showing.
dynamic astActiveRoot(
  Map<String, dynamic>? rawAst,
  Map<String, dynamic> state, {
  String? audience,
}) {
  final ast = astResolveSurface(rawAst, state, audienceOverride: audience);
  if (ast == null) return null;
  final screens = ast['screens'];
  if (screens is Map && screens.isNotEmpty) {
    return screens[astActiveScreenName(ast, state)] ?? screens.values.first;
  }
  return ast['ui'];
}

// ============================================================================
// COMPONENT-CONTRACT-PLAN §1 — AN EVENT HAS TWO PAGES, EACH ITS OWN SCREEN.
//
// Plans is the screen `initial_screen` names; Memories is the screen named
// "after", which replaces Plans once the event is over (`$context.event.page`,
// the server's answer – or, in edit mode, the tab the host is on). Any other
// screen is an inner screen a button opens. A navigate to either page screen
// means "the page", whichever is showing, so a Back button on an inner
// screen returns a guest to Memories after the event and to Plans before it.
// ============================================================================

/// The screen that IS the Memories page.
const String kMemoriesScreen = 'after';

/// A SERIES' MEMORIES PAGE KEEPS ITS WAY BACK TO PAST ROUNDS (MANUAL-
/// LIFECYCLE-AUDIT F60). The door is NextUp's round line, and NextUp is a
/// Plans block: a club that ended landed on Memories with its saved weeks
/// out of reach – the run club once, the volunteer shift board again
/// (Journey 69). So the platform adds it: on the Memories page, outside edit
/// mode, when the series has a past and the page has no door of its own, a
/// "Past weeks" link at the foot. Only the render copy changes.
Map withPastRoundsDoor(Map root, String screenName, Map<String, dynamic> state, {bool editing = false}) {
  if (editing || screenName != kMemoriesScreen) return root;
  if (!StateResolver.resolveBool(r'$context.event.has_past_rounds', state)) return root;
  final children = root['children'];
  if (children is! List) return root;
  bool hasDoor(dynamic n) {
    if (n is Map) {
      if (n['action_id'] == '__epoch_history__') return true;
      return n.values.any(hasDoor);
    }
    if (n is List) return n.any(hasDoor);
    return false;
  }
  if (hasDoor(children)) return root;
  final noun = StateResolver.resolveString(r'$context.event.round_label', state).trim().toLowerCase();
  return {
    ...root,
    'children': [
      ...children,
      {
        'type': 'Button',
        'label': 'Past ${noun.isEmpty ? 'round' : noun}s',
        'icon': 'calendar',
        'variant': 'ghost',
        'size': 'sm',
        'action_id': '__epoch_history__',
      },
    ],
  };
}

/// Drawn for the Memories tab of an event that has no Memories page yet.
const Map<String, dynamic> kEmptyMemoriesPage = {'type': 'Page', 'children': <dynamic>[]};

/// The page being shown: 'after' once the event is over (and the host has
/// Memories on), else 'before'. Read from `$context.event.page`.
String astPageOf(Map<String, dynamic> state) {
  final ctx = state[r'$context'];
  final ev = ctx is Map ? ctx['event'] : null;
  return ev is Map && '${ev['page'] ?? ''}' == 'after' ? 'after' : 'before';
}

/// The screen that draws the page being shown: Memories when it is the page
/// and the tree has one, else Plans (the initial screen, never "after").
String? astPageScreenName(Map<String, dynamic> surface, Map<String, dynamic> state) {
  final screens = surface['screens'];
  if (screens is! Map || screens.isEmpty) return null;
  if (astPageOf(state) == 'after' && screens[kMemoriesScreen] is Map) return kMemoriesScreen;
  final initial = surface['initial_screen']?.toString();
  if (initial != null && screens[initial] is Map) return initial;
  for (final k in screens.keys) {
    if ('$k' != kMemoriesScreen) return '$k';
  }
  return '${screens.keys.first}';
}

/// Is the viewer on an INNER screen – one a button opened, not a page?
bool _onInnerScreen(Map<String, dynamic> surface, Map screens, Map<String, dynamic> state) {
  final local = state[r'$local'];
  final current = (local is Map) ? local['__screen__']?.toString() : null;
  return current != null &&
      screens[current] is Map &&
      current != kMemoriesScreen &&
      current != surface['initial_screen']?.toString();
}

/// The screen showing: an inner screen a button opened, else the page's own.
String? astActiveScreenName(Map<String, dynamic> surface, Map<String, dynamic> state) {
  final screens = surface['screens'];
  if (screens is! Map || screens.isEmpty) return null;
  if (_onInnerScreen(surface, screens, state)) {
    return '${(state[r'$local'] as Map)['__screen__']}';
  }
  return astPageScreenName(surface, state);
}

/// Direct-child nodes of the active screen whose type is in [types] (pinned
/// chrome). Shallow by contract: StickyBar/Fab are declared at the top level of
/// a screen's Page, so we never dig into nested subtrees.
List<Map<String, dynamic>> astPinnedNodes(
  Map<String, dynamic>? ast,
  Map<String, dynamic> state,
  Set<String> types, {
  String? audience,
}) {
  final root = astActiveRoot(ast, state, audience: audience);
  if (root is! Map) return const [];
  final kids = root['children'];
  if (kids is! List) return const [];
  final out = <Map<String, dynamic>>[];
  for (final k in kids) {
    if (k is Map && types.contains(k['type'])) {
      out.add(Map<String, dynamic>.from(k));
    }
  }
  return out;
}

/// True when the active screen declares a StickyBar — hosts use this to reserve
/// bottom room in the scroll so the bar never covers the last of the content.
bool astHasStickyBar(
  Map<String, dynamic>? ast,
  Map<String, dynamic> state, {
  String? audience,
}) =>
    astPinnedNodes(ast, state, const {'StickyBar'}, audience: audience)
        .isNotEmpty;

/// The viewport-fixed chrome layer. Hosts drop it into their overlay Stack as
/// `Positioned(left: 0, right: 0, bottom: 0, child: AstChrome(...))`. Renders
/// nothing (and lets taps fall through) when the screen has no pinned chrome.
class AstChrome extends StatefulWidget {
  final Map<String, dynamic>? ast;
  final Map<String, dynamic> state;
  final DesignTokens tokens;
  final void Function(String actionId, dynamic payload)? onAction;

  /// Editor audience-surface override — see [AstRenderer.audience].
  final String? audience;

  /// The screen's shared ephemeral store — see [AstRenderer.ephemeral].
  ///
  /// THIS LAYER IS WHY THAT PARAMETER EXISTS. The pinned nodes rendered here
  /// were lifted OUT of the page tree, but they are still part of the same
  /// screen and must see the same ephemeral tier: a `Fab` with
  /// `"opens_modal":"x"` has to reach the `Modal` that stayed behind in the
  /// body. Hosts pass the SAME store to both halves. Null falls back to a
  /// private one, which is correct only for a screen with no body renderer.
  final EphemeralStore? ephemeral;

  /// See [AstRenderer.onRenderProblem]: the pinned bar and buttons are drawn
  /// by this layer, not the body's renderer, so they report here.
  final void Function(RenderProblem problem)? onRenderProblem;

  const AstChrome({
    super.key,
    required this.ast,
    required this.state,
    required this.tokens,
    this.onAction,
    this.audience,
    this.ephemeral,
    this.onRenderProblem,
  });

  @override
  State<AstChrome> createState() => _AstChromeState();
}

class _AstChromeState extends State<AstChrome> {
  /// Private fallback; disposed here because it is owned here. An injected
  /// store belongs to the host and is shared with the body renderer.
  final EphemeralStore _ownedEphemeral = EphemeralStore();

  final AnchorRegistry _fallbackAnchors = AnchorRegistry();

  /// The store this layer reads and writes. See [AstChrome.ephemeral].
  EphemeralStore get _ephemeral => widget.ephemeral ?? _ownedEphemeral;

  // Once per problem, as the body renderer does.
  final Set<String> _reportedProblems = {};

  void _reportProblem(RenderProblem problem) {
    final hook = widget.onRenderProblem;
    if (hook == null) return;
    if (!_reportedProblems.add('${problem.kind}|${problem.component}|${problem.path}')) return;
    hook(problem);
  }

  @override
  void dispose() {
    _ownedEphemeral.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pinned = astPinnedNodes(
      widget.ast,
      widget.state,
      const {'StickyBar', 'Fab'},
      audience: widget.audience,
    );
    if (pinned.isEmpty) return const SizedBox.shrink();

    Widget renderPinned(Map<String, dynamic> node, String id) => _RenderNode(
      node: node,
      state: widget.state,
      onAction: widget.onAction,
      ephemeral: _ephemeral,
      path: 'chrome/$id',
      chrome: true,
    );

    return RenderProblemScope(
      report: _reportProblem,
      child: TokenScope(
      tokens: widget.tokens,
      child: EditScope(
        editing: false,
        child: AnchorScope(
          registry: _fallbackAnchors,
          child: AnimatedBuilder(
            animation: _ephemeral,
            builder: (context, _) {
              // Fabs float above the bar (right-aligned); the bar spans full
              // width at the very bottom. mainAxisSize.min keeps the layer as a
              // thin bottom strip so the empty area above passes taps through.
              final fabs = pinned.where((n) => n['type'] == 'Fab').toList();
              final bars = pinned
                  .where((n) => n['type'] == 'StickyBar')
                  .toList();
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < fabs.length; i++)
                    renderPinned(fabs[i], 'fab$i'),
                  for (var i = 0; i < bars.length; i++)
                    renderPinned(bars[i], 'bar$i'),
                ],
              );
            },
          ),
        ),
      ),
      ),
    );
  }
}

/// Builds the PINNED app-shell nav from a top-level `ast['nav']` declaration, or
/// null when the app declares none. `rail: true` → a fixed left rail (desktop);
/// otherwise a bottom tab bar (mobile). Hosts wrap their scrolling body with
/// this so the shell stays fixed while content scrolls. It reuses the full
/// renderer — icon mapping, theming, role-gating, and $local.__screen__ screen
/// switching — by rendering a synthetic single-NavBar screen wired to the host's
/// onAction (the same __input_update__ path the host already handles).
Widget? buildPinnedNav({
  required Map<String, dynamic>? ast,
  required Map<String, dynamic> state,
  required DesignTokens tokens,
  required void Function(String actionId, dynamic payload)? onAction,
  required bool rail,
  String? audience,
}) {
  // COMPONENT-CONTRACT-PLAN §3 (owner, Sep 24 2026): an event is a page, never
  // an app – no pinned tab bar, whatever a tree declares. Kept plumbed rather
  // than deleted (house rule): every host screen already handles a null here,
  // and the server drops "nav" from anything the builder writes.
  const noTabBar = true;
  if (noTabBar) return null;
  final nav =
      astResolveSurface(ast, state, audienceOverride: audience)?['nav'];
  if (nav is! Map) return null;
  final items = nav['items'];
  if (items is! List || items.isEmpty) return null;
  return AstRenderer(
    ast: {
      'screens': {
        '__nav__': {
          'type': 'NavBar',
          'items': items,
          'layout': rail ? 'rail' : 'bar',
        },
      },
      'initial_screen': '__nav__',
    },
    state: state,
    tokens: tokens,
    onAction: onAction,
  );
}

/// Wraps a host Scaffold's body with the pinned app-shell nav (or returns the
/// body unchanged when the app declares no `nav`): a fixed left rail on wide
/// (desktop); on narrow the floating dock OVERLAYS the body — content scrolls
/// beneath the capsule and the page background shows around it (no reserved
/// strip). Hosts reserve tail room in their scroll content so the last of the
/// app's content clears the dock (same pattern as StickyBar), and lift any
/// bottom-pinned chrome (AstChrome) above it.
/// [bottomInset] lifts the narrow floating dock above host chrome that already
/// owns the bottom of the viewport — in practice the owner's edit bar.
///
/// The nav used to be suppressed outright while editing on narrow, precisely
/// because it and the edit bar both sit at `bottom: 0` and would stack. That
/// traded away the wrong thing: an app's screens are exactly what an owner
/// moves between while editing one. Lifting is the fix; hiding was the
/// workaround.
Widget wrapWithPinnedNav(
  Widget body,
  Widget? nav, {
  required bool rail,
  double bottomInset = 0,
}) {
  if (nav == null) return body;
  return rail
      ? Row(
          children: [
            nav,
            Expanded(child: body),
          ],
        )
      : Stack(
          children: [
            Positioned.fill(child: body),
            // Animated so the dock rides up as the edit bar appears/grows
            // (a suggestion row landing) instead of teleporting.
            AnimatedPositioned(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              left: 0,
              right: 0,
              bottom: bottomInset,
              child: nav,
            ),
          ],
        );
}

/// Vertical footprint of the floating bottom dock (capsule + margins) — the
/// tail clearance hosts should reserve under scrolling content on narrow.
const double kPinnedNavClearance = 86;

/// Ephemeral slot holding the currently selected block in touch Edit Mode
/// (empty when nothing is selected). Public so a HOST can react to selection
/// without reaching into renderer internals — miniapp_screen drops the app's
/// nav dock while a block is selected, so the block toolbar and the edit bar
/// don't have to share a phone's bottom edge with it.
const String kNodeSelectionKey = 'nodeops#selected';

/// The platform runs ONE content column. Every screen of every generated app
/// and the platform screens all align to kChromeInnerWidth —
/// there is no "narrow app" or "wide dashboard" alignment, by policy.
///
/// A generated Page's declared `max_width` is therefore collapsed onto that
/// single column. The fleet bakes everything from 600 to 1280 (720 alone on 33
/// screens); honored verbatim, narrow ones read "smaller than the platform"
/// and wide ones break the shared alignment. Both are wrong — one column is the
/// whole point.
///
/// Collapsing is safe because content self-limits INSIDE the column regardless
/// of its width: input-bearing cards and long-form text/Markdown cap+center to
/// kReadingMeasure (see `_containsInput`), card grids reflow, and wide data
/// (Table/Kanban) scrolls within the column. So a focused form or a reading
/// pane stays comfortable in the shared column instead of hugging a narrow
/// page — the same way the platform screens lay the same content out.
///
/// (Kept as a function taking the declared width so callers stay one-line and
/// the single-column policy lives in exactly one place. A truly focused task
/// should be a Modal/overlay over its parent screen, NOT a narrow nav screen —
/// width is not how the platform expresses focus.)
double astSnapContentWidth(double _declaredWidth) => kChromeInnerWidth;

/// Hoists a Modal's card into the root Overlay so it floats over the whole
/// viewport (with a scrim), instead of rendering inline in the scroll flow where
/// it appears below the content and is easy to miss. The in-flow widget renders
/// nothing; the overlay is inserted/removed as [open] flips, and its content is
/// rebuilt with the latest [child] every frame so form inputs stay reactive.
/// Wraps the overlay in a fresh TokenScope since inherited scopes don't cross the
/// Overlay boundary. Works in any host (uses the app's root Overlay).
// Exposes the enclosing Modal's ephemeral open-key to its descendants, so a
// Form (or any control) inside a Modal can dismiss it on success without the
// author wiring a close_action. Null when not inside a modal, so inline forms
// are unaffected.
class _ModalScope extends InheritedWidget {
  final String? openKey;
  const _ModalScope({required this.openKey, required super.child});

  static String? openKeyOf(BuildContext context) {
    final el = context.getElementForInheritedWidgetOfExactType<_ModalScope>();
    return (el?.widget as _ModalScope?)?.openKey;
  }

  static bool inModal(BuildContext context) =>
      context.getElementForInheritedWidgetOfExactType<_ModalScope>() != null;

  /// THE ONE RULE FOR OPENING A ROUTE FROM INSIDE THE RENDERER.
  ///
  /// A Modal is a hoisted OverlayEntry inserted ABOVE every entry the root
  /// Navigator owns (see _ModalOverlayState._sync). So a route pushed into the
  /// ROOT Navigator lands below the modal's entry and paints behind the card +
  /// scrim — the picker opens, and the user sees nothing but a dimmer modal.
  ///
  /// _ModalOverlayState._content therefore hosts the modal's content in its own
  /// NESTED Navigator. Routes pushed into that one live inside the modal's
  /// entry and paint above the card, which is what we want.
  ///
  /// The catch: Flutter's showDialog / showDatePicker / showDateRangePicker /
  /// showTimePicker / showGeneralDialog all default `useRootNavigator` to TRUE,
  /// which walks straight past the nested Navigator. (showModalBottomSheet and
  /// showMenu/PopupMenuButton default to false and are fine either way — which
  /// is exactly the trap: get this wrong and a sheet works on a phone and
  /// breaks on a desktop, because showAdaptiveSheet picks a different helper
  /// per width.)
  ///
  /// So: EVERY show*/push call in this file passes
  /// `useRootNavigator: _ModalScope.useRootNavigator(context)`. Outside a modal
  /// it returns true and nothing changes; inside one it returns false and the
  /// route lands where it can be seen.
  static bool useRootNavigator(BuildContext context) => !inModal(context);

  @override
  bool updateShouldNotify(_ModalScope oldWidget) => oldWidget.openKey != openKey;
}

// Marks the rows of a List rendered with variant:"grouped" — one shared card
// holding flat rows, instead of the default stack of individually-carded rows.
//
// The two forms answer different questions. Separate row-cards say "each of
// these is a thing you act on" (tasks, orders, people). A grouped list says
// "these belong together and you're reading down them" — favorite spots,
// settings, a compact reference list. Before this there was only the first, so
// any author wanting the second hand-built Flex+Text rows and lost every
// affordance ListRow carries (leading glyph, trailing value, checkable, gates,
// edit-mode row CRUD).
//
// Read by _listRow, which drops its own container when it finds this. Nothing
// in the AST can see it: it's presentation, set by the parent List.
class _GroupedRowScope extends InheritedWidget {
  const _GroupedRowScope({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_GroupedRowScope>() != null;

  @override
  bool updateShouldNotify(_GroupedRowScope oldWidget) => false;
}

// RENDER-PLAN part 4 — "YOU ARE BEING MEASURED FOR INTRINSIC SIZE".
//
// Three places put AST children under IntrinsicWidth: a horizontal-scrolling
// Row/Stack and the two horizontal List strips. A LayoutBuilder below one of
// them asserts, so width-reading widgets (WordFit on Heading / EditInline)
// must know. Those three set this; everything else reads its real width. It
// used to be screen-bound everywhere, which let a heading break mid-word in
// any column narrower than the screen less a guessed gutter.
class _IntrinsicScope extends InheritedWidget {
  const _IntrinsicScope({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_IntrinsicScope>() != null;

  @override
  bool updateShouldNotify(_IntrinsicScope oldWidget) => false;
}

class _ModalOverlay extends StatefulWidget {
  final bool open;
  final Widget child;
  final DesignTokens tokens;
  final VoidCallback? onScrimTap;

  const _ModalOverlay({
    required this.open,
    required this.child,
    required this.tokens,
    this.onScrimTap,
  });

  @override
  State<_ModalOverlay> createState() => _ModalOverlayState();
}

class _ModalOverlayState extends State<_ModalOverlay> {
  OverlayEntry? _entry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void didUpdateWidget(_ModalOverlay old) {
    super.didUpdateWidget(old);
    // Defer to AFTER this frame: open/close the entry and refresh it with the
    // latest card (so the form's buttons re-enable as the user types). Touching
    // the OverlayEntry inline would markNeedsBuild() during the parent's build
    // phase — illegal, since the entry is a sibling in the Overlay, not a
    // descendant currently building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _sync();
      _entry?.markNeedsBuild();
    });
  }

  void _sync() {
    if (!mounted) return;
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    if (widget.open && _entry == null) {
      // The builder uses its OWN context (ctx, inside the Overlay) for inherited
      // lookups — never this State's context, which becomes unsafe to read once
      // the widget is deactivated/disposed.
      _entry = OverlayEntry(builder: (ctx) => _content(ctx));
      overlay.insert(_entry!);
    } else if (!widget.open && _entry != null) {
      _entry!.remove();
      _entry = null;
    }
  }

  Widget _content(BuildContext ctx) {
    if (!widget.open) return const SizedBox.shrink();
    return TokenScope(
      tokens: widget.tokens,
      // The modal's content lives in its OWN Navigator so that dropdowns, date
      // pickers, confirm dialogs and menus opened from inside the modal push
      // routes into an Overlay that sits INSIDE this hoisted entry — i.e. above
      // the card — instead of into the root Navigator's overlay, which is below
      // it. See _ModalScope.useRootNavigator for the full rule.
      //
      // Three things here are load-bearing:
      //  1. HeroControllerScope.none — MaterialApp installs a HeroController,
      //     and a second live Navigator under the same one throws "A
      //     HeroController can not be shared by multiple Navigators" in debug.
      //  2. The Navigator wraps the WHOLE Stack (scrim included), not just the
      //     card. Wrapping only the card would constrain the nested overlay to
      //     the card's box, so dropdown routes would be positioned and clipped
      //     inside it — worse than the bug being fixed.
      //  3. pageBuilder calls _card(routeCtx), which reads `widget.child` at
      //     BUILD time rather than capturing it. onGenerateRoute runs once, so a
      //     captured child would freeze the modal at its first frame and the
      //     form buttons would never re-enable as the user types. The rebuild
      //     path is: didUpdateWidget -> _entry.markNeedsBuild() -> this builder
      //     -> Navigator.didUpdateWidget -> changedExternalState() -> the base
      //     route rebuilds -> _card reads the current child.
      child: HeroControllerScope.none(
        child: Navigator(
          onGenerateRoute: (_) => PageRouteBuilder(
            opaque: false,
            barrierDismissible: false,
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (routeCtx, _, __) => _card(routeCtx),
          ),
        ),
      ),
    );
  }

  Widget _card(BuildContext ctx) {
    final maxH = MediaQuery.of(ctx).size.height * 0.9;
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: widget.onScrimTap,
            child: ColoredBox(color: Colors.black.withValues(alpha: 0.45)),
          ),
        ),
        Center(
          // Material ancestor so TextField/InkWell inside the modal (name,
          // contact, etc.) resolve their LookupBoundary. Transparent because
          // the card paints its own surface.
          child: Material(
            type: MaterialType.transparency,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: widget.child,
            ),
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _entry?.remove();
    _entry = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

bool _isNestedEditTarget(List<Object> path) {
  final start = path.firstOrNull == 'audiences' ? 2 : 0;
  if (path.length <= start) return false;
  return path.length > start + (path[start] == 'ui' ? 1 : 2);
}

const _inspectionKey = 'editor#viewingOutcome';
const _editingRowKey = 'editor#rowLayout';
const _repeatTemplateTypes = {'List', 'Grid', 'Carousel', 'Kanban', 'StatusFlow'};

/// An editor can view a conditional outcome or a detail pane without
/// writing to the event or dispatching any of its actions.
class _EditInspection extends InheritedWidget {
  const _EditInspection({required this.id, required this.labels, required super.child});
  final String id;
  final Map<String, String> labels;
  static _EditInspection? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_EditInspection>();
  @override
  bool updateShouldNotify(_EditInspection old) => old.id != id || !mapEquals(old.labels, labels);
}

Map<String, String> _inspectionLabels(Map node) {
  if (node['type'] == 'SplitView') {
    return {if (node['master'] is Map) 'master': 'List', if (node['detail'] is Map) 'detail': 'Details'};
  }
  if (node['type'] != 'Match') return const {};
  final cases = node['cases'];
  final options = <String, String>{};
  if (cases is Map) {
    for (final entry in cases.entries) {
      final value = entry.value;
      final first = value is List ? value.whereType<Map>().firstOrNull : value;
      final title = first is Map ? (first['title'] ?? first['label']) : null;
      final key = '${entry.key}';
      final words = title is String && title.trim().isNotEmpty && !title.contains(r'$')
          ? title
          : switch (key) {
              'true' => 'Condition met',
              'false' => 'Condition unmet',
              _ => key,
            };
      options['case/$key'] = words;
    }
  }
  if (node.containsKey('default')) options['fallback'] = 'Otherwise';
  return options;
}

class _RenderNode extends StatelessWidget {
  final Map<String, dynamic> node;
  final Map<String, dynamic> state;
  final void Function(String actionId, dynamic payload)? onAction;
  final Future<String?> Function(String accept)? onPickFile;
  final Future<String?> Function(List<int> bytes, String mime, String ext)?
  onUploadAudio;
  final Future<Map<String, String>?> Function()? onUploadVideo;
  final Future<bool> Function(String collection, String url, String mode)?
  onImportCsv;
  final Future<List<Map<String, dynamic>>> Function()? onListMembers;
  final Future<List<Map<String, dynamic>>?> Function(String)? onPlaceSearch;
  final EphemeralStore ephemeral;

  /// Stable identity for this node within the tree, used to key ephemeral
  /// view state (e.g. uncontrolled accordion open/closed). Derived from the
  /// parent path + child index, with the node's own `id` preferred if given.
  final String path;

  /// True only for the pinned-chrome layer (StickyBar / Fab rendered by
  /// [AstChrome] as a viewport-fixed overlay). In the normal in-scroll flow it
  /// is false, so a StickyBar/Fab that appears inside the page body renders
  /// nothing there — it is drawn once, pinned, by the chrome layer instead.
  /// Never propagated to children (see [_child]), so it only gates the top node.
  final bool chrome;

  /// Owner quick node ops (Edit Mode). Threaded from [AstRenderer.onNodeOp];
  /// null everywhere ops aren't offered (row templates, chrome, viewers).
  final void Function(
    String op,
    List<Object> path,
    String type, [
    Map<String, dynamic>? props,
  ])?
  onNodeOp;

  /// This node's JSON path from the AST root — non-null ONLY for the active
  /// root and for BLOCK-level nodes (direct children of Page/Band; see
  /// [_child]'s propagation rule). Its presence is what makes the node op
  /// affordance eligible; anything deeper in the tree has no path and can
  /// never grow delete/reorder chrome.
  final List<Object>? jsonPath;

  /// Sibling count in the parent's children array (for disabling move-up on
  /// the first block / move-down on the last). Only meaningful with [jsonPath].
  final int siblingCount;

  /// LAYOUT-AWARE OPS (Edit Mode): whether this node's siblings flow
  /// HORIZONTALLY at the current viewport (parent is a multi-column Grid or
  /// a row Flex) — flips the move affordance to ←/→ so the arrows match what
  /// the eye will see. Same sibling-swap op underneath.
  final bool horizontalOps;

  /// Whether this node is a direct Grid child — unlocks the style sheet's
  /// WIDTH (span) section, which only means anything inside a Grid.
  final bool inGrid;

  /// Ancestor chain for the selection BREADCRUMB (compact edit mode):
  /// (typeLabel → selection id) for every op-wrapped ancestor, nearest last.
  /// Lets the owner hop the selection up to a container they could never
  /// cleanly tap (its children cover it).
  final List<MapEntry<String, String>> opAncestors;

  /// LONG-PRESS QUICK EDIT (view mode, touch): see [AstRenderer.onQuickEdit].
  final void Function(String? nid)? onQuickEdit;

  const _RenderNode({
    required this.node,
    required this.state,
    required this.onAction,
    this.onPickFile,
    this.onUploadAudio,
    this.onUploadVideo,
    this.onImportCsv,
    this.onListMembers,
    this.onPlaceSearch,
    required this.ephemeral,
    required this.path,
    this.chrome = false,
    this.onNodeOp,
    this.jsonPath,
    this.siblingCount = 0,
    this.horizontalOps = false,
    this.inGrid = false,
    this.opAncestors = const [],
    this.onQuickEdit,
  });

  DesignTokens t(BuildContext c) => TokenScope.of(c);

  /// OWNER COLOR RULE: this node carries its own Edit-Mode accent and no
  /// explicit tone — its primary colorable surface paints with the picked
  /// color (which IS tok.accent under this node's TokenScope). Applied in
  /// every builder whose default surface is neutral-toned, so "pick a color"
  /// is never invisible. An explicit tone always wins.
  bool get _hasOwnAccent =>
      node['tone'] == null && _parseHexColor(node['accent']) != null;

  /// "own_only": true on a Button / ListRow action inside a row template —
  /// render it only for the row's AUTHOR or the app owner. WHICH FIELD names
  /// the author is "own_field", defaulting to the server-stamped "created_by"
  /// a collection row carries; a $state array holds its author under whatever
  /// its value_source named ("member", "logged_by", "user_id"), and
  /// ast_repair's own_only propagation carries the action's own_field onto the
  /// control so this reader and the executor's own_guard read ONE field name.
  /// Reading a different one here would hide the control from exactly the
  /// person the server allows — a worse failure than not gating at all.
  /// UI convenience only; the executor enforces the same rule on the write.
  bool _ownOnlyAllowed(Map spec) {
    if (spec['own_only'] != true) return true;
    final ctx = state[r'$context'];
    // Matches own_guard on the server: the override belongs to whoever is
    // RUNNING the event, which includes the co-hosts. Reading only is_owner
    // here would hide a control from someone the server would have allowed.
    if (ctx is Map && (ctx['is_owner'] == true || ctx['is_host'] == true)) {
      return true;
    }
    final item = state[r'$item'];
    if (item is! Map) return false;
    final declared = '${spec['own_field'] ?? ''}'.trim();
    final field = declared.isEmpty ? 'created_by' : declared;
    final creator = '${item[field] ?? ''}';
    final caller = ctx is Map ? '${ctx['caller_id'] ?? ''}' : '';
    return creator.isNotEmpty && creator == caller;
  }

  /// AUTO-SKELETON: is this data source still LOADING (vs genuinely empty)?
  /// Zero AST wiring — the renderer infers it from signals that already
  /// exist: the executor's `<target>_pending` flags (llm_prompt/ai_extract),
  /// a fetch_data cold-start "stale" placeholder, or a collection-backed key
  /// that is entirely ABSENT from state (its collection_query hasn't landed —
  /// a landed-but-empty query is `[]`, which correctly falls through to the
  /// declared empty state).
  bool _pendingSource(BuildContext context, dynamic src) {
    if (src is! String || !src.startsWith(r'$state.')) return false;
    final root = src.substring(7).split('.').first.split('|').first.trim();
    if (root.isEmpty) return false;
    final st = state[r'$state'];
    if (st is! Map) return false;
    if (st['${root}_pending'] == true) return true;
    final raw = st[root];
    if (raw is Map && raw['stale'] == true) return true;
    if (raw is List && raw.isNotEmpty) {
      final first = raw.first;
      if (first is Map && first['stale'] == true) return true;
    }
    if (!st.containsKey(root) &&
        CollectionScope.of(context).containsKey(root)) {
      return true;
    }
    return false;
  }

  /// Shimmering placeholder rows shown while [_pendingSource] is true —
  /// "the app is getting your data" instead of a blank flash or a premature
  /// "nothing here yet".
  Widget _skeletonRows(DesignTokens tok, {int rows = 3}) {
    Widget bar({double? width, required double height, double radius = 6}) =>
        Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: tok.surfaceInset,
            borderRadius: BorderRadius.circular(radius),
          ),
        );

    return Animate(
      onPlay: (c) => c.repeat(),
      effects: [
        ShimmerEffect(
          duration: const Duration(milliseconds: 1400),
          color: tok.surface.withOpacity(0.7),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < rows; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i < rows - 1 ? 14.0 : 0),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: tok.surfaceInset,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        bar(height: 12),
                        const SizedBox(height: 8),
                        FractionallySizedBox(
                          widthFactor: 0.55,
                          child: bar(height: 10),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _inspectRow(BuildContext context, Map template) {
    final rows = StateResolver.resolveList(node['data_source'] ?? node['items'], state);
    final sample = rows.firstOrNull ?? 'Example row';
    final iterator = node['iterator'] ?? 'item';
    final rowState = {...state, r'$item': sample, r'$card': sample, '\$$iterator': sample};
    final tok = t(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            icon: const Icon(Icons.check_rounded, size: 16),
            style: TextButton.styleFrom(foregroundColor: tok.accentInk),
            label: const Text('Done editing row'),
            onPressed: () => ephemeral.set(_editingRowKey, null),
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
          child: _child(context, template, 0, slotKey: 'row-layout', slotJsonPath: [...jsonPath!, 'template'],
            slotSiblings: 1, stateOverride: rowState, readOnlyPreview: true),
        ),
      ],
    );
  }

  bool isWide(BuildContext c) => MediaQuery.of(c).size.width >= kWideBreakpoint;

  // Node types that render nothing (or nothing useful) in the scroll flow —
  // floating quick-op buttons over an invisible node would just confuse.
  static const _opExcludedTypes = {'StickyBar', 'Fab', 'Modal', 'Spacer'};

  /// CONTAINERS whose children the platform can address — one set, used for
  /// three things that used to disagree with each other: which children get a
  /// jsonPath (and therefore any edit chrome at all), where the dashed "add
  /// block" slot appears, and what a drag may be dropped INTO.
  ///
  /// Keeping them separate produced exactly the incoherence you would
  /// predict: a Card's children could be styled and deleted but not added to,
  /// and a Flex row's children could be neither. This is the client's mirror
  /// of the server's `@host_types`; the server remains the judge, and it is
  /// deliberately the more permissive of the two — an affordance the client
  /// declines to offer is a missing feature, but an affordance it offers that
  /// the server refuses is a broken one.
  static const _hostTypes = {
    'Page',
    'Band',
    'Grid',
    'Section',
    'Container',
    'Card',
    'Flex',
  };

  @override
  Widget build(BuildContext context) {
    // NODE-SCOPED BRAND (Edit Mode restyle): a valid "accent" hex re-brands
    // this node AND its subtree. It must wrap BEFORE the node builds — the
    // node's own chrome (a Button's fill, a Card's border) reads tokens from
    // its build context, so the scope has to sit ABOVE that context, not
    // around the finished widget. Builder supplies the inner context.
    final nodeAccent = _parseHexColor(node['accent']);
    final nodeAccent2 = _parseHexColor(node['accent2']);
    // A BLOCK'S OWN FONT (LLM-CALLS-PLAN E): on every block that shows text
    // but the three that set it on their own words, `font` is the block's
    // headline face – its titles and big numbers, and on a container the
    // headings inside it – scoped exactly as its own colour is, above the
    // context the block builds in.
    final type = '${node['type'] ?? ''}';
    final nodeFont = '${node['font'] ?? ''}'.trim();
    final scopesFont = nodeFont.isNotEmpty && isFontBlock(type) && !kOwnWordsFontBlocks.contains(type);
    if (nodeAccent != null || nodeAccent2 != null || scopesFont) {
      var tok = TokenScope.of(context);
      if (nodeAccent != null || nodeAccent2 != null) {
        tok = tok.withBrand(nodeAccent ?? tok.accent, newAccent2: nodeAccent2);
      }
      if (scopesFont) {
        final family = tok.resolveNodeFont(nodeFont, display: true);
        if (family != null) tok = tok.withNodeFont(family);
      }
      return TokenScope(
        tokens: tok,
        child: Builder(builder: _buildScoped),
      );
    }
    return _buildScoped(context);
  }

  /// THE FOUR NODE-LEVEL GATES, in one place.
  ///
  /// Extracted (OCCASION-PLAN §1) because the page's jump bar has to ask the
  /// same question before drawing a chip: a chip that scrolls to a section
  /// this viewer cannot see is worse than no chip. Two copies of a
  /// visibility rule is exactly the drift that leaves one surface showing
  /// what another withholds, so there is one predicate and both callers use
  /// it.
  ///
  /// NOTE what this is NOT: presentation, over data the viewer already holds.
  /// The real withholding happens server-side — `Audiences.resolve` strips
  /// the tree per tier, `GuestPrivacy` redacts fields — and a gate here never
  /// stands in for either.
  static bool nodeVisible(
    BuildContext context,
    Map node,
    Map<String, dynamic> state,
  ) {
    // OWNER VISIBILITY OVERRIDE ("hidden": true — set from Edit Mode, stripped
    // from every model round-trip like the style props): hidden nodes vanish
    // for viewers; in Edit Mode they render ghosted (see below) so the owner
    // can find and un-hide them.
    if (node['hidden'] == true && !EditScope.of(context)) return false;
    // Declarative visibility: `show` hides a node when its binding is falsey.
    // This reads $state/$local only — never ephemeral.
    // Conditional visibility. "show"/"visible_when" render only when truthy;
    // "hidden_when" is the inverse (render UNLESS truthy) — needed because a
    // plain binding can't be negated. Drives wizards, progressive disclosure,
    // status-gated sections.
    // resolveGate (not resolveBool): gates speak the closed comparison
    // vocabulary, and orElse is the PERMISSIVE direction -- an unparseable gate
    // degrades to "no gate" and the node RENDERS. It must never silently hide
    // content, which is what the old truthy-string path did in reverse.
    final show = node['show'] ?? node['visible_when'];
    if (show != null && !StateResolver.resolveGate(show, state, orElse: true)) {
      return false;
    }
    final hide = node['hidden_when'];
    if (hide != null && StateResolver.resolveGate(hide, state, orElse: false)) {
      return false;
    }
    // Role gate (declarative, NOT an expression — fits the truthy-only rule):
    // "visible_roles":["coach"] shows the node only to viewers who hold one of
    // those roles. Matches against the viewer's EFFECTIVE role set ($context.roles
    // = their role + everything it inherits), falling back to the single
    // $context.role for older state. The hosts are superusers and always see
    // it (as the nav's "roles" gate lets them in). A view gate only;
    // host_only / owner_only on the action secures it.
    final roleGate = node['visible_roles'];
    if (roleGate is List && roleGate.isNotEmpty) {
      final isOwner = _hostViewer(state);
      final mine = <String>{};
      final ctx = state[r'$context'];
      if (ctx is Map) {
        final rs = ctx['roles'];
        if (rs is List) mine.addAll(rs.map((e) => '$e'));
        final r0 = ctx['role'];
        if (r0 != null && '$r0'.isNotEmpty) mine.add('$r0');
      }
      final allowed = roleGate.map((e) => '$e').toSet();
      if (!isOwner && !mine.any(allowed.contains)) return false;
    }
    return true;
  }

  Widget _buildScoped(BuildContext context) {
    if (!nodeVisible(context, node, state)) return const SizedBox.shrink();

    // PROFILE PRIMITIVES (Phase 3) — the owner-fill contract: a node whose
    // own props bind $profile.owner.<field> renders normally when ANY
    // referenced handle is filled; when ALL are empty it degrades to a
    // NEEDING-ACTION chip for the owner ("Add your Instagram", deep-linking
    // to profile settings) and renders NOTHING for everyone else. SocialRow
    // owns its own richer per-field states and is exempt.
    final ownerFillFallback = _ownerFillGate(context);
    if (ownerFillFallback != null) return ownerFillFallback;

    // ERROR BOUNDARY — the declarative tree's crash-isolation guarantee: a
    // component throwing on unexpected data (malformed date, string where a
    // map was expected, a bad cast in a builder) costs ONE section, never the
    // whole app. Catches synchronous throws in the builder methods, which is
    // where all the node-parsing happens; the placeholder is deliberately
    // quiet — a broken section should read as a hiccup, not a crash.
    Widget built;
    try {
      final template = node['template'];
      final editRow = template is Map && _repeatTemplateTypes.contains(node['type']) &&
          onNodeOp != null && jsonPath != null && EditScope.of(context);
      final id = '${node['nid'] ?? path}';
      if (editRow && ephemeral.get<String>(_editingRowKey, '') == id) {
        built = _inspectRow(context, template);
      } else {
        built = _buildInner(context);
        if (editRow && StateResolver.resolveList(node['data_source'] ?? node['items'], state).isEmpty) {
          built = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              built,
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => ephemeral.set(_editingRowKey, id),
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Edit row layout'),
                  style: TextButton.styleFrom(foregroundColor: t(context).accentInk),
                ),
              ),
            ],
          );
        }
      }
    } catch (e, st) {
      debugPrint('Render error in ${node['type']} at $path: $e\n$st');
      RenderProblemScope.reportOf(
        context,
        RenderProblem(component: '${node['type']}', kind: 'crash', error: e.runtimeType.toString(), path: path),
      );
      built = _renderFailure(context);
    }

    // Entrance MOTION: a node may declare "animate" ("fade-up" | "fade" |
    // "scale-in" | "slide-in" | "shimmer", or a map with delay/duration). Pure
    // per-client visual polish (the ephemeral tier — never synced). SUPPRESSED in
    // Edit Mode (the owner needs a stable canvas whose tap targets don't move)
    // and when the OS asks to reduce motion (accessibility). Keyed to the node
    // path so it plays ONCE on first mount and never replays on a data rebuild.
    final animate = node['animate'];
    if (animate != null &&
        !EditScope.of(context) &&
        !MediaQuery.of(context).disableAnimations) {
      built = _applyAnimate(built, animate);
    }

    // SCROLL-REVEAL for Bands — sections fade up as they enter the viewport.
    // Renderer-owned polish (zero AST involvement): skipped when the author
    // declared explicit motion, on chrome copies, in Edit Mode (stable
    // canvas), and under OS reduce-motion.
    if (node['type'] == 'Band' &&
        animate == null &&
        !chrome &&
        !EditScope.of(context) &&
        !MediaQuery.of(context).disableAnimations) {
      built = _ScrollReveal(child: built);
    }

    // Owner-hidden ghost (Edit Mode only — viewers already returned above).
    if (node['hidden'] == true) {
      built = Opacity(opacity: 0.35, child: built);
    }

    // QUICK NODE OPS (Edit Mode): block-level nodes — the only ones holding a
    // jsonPath — get a small delete / move-up / move-down overlay. Never in
    // preview (EditScope off), never on chrome copies, never on nodes that
    // render nothing in-flow.
    // A block may live in an indexed list or a single named slot.
    // The page root remains outside the block toolbar.
    if (jsonPath != null &&
        jsonPath!.isNotEmpty &&
        _isNestedEditTarget(jsonPath!) &&
        onNodeOp != null &&
        !chrome &&
        EditScope.of(context) &&
        !_opExcludedTypes.contains(node['type'])) {
      final idx = jsonPath!.last is int ? jsonPath!.last as int : 0;
      final platform = Theme.of(context).platform;
      final phone = MediaQuery.sizeOf(context).shortestSide < 600 &&
          (platform == TargetPlatform.android || platform == TargetPlatform.iOS);
      built = _BlockEditControls(
        typeLabel: '${node['type'] ?? ''}',
        canMoveUp: idx > 0,
        canMoveDown: idx < siblingCount - 1,
        path: path,
        ephemeral: ephemeral,
        // Touch viewports get tap-to-select instead of hover pills.
        compact: phone || !isWide(context),
        node: node,
        horizontal: horizontalOps,
        inGrid: inGrid,
        ancestors: opAncestors,
        // DRAG addressing. Same path the ops carry — a block is draggable
        // exactly when it is addressable, so there is one rule to reason
        // about rather than two.
        jsonPath: jsonPath,
        hostsChildren: _hostTypes.contains(node['type']),
        // Shows a people list → the sheet offers "Who sees names".
        namesBlock: _namesBlock(node, state),
        // UX-AUDIT-9 M1: how many stored rows this block is the view of, so
        // delete can say the number before it takes them off the page.
        // Counted here because this is where the resolved state is.
        records: _recordsBehind(node, state),
        // A List's or Table's row fields, for Order and Group by.
        rowKeys: _rowKeysOf(node, state),
        // How many days the event runs (`$context.event.days`): the RSVP's
        // "Which days" choice is offered only when there is more than one.
        eventDays: switch ((state[r'$context'] as Map?)?['event']) {
          final Map e => int.tryParse('${e['days'] ?? ''}') ?? 1,
          _ => 1,
        },
        // Every op carries the node's platform nid so the server can refuse
        // a stale-tree race exactly instead of by type fingerprint alone.
        // 'anchor' is a human snippet of this block ("Weekly Scores") — the
        // add palette's Mimi tier uses it to phrase an anchored evolve
        // prompt (models never see nids; visible content is the anchor).
        onOp: (op) {
          onNodeOp!(op, jsonPath!, '${node['type']}', {
            'nid': '${node['nid'] ?? ''}',
            'anchor': _anchorTextFor(node),
          });
        },
        onStyle: (props) => onNodeOp!(
          'set_style',
          jsonPath!,
          '${node['type']}',
          {...props, 'nid': '${node['nid'] ?? ''}'},
        ),
        onToPage: (page, copy) => onNodeOp!(
          'to_page',
          jsonPath!,
          '${node['type']}',
          {'nid': '${node['nid'] ?? ''}', 'page': page, 'copy': copy},
        ),
        child: built,
      );
    }

    // LONG-PRESS QUICK EDIT (owner, VIEW mode, touch viewports): hold any
    // block to jump straight into Edit Mode with that block selected. The
    // selection is written BEFORE the host flips editing on — the ephemeral
    // store survives the flip, so the block's toolbar is already open when
    // the edit chrome mounts. Same block-level gate as the ops wrap (jsonPath
    // present + index-addressed), and never on chrome copies. Long-press
    // wins the gesture arena over taps and scroll-holds, so this works even
    // on top of Buttons and inputs.
    if (onQuickEdit != null &&
        !EditScope.of(context) &&
        jsonPath != null &&
        jsonPath!.isNotEmpty &&
        _isNestedEditTarget(jsonPath!) &&
        !chrome &&
        !_opExcludedTypes.contains(node['type']) &&
        !isWide(context)) {
      built = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: () {
          ephemeral.set(
            'nodeops#selected',
            '${node['nid'] ?? path}',
          );
          final nid = node['nid'];
          onQuickEdit!(nid is String && nid.isNotEmpty ? nid : null);
        },
        child: built,
      );
    }

    // JUST ADDED: the block an accepted addition put on the page glows once
    // and registers the reserved anchor the landing notice scrolls to.
    final spot = AnchorScope.maybeOf(context);
    final nid = node['nid'];
    if (spot != null && nid is String && nid.isNotEmpty && nid == spot.spotlightNid) {
      built = _AnchorMarker(
        anchor: kAddedAnchor,
        registry: spot,
        child: _JustAddedGlow(pulse: spot.spotlightPulse, child: built),
      );
    }

    if (spot != null && nid is String && nid.isNotEmpty && nid == spot.revealNid) {
      built = _AnchorMarker(anchor: kRevealAnchor, registry: spot, child: built);
    }

    // Scroll anchor: a node may declare "anchor":"<name>" so a `scroll_to`
    // action can bring it into view. Wrap it in a marker that registers its
    // mounted context under that name (via the AnchorScope).
    final anchor = node['anchor'];
    if (anchor is String && anchor.isNotEmpty) {
      final registry = AnchorScope.maybeOf(context);
      if (registry != null) {
        return _AnchorMarker(anchor: anchor, registry: registry, child: built);
      }
    }
    return built;
  }

  // The group's vote registers the reserved "See votes" anchor, the way the
  // event's Rsvp registers "See who" (see _rsvp). A page with no AnchorScope
  // (a preview, a thumbnail) draws it unwrapped.
  Widget _groupPickAnchored(BuildContext context, Widget built) {
    final registry = AnchorScope.maybeOf(context);
    return registry == null
        ? built
        : _AnchorMarker(anchor: kGroupPickAnchor, registry: registry, child: built);
  }

  // The place vote's own "See votes" anchor (Sep 25 2026) – a page may carry
  // the day vote too, and each desk row lands on its own vote.
  Widget _placeVoteAnchored(BuildContext context, Widget built) {
    final registry = AnchorScope.maybeOf(context);
    return registry == null
        ? built
        : _AnchorMarker(anchor: kPlaceVoteAnchor, registry: registry, child: built);
  }

  // Map the declarative "animate" spec to a flutter_animate entrance. Closed set
  // of named effects (an unknown name → no motion, never a crash). Keyed to the
  // node path so Flutter reuses the Animate controller across rebuilds — the
  // effect plays ONCE on first mount and a data change never replays it.
  Widget _applyAnimate(Widget child, dynamic spec) {
    String name;
    var delayMs = 0;
    var durMs = 350;
    if (spec is String) {
      name = spec;
    } else if (spec is Map) {
      name = (spec['effect'] ?? 'fade').toString();
      delayMs = _optInt(spec['delay']) ?? 0;
      durMs = _optInt(spec['duration']) ?? 350;
    } else {
      return child;
    }
    final delay = Duration(milliseconds: delayMs);
    final dur = Duration(milliseconds: durMs);
    const curve = Curves.easeOutCubic;
    final key = ValueKey('$path#anim');

    // Shimmer is a looping LOADING effect, not an entrance.
    if (name == 'shimmer') {
      return Animate(
        key: key,
        onPlay: (c) => c.repeat(),
        effects: [ShimmerEffect(duration: const Duration(milliseconds: 1200))],
        child: child,
      );
    }

    final List<Effect> effects;
    switch (name) {
      case 'fade-up':
        effects = [
          FadeEffect(delay: delay, duration: dur, curve: curve),
          SlideEffect(
            begin: const Offset(0, 0.12),
            end: Offset.zero,
            delay: delay,
            duration: dur,
            curve: curve,
          ),
        ];
        break;
      case 'scale-in':
        effects = [
          FadeEffect(delay: delay, duration: dur, curve: curve),
          ScaleEffect(
            begin: const Offset(0.92, 0.92),
            end: const Offset(1, 1),
            delay: delay,
            duration: dur,
            curve: curve,
          ),
        ];
        break;
      case 'slide-in':
        effects = [
          FadeEffect(delay: delay, duration: dur, curve: curve),
          SlideEffect(
            begin: const Offset(-0.12, 0),
            end: Offset.zero,
            delay: delay,
            duration: dur,
            curve: curve,
          ),
        ];
        break;
      case 'fade':
        effects = [FadeEffect(delay: delay, duration: dur, curve: curve)];
        break;
      default:
        return child; // unknown effect → no motion, never broken
    }
    return Animate(key: key, effects: effects, child: child);
  }

  Widget _buildInner(BuildContext context) {
    final type = node['type'] as String?;
    switch (type) {
      // Shell & layout
      case 'Page':
        return _page(context);
      case 'Band':
        return _band(context);
      case 'Container':
        return _container(context);
      case 'Section':
        return _section(context);
      case 'Grid':
        return _grid(context);
      case 'Flex':
        return _flex(context);
      case 'Card':
        return _card(context);
      case 'Divider':
        return _divider(context);
      case 'Spacer':
        return _spacer(context);
      case 'Modal':
        return _modal(context);

      // Typography
      case 'Heading':
        return _heading(context);
      case 'Text':
        return _text(context);
      case 'Markdown':
        return _markdown(context);
      case 'Overline':
        return _overline(context);
      case 'EditInline':
        return _editInline(context);

      // Media
      case 'Image':
        return _image(context);
      case 'Icon':
        return _icon(context);
      case 'Avatar':
        return _avatar(context);

      // Indicators
      case 'Badge':
        return _badge(context);
      case 'Alert':
        return _alert(context);
      case 'ProgressBar':
        return _progressBar(context);
      case 'Spinner':
        return _spinner(context);
      case 'StatCard':
        return _statCard(context);
      case 'StatRow':
        return _statRow(context);
      case 'StatCluster':
        return _statCluster(context);

      // Interactive
      case 'Button':
        return _withNamesActionLine(context, _button(context));
      case 'Link':
        return _link(context);
      case 'PayButton':
        return _payButton(context);
      case 'Accordion':
        return _accordion(context);

      // Inputs
      case 'TextInput':
        return _textInput(context);
      case 'SearchInput':
        return _textInput(context, isSearch: true);
      case 'NumberInput':
        return _textInput(context, isNumber: true);
      case 'TextArea':
        return _textInput(context, isArea: true);
      case 'Select':
        return _select(context);
      case 'Toggle':
        return _toggle(context);
      case 'RadioGroup':
        return _radioGroup(context);
      case 'MultiSelect':
        return _multiSelect(context);
      case 'CustomFields':
        return _customFields(context);
      case 'Stepper':
        return _stepper(context);
      case 'Counter':
        return _counter(context);
      case 'Matrix':
        return _matrix(context);
      case 'Checkbox':
        return _checkbox(context);
      case 'Slider':
        return _slider(context);
      case 'DatePicker':
        return _datePicker(context);
      case 'Rating':
        return _rating(context);
      case 'FileInput':
        return _fileInput(context);
      case 'BarcodeScanner':
        return _barcodeScanner(context);
      case 'SignaturePad':
        return _signaturePad(context);
      case 'MemberPicker':
        return _memberPicker(context);
      case 'PlaceInput':
        return _placeInput(context);
      case 'ImageViewer':
        return _imageViewer(context);
      case 'PdfViewer':
        return _pdfViewer(context);
      case 'SegmentedControl':
        return _segmentedControl(context);

      // Data display
      case 'Countdown':
        return _countdown(context);
      case 'Gauge':
        return _gauge(context);
      case 'Map':
        return _map(context);
      case 'MapPicker':
        return _mapPicker(context);
      case 'Kanban':
        return _kanban(context);
      case 'Calendar':
        return _calendar(context);
      case 'List':
        return _withNamesLine(context, _list(context));
      case 'ListRow':
        return _listRow(context);
      case 'MediaRow':
        return _mediaRow(context);
      case 'VoiceRecorder':
        return _voiceRecorder(context);
      case 'MediaCard':
        return _mediaCard(context);
      case 'AudioPlayer':
      case 'VoiceNote':
        return _audioPlayer(context);
      case 'Table':
        return _withNamesLine(context, _table(context));
      case 'KeyValue':
        return _keyValue(context);
      case 'DetailView':
        return _detailView(context);
      case 'Match':
        return _match(context);
      case 'EmptyState':
        return _emptyState(context);
      case 'Chart':
        return _chart(context);
      case 'Quiz':
        return _quiz(context);
      case 'Scoreboard':
        return _scoreboard(context);
      case 'ChatThread':
        return _chatThread(context);
      case 'ReactionBar':
        return _reactionBar(context);
      case 'CommentThread':
        return _commentThread(context);
      case 'Leaderboard':
        return _withNamesLine(context, _leaderboard(context));
      case 'Poll':
        return _poll(context);
      case 'TickerStrip':
        return _tickerStrip(context);
      case 'Funnel':
        return _funnel(context);
      case 'WeatherCard':
        return _weatherCard(context);
      case 'AirQualityCard':
        return _airQualityCard(context);
      case 'StandingsTable':
        return _standingsTable(context);
      case 'MarketCard':
        return _marketCard(context);
      case 'LocalTime':
        return _localTime(context);
      case 'Sparkline':
        return _sparkline(context);
      case 'QRCode':
        return _qrCode(context);
      case 'Carousel':
        return _carousel(context);
      case 'Checklist':
        return _withHostList(context, _checklist(context));
      case 'Cart':
        return _cart(context);
      case 'Settlement':
        return _settlement(context);
      case 'Timer':
        return _timer(context);
      case 'IntervalTimer':
        return _intervalTimer(context);
      case 'HeroCard':
        return _heroCard(context);
      case 'DayStrip':
        return _dayStrip(context);
      case 'ActivityRings':
        return _activityRings(context);
      case 'CounterRing':
        return _counterRing(context);
      case 'AvatarGroup':
        return _avatarGroup(context);
      case 'Tile':
        return _tile(context);
      case 'Agenda':
        return _withHostList(context, _agenda(context));
      case 'PeriodSelector':
        return _periodSelector(context);
      // StickyBar / Fab are pinned chrome: they render ONLY in the fixed overlay
      // layer (see [AstChrome]). Placed in the scrolling body they draw nothing,
      // so the same node can live at the end of a Page without double-rendering.
      case 'StickyBar':
        return chrome ? _stickyBar(context) : const SizedBox.shrink();
      case 'Fab':
        return chrome ? _fab(context) : const SizedBox.shrink();
      case 'Calculator':
        return _calculator(context);
      case 'SpinWheel':
        return _spinWheel(context);
      // Game mechanics — renderer-owned engines (Quiz precedent).
      case 'SlideMergeGrid':
        return _slideMergeGrid(context);
      case 'WordGuess':
        return _wordGuess(context);
      case 'MemoryGrid':
        return _memoryGrid(context);
      case 'DiceRoller':
        return _diceRoller(context);
      case 'CardDeck':
        return _cardDeck(context);
      case 'TicTacToe':
        return _ticTacToe(context);
      case 'ConnectFour':
        return _connectFour(context);
      case 'Minesweeper':
        return _minesweeper(context);
      case 'SlidingPuzzle':
        return _slidingPuzzle(context);
      case 'Wizard':
        return _wizard(context);
      case 'SlotPicker':
        return _slotPicker(context);
      case 'Form':
        return _form(context);
      case 'CollectionForm':
        return _collectionForm(context);
      case 'FormCard':
        return _formCard(context);
      case 'VideoEmbed':
        return _videoEmbed(context);
      case 'TagInput':
        return _tagInput(context);
      case 'RangeSlider':
        return _rangeSlider(context);
      case 'TreeView':
        return _treeView(context);
      case 'Heatmap':
        return _heatmap(context);
      case 'Pagination':
        return _pagination(context);
      case 'Banner':
        return _banner(context);
      case 'DateRangePicker':
        return _dateRangePicker(context);
      case 'CodeBlock':
        return _codeBlock(context);
      case 'Stat':
        return _stat(context);
      case 'Guestbook':
        return _guestbook(context);
      case 'Reviews':
        return _reviews(context);
      case 'Waitlist':
        return _waitlist(context);
      case 'DatePoll':
        return _groupPickAnchored(context, _withNamesLine(context, _withHostList(context, _datePoll(context))));
      // THE PLACE VOTE (Sep 25 2026): a platform primitive, the place's
      // DatePoll – every write a reserved __place_vote_*__ intent.
      case 'PlaceVote':
        return _placeVoteAnchored(context, _withNamesLine(context, _placeVote(context)));
      case 'Rsvp':
        return _rsvp(context);
      case 'SeatingChart':
        return _withHostList(context, _seatingChart(context));
      case 'NextUp':
        return _nextUp(context);
      case 'StatusFlow':
        return _statusFlow(context);
      case 'OpenSign':
        return _openSign(context);
      case 'StickerWall':
        return _stickerWall(context);
      case 'Currently':
        return _currently(context);
      case 'Collage':
        return _collage(context);
      case 'QABox':
        return _qaBox(context);
      case kMemoryDropType:
        return _memoryDrop(context);
      case 'PhotoDrop':
        return _photoDropBlock(context);
      case 'PhotoGallery':
        return _photoGallery(context);
      case 'ProfileHeader':
        return _profileHeader(context);
      case 'AccountCard':
        return _accountCard(context);
      case 'SocialRow':
        return _socialRow(context);
      case 'Timeline':
        return _timeline(context);
      case 'DefinitionList':
        return _definitionList(context);
      case 'Chip':
        return _chip(context);
      case 'ChipGroup':
        return _chipGroup(context);
      case 'StatusToggle':
        return _statusToggle(context);
      case 'CategoryField':
        return _categoryField(context);
      case 'SlotBoard':
        return _withHostList(context, _slotBoard(context));
      case 'AvailabilityGrid':
        return _groupPickAnchored(context, _withNamesLine(context, _availabilityGrid(context)));
      case 'Bracket':
        return _bracket(context);
      case 'Callout':
        return _callout(context);
      case 'Skeleton':
        return _skeleton(context);
      case 'Steps':
        return _steps(context);

      // Navigation
      case 'Tabs':
        return _tabs(context);
      case 'TabPanel':
        return _tabPanel(context);
      case 'TabView':
        return _tabView(context);
      case 'Breadcrumbs':
        return _breadcrumbs(context);
      case 'Sidebar':
        return _sidebar(context);
      case 'NavBar':
        return _navBar(context);
      case 'Drawer':
        return _drawer(context);
      case 'Tooltip':
        return _tooltip(context);
      case 'Menu':
        return _menu(context);
      case 'Toolbar':
        return _toolbar(context);
      case 'PageHeader':
        return _pageHeader(context);
      case 'CheckRow':
        return _checkRow(context);
      case 'AsyncContent':
        return _asyncContent(context);
      case 'StatusButton':
        return _statusButton(context);
      case 'ContactCapture':
        return _contactCapture(context);
      case 'FilterBar':
        return _filterBar(context);
      case 'SplitView':
        return _splitView(context);
      case 'AttachmentList':
        return _attachmentList(context);

      default:
        return _unsupported(context, type);
    }
  }

  /// The error-boundary placeholder: quiet, small, and honest — one broken
  /// section reads as a hiccup while the rest of the app keeps working. No
  /// internals leak to the viewer (the node type + error go to debugPrint).
  Widget _renderFailure(BuildContext context) {
    final tok = t(context);
    return Container(
      padding: tok.pad('normal'),
      decoration: BoxDecoration(
        color: tok.surfaceInset,
        borderRadius: tok.brFor('card'),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 16, color: tok.textMuted),
          SizedBox(width: tok.space('tight')),
          Expanded(
            child: Text(
              "This section hit a snag – the rest of the event is fine.",
              style: tok.bodyStyle('xs', color: tok.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  // VIRTUAL-PLAN §M3 — THE JOIN CARD, and it is renderer-owned on purpose.
  //
  // A page CAN bind $context.event.join_url, and the doctrine teaches it. This
  // draws anyway, on every online event, because the audit's failure mode is a
  // page-authored link: the way in has to look and behave the same everywhere,
  // and what most easily goes wrong is what no page should be asked to get
  // right twice.
  //
  // IT NEVER DRAWS THE URL. A URL rendered as text is a URL that leaves in a
  // screenshot, and a join link is the door key — which is the whole reason
  // `Autogenesis.Channel` puts a floor under it the address does not have. So
  // the card shows the SERVICE's name and a button, and never the link.
  //
  // The name is derived HERE rather than published as a $context key. That is
  // deliberate: $context.event has two implementations (EventContext and
  // BuildChannelService.eventContext) and its drift guard has no exceptions,
  // so a key added for presentation alone is a two-sided change and a
  // permanent liability for no gain. Nothing about the label is a fact the
  // platform owns — it is a reading of a string the client already has.
  //
  // NO SVG AND NO WORDMARKS. Plain text names, so the card renders identically
  // under flutter_svg and resvg by going near neither, and carries no
  // third-party mark to license.
  static const _joinPlatforms = <String, String>{
    'zoom.us': 'Zoom',
    'meet.google.com': 'Google Meet',
    'teams.microsoft.com': 'Microsoft Teams',
    'teams.live.com': 'Microsoft Teams',
    'discord.gg': 'Discord',
    'discord.com': 'Discord',
    'twitch.tv': 'Twitch',
    'youtube.com': 'YouTube',
    'youtu.be': 'YouTube',
    'facetime.apple.com': 'FaceTime',
    'webex.com': 'Webex',
    'whereby.com': 'Whereby',
    'meet.jit.si': 'Jitsi',
  };

  /// The service, or '' — and the "other" case is FIRST-CLASS: a host using
  /// something nobody has heard of gets the same card, just without a name.
  static String _joinPlatformName(String url) {
    var host = url.trim().toLowerCase();
    final scheme = host.indexOf('://');
    if (scheme >= 0) host = host.substring(scheme + 3);
    final slash = host.indexOf('/');
    if (slash >= 0) host = host.substring(0, slash);
    if (host.startsWith('www.')) host = host.substring(4);
    for (final e in _joinPlatforms.entries) {
      if (host == e.key || host.endsWith('.${e.key}')) return e.value;
    }
    return '';
  }

  /// Why the link is withheld, in the viewer's language. `join_locked` carries
  /// 'rsvp' (answer first), 'reveal' (not yet), or the rung's own name — and
  /// only the first two are something the viewer can act on, which is the
  /// whole reason the server sends a reason rather than a bare empty.
  static String _joinLockedLine(String reason) {
    switch (reason) {
      case 'rsvp':
        return 'Answer above and the link appears here.';
      case 'reveal':
        return 'The link appears here closer to the time.';
      case 'approval':
        return 'The link appears here once the host has you on the list.';
      default:
        return 'The host shares the link with the people who are coming.';
    }
  }

  // ==========================================================================
  // GRID  (spanning + responsive)
  // ==========================================================================
  //
  // columns:  base column count on wide viewports (1–12)
  // mobile_columns: column count on phones (defaults to 1, or 2 if columns>=4)
  // Each child may carry "span": N to occupy N of the columns (asymmetry).
  // On phones, spans clamp to the mobile column count.

  // Node types whose natural footprint is small and self-contained — a metric
  // card, a gauge, a tiny ring/chart. A Grid made ENTIRELY of these reads as a
  // strip and stays multi-column on phones by default; a Grid that holds a
  // Card/Text/List/Table collapses to one column instead (text needs the width).
  // This is the renderer-owned half of "compact pairs stay side-by-side on
  // narrow"; the generator supplies the other half by reaching for StatRow / a
  // Grid with these children (or an explicit mobile_columns) for KPI strips.
  static const _compactGridTypes = <String>{
    'StatCard',
    'StatRow',
    'Stat',
    'Gauge',
    'CounterRing',
    'ActivityRings',
    'Sparkline',
    'ProgressBar',
    'Badge',
    'Tile',
    'QRCode',
    'WeatherCard',
  };

  // ==========================================================================
  // FLEX
  // ==========================================================================

  // Intrinsically-sized "atom" components: their natural width is small and
  // meaningful, so inside a row they should keep that width (not flex). Leaving
  // these natural is what preserves justify/spacing for control rows (a row of
  // buttons, chips, icons, a label + toggle, etc.). EVERYTHING ELSE in a bounded
  // row is given a flexible width share — content and layout components (Text,
  // Heading, Markdown, inputs, Select, Card, List, Table, Chart, Image, nested
  // Flex/Grid, …) must never be measured with unbounded width, or width-hungry
  // widgets (Select's DropdownButton, Table, Slider) crash and long text
  // overflows. Flexing them feeds a finite width and lets them shrink/wrap.
  static const _intrinsicAtoms = <String>{
    'Icon',
    'Button',
    'Link',
    'Chip',
    'Badge',
    'Avatar',
    'Toggle',
    'Checkbox',
    'Switch',
    'Stepper',
    'FileInput',
    'Spacer',
    'Divider',
    'Tooltip',
    'Spinner',
  };

  static bool _isIntrinsicAtom(dynamic type) =>
      type is String && _intrinsicAtoms.contains(type);

  // Map a row's MainAxisAlignment to the equivalent WrapAlignment, so an
  // auto-wrapped toolbar keeps the row's justify behavior.
  static WrapAlignment _wrapAlign(MainAxisAlignment j) {
    switch (j) {
      case MainAxisAlignment.center:
        return WrapAlignment.center;
      case MainAxisAlignment.end:
        return WrapAlignment.end;
      case MainAxisAlignment.spaceBetween:
        return WrapAlignment.spaceBetween;
      case MainAxisAlignment.spaceAround:
        return WrapAlignment.spaceAround;
      case MainAxisAlignment.spaceEvenly:
        return WrapAlignment.spaceEvenly;
      default:
        return WrapAlignment.start;
    }
  }

  /// Minimum readable width share per row child. A bounded row that cannot
  /// give each child at least this many pixels is auto-stacked into a column
  /// (see the NARROW-ROW GUARD in [_flex]) instead of producing one-character-
  /// per-line text strips and overflow stripes.
  static const double _kMinRowShare = 72.0;

  // Row children that carry no words, so a larger font does not widen them.
  static const _glyphAtoms = <String>{
    'Icon', 'Avatar', 'Toggle', 'Checkbox', 'Switch', 'Spacer', 'Divider', 'Spinner',
  };

  static const _inputComponentTypes = {
    'TextInput',
    'TextArea',
    'NumberInput',
    'SearchInput',
    'Select',
    'RadioGroup',
    'MultiSelect',
    'Toggle',
    'Checkbox',
    'Slider',
    'Stepper',
    'DatePicker',
    'DateRangePicker',
    'RangeSlider',
    'TagInput',
    'SegmentedControl',
    'Rating',
    'FileInput',
    'Form',
    'CollectionForm',
    'SignaturePad',
    'MapPicker',
    'PlaceInput',
  };

  // ".svg" by path, ignoring querystrings ("logo.svg?width=200").
  static bool _isSvgUrl(String url) {
    final q = url.indexOf('?');
    final path = (q == -1 ? url : url.substring(0, q)).toLowerCase();
    return path.endsWith('.svg');
  }

  // Tones that carry actual MEANING (state, not decoration). Everything else
  // normalizes to the brand accent in stat icon chips — color is reserved for
  // semantics, identity comes from the one brand hue.
  static const Set<String> _semanticTones = {'success', 'warning', 'danger'};

  // An empty-state / badge glyph may be an EMOJI ("⭐") shown as text, or a
  // NAMED icon ("star", "crown", "history") drawn from the icon set. Icon names
  // are ascii words (a letter, then letters/digits/_/-); emoji are non-ascii and
  // won't match — so this routes each correctly instead of printing "star"
  // verbatim in the empty-state badge.
  static final RegExp _iconNameRe = RegExp(r'^[a-z][a-z0-9_-]+$');

  // ==========================================================================
  // CALENDAR — agenda (grouped-by-day list) + month grid
  // ==========================================================================

  static const List<String> _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  static const List<String> _weekdayShort = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];

  /// Resolve a possibly-dotted key against a record map.
  static dynamic _deepGet(dynamic row, String key) {
    if (row is! Map) return null;
    if (!key.contains('.')) return row[key];
    dynamic cur = row;
    for (final part in key.split('.')) {
      if (cur is Map) {
        cur = cur[part];
      } else {
        return null;
      }
    }
    return cur;
  }

  /// Parse a record's date value into a LOCAL DateTime plus whether it carried a
  /// time-of-day. Deliberately lenient: real records (LLM-baked or scraped)
  /// arrive as ISO, epoch (seconds OR millis), "June 12, 2026", "6/12/2026",
  /// "12 Jun 2026", often with a trailing time ("... 7:00 PM", "9am"). Returns
  /// null only when nothing date-like is found, so the caller can surface the
  /// record as "undated" instead of silently dropping it.
  static ({DateTime when, bool hasTime})? _parseEventDateTime(dynamic raw) {
    if (raw == null) return null;

    // Epoch — distinguish seconds from milliseconds by magnitude (ms for a
    // modern date is ~1e12; seconds ~1e9). hasTime when it isn't on a day edge.
    if (raw is num) {
      final n = raw.toInt();
      if (n == 0) return null;
      final ms = n.abs() < 100000000000 ? n * 1000 : n;
      final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
      final hasTime = dt.hour != 0 || dt.minute != 0 || dt.second != 0;
      return (when: dt, hasTime: hasTime);
    }

    var s = raw.toString().trim();
    if (s.isEmpty) return null;

    // 1. Strict ISO fast path (also handles "...T..Z"/offset; normalize to local
    //    so the day bucket matches the viewer's calendar, not UTC).
    final iso = DateTime.tryParse(s);
    if (iso != null) {
      final local = iso.isUtc ? iso.toLocal() : iso;
      return (when: local, hasTime: s.contains('T') || s.contains(':'));
    }

    // 2. Peel an optional time-of-day off the string ("7:00 PM", "9am", "17:30").
    int hour = 0, minute = 0;
    bool hasTime = false;
    final ampm = RegExp(
      r'(\d{1,2})(?::(\d{2}))?\s*([ap])\.?m\.?',
      caseSensitive: false,
    ).firstMatch(s);
    if (ampm != null) {
      hour = int.parse(ampm.group(1)!);
      minute = int.parse(ampm.group(2) ?? '0');
      final pm = ampm.group(3)!.toLowerCase() == 'p';
      if (pm && hour < 12) hour += 12;
      if (!pm && hour == 12) hour = 0;
      hasTime = true;
      s = s.replaceRange(ampm.start, ampm.end, ' ').trim();
    } else {
      final t24 = RegExp(r'(\d{1,2}):(\d{2})').firstMatch(s);
      if (t24 != null) {
        hour = int.parse(t24.group(1)!);
        minute = int.parse(t24.group(2)!);
        hasTime = true;
        s = s.replaceRange(t24.start, t24.end, ' ').trim();
      }
    }
    s = s
        .replaceAll(RegExp(r'[,@]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    DateTime? date;

    // 3. Month-name formats: "June 12 2026" / "Jun 12" / "12 June 2026".
    final monthIdx = _monthIndexIn(s);
    if (monthIdx != null) {
      final dayM = RegExp(r'\b(\d{1,2})\b').firstMatch(s);
      final yearM = RegExp(r'\b(\d{4})\b').firstMatch(s);
      if (dayM != null) {
        final day = int.parse(dayM.group(1)!);
        final year = yearM != null
            ? int.parse(yearM.group(1)!)
            : DateTime.now().year;
        date = _ymd(year, monthIdx, day);
      }
    }

    // 4. Numeric: "2026/06/12" (year-first) or "6/12/2026" (US month-first);
    //    '/', '-' or '.' separators.
    if (date == null) {
      final parts = s
          .split(RegExp(r'[/\-.]'))
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();
      if (parts.length == 3 && parts.every((p) => int.tryParse(p) != null)) {
        final a = int.parse(parts[0]);
        final b = int.parse(parts[1]);
        final c = int.parse(parts[2]);
        date = a > 31 ? _ymd(a, b, c) : _ymd(c, a, b);
      }
    }

    if (date == null) return null;
    return (
      when: DateTime(date.year, date.month, date.day, hour, minute),
      hasTime: hasTime,
    );
  }

  // 1..12 if a full or 3-letter month name appears in the string, else null.
  static int? _monthIndexIn(String s) {
    final lower = s.toLowerCase();
    for (var i = 0; i < _monthNames.length; i++) {
      final full = _monthNames[i].toLowerCase();
      if (lower.contains(full) || lower.contains(full.substring(0, 3))) {
        return i + 1;
      }
    }
    return null;
  }

  // Build a valid date or null; 2-digit years map to 2000+.
  static DateTime? _ymd(int y, int m, int d) {
    if (m < 1 || m > 12 || d < 1 || d > 31) return null;
    if (y < 100) y += 2000;
    return DateTime(y, m, d);
  }

  // 12-hour clock label, e.g. "9:05 AM", "12:30 PM".
  static String _fmtTime(DateTime dt) {
    final ampm = dt.hour < 12 ? 'AM' : 'PM';
    var h = dt.hour % 12;
    if (h == 0) h = 12;
    return '$h:${dt.minute.toString().padLeft(2, '0')} $ampm';
  }

  // ==========================================================================
  // OVERFLOW CAP — how many rows a list shows before it collapses.
  //
  // Full-width rows are the expensive case: 8 ListRows is already most of a
  // phone screen. Compact tiles pack 3–6 across, so the same vertical budget
  // holds far more of them and the cap is raised to match — 18 tiles is six
  // rows of three, roughly the same height as 8 full-width rows.
  //
  // These are presentation constants, not policy: nothing in the AST, the
  // actions or the state can read or set them. An author who wants explicit
  // control declares "paginate", which suppresses the cap entirely.
  // ==========================================================================
  static const int _rowOverflowCap = 8;
  static const int _tileOverflowCap = 18;

  // HYSTERESIS. Collapsing is only worth a tap if it hides a meaningful
  // amount: a list of 21 tiles against an 18 cap would otherwise bury three
  // of them behind "Show all 3 more", which is strictly worse than showing
  // them. So the cap engages only once the list exceeds it by this margin —
  // and when it does engage, it still cuts back to the full cap, so the
  // button is never offered for a trivial remainder.
  static const int _overflowSlack = 3;

  // Types that make a template too heavy to be a "compact tile" — prose, wide
  // data, nested collections, or a full row layout of its own.
  static const _nonTileTypes = {
    'ListRow',
    'MediaRow',
    'Table',
    'Chart',
    'Markdown',
    'Timeline',
    'Kanban',
    'Calendar',
    'Agenda',
    'DetailView',
    'KeyValue',
    'DefinitionList',
    'Form',
    'CollectionForm',
    'FormCard',
    'ContactCapture',
    'TextArea',
    'CommentThread',
    'ChatThread',
    'List',
    'Grid',
    'Wizard',
    'SplitView',
    // Data-dense LEAVES: one node in the walk (so a Card wrapping one passes
    // the ≤6-node shallowness test), but each renders a full column of ranked/
    // aggregated rows with names and values. At the tile treatment's 150px
    // minCell the name column collapses to nothing — observed as a grouped
    // Leaderboard ellipsizing every name to two letters at desktop width and
    // to zero on a tablet. These need the full-card reflow (kCardMinCell),
    // never the avatar-chip packing. (Stat / Gauge / CounterRing / Sparkline
    // stay tile-able on purpose — a single number IS the compact-tile case.)
    'Leaderboard',
    'Poll',
    'Funnel',
    'Scoreboard',
    'StandingsTable',
    'Quiz',
    'Checklist',
    'Cart',
    'Settlement',
    'TreeView',
    'Heatmap',
    'SlotBoard',
    'PhotoGallery',
    'Reviews',
    'Guestbook',
    // Things a person ANSWERS need the room to do it. F76 (Journey 63): a
    // run club's Card(Text, Rsvp) counted as a two-node tile, so two runs
    // packed into 150px cells and the answer form had no usable button –
    // at 390 and at 1280 alike.
    'Rsvp',
    'DatePoll',
    'PlaceVote',
    'TextInput',
    'NumberInput',
    'SearchInput',
    'Select',
    'MultiSelect',
    'SegmentedControl',
    'DatePicker',
    'FileInput',
    // F76 again (Journey 71): a choir's song card – Card(EditInline, Text,
    // Flex(StatusToggle, Button)) – packed two to a phone row, and the status
    // choices read "L… / R… / G…". A switch of words and an editable title
    // need the row's width as much as a form does.
    'StatusToggle',
    'StatusButton',
    'EditInline',
    'Stepper',
  };

  // Templates that read best full-width as a list and should NOT reflow into a
  // grid (prose rows, key/value detail rows, a nested table/chart). Everything
  // else — Card / ListRow / MediaRow / Flex / Tile / … — reflows on wide.
  static const _noReflowTemplateTypes = {
    'Text',
    'Heading',
    'Markdown',
    'Overline',
    'Divider',
    'Spacer',
    'KeyValue',
    'DefinitionList',
    'Table',
    'Chart',
    'Timeline',
    'Steps',
  };

  // Normalize whatever is in the bound key into the canonical ref shape, with
  // every key present as a String so callers never null-check.
  //
  // THREE INPUT SHAPES, all real:
  //   • the server's media ref map (the normal case)
  //   • $context.now_playing (different key names — "artist", plus connected/
  //     playing/found flags)
  //   • a BARE STRING — a plain url stored by the old bound-AudioPlayer flow,
  //     which AstRepair migrates the NODE of but deliberately not the DATA.
  //     Treated as a direct file so those pages keep playing.
  static Map<String, String> _mediaRef(dynamic raw) {
    final out = <String, String>{
      'provider': '',
      'kind': '',
      'url': '',
      'embed_url': '',
      'preview_url': '',
      'title': '',
      'subtitle': '',
      'artwork': '',
    };

    if (raw is String) {
      final s = raw.trim();
      if (s.isEmpty) return out;
      out['provider'] = 'file';
      out['url'] = s;
      if (isDirectAudio(s)) {
        out['kind'] = 'audio';
        out['preview_url'] = s;
      } else if (isDirectVideo(s)) {
        out['kind'] = 'video';
        out['embed_url'] = s;
      } else {
        // A legacy non-file url (someone pasted a page link into the old slot).
        // Best effort: normalize it the same way VideoEmbed would.
        out['kind'] = 'link';
        final e = embedUrlFor(s);
        if (e != s) out['embed_url'] = e;
      }
      return out;
    }

    if (raw is! Map) return out;
    final m = Map<String, dynamic>.from(raw);

    String pick(List<String> keys) {
      for (final k in keys) {
        final v = m[k];
        if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
      }
      return '';
    }

    // now_playing says nothing is there — render the empty slot, not a card
    // with a blank title.
    if (m.containsKey('found') && m['found'] != true) return out;

    out['provider'] = pick(['provider']);
    out['kind'] = pick(['kind']);
    out['url'] = pick(['url']);
    out['embed_url'] = pick(['embed_url']);
    out['preview_url'] = pick(['preview_url']);
    out['title'] = pick(['title']);
    // now_playing calls it "artist"; the resolver calls it "subtitle".
    out['subtitle'] = pick(['subtitle', 'artist']);
    out['artwork'] = pick(['artwork', 'artwork_url', 'image']);

    if (out['provider']!.isEmpty && m.containsKey('connected')) {
      out['provider'] = 'spotify';
    }
    return out;
  }

  /// PhotoGallery: a grid of photos with a tap-to-zoom lightbox. With "bind"
  /// (a $state key holding a LIST of image urls) the owner — in edit mode —
  /// gets an add tile and per-photo remove; writes go through the gated
  /// owner-field path as the whole array. Read-only "data_source" mode renders
  /// any list of urls / records with an image field.
  /// Currently: the owner's "current obsessions" art wall. Rows live in a
  /// bound owner-writable $state array ({id, kind, title, image}) and render
  /// grouped by kind (Reading / Watching / Streaming / Listening to /
  /// Playing / Into) — a kind with no entries simply doesn't render, so
  /// "deleting the book section" is just deleting its entries. Adding fires
  /// the reserved __currently_add__ intent (the SERVER resolves real cover
  /// art); removing writes the filtered array via __owner_field_update__.
  /// Owner affordances show whenever the viewer owns the page — this is
  /// weekly-touch content, not page design, so no Edit Mode required.
  static const _currentlyKinds = [
    ('book', '📖', 'Reading'),
    ('movie', '🎬', 'Watching'),
    ('tv', '📺', 'Streaming'),
    ('music', '🎵', 'Listening to'),
    ('game', '🎮', 'Playing'),
    ('other', '✨', 'Into'),
  ];


  // ==========================================================================
  // COLLAGE — the owner's freeform deco layer: emoji stickers and photos
  // placed anywhere on a canvas. Positions are FRACTIONS of the canvas
  // (x/y 0..1, size as a fraction of width, rot in degrees), stored as owner
  // content in a $state array via `bind`:
  //   {"type":"Collage","bind":"$state.deco","height":320,
  //    "empty":"Nothing here yet"}
  //   items: [{id, kind:"emoji"|"photo", value, x, y, size, rot}]
  // Owner curation is ORDINARY use (live in view mode, like Currently /
  // PhotoGallery): tap to select (toolbar: bigger / smaller / rotate /
  // remove), drag to move, add via the + chips. Visitors see a static
  // collage. All writes ride the owner-gated __owner_field_update__ path.
  // ==========================================================================
  // Its stickers are the event's one emoji set (`kEventEmoji`, DECORATE-PLAN).

  /// ProfileHeader: the identity hero in one node. Structure is standardized
  /// (avatar + name + tagline + status + optional extras); the LOOK comes from
  /// the theme plus a "layout" variant, so pages stay distinct. Name/avatar
  /// default to the owner's PLATFORM identity ($context.owner_*) so the header
  /// never goes stale — the AST can still override with its own bindings.
  // ==========================================================================
  // PROFILE PRIMITIVES (Phase 3 — SPEC_audience_tiers.md)
  //
  // SocialRow: the owner-fill social/handles strip. Reads the platform
  // profile ($profile.owner.<field>) — never app state, never an input.
  //   {"type":"SocialRow"}                          // all filled handles
  //   {"type":"SocialRow","fields":["instagram","venmo"]}
  // Filled handles render as tappable pills linking out; unset ones show as
  // owner-only "Add your …" chips deep-linking to profile settings; visitors
  // see only what's filled. Zero state or actions to wire.
  // ==========================================================================

  static const Map<String, String> _socialLabels = {
    'venmo': 'Venmo',
    'cashapp': 'Cash App',
    'instagram': 'Instagram',
    'twitter': 'X',
    'tiktok': 'TikTok',
    'linkedin': 'LinkedIn',
  };

  static const Map<String, IconData> _socialIcons = {
    'venmo': Icons.payments_outlined,
    'cashapp': Icons.attach_money,
    'instagram': Icons.photo_camera_outlined,
    'twitter': Icons.alternate_email,
    'tiktok': Icons.music_note_outlined,
    'linkedin': Icons.work_outline,
  };

  static String? _socialUrl(String field, String handle) {
    final h = Uri.encodeComponent(handle);
    switch (field) {
      case 'venmo':
        return 'https://venmo.com/$h';
      case 'cashapp':
        return 'https://cash.app/\$$h';
      case 'instagram':
        return 'https://instagram.com/$h';
      case 'twitter':
        return 'https://x.com/$h';
      case 'tiktok':
        return 'https://www.tiktok.com/@$h';
      case 'linkedin':
        return 'https://www.linkedin.com/in/$h';
    }
    return null;
  }

  // The generic owner-fill gate (see _buildScoped). Scans this node's OWN
  // string props (shallow — children keep their own gates) for
  // $profile.owner.<field> tokens.
  static final RegExp _ownerFillToken =
      RegExp(r'\$profile\.owner\.([a-zA-Z0-9_]+)');

  // ==========================================================================
  // CHART (fl_chart) — variant: line | bar | area | pie
  // ==========================================================================
  // data_source resolves to a list of points. For line/bar/area each point is
  // {"label": "Mon", "value": 12}; for pie each is {"label": "A", "value": 30}.
  // Optional: "title", "height", "tone" (series color).
  // ==========================================================================
  // QUIZ — a self-contained interactive multiple-choice quiz. data_source is a
  // list of {q, options:[{text, correct}], explanation}. The widget OWNS the
  // ephemeral answered-state (which option you tapped per question), highlights
  // correct/wrong on answer, reveals the explanation, and tallies a score. An
  // optional "bind" writes the running score to a $state/$local key so the app
  // can observe it. Logic stays here as EPHEMERAL view state — the AST only
  // declares the questions; it cannot read who tapped what.
  // ==========================================================================
  static bool _optCorrect(Map? opt) {
    if (opt == null) return false;
    final c = opt['correct'];
    return c == true || c == 'true' || c == 1;
  }

  static const _memDefaultFaces = [
    '🍎', '🚀', '🎈', '🐙', '🌵', '🎧', '🦊', '🍩', '⚽', '🌙', '🐳', '🎲', //
  ];

  // VideoEmbed: plays a video inline on EVERY platform (web iframe / native
  // webview, both via the managed-pipeline player). Three modes:
  //   • url/src set        → play it.
  //   • bind set, no value → in-app UPLOAD: tap to pick a video from the device;
  //     the host uploads it (Cloudflare Stream, cross-device transcode + poster)
  //     and writes the playback url back to the bind. Zero technical steps.
  //   • placeholder/poster → a designed "coming soon" slot (author templating).
  // A VideoEmbed's uploaded URL is DURABLE content (must persist across reloads
  // and sync to every viewer), so it lives in $state — NOT the per-client $local
  // that a bare bind defaults to. Returns (readPath, writeKey): the $state.<key>
  // path to read, and the raw key the server's update_input writes.
  static (String, String) _videoBindPaths(String bind) {
    if (bind.startsWith(r'$state.')) {
      final k = bind.substring(7);
      return ('\$state.$k', k);
    }
    // A generated "$local.<key>" bind on a DURABLE-bind component (VideoEmbed /
    // Currently / PhotoGallery / AudioPlayer) is always a mistake: the server
    // writes these binds into SHARED app_state under the raw key, so honoring
    // $local here splits the pair — the write lands in app_state under the
    // literal string "$local.<key>" while the read looks at per-client local
    // state and stays empty forever, with zero errors anywhere (the
    // "$local.currently" ghost-rows bug). Normalize to the $state key so read
    // and write can never disagree. The server normalizes the same way
    // (normalize_owner_state_key in build_channel.ex) for older clients.
    if (bind.startsWith(r'$local.')) {
      final k = bind.substring(7);
      return ('\$state.$k', k);
    }
    if (bind.startsWith(r'$'))
      return (bind, bind); // other $-roots — leave as-is
    return ('\$state.$bind', bind); // bare → $state
  }

  // ==========================================================================
  // CHART — one component, many views
  // ==========================================================================
  //
  // `variant` picks the STARTING view. The viewer switches between every view
  // the data can honestly support, the way they would in a spreadsheet. Two
  // reasons it works this way rather than one component per chart type:
  //
  //   1. It removes a guess from the generator. The model picks a data_source
  //      and a sensible default; it no longer has to divine which of seven
  //      chart types the user pictured, and guessing wrong is no longer a
  //      re-generate — it's a tap.
  //   2. "Which view am I looking at" is EPHEMERAL. It is renderer-owned visual
  //      state, the same tier as List.searchable / filter / paginate: nothing in
  //      the AST can read it — no action, no derived_key, no gate, no binding —
  //      it has no path syntax, and it is never synced. Two people reading the
  //      same shared numbers can hold different views of them, which is the
  //      correct behaviour and the reason this doesn't belong in $local.
  //
  // The offered set is DERIVED FROM THE DATA, never declared. A view that would
  // misrepresent the numbers is not offered at all — see _chartViews.

  static const Map<String, String> _chartViewLabels = {
    'bar': 'Column',
    'hbar': 'Bar',
    'line': 'Line',
    'area': 'Area',
    'donut': 'Donut',
    'pie': 'Pie',
    'scatter': 'Scatter',
  };

  static const Map<String, IconData> _chartViewIcons = {
    'bar': Icons.bar_chart,
    'hbar': Icons.align_horizontal_left,
    'line': Icons.show_chart,
    'area': Icons.area_chart,
    'donut': Icons.donut_large,
    'pie': Icons.pie_chart,
    'scatter': Icons.scatter_plot,
  };

  // ==========================================================================
  // AvailabilityGrid: the when2meet-style group availability poll in one node.
  // "days" are the columns; optional "times" adds rows (day-only grids render
  // as one strip). Marks are rows {id, slot, name, member} in the bound
  // data_source; each cell shades by how many DISTINCT members marked it,
  // outlines the caller's own marks, and a summary line surfaces the best
  // slot. Tapping toggles: fires mark_action when the caller has no mark on
  // the cell, unmark_action when they do (CheckRow's symmetric pair). The
  // payload carries the composite "mark_id" ("<slot>|<caller id>") so both
  // stay one-step array ops — the contract lives in ComponentReference
  // @action_payloads and the AVAILABILITYGRID doctrine.
  // ==========================================================================
  /// Does this slot name a weekday? Mirrors Cadence.dows/0 on the server,
  /// which is what decides whether the lock can settle anything — the two
  /// answers must agree or the host is offered a button the platform refuses.
  static const _slotDows = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

  static int _bracketRoundCount(int size) {
    var rounds = 0;
    var s = size;
    while (s > 1) {
      s ~/= 2;
      rounds++;
    }
    return rounds;
  }
}
