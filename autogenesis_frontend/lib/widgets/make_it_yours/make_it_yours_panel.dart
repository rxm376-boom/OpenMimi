// lib/widgets/make_it_yours/make_it_yours_panel.dart
//
// MAKE IT YOURS – ONE PANEL (ONE-PANEL-PLAN, owner Sep 26 2026).
//
// Make it yours, edit mode and Settings all changed the same event at
// different moments with a slightly different focus: Make it yours had the
// look, the details and the ideas but none of edit mode's tools, edit mode
// had the tools behind a Manual/Ask switch, and Settings was a sheet of its
// own that wrote at once. Now they are this one panel, opened by the pencil
// (the gear went), called Make it yours every time.
//
//   * Its first screen is two sides behind one switch (owner, Sep 29 2026):
//     DETAILS – the event's name, When, Where, Who and Memories, with the
//     rare bigger changes as a quiet line – and DESIGN – Theme (the looks,
//     then one row for colours, fonts and artwork), Components (the
//     catalogue itself), Decorate, and Fixes last while there are any. Each
//     side is drawn as soon as it is picked. Plans ▾ – which page is being
//     edited – sits in the title row, and the Ask box (ask Mimi in your own
//     words) is one line at the foot, under whichever side shows: both
//     doors on every screen.
//   * The event beside it IS being edited while the panel is up, whatever
//     page the panel is on: tap its words, and every block's own toolbar
//     (drag, add, show or hide, colours, ask Mimi about this block, move,
//     delete) works as it did in edit mode. Components is only where NEW
//     blocks come from.
//   * EVERYTHING in it waits for Save – the page, the look, the details and
//     every setting – and Preview (with Guest view) shows the unsaved event.
//     Undo, redo and the edit history are one button.
//   * On a new event's first open it opens by itself, "What Mimi read" sits
//     at the top of Details, and the first Save leads to inviting people.
//
// Placed by the event screen: standing in the desk's column on a wide window
// ([docked]), and at the foot of a device as a bar that opens into the panel
// and folds back so the host can see – and edit – their event.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../renderer/design_tokens.dart';
import '../../services/build_channel_service.dart';
import '../../services/funnel_client.dart';
import '../edit_facts_prompt.dart' show DraftFactLines;
import '../event_panel.dart';
import '../mimi_star.dart';
import '../mimi_ui.dart';
import '../house_palette.dart';

/// THE TWO SIDES of the panel's first screen (owner, Sep 29 2026): the
/// event's details and settings, and its design – each drawn as soon as it is
/// picked, rather than as rows that each open a page.
enum PanelSide { details, design }

/// What the panel can be turned to from outside, and the pages it pushes.
/// [details] and [settings] are the Details side (a Settings section is
/// pushed on it); [components] and [fixes] the Design side; [theme] and
/// [decorate] are pages of their own. The Look page is [theme]'s "Colours,
/// fonts and artwork" now, and "Add to it" is Design's Components.
// DECORATE-PLAN (Sep 29 2026): Decorate – stickers, words and pictures placed
// on the page – sits under Components on Design.
enum PanelPage { details, theme, decorate, components, fixes, settings }

/// What a part of the first screen says about itself.
class PanelRowInfo {
  const PanelRowInfo({this.summary, this.attention = false, this.shown = true, this.count = 0});

  /// What it is set to now ("Sat, Oct 31 · no start time").
  final String? summary;

  /// Something is missing: the summary says so in colour.
  final bool attention;

  /// Fixes is left out when there are none.
  final bool shown;

  /// Things waiting on the host there – the side switch's count.
  final int count;
}

/// Add names read INSIDE a sentence (WALK-LOG journey 7): "Adding A day-of
/// schedule, A photo wall for after" had capitals mid-sentence and no "and".
/// A leading article is lowered ("a day-of schedule"); any other word keeps
/// its capital, because it may be a name ("Movie Snaps"). Joined as "x", "x
/// and y", "x, y and z".
String addNamesInSentence(List<String> names) {
  String inner(String n) {
    final m = RegExp(r'^(A|An|The)\b').firstMatch(n);
    return m == null ? n : n.replaceRange(0, 1, n[0].toLowerCase());
  }

  final words = [for (final n in names) inner(n.trim())];
  if (words.isEmpty) return '';
  if (words.length == 1) return words.first;
  return '${words.sublist(0, words.length - 1).join(', ')} and ${words.last}';
}

