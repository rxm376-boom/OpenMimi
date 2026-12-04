// CHROME THAT SITS ON THE ARTWORK.
//
// An event page opens on its own band - a motif, the host's cover picture, or a
// band ground - and the buttons over it have to stay legible against somebody
// else's photograph. They do it the same way on every surface: a translucent
// disc in the page colour, a hairline in the page's ink, and a soft shadow.
//
// Sep 17 2026: this was a closure inside `miniapp_screen.dart`, which is where
// it stayed while the guest page had no artwork to float anything over. Giving
// the guest page the same artwork gave it the same problem, so the recipe moved
// here rather than being typed a second time.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';

/// One round button, legible over an event's artwork.
class PageChromeButton extends StatelessWidget {
  const PageChromeButton({
    super.key,
    required this.tokens,
    required this.icon,
    required this.tooltip,
    this.onPressed,
    this.selected = false,
    this.color,
    this.badge = 0,
    this.glyph,
  });

  final DesignTokens tokens;
  final IconData icon;
  final String tooltip;

  /// Drawn in place of [icon] – the Mimi star on the desk's button. [icon]
  /// still names the button for anything that finds it by icon.
  final Widget? glyph;

  /// Nullable so a button can render disabled (greyed) - passing null lets the
  /// inner IconButton grey itself natively.
  final VoidCallback? onPressed;

  final bool selected;
  final Color? color;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final btn = Container(
      margin: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: selected
            ? tokens.accent.withOpacity(0.16)
            : tokens.bg.withOpacity(0.60),
        shape: BoxShape.circle,
        border: Border.all(color: tokens.textStrong.withOpacity(0.08)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.10),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: IconButton(
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        icon: glyph ?? Icon(icon, size: 22, color: color ?? tokens.textStrong),
        onPressed: onPressed,
      ),
    );
    if (badge <= 0) return btn;
    // RENDER-PLAN part 3: the button and its icon keep their size at every text
    // size, but the count grew with it - at iOS's 3.1x a red disc covered the
    // next button. The count grows to 1.3x at most so it stays pinned to its
    // button. DECIDED (part 4, owner handed the call over): this is not reading
    // text - it is a mark on a fixed-size icon, like the icon itself, and it is
    // the ONE exception to "never cap text scaling". Everything a person reads
    // still scales.
    return Badge(
      isLabelVisible: true,
      label: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Text(badge > 99 ? '99+' : '$badge'),
      ),
      child: btn,
    );
  }
}
