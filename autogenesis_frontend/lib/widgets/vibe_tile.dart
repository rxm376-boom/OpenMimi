// VIBE TILE — one preset, shown as the event itself: the real AST through
// the renderer with that preset's tokens, scaled to a phone-wide thumbnail.
// Shared by the Looks strip (after a build lands) and the edit-mode Look
// sheet's presets row, so "what will it look like" is answered the same way
// in both places and neither drifts into colour dots.
//
// SAVED LOOKS draw through this too: a host's own look is a theme map and a
// name, exactly what a preset is, so it passes [label] instead of relying on
// the id, a [mark] when it is the look new events start in, and the ways into
// its menu ([onLongPress], and [onMore] for a mouse, a keyboard or a screen
// reader, which cannot long-press).

import 'package:flutter/material.dart';

import '../renderer/ast_renderer.dart';
import '../renderer/design_tokens.dart';
import 'motif_background.dart';
import 'page_artwork.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

class VibeTile extends StatelessWidget {
  const VibeTile({
    super.key,
    required this.id,
    required this.theme,
    required this.ast,
    required this.state,
    required this.selected,
    required this.onTap,
    this.width = 104,
    this.height = 156,
    this.label,
    this.mark,
    this.onLongPress,
    this.onMore,
    this.moreTooltip,
    this.event,
    this.pageTheme,
  });

  /// THE EVENT'S OWN PICTURE IN THE TILE (Journey 17: every tile was a
  /// gradient, "eight ways to throw the photo away"). Given (the build
  /// payload), the tile draws the look over the event's cover or drawing,
  /// exactly as Save would show it; null draws the look on its own (a saved
  /// look away from any event).
  final Map? event;

  /// The theme the page would wear with this look on (the event's current
  /// theme with the look's merged over it), so light or dark is decided as
  /// the page decides it: the cover's tone, unless the host set Mode
  /// (`eventBrightness`). Null: the look's own.
  final Map<String, dynamic>? pageTheme;

  final String id;
  final Map<String, dynamic> theme;
  final Map<String, dynamic> ast;
  final Map<String, dynamic> state;
  final bool selected;
  final VoidCallback onTap;
  final double width;
  final double height;

  /// The words under the tile. Null = the preset id, spaced.
  final String? label;

  /// A short second line under the label ("New events").
  final String? mark;

  final VoidCallback? onLongPress;

  /// A "…" button on the tile's corner. Null draws none.
  final VoidCallback? onMore;
  final String? moreTooltip;

  @override
  Widget build(BuildContext context) {
    final mode = '${theme['mode'] ?? 'light'}';
    final event = this.event;
    final brightness = event != null
        ? eventBrightness(context, pageTheme ?? theme, event)
        : mode == 'dark'
            ? Brightness.dark
            : (mode == 'auto' ? MediaQuery.platformBrightnessOf(context) : Brightness.light);
    final tokens = DesignTokens.fromThemeBlock(theme, brightness);
    final themed = <String, dynamic>{...ast, 'theme': theme};
    final label = this.label ?? id.replaceAll('-', ' ');
    final mark = this.mark;

    return Semantics(
      button: true,
      selected: selected,
      label: mark == null ? label : '$label, $mark',
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: width,
          height: height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? context.house.text : context.house.hairline,
              width: selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // The real first screen, scaled down: a phone-wide layout so the
              // tile reads like the device will, never a squeezed reflow.
              IgnorePointer(
                child: FittedBox(
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox(
                    width: 360,
                    height: 540,
                    child: ColoredBox(
                      color: tokens.bg,
                      // RENDER-PLAN part 4: the page is laid out as the event
                      // page lays it out — in a scroll view, so as tall as it
                      // is — and the tile shows its top. Pinned to 540 it
                      // overflowed by thousands of pixels in every tile.
                      // THE LOOK, NOT THE ARTWORK (walk, Sep 22 2026). A
                      // tile drawn INSIDE the page – the "Make it yours"
                      // strip – inherited the page's MotifScope, so its band
                      // became a masthead over the event's picture, while the
                      // theme sheet's tiles, on their own route, drew the
                      // plain look. An empty scope makes both draw the same
                      // thing: the preset's colours on the event's own words.
                      //
                      // And a thumbnail does not animate. The band's entrance
                      // fade stuck at nothing in that strip on the web, so
                      // every tile showed a blank band until something redrew
                      // it; `_EntranceFade` starts finished with animations
                      // off.
                      //
                      // Given the event, both doors draw it over the event's
                      // own artwork instead (Journey 17) – the same thing in
                      // both places again, and the picture the host chose.
                      // Still, whichever it draws: the artwork's drift and
                      // effect never move in a thumbnail.
                      child: MediaQuery(
                        data: MediaQuery.of(context).copyWith(disableAnimations: true),
                        child: () {
                          final page = SingleChildScrollView(
                            physics: const NeverScrollableScrollPhysics(),
                            child: AstRenderer(
                              ast: themed,
                              state: state,
                              tokens: tokens,
                              pageMaxWidthOverride: 360,
                            ),
                          );
                          if (event == null) return MotifScope(hero: null, motif: null, child: page);
                          return PageArtwork(event: event, tokens: tokens, theme: pageTheme ?? theme, children: [page]);
                        }(),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ExcludeSemantics(
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(8, 5, 8, 6),
                    color: Colors.white.withValues(alpha: 0.92),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: MimiType.micro, fontWeight: FontWeight.w700, color: context.house.text),
                              ),
                              if (mark != null)
                                Text(
                                  mark,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: context.house.muted),
                                ),
                            ],
                          ),
                        ),
                        if (selected) Icon(Icons.check_circle, size: 14, color: context.house.text),
                      ],
                    ),
                  ),
                ),
              ),
              if (onMore != null)
                Positioned(
                  top: 4,
                  right: 4,
                  child: IconButton(
                    tooltip: moreTooltip ?? 'More',
                    onPressed: onMore,
                    icon: const Icon(Icons.more_horiz, size: 16),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.white.withValues(alpha: 0.92),
                      foregroundColor: context.house.text,
                      fixedSize: const Size.square(28),
                      minimumSize: const Size.square(28),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.padded,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