class MakeItYoursPanel extends StatefulWidget {
  const MakeItYoursPanel({
    super.key,
    required this.svc,
    required this.tokens,
    required this.ask,
    required this.side,
    required this.details,
    required this.theme,
    required this.components,
    required this.buildPage,
    required this.rowInfo,
    required this.onClose,
    required this.onSave,
    required this.onHistory,
    required this.busy,
    this.busyChanges,
    this.replyLine,
    this.onPreview,
    this.onDiscard,
    this.whatMimiRead,
    this.whatMimiReadTitle = 'What Mimi read',
    this.fixes,
    this.screens,
    this.first = false,
    this.docked = false,
    this.folded = false,
    this.onFold,
    this.navigatorKey,
    this.pendingCount = 0,
    this.onPageChanged,
    this.pageMenu,
    this.intro,
  });

  /// PLANS ▾ – WHICH PAGE IS BEING EDITED, in the title row (owner, Sep 29
  /// 2026): it steers the page beside the panel, where anything new lands and
  /// Ask's suggestions, so it governs the whole panel. Null (a past event's
  /// one page) leaves it out.
  final Widget? pageMenu;

  /// PLAY-IT-THROUGH's first-time card, under the side switch until it is
  /// dismissed. Null: none.
  final Widget? intro;

  final BuildChannelService svc;

  /// The EVENT's palette: everything inside an event is the event.
  final DesignTokens tokens;

  /// The Ask box (the event screen builds it: it owns the sending), pinned
  /// at the foot under whichever side shows.
  final Widget ask;

  /// Which side shows. The screen owns it, so its doors (Settings, the desk's
  /// details row) can turn the panel to a side.
  final ValueNotifier<PanelSide> side;

  /// THE DETAILS SIDE: the event's settings summary – the name, When, Where,
  /// Who and Memories, and the rare bigger changes as a quiet line.
  final Widget details;

  /// THEME: the strip of looks (the rest opens from the row under it).
  final Widget theme;

  /// COMPONENTS: the catalogue itself, drag or tap.
  final Widget components;

  /// FIXES, at the bottom of Design while there are any ([rowInfo] says).
  final Widget? fixes;

  /// A page of its own ([PanelPage.theme], [PanelPage.decorate] – opened at
  /// [part], one of 'stickers', 'words', 'pictures').
  final Widget Function(BuildContext context, PanelPage page, String? part) buildPage;

  final PanelRowInfo Function(PanelPage page) rowInfo;

  /// × – the host's way out; the screen asks Save / Discard / Keep editing
  /// when something is waiting.
  final VoidCallback onClose;

  /// Save. Enabled when something is waiting.
  final Future<void> Function() onSave;

  /// Discard – throw away everything since the last Save and carry on
  /// editing, as Save carries on. Shown beside Save while something is
  /// waiting; null draws none.
  final Future<void> Function()? onDiscard;

  /// Edit history (the history button's third item).
  final VoidCallback onHistory;

  /// The first line of what Mimi last said – a new event's note or an ask's
  /// reply – for the folded bar, which is all a device shows at first
  /// (owner, Sep 30 2026). Null or empty: the bar's own line.
  final String? Function()? replyLine;

  /// Preview ("How your event runs", with Guest view). Null draws none.
  final VoidCallback? onPreview;

  /// Is the event being changed right now (a request being built)? Save
  /// waits while it is. Read when [busyChanges] (or the event) notifies.
  final bool Function() busy;
  final Listenable? busyChanges;

  /// "What Mimi read" – the chips – at the top of Details on a new event's
  /// first open. Null leaves it out.
  final Widget? whatMimiRead;

