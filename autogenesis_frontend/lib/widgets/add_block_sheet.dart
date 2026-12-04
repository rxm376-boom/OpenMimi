import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import '../services/build_channel_service.dart';
import 'event_panel.dart';
import 'mimi_panel_theme.dart';
import 'mimi_star.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// EDIT-MODE ADD PALETTE — "what can I add here?"
///
/// Tap a recipe to insert it, including its data and actions, in one draft
/// edit. Recipes with a Mimi prompt also offer a separate customize button.
///
/// The catalog itself is server-sent (`list_insert_templates`) so this sheet
/// can never offer something the server would refuse. Mimi chrome styling —
/// this is platform tooling, not app canvas.
Future<void> showAddBlockSheet({
  required BuildContext context,
  required BuildChannelService svc,
  required void Function(String templateId) onInsert,
  required void Function(Map<String, dynamic> template) onMimi,
  /// Adding inside a platform part's slot (COMPONENT-CONTRACT-PLAN §4): only
  /// the blocks the server marked as display blocks (`slot`).
  bool slotOnly = false,
  VoidCallback? onSavedSections,
  /// The event's palette. Inside an event the sheet wears it, as the Add dock
  /// does (walk, Journey 35: white house tiles over a dark moss page).
  DesignTokens? tokens,
}) {
  final t = tokens ?? EventPanel.ambientTokens;
  final palette = t == null ? context.house : HousePalette.fromEvent(t);
  Widget themed(Widget child) =>
      t == null ? child : HouseColors(palette: palette, child: Theme(data: eventPanelTheme(t), child: child));
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: palette.ground,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => themed(SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: svc.listInsertTemplates(),
          builder: (ctx, snap) {
            final all = svc.placeableHere(snap.data ?? const <Map<String, dynamic>>[]);
            final templates = slotOnly ? [for (final t in all) if (t['slot'] == true) t] : all;
            if (!snap.hasData) {
              return const SizedBox(
                height: 160,
                child: Center(
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: MimiBrand.skyBlue,
                  ),
                ),
              );
            }
            if (templates.isEmpty) {
              return const SizedBox(
                height: 120,
                child: Center(
                  child: Text("Couldn't load the palette – try again."),
                ),
              );
            }

            return AddBlockPalette(
              templates: templates,
              onSavedSections: slotOnly || onSavedSections == null ? null : () {
                Navigator.pop(ctx);
                onSavedSections();
              },
              onInsert: (id) {
                Navigator.pop(ctx);
                onInsert(id);
              },
              onMimi: slotOnly ? null : (t) {
                Navigator.pop(ctx);
                onMimi(t);
              },
            );
          },
        ),
      ),
    )),
  );
}

/// The sheet's body: the catalog by group, and — for a part that comes in
/// READY DESIGNS (COMPONENT-CONTRACT-PLAN §6) — the looks to pick from.
///
/// A palette entry may carry `designs: [{id, label, hint}]`, default first.
/// Tapping such a tile opens the picker in place; picking a look sends THAT
/// look's template id down the ordinary insert path, which is all a design
/// is on the server — another recipe. An entry with no `designs` (or only
/// one) inserts on tap exactly as it always has.
class AddBlockPalette extends StatefulWidget {
  const AddBlockPalette({
    super.key,
    required this.templates,
    required this.onInsert,
    required this.onMimi,
    this.onSavedSections,
  });

  final List<Map<String, dynamic>> templates;
  final VoidCallback? onSavedSections;
  final void Function(String templateId) onInsert;
  final void Function(Map<String, dynamic> template)? onMimi;

  /// The looks a palette entry offers, in the server's order. Malformed rows
  /// are dropped rather than drawn as blank choices.
  static List<Map<String, dynamic>> designsOf(Map<String, dynamic> template) {
    final raw = template['designs'];
    if (raw is! List) return const [];
    return [
      for (final d in raw)
        if (d is Map && '${d['id'] ?? ''}'.isNotEmpty && '${d['label'] ?? ''}'.isNotEmpty)
          Map<String, dynamic>.from(d),
    ];
  }

  @override
  State<AddBlockPalette> createState() => _AddBlockPaletteState();
}

class _AddBlockPaletteState extends State<AddBlockPalette> {
  /// The entry whose looks are showing, or null for the catalog.
  Map<String, dynamic>? _picking;

