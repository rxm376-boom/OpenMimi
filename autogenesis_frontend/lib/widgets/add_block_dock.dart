import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../renderer/drag_drop.dart';
import '../services/build_channel_service.dart';
import 'add_block_sheet.dart';
import 'event_panel.dart';
import 'mimi_wordmark.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// EDIT-MODE ADD DOCK — the palette as a persistent tray instead of a modal.
///
/// The sheet this sits beside ([showAddBlockSheet]) answers "put something in
/// THIS slot": the owner has already tapped a specific gap, the palette opens
/// over the app, and the pick lands where they pointed. That flow is precise
/// and it stays.
///
/// This one answers the other half — "I want to add things", with no slot
/// decided yet. A modal can't serve that, because the moment the palette
/// covers the canvas the owner can no longer see where anything would go. So
/// the dock is a tray: it takes a strip above the edit bar, leaves the app
/// visible, and its tiles are draggable straight onto the canvas, where the
/// drop line shows the destination before the finger lifts. Tapping a tile is
/// still supported and appends to the end of the screen — a drag is a
/// commitment, and a first-time owner shouldn't have to make one to find out
/// what a Callout looks like.
///
/// Recipes also offering Mimi keep their customize button outside the draggable tile.
class AddBlockDock extends StatefulWidget {
  final BuildChannelService svc;

  /// Tokens for the drag ghost. The ghost mounts in the ROOT overlay, outside
  /// every TokenScope in the app, so it has to carry its own.
  final DesignTokens tokens;

  /// Tap-to-append: the template lands at the end of the current screen.
  final void Function(String templateId) onTapInsert;

  /// Hands the chosen customization prompt to the edit bar.
  final void Function(Map<String, dynamic> template) onMimi;

  /// The strip's close. Null draws none: in Make it yours the tray is a page
  /// of the panel, and back is the way out (ONE-PANEL-PLAN §2).
  final VoidCallback? onClose;

  /// VERTICAL: the tray standing in the right-hand edit column on a wide
  /// window, filling it top to bottom — groups wrap, tiles form a grid, and
  /// there is no close (the panel's back is the way out).
  final bool vertical;

  /// Above the tiles, in the same scroll: Make it yours' "Add to it" page
  /// puts Mimi's ideas for the page here, first (ONE-PANEL-PLAN §2).
  final Widget? lead;

  /// INLINE: the catalogue as one section of Make it yours' Design side
  /// ("Components", owner Sep 29 2026) – the vertical tray's groups and
  /// grid, laid out in the side's own scroll instead of a scroll of its own.
  final bool inline;
  final VoidCallback? onSavedSections;

  const AddBlockDock({
    super.key,
    required this.svc,
    required this.tokens,
    required this.onTapInsert,
    required this.onMimi,
    this.onClose,
    this.vertical = false,
    this.lead,
    this.inline = false,
    this.onSavedSections,
  });

  @override
  State<AddBlockDock> createState() => _AddBlockDockState();
}

class _AddBlockDockState extends State<AddBlockDock> {
  late Future<List<Map<String, dynamic>>> _templates;
  String? _group;

  @override
  void initState() {
    super.initState();
    // Cached in the service for the session, so reopening the dock is free.
    _templates = widget.svc.listInsertTemplates();
  }

  // Inside an event, so in the EVENT'S colours (HOUSE-PALETTE-PLAN, the
  // event wall): the house pieces below read the event's palette.
  @override
  Widget build(BuildContext context) =>
      HouseColors(palette: HousePalette.fromEvent(widget.tokens), child: Builder(builder: _build));