  /// Its section title – "Add the details" on a template copy, where no
  /// sentence was read.
  final String whatMimiReadTitle;

  /// The event's inner screens, as chips, on a device – where the panel
  /// holds the bottom edge the event's own tabs use. On Design, above
  /// Components (a tap adds to the screen showing). Null leaves it out.
  final Widget? screens;

  /// A new event's first open.
  final bool first;

  /// Standing in the desk's column on a wide window.
  final bool docked;

  /// On a device: folded to its bar.
  final bool folded;
  final ValueChanged<bool>? onFold;

  /// The panel's own page stack, for the screen to open a page (a Settings
  /// section, from any of its doors) or walk back to the first screen.
  final GlobalKey<NavigatorState>? navigatorKey;

  /// Things still to look at – the folded bar's count.
  final int pendingCount;

  /// The page showing changed (null: the first screen).
  final ValueChanged<PanelPage?>? onPageChanged;

  @override
  State<MakeItYoursPanel> createState() => _MakeItYoursPanelState();
}

/// The least the Design side may be on a device, in points (see the panel's
/// cap in [_MakeItYoursPanelState.build]).
const _kDesignFloor = 300.0;

/// THE HEIGHTS A HOST CAN DRAG THE DEVICE PANEL TO (Journeys 17 and 21: at a
/// third, Design showed about 40 points of controls and could not be made
/// taller). The side's own height (a third for Design, most for Details),
/// half, and most of the screen; a drag lets go on the nearest.
const _kHalf = 0.5;
const _kMost = 0.86;

class _MakeItYoursPanelState extends State<MakeItYoursPanel> {
  late final GlobalKey<NavigatorState> _nav = widget.navigatorKey ?? GlobalKey<NavigatorState>();
  late final _observer = _PageObserver(_onPage);
  PanelPage? _page;

  // THE HOST'S HEIGHT for each side on a device (null: the side's own), and
  // the height under a finger mid-drag.
  final Map<PanelSide, double> _chosen = {};
  double? _dragShare;

  // THE ASK LINE ON A SMALL DESIGN PANEL folds into the foot's star button
  // (Journey 17: the title, the Ask box and the Save row took ~260 of a
  // 300-point panel). Opened by that button, it stays until the side changes
  // or the panel folds.
  bool _askOpen = false;

  void _onPage(PanelPage? page) {
    if (!mounted || page == _page) return;
    setState(() => _page = page);
    widget.onPageChanged?.call(page);
  }

  @override
  void initState() {
    super.initState();
    widget.side.addListener(_onSide);
  }

  @override
  void didUpdateWidget(covariant MakeItYoursPanel old) {
    super.didUpdateWidget(old);
    if (old.side != widget.side) {
      old.side.removeListener(_onSide);
      widget.side.addListener(_onSide);
    }
  }

  @override
  void dispose() {
    widget.side.removeListener(_onSide);
    super.dispose();
  }

  // The device panel's height follows the side (Design leaves more of the
  // event in view, for dragging a component onto it).
  void _onSide() {
    if (mounted) setState(() => _askOpen = false);
  }

  void _open(BuildContext context, PanelPage page, {String? part}) {
    FunnelClient.instance.track('panel_row_opened', buildId: widget.svc.buildId, props: {
      'row': page.name,
      'part': ?part,
    });
    pushEventPanelPage<void>(context, (c) => widget.buildPage(c, page, part), name: page.name);
  }

  void _turn(PanelSide side) {
    if (widget.side.value == side) return;
    widget.side.value = side;
    FunnelClient.instance.track('panel_side', buildId: widget.svc.buildId, props: {'side': side.name, 'door': 'switch'});
  }

  // ── the first screen ────────────────────────────────────────────────────

