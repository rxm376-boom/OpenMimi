import 'package:flutter/widgets.dart';

/// Standard max content width for the platform CHROME (launcher, alerts,
/// community, settings). On wide/desktop web these screens otherwise stretch
/// edge-to-edge — rows spanning ~1800px with the content hugging the left and
/// actions flung to the far right, a launcher grid floating in a sea of
/// whitespace. Constraining + centering to a comfortable column is the single
/// biggest "reads intentional, not sparse" fix. Below this width it's a no-op,
/// so mobile/native is unchanged.
// 1250 (was 1160): the wide gutters read ~40% too generous — this widens the
// standard column so left/right gaps shrink accordingly. EVERY wide surface
// keys off this pair (platform screens via CenteredContent, and generated apps
// via the renderer's _page default), so
// they all land on the same alignment.
const double kChromeMaxWidth = 1250;
const double kChromeHorizontalPadding = 24;
const double kChromeInnerWidth =
    kChromeMaxWidth - (kChromeHorizontalPadding * 2);
const double kPlatformRailWidth = 84;

// ── THE DESKTOP SPLIT ───────────────────────────────────────────────────────
//
// ONE SPLIT FOR EVERY DESKTOP SURFACE THAT HAS A SECOND COLUMN (2026-09-13,
// owner): the home (events | alerts), the event page and its preview (page |
// desk or room), and create (describe | occasions). They already shared the
// outer frame — the 1250 cap and the 24pt gutters — but each split the 1202
// inside it its own way: the home 704 | 38 | 460 (a 32 gap plus 6 the capped
// rail left over), the event page 846 | 16 | 340. Moving between them the
// columns jumped. Now all of them draw [FrameSplit] and there is one set of
// numbers.
//
// THE HOME'S SPLIT WON, and on what it looks like, not on arithmetic: the
// desk at 340 was wrapping its own row titles, and 460 is what the occasion
// gallery needs to stand two cards across.

/// Where a surface opens its second column instead of keeping it behind a
/// button.
///
/// A WINDOW IS MEASURED IN LOGICAL PIXELS, NOT IN THE PANEL'S. Windows ships
/// laptops at 150% display scaling, so a 1920 panel is a 1280-pixel window and
/// a 2560 one is 1707. The event page's bar was 1320 for one day and put the
/// panes just out of reach of the commonest screen the product will ever meet.
/// Never pick a breakpoint from a panel size; the number a layout sees is the
/// panel divided by the scale factor.
///
/// It is deliberately ABOVE `>= 1000`, the home rail's own wide breakpoint, so
/// the two questions stay separate: 1000 asks "is this a desktop", and this
/// asks "is there room to spare".
const double kFrameSplitBreakpoint = 1200;

/// The right column. FIXED, not flexible, and that is the whole argument for
/// it reading as subordinate: a column that grows with the window stops being
/// a pane and starts being a second half of the screen.
const double kFrameSideWidth = 460;
const double kFrameGap = 32;

/// The primary column, EXACT rather than capped: `kChromeInnerWidth` is fixed
/// at 1202 whatever the window does above the breakpoint, so the primary is
/// what the side column and the gap leave — 710 — at every desktop size. The
/// old home capped its column and let a few points fall into the gutter,
/// which is precisely how its gap came out 38 where it said 32.
const double kFrameMainWidth = kChromeInnerWidth - kFrameGap - kFrameSideWidth;

/// SHELL-PLAN §12 — the home's name for the split breakpoint.
const double kHomePanesBreakpoint = kFrameSplitBreakpoint;

/// The widest a home-rail column is ever drawn — the frame's primary column.
///
/// A CARD MUST NOT GROW WITH THE WINDOW. Left to fill a 1,250pt column its
/// four facts hug the left edge while the answer control is flung to the far
/// right — the exact "reads sparse, not intentional" failure `kChromeMaxWidth`
/// above was introduced to fix, reappearing one level down. Capping the column
/// rather than the card keeps the floating create pill with the cards, which a
/// per-card cap would leave stranded out at the column's edge. (It was 704 — a
/// 620 card plus the date gutter and list padding — and is 710 so the rail and
/// the frame's primary column are one width.)
const double kRailColumnMax = kFrameMainWidth;

/// The event page's names for the same split. `kEventPaneWidth` was 340 on
/// the argument that this column carries a conversation and short rows rather
/// than the home's photo grid; the render said otherwise (the desk wrapped).
const double kEventPanesBreakpoint = kFrameSplitBreakpoint;
const double kEventPaneWidth = kFrameSideWidth;

/// The VERTICAL gap between two panes stacked in the side column (a guest's
/// alerts above the room). Not the split's gutter — that is [kFrameGap] — and
/// kept at 16 because a stack reads as one column, where the gutter separates
/// two.
const double kEventPaneGap = 16;

/// AND A FLOOR ON HEIGHT, because the column is two panes stacked. Below this
/// the room gets a couple of visible messages and the desk gets its note and
/// nothing else, which is worse than the buttons they replaced. Deliberately
/// low: it is a guard against a genuinely small window, not a second
/// breakpoint — the failure to avoid is a feature that quietly does not appear
/// on an ordinary screen, which is the one this file just made.
const double kEventPanesMinHeight = 480;

/// THE SPLIT ITSELF — the primary column, the gutter, the side column. Every
/// desktop two-column surface draws this rather than its own Row, so the
/// numbers above cannot drift apart again one screen at a time.
///
/// Only the split: the outer frame (`CenteredContent` + the chrome gutters)
/// and each column's box stay with the surface, because a home pane, an event
/// panel and a create pane wear different grounds.
class FrameSplit extends StatelessWidget {
  final Widget main;
  final Widget side;

  const FrameSplit({super.key, required this.main, required this.side});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: main),
        const SizedBox(width: kFrameGap),
        SizedBox(width: kFrameSideWidth, child: side),
      ],
    );
  }
}

/// Centers [child] and caps it at [maxWidth]. Wrap a screen's scroll body with
/// it. Top-aligned so the content column starts at the top and scrolls normally.
class CenteredContent extends StatelessWidget {
  final Widget child;
  final double maxWidth;

  const CenteredContent({
    super.key,
    required this.child,
    this.maxWidth = kChromeMaxWidth,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