  Widget _build(BuildContext context) {
    final column = widget.vertical || widget.inline;
    return Material(
      color: column ? Colors.transparent : context.house.ground,
      child: DecoratedBox(
        decoration: column
            ? const BoxDecoration()
            : BoxDecoration(
                border: Border(top: BorderSide(color: context.house.hairline)),
              ),
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _templates,
          builder: (context, snap) {
            if (!snap.hasData) {
              return const SizedBox(
                height: 132,
                child: Center(
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: MimiBrand.skyBlue,
                  ),
                ),
              );
            }
            final all = widget.svc.placeableHere(snap.data ?? const <Map<String, dynamic>>[]);
            if (all.isEmpty) {
              return const SizedBox(
                height: 108,
                child: Center(
                  child: Text("Couldn't load the palette – try again."),
                ),
              );
            }

            // Server order is the curated order, so the groups come out in
            // the order the catalog meant them, and the first one is the
            // default tab.
            final groups = <String>[];
            for (final t in all) {
              final g = '${t['group']}';
              if (g.isNotEmpty && !groups.contains(g)) groups.add(g);
            }
            final active = _group ?? (groups.isEmpty ? '' : groups.first);
            final shown = all
                .where((t) => '${t['group']}' == active)
                .toList(growable: false);

            Widget tile(Map<String, dynamic> t) => RecipeTileActions(
              template: t,
              onCustomize: widget.onMimi,
              child: _DockTile(template: t, tokens: widget.tokens, onTap: () => widget.onTapInsert('${t['id']}')),
            );

            if (column) {
              final children = <Widget>[
                  if (widget.lead != null) widget.lead!,
                  if (widget.onSavedSections != null)
                    Align(alignment: Alignment.centerLeft, child: MimiLink(label: 'Saved sections', onPressed: widget.onSavedSections!)),
                  Text(
                    'Drag onto your event, or tap to add at the end',
                    style: TextStyle(
                      fontSize: MimiType.rowLine,
                      fontWeight: FontWeight.w600,
                      color: context.house.muted,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final g in groups)
                        _GroupChip(
                          label: g,
                          selected: g == active,
                          tokens: widget.tokens,
                          onTap: () => setState(() => _group = g),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final t in shown)
                        tile(t),
                    ],
                  ),
                ];
              if (widget.inline) {
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: children);
              }
              return ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 20), children: children);
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.lead != null) widget.lead!,
                _header(context),
                SizedBox(
                  height: 34,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: groups.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 6),
                    itemBuilder: (_, i) => _GroupChip(
                      label: groups[i],
                      selected: groups[i] == active,
                      tokens: widget.tokens,
                      onTap: () => setState(() => _group = groups[i]),
                    ),
                  ),
                ),
                SizedBox(
                  height: math.max(104, _DockTile.heightFor(context) + 18),
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                    itemCount: shown.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) => tile(shown[i]),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _header(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 10, 6, 2),
    child: Row(
      children: [
        Icon(
          Icons.add_circle_outline,
          size: 15,
          color: context.house.text,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Drag onto your event, or tap to add at the end',
            style: TextStyle(
              fontSize: MimiType.caption,
              fontWeight: FontWeight.w600,
              color: context.house.muted,
            ),
          ),
        ),
        if (widget.onSavedSections != null)
          IconButton(tooltip: 'Saved sections', icon: const Icon(Icons.bookmarks_outlined), onPressed: widget.onSavedSections),
        if (widget.onClose != null)
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            tooltip: 'Close',
            icon: Icon(Icons.close_rounded, color: context.house.muted),
            onPressed: widget.onClose,
          )
        else
          const SizedBox(height: 36),
      ],
    ),
  );
}

/// A group of the catalogue. IN THE EVENT'S COLOURS (Sep 29 2026): the
/// panel's pill ground, and the event's accent for the one picked. It was a
/// fixed white chip with the event's ink on it – white on white on a dark
/// event – and the brand's sky blue for the picked one.
class _GroupChip extends StatelessWidget {
  final String label;
  final bool selected;
  final DesignTokens tokens;
  final VoidCallback onTap;

  const _GroupChip({
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(20),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: selected ? tokens.accent : eventPanelGround(tokens, house: context.house),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: MimiType.caption,
          fontWeight: FontWeight.w700,
          color: selected ? tokens.onAccent : eventPanelInk(tokens, house: context.house),
        ),
      ),
    ),
  );
}

class _DockTile extends StatelessWidget {
  final Map<String, dynamic> template;
  final DesignTokens tokens;
  final VoidCallback onTap;

  const _DockTile({
    required this.template,
    required this.tokens,
    required this.onTap,
  });

  static double heightFor(BuildContext context) {
    final twoLines = MediaQuery.textScalerOf(context).scale(MimiType.caption) * 1.15 * 2;
    // Include both borders and a pixel for web font rounding.
    return 10 + 21 + 6 + twoLines.ceilToDouble() + 10 + 3;
  }

  @override
  Widget build(BuildContext context) {
    final icon = paletteIcon(template['icon']);
    final label = '${template['label'] ?? template['id']}';

    // IN THE EVENT'S COLOURS (Sep 29 2026): the panel's card and hairline,
    // like every card beside it. It was a fixed white tile with the event's
    // ink on it – white on white on a dark event.
    final tile = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 92,
        height: heightFor(context),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: eventPanelCardColor(tokens, house: context.house),
          border: Border.all(color: eventPanelHairline(tokens, house: context.house)),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 21, color: eventPanelInk(tokens, house: context.house)),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: MimiType.caption,
                height: 1.15,
                fontWeight: FontWeight.w600,
                color: eventPanelInk(tokens, house: context.house),
              ),
            ),
          ],
        ),
      ),
    );

    return LongPressDraggable<PaletteDragPayload>(
      data: PaletteDragPayload(
        templateId: '${template['id']}',
        label: label,
      ),
      // Short delay rather than the 500ms default: the tray is a deliberate
      // "I am adding something" mode, so the owner is already committed, and
      // a half-second wait on every tile reads as an unresponsive palette.
      delay: const Duration(milliseconds: 140),
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: DragGhost(
        label: label,
        icon: paletteIcon(template['icon']),
        tokens: tokens,
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: tile),
      child: tile,
    );
  }
}