  Widget _home(BuildContext context) {
    final t = widget.tokens;
    return EventPanelPage(
      title: 'Make it yours',
      actions: [
        ?widget.pageMenu,
        _HistoryButton(svc: widget.svc, tokens: t, onHistory: widget.onHistory),
        if (!widget.docked && widget.onFold != null)
          EventPanelCircleButton(
            icon: Icons.keyboard_arrow_down_rounded,
            tooltip: 'Fold it away to look at your event',
            onPressed: () => _fold(true),
          ),
        // IN THE COLUMN the pencil puts it away (owner, Sep 28 2026): the
        // event slides back to the middle, editing goes on, and the bar holds
        // Save until the pencil brings it back. No button here does it twice.
      ],
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: ListenableBuilder(
        listenable: Listenable.merge([widget.svc, widget.side]),
        builder: (context, _) {
          final side = widget.side.value;
          final details = widget.rowInfo(PanelPage.details);
          final fixes = widget.rowInfo(PanelPage.fixes);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MimiSwitch<PanelSide>(
                key: const ValueKey('panel-sides'),
                value: side,
                expand: true,
                tokens: t,
                onChanged: _turn,
                segments: [
                  MimiSegment(PanelSide.details, 'Details', count: details.count, key: const ValueKey('panel-side-details')),
                  MimiSegment(PanelSide.design, 'Design', count: fixes.shown ? fixes.count : 0, key: const ValueKey('panel-side-design')),
                ],
              ),
              if (widget.intro != null) widget.intro!,
              const SizedBox(height: 6),
              if (side == PanelSide.details) ..._detailsSide() else ..._designSide(context, t),
              _waiting(t),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _detailsSide() => [
        if (widget.whatMimiRead != null) ...[
          EventPanelSection(widget.whatMimiReadTitle),
          widget.whatMimiRead!,
          const SizedBox(height: 6),
          const EventPanelSection('The event'),
        ] else
          const SizedBox(height: 10),
        widget.details,
      ];

  List<Widget> _designSide(BuildContext context, DesignTokens t) {
    final theme = widget.rowInfo(PanelPage.theme);
    final fixes = widget.rowInfo(PanelPage.fixes);
    return [
      // THEME FIRST (owner, Sep 29 2026): the looks, one tap each, then the
      // one row that opens the rest of them.
      const EventPanelSection('Theme'),
      widget.theme,
      const SizedBox(height: 10),
      EventPanelCard(
        children: [
          _handTool(
            EventPanelRow(
              key: const ValueKey('panel-row-theme'),
              icon: Icons.tune_rounded,
              title: 'Colours, fonts and artwork',
              subtitle: theme.summary,
              onTap: () => _open(context, PanelPage.theme),
            ),
          ),
        ],
      ),
      ?widget.screens,
      // COMPONENTS SECOND: the catalogue itself – nothing to open first.
      const EventPanelSection('Components'),
      widget.components,
      const EventPanelSection('Decorate'),
      _handTool(_DecorateTiles(tokens: t, onOpen: (part) => _open(context, PanelPage.decorate, part: part))),
      // FIXES LAST, only while there are some.
      if (fixes.shown && widget.fixes != null) ...[
        EventPanelSection(fixes.count > 0 ? 'Fixes · ${fixes.count}' : 'Fixes'),
        widget.fixes!,
      ],
    ];
  }

  // A WHOLE-PAGE REWRITE owns the page while it runs (owner, Sep 29 2026):
  // the hand tools that write it wait – greyed, as the event screen greys
  // the look strip, the catalogue and the fixes it hands in. The server
  // refuses them too (`Hosting.page_locked/2`).
  Widget _handTool(Widget child) => ListenableBuilder(
        listenable: widget.svc,
        builder: (context, _) {
          final on = widget.svc.draftRewriting;
          return IgnorePointer(
            ignoring: on,
            child: AnimatedOpacity(opacity: on ? 0.4 : 1, duration: const Duration(milliseconds: 200), child: child),
          );
        },
      );

  /// What Save will do: what Mimi is still building, and the lines Save
  /// writes about the event itself (the day, the place, a setting…).
  Widget _waiting(DesignTokens t) {
    final adds = widget.svc.pendingAdds;
    String name(Map<String, dynamic> p) =>
        (p['label']?.toString().trim().isNotEmpty ?? false) ? '${p['label']}' : 'Something new';
    final building = [for (final p in adds) if (p['status'] != 'failed') name(p)];
    final failed = [for (final p in adds) if (p['status'] == 'failed') name(p)];
    final lines = widget.svc.draftFactLines;
    if (building.isEmpty && failed.isEmpty && lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (building.isNotEmpty)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 3),
                  child: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.6)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    building.length == 1
                        ? 'Adding ${addNamesInSentence(building)} – it appears when it is ready.'
                        : 'Adding ${addNamesInSentence(building)} – each appears as it is ready.',
                    style: roleStyle(TextRole.rowLine, tokens: t, house: context.house),
                  ),
                ),
              ],
            ),
          if (failed.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: building.isEmpty ? 0 : 6),
              child: Text(
                "Couldn't add ${addNamesInSentence(failed)} – try again from the desk.",
                style: roleStyle(TextRole.rowLine, tokens: t, house: context.house),
              ),
            ),
          if (lines.isNotEmpty) ...[
            if (building.isNotEmpty || failed.isNotEmpty) const SizedBox(height: 12),
            DraftFactLines(
              lines: lines,
              textColor: t.textStrong,
              mutedColor: t.textMuted,
              heading: 'Changes to the event when you save',
            ),
          ],
        ],
      ),
    );
  }

  // ── the way out, pinned under every page ───────────────────────────────

  Widget _footer({bool askFolded = false}) {
    final t = widget.tokens;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.svc, widget.busyChanges]),
      builder: (context, _) {
        final canSave = widget.svc.draftHasChanges && !widget.busy();
        // DISCARD, beside Save while something waits (owner, Sep 28 2026:
        // with the panel's close gone, it was only in the leaving question).
        // A destructive link in a form: the one red, words only.
        final canDiscard = widget.onDiscard != null && canSave;
        // ONE LINE, ALWAYS: at large text Preview drops its word and keeps
        // its ▶ (a round button with a tooltip), so Save never wraps or
        // runs off the edge.
        // With the Ask star beside it on a narrow device, Preview keeps its
        // ▶ and drops its word too, so Save never runs off the edge.
        final big = MediaQuery.textScalerOf(context).scale(14) / 14 >= 1.6 ||
            (askFolded && MediaQuery.sizeOf(context).width < 360);
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: eventPanelHairline(t, house: context.house)))),
          child: Row(
            children: [
              if (widget.onPreview != null)
                big
                    ? EventPanelCircleButton(
                        key: const ValueKey('panel-preview'),
                        icon: Icons.play_arrow_rounded,
                        tooltip: 'Preview',
                        tokens: t,
                        onPressed: widget.onPreview,
                      )
                    : FilledButton.icon(
                        key: const ValueKey('panel-preview'),
                        style: eventPanelPillStyle(t, compact: true, house: context.house),
                        onPressed: widget.onPreview,
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: const Text('Preview'),
                      ),
              if (askFolded) ...[
                const SizedBox(width: 8),
                EventPanelCircleButton(
                  key: const ValueKey('panel-ask-open'),
                  icon: Icons.auto_awesome_outlined,
                  tooltip: 'Ask Mimi',
                  tokens: t,
                  onPressed: () {
                    setState(() => _askOpen = true);
                    FunnelClient.instance.track('panel_ask_opened', buildId: widget.svc.buildId, props: {'door': 'foot'});
                  },
                ),
              ],
              const Spacer(),
              if (canDiscard) ...[
                big
                    ? IconButton(
                        key: const ValueKey('panel-discard'),
                        tooltip: 'Discard changes',
                        icon: Icon(Icons.delete_outline, color: context.house.danger),
                        onPressed: widget.onDiscard,
                      )
                    : TextButton(
                        key: const ValueKey('panel-discard'),
                        style: eventPanelLinkStyle(t, house: context.house).copyWith(
                          foregroundColor: WidgetStatePropertyAll(context.house.danger),
                        ),
                        onPressed: widget.onDiscard,
                        child: const Text('Discard'),
                      ),
                const SizedBox(width: 8),
              ],
              // THE PANEL'S ONE MAIN ACTION, in the EVENT's accent (owner, Sep
              // 27 2026: everything inside an event is the event's, host tools
              // included). It was the brand's sky blue "so it matched in every
              // event" – the reasoning that rule rules out.
              FilledButton(
                key: const ValueKey('panel-save'),
                style: eventPanelPrimaryStyle(t, height: 38, house: context.house).copyWith(
                  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 20)),
                ),
                onPressed: canSave ? widget.onSave : null,
                child: const Text('Save'),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── the handle, on a device ─────────────────────────────────────────────

  // THE PANEL'S TOP EDGE: drag it up or down; it lets go on the nearest of
  // the side's own height, half and most. A tap (or a screen reader's
  // activate) steps through the three.
  Widget _handle(double screen, double own, double share, PanelSide side) {
    final stops = <double>{own, _kHalf, _kMost}.toList()..sort();
    String nameOf(double s) => s == own ? 'own' : (s == _kHalf ? 'half' : 'most');

    void settle(double to, String how) {
      setState(() {
        _dragShare = null;
        if (to == own) {
          _chosen.remove(side);
        } else {
          _chosen[side] = to;
        }
      });
      FunnelClient.instance.track('make_it_yours_resized', buildId: widget.svc.buildId, props: {
        'to': nameOf(to),
        'side': side.name,
        'how': how,
      });
    }

    double nearest(double s) => stops.reduce((a, b) => (a - s).abs() <= (b - s).abs() ? a : b);
    final at = nearest(share);
    final next = stops[(stops.indexOf(at) + 1) % stops.length];
    return Semantics(
      button: true,
      label: 'Resize the panel',
      onTapHint: next > at ? 'Make it taller' : 'Make it smaller',
      child: GestureDetector(
        key: const ValueKey('panel-handle'),
        behavior: HitTestBehavior.opaque,
        onTap: () => settle(next, 'tap'),
        onVerticalDragUpdate: (d) => setState(() {
          final from = _dragShare ?? share;
          _dragShare = (from - d.delta.dy / screen).clamp(stops.first, 0.92);
        }),
        onVerticalDragEnd: (d) {
          final s = _dragShare ?? share;
          // A flick goes one stop in its direction; a slow drag to the nearest.
          final v = d.primaryVelocity ?? 0;
          final to = v < -400
              ? stops.firstWhere((x) => x > s + 0.01, orElse: () => stops.last)
              : v > 400
                  ? stops.lastWhere((x) => x < s - 0.01, orElse: () => stops.first)
                  : nearest(s);
          settle(to, 'drag');
        },
        child: SizedBox(
          height: 18,
          child: Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: eventPanelHairline(widget.tokens, house: context.house),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── the bar, folded on a device ─────────────────────────────────────────

  void _fold(bool fold) {
    if (fold) _askOpen = false;
    widget.onFold?.call(fold);
    FunnelClient.instance.track('make_it_yours_folded', buildId: widget.svc.buildId, props: {'to': fold ? 'bar' : 'open'});
  }

  Widget _bar() {
    final t = widget.tokens;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.svc, widget.busyChanges]),
      builder: (context, _) {
        final big = MediaQuery.textScalerOf(context).scale(14) / 14 >= 1.6;
        final waiting = widget.svc.draftHasChanges;
        final n = widget.pendingCount;
        // The short line at large text: a bar the host folds to SEE their
        // event cannot be half of it.
        final said = (widget.replyLine?.call() ?? '').trim();
        final line = big
            ? (waiting ? 'Changes waiting' : said.isNotEmpty ? said : n > 0 ? '$n to look at' : 'Tap to open')
            : waiting
                ? 'Changes waiting – guests see them once you save'
                : said.isNotEmpty
                    ? said
                    : n > 0
                        ? '$n ${n == 1 ? 'thing' : 'things'} to look at – tap to open'
                        : 'Your details and design – tap to open';
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Material(
              color: t.surface,
              elevation: 10,
              shadowColor: Colors.black26,
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _fold(false),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                  child: Row(
                    children: [
                      const MimiStar(size: 26),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Folded, the panel is a row: a row's two lines.
                            Text('Make it yours', style: roleStyle(TextRole.rowTitle, tokens: t, color: t.textStrong, house: context.house)),
                            const SizedBox(height: 1),
                            Text(
                              line,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: roleStyle(TextRole.rowLine, tokens: t, house: context.house),
                            ),
                          ],
                        ),
                      ),
                      if (!big) ...[
                        const SizedBox(width: 6),
                        // Save when something is waiting – the bar's one job
                        // then – else Open.
                        waiting
                            ? FilledButton(
                                key: const ValueKey('panel-bar-save'),
                                onPressed: widget.busy() ? null : widget.onSave,
                                style: eventPanelPrimaryStyle(t, compact: true, house: context.house),
                                child: const Text('Save'),
                              )
                            : FilledButton(
                                style: eventPanelPillStyle(t, compact: true, house: context.house),
                                onPressed: () => _fold(false),
                                child: const Text('Open'),
                              ),
                      ],
                      IconButton(
                        tooltip: 'Close',
                        icon: Icon(Icons.close, size: 18, color: t.textMuted),
                        visualDensity: VisualDensity.compact,
                        onPressed: widget.onClose,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // FOLDED ON A DEVICE: the bar, so the host can look at – and edit – their
    // event. The stack stays alive under it (the page the host was on, a
    // half-typed field), so opening again puts them back where they were.
    final foldedNow = !widget.docked && widget.folded;

    // A DEVICE PANEL, CAPPED FROM THE OUTSIDE. Details – the name, When,
    // Where, Who – is most of the screen: a setting doesn't need the page in
    // view. DESIGN IS A THIRD (owner, Oct 1 2026, journey 10): the look is
    // judged on the page, and at 62% the host designed blind, folding and
    // unfolding for every pick. Every page opened from Design (colours, fonts,
    // artwork, a picture, the components) keeps the third, and scrolls. Never
    // under [_kDesignFloor]: the panel's own title, the Ask box and the Save
    // row need about 260 points, so on a small device (640 tall) a third
    // left nothing to scroll. From about 900 tall it is a true third. At large text the cap gives way to the
    // content (a guard the host has to scroll to find is not a guard).
    //
    // THE HOST CAN DRAG IT (Journeys 17 and 21): the handle on its top edge
    // takes it to half or most of the screen and back, per side, and the
    // height stays while the event is open.
    final size = MediaQuery.sizeOf(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final side = widget.side.value;
    final design = side == PanelSide.design;
    final own = design ? (math.max(size.height / 3, _kDesignFloor) / size.height).clamp(0.0, 0.72) : 0.72;
    final share = scale >= 1.6 ? 0.94 : (_dragShare ?? _chosen[side] ?? own);

    // The Ask line folds into the foot only where room is scarcest: Design,
    // on a device, at its own small height – and never once opened.
    final askFolded = !widget.docked && design && scale < 1.6 && !_askOpen && share < _kHalf - 0.01;

    final panel = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: EventPanelEmbed(
            tokens: widget.tokens,
            closeButton: !widget.docked,
            navigatorKey: _nav,
            observers: [_observer],
            close: ([_]) => widget.onClose(),
            root: _home,
          ),
        ),
        // ASK MIMI, PINNED AT THE FOOT (owner, Sep 29 2026) – one line, like a
        // chat box, under every page of the panel: the second door beside
        // whatever the host is changing by hand. Kept mounted when folded
        // into the foot's star, so a half-typed ask is still there.
        Offstage(
          offstage: askFolded,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: eventPanelHairline(widget.tokens, house: context.house)))),
            child: widget.ask,
          ),
        ),
        _footer(askFolded: askFolded),
      ],
    );

    if (widget.docked) return Material(color: widget.tokens.surface, child: panel);

    return Stack(
      children: [
        Offstage(
          offstage: foldedNow,
          child: TickerMode(
            enabled: !foldedNow,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: SizedBox(
                  height: size.height * share,
                  child: Material(
                    color: widget.tokens.surface,
                    elevation: 12,
                    shadowColor: Colors.black26,
                    borderRadius: BorderRadius.circular(18),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (scale < 1.6) _handle(size.height, own.toDouble(), share.toDouble(), side),
                        Expanded(child: panel),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (foldedNow) _bar(),
      ],
    );
  }
}

/// DECORATE'S THREE DOORS on the Design side: each opens the Decorate page
/// at its own part.
class _DecorateTiles extends StatelessWidget {
  const _DecorateTiles({required this.tokens, required this.onOpen});

  final DesignTokens tokens;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    Widget tile(String part, IconData icon, String label) => Expanded(
          child: Material(
            color: eventPanelCardColor(t, house: context.house),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: eventPanelHairline(t, house: context.house)),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: ValueKey('decorate-tile-$part'),
              onTap: () => onOpen(part),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 22, color: eventPanelInk(t, house: context.house)),
                    const SizedBox(height: 4),
                    Text(label, textAlign: TextAlign.center, style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house)),
                  ],
                ),
              ),
            ),
          ),
        );
    return Row(
      children: [
        tile('stickers', Icons.add_reaction_outlined, 'Stickers'),
        const SizedBox(width: 8),
        tile('words', Icons.title_rounded, 'Words'),
        const SizedBox(width: 8),
        tile('pictures', Icons.image_outlined, 'Pictures'),
      ],
    );
  }
}