  void _tap(Map<String, dynamic> t) {
    if (AddBlockPalette.designsOf(t).length > 1) {
      setState(() => _picking = t);
      return;
    }
    widget.onInsert('${t['id']}');
  }

  @override
  Widget build(BuildContext context) {
    final picking = _picking;
    if (picking != null) {
      return SingleChildScrollView(
        child: _DesignPicker(
          template: picking,
          designs: AddBlockPalette.designsOf(picking),
          onBack: () => setState(() => _picking = null),
          onPick: widget.onInsert,
        ),
      );
    }

    // Preserve the server's group order.
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final t in widget.templates) {
      groups.putIfAbsent('${t['group'] ?? 'More'}', () => []).add(t);
    }

    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const MimiPanelTitle(
            title: 'Add to your event',
            icon: Icons.add_circle_outline,
            fontSize: MimiType.section,
          ),
          if (widget.onSavedSections != null)
            MimiLink(label: 'Saved sections', onPressed: widget.onSavedSections!),
          const SizedBox(height: 4),
          for (final entry in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.only(top: 14, bottom: 8),
              child: RoleLabel(entry.key),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final t in entry.value)
                  RecipeTileActions(
                    template: t,
                    onCustomize: widget.onMimi,
                    child: _TemplateTile(template: t, onTap: () => _tap(t)),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// "Which look?" — the part's name as the section title, one line on what
/// happens next, and a row per look (its name and what makes it different).
class _DesignPicker extends StatelessWidget {
  const _DesignPicker({
    required this.template,
    required this.designs,
    required this.onBack,
    required this.onPick,
  });

  final Map<String, dynamic> template;
  final List<Map<String, dynamic>> designs;
  final VoidCallback onBack;
  final void Function(String templateId) onPick;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            MimiCircleButton(
              icon: Icons.arrow_back,
              tooltip: 'Back',
              onCard: true,
              onPressed: onBack,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: MimiHeading('${template['label'] ?? template['id']}'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Pick a look – you can change the words and pictures after.',
          style: TextStyle(fontSize: MimiType.rowLine, color: context.house.muted),
        ),
        const SizedBox(height: 12),
        MimiCard.rows(
          rows: [
            for (final d in designs)
              MimiRow(
                icon: paletteIcon(template['icon']),
                title: '${d['label']}',
                subtitle: '${d['hint'] ?? ''}'.isEmpty ? null : '${d['hint']}',
                onTap: () => onPick('${d['id']}'),
              ),
          ],
        ),
      ],
    );
  }
}