/// UNDO · REDO · EDIT HISTORY – one button (owner, Sep 26 2026: "make it one
/// button that gives those three options"). A dot on it while something is
/// waiting, so the question "is there anything to save?" has its yes in the
/// top line as well as on Save.
class _HistoryButton extends StatelessWidget {
  const _HistoryButton({required this.svc, required this.tokens, required this.onHistory});

  final BuildChannelService svc;
  final DesignTokens tokens;
  final VoidCallback onHistory;

  void _track(String op) =>
      FunnelClient.instance.track('panel_history', buildId: svc.buildId, props: {'op': op});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) => PopupMenuButton<String>(
        key: const ValueKey('panel-history'),
        tooltip: 'Undo, redo and history',
        position: PopupMenuPosition.under,
        onSelected: (op) {
          _track(op);
          switch (op) {
            case 'undo':
              svc.draftUndo();
            case 'redo':
              svc.draftRedo();
            case 'history':
              onHistory();
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem(
            value: 'undo',
            enabled: svc.draftCanUndo,
            child: const ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.undo_rounded), title: Text('Undo')),
          ),
          PopupMenuItem(
            value: 'redo',
            enabled: svc.draftCanRedo,
            child: const ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.redo_rounded), title: Text('Redo')),
          ),
          const PopupMenuItem(
            value: 'history',
            child: ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: Icon(Icons.history_rounded), title: Text('Edit history')),
          ),
        ],
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(color: eventPanelGround(tokens, house: context.house), shape: BoxShape.circle),
              child: Icon(Icons.history_rounded, size: 19, color: eventPanelInk(tokens, house: context.house)),
            ),
            if (svc.draftHasChanges)
              Positioned(
                right: 1,
                top: 1,
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: tokens.accent,
                    shape: BoxShape.circle,
                    border: Border.all(color: tokens.surface, width: 1.5),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Which page of the panel's stack is showing.
class _PageObserver extends NavigatorObserver {
  _PageObserver(this.onPage);

  final ValueChanged<PanelPage?> onPage;

  PanelPage? _of(Route<dynamic>? route) {
    final name = route?.settings.name;
    for (final p in PanelPage.values) {
      if (p.name == name) return p;
    }
    return null;
  }

  PanelPage? _last;

  // A sub-page of a row (a Settings section, and anything it opens) keeps the
  // row's page; only the first screen clears it.
  void _set(Route<dynamic>? top, Route<dynamic>? below) {
    final page = top?.isFirst == true ? null : (_of(top) ?? _of(below) ?? _last);
    _last = page;
    WidgetsBinding.instance.addPostFrameCallback((_) => onPage(page));
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(route, previousRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(previousRoute, null);
}