/// Server icon names → local icons; unknown names degrade to a neutral tile
/// glyph, never a crash (the catalog is allowed to grow ahead of the client —
/// and it had: `star`, `playlist_add`, `linear_scale` and `storefront` were
/// all shipping as the fallback glyph because the palette grew and this map
/// didn't).
///
/// Shared with the add DOCK, which renders the same catalog as a draggable
/// tray. One map, so the two surfaces can't disagree about what a template
/// looks like.
const _paletteIcons = <String, IconData>{
  // Text
  'title': Icons.title,
  'notes': Icons.notes,
  'article': Icons.article_outlined,
  'short_text': Icons.short_text,
  'info': Icons.info_outline,
  'campaign': Icons.campaign_outlined,
  'flag': Icons.flag_outlined,
  'code': Icons.code,
  'quiz': Icons.quiz_outlined,
  // Media
  'image': Icons.image_outlined,
  'branding_watermark': Icons.branding_watermark_outlined,
  'account_circle': Icons.account_circle_outlined,
  'photo_library': Icons.photo_library_outlined,
  'dashboard_customize': Icons.dashboard_customize_outlined,
  'play_circle': Icons.play_circle_outline,
  'music_note': Icons.music_note_outlined,
  'album': Icons.album_outlined,
  'auto_stories': Icons.auto_stories_outlined,
  // Layout
  'horizontal_rule': Icons.horizontal_rule,
  'height': Icons.height,
  'crop_square': Icons.crop_square,
  'view_column': Icons.view_column_outlined,
  'view_week': Icons.view_week_outlined,
  'segment': Icons.segment,
  'gradient': Icons.gradient,
  'select_all': Icons.select_all,
  'expand_more': Icons.expand_more,
  'wallpaper': Icons.wallpaper_outlined,
  'vertical_split': Icons.vertical_split_outlined,
  // Data
  'trending_up': Icons.trending_up,
  'leaderboard': Icons.leaderboard_outlined,
  'list_alt': Icons.list_alt_outlined,
  'linear_scale': Icons.linear_scale,
  'speed': Icons.speed_outlined,
  'percent': Icons.percent,
  'event': Icons.event_outlined,
  'qr_code': Icons.qr_code_2,
  'sell': Icons.sell_outlined,
  'timeline': Icons.timeline_outlined,
  'list': Icons.list,
  'table_chart': Icons.table_chart_outlined,
  'bar_chart': Icons.bar_chart,
  'edit_note': Icons.edit_note,
  // Social
  'emoji_emotions': Icons.emoji_emotions_outlined,
  'star': Icons.star_outline_rounded,
  'playlist_add': Icons.playlist_add,
  'draw': Icons.draw_outlined,
  'help_outline': Icons.help_outline,
  'flag_circle': Icons.flag_circle_outlined,
  'share': Icons.share_outlined,
  'storefront': Icons.storefront_outlined,
  // Play
  'timer': Icons.timer_outlined,
  'fitness_center': Icons.fitness_center,
  'calculate': Icons.calculate_outlined,
  'casino': Icons.casino_outlined,
  'rotate_right': Icons.rotate_right,
  'grid_3x3': Icons.grid_3x3,
  'grid_on': Icons.grid_on,
  'extension': Icons.extension_outlined,
  'psychology': Icons.psychology_outlined,
  'style': Icons.style_outlined,
  'apps': Icons.apps,
  // Interactive
  'smart_button': Icons.smart_button,
  'how_to_vote': Icons.how_to_vote_outlined,
  // Event (the events audit, Sep 12 2026)
  'how_to_reg': Icons.how_to_reg_outlined,
  'event_available': Icons.event_available_outlined,
  'payments': Icons.payments_outlined,
  'shopping_basket': Icons.shopping_basket_outlined,
  'restaurant_menu': Icons.restaurant_menu,
  'schedule': Icons.schedule,
  'date_range': Icons.date_range_outlined,
  'place': Icons.place_outlined,
  'groups': Icons.groups_outlined,
  'call_split': Icons.call_split,
  'pending_actions': Icons.pending_actions_outlined,
  'event_seat': Icons.event_seat_outlined,
  'checklist': Icons.checklist,
  'map': Icons.map_outlined,
  'wb_sunny': Icons.wb_sunny_outlined,
  'emoji_events': Icons.emoji_events_outlined,
  'account_tree': Icons.account_tree_outlined,
};

/// Resolve a server-sent icon name. An unknown name is expected rather than
/// exceptional — the server owns the catalog and may ship a new template to a
/// client that predates it.
IconData paletteIcon(Object? name) =>
    _paletteIcons['${name ?? ''}'] ?? Icons.widgets_outlined;

/// Keeps the primary tap and drag on the recipe itself. A separate touch
/// target opens its optional prompt in the existing Mimi composer.
class RecipeTileActions extends StatelessWidget {
  const RecipeTileActions({
    super.key,
    required this.template,
    required this.onCustomize,
    required this.child,
  });

  final Map<String, dynamic> template;
  final void Function(Map<String, dynamic>)? onCustomize;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final stub = template['prompt_stub'];
    if (template['tier'] != 'instant' || onCustomize == null || stub is! String || stub.trim().isEmpty) {
      return child;
    }
    return Stack(
      children: [
        child,
        PositionedDirectional(
          top: 0,
          end: 0,
          child: IconButton(
            tooltip: 'Customize ${template['label']} with Mimi',
            constraints: const BoxConstraints.tightFor(width: 40, height: 40),
            padding: EdgeInsets.zero,
            icon: const MimiStar(size: 20),
            onPressed: () => onCustomize!(template),
          ),
        ),
      ],
    );
  }
}

class _TemplateTile extends StatelessWidget {
  final Map<String, dynamic> template;
  final VoidCallback onTap;

  const _TemplateTile({required this.template, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final icon = paletteIcon(template['icon']);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 104,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
        decoration: BoxDecoration(
          color: context.house.card,
          border: Border.all(color: context.house.hairline),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 22, color: context.house.text),
            const SizedBox(height: 6),
            Text(
              '${template['label'] ?? template['id']}',
              // Two lines, as in the dock: "Song, playlist or video" and
              // "When's everyone free" are real names, not ones to ellipsize.
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: MimiType.caption,
                fontWeight: FontWeight.w600,
                color: context.house.text,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
