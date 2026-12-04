import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'text_roles.dart';
import 'house_palette.dart';

/// A PANE — one section of a surface that stands open beside its primary
/// column: a quiet ground, a hairline, a small uppercase header, and whatever
/// belongs inside it.
///
/// SHELL-PLAN §12 drew the first two on the wide home (alerts and memories
/// beside the event rail). The desktop event page then wanted the same thing
/// for the desk and the room, so the frame moved here rather than being drawn
/// twice: two surfaces that are meant to read as the same kind of thing must
/// not each own their own idea of what that looks like.
///
/// The CONTENTS stay with their surface. This file owns the box.
///
/// A PANE CAN WEAR THE SURFACE IT STANDS BESIDE. On the home the panes sit on
/// the platform's own ground and take the platform's near-white; beside an
/// event they are part of that event's screen, and her rule for the event
/// page is that everything inside an event is the EVENT's theming, not the
/// platform's. So every colour here is optional-token-driven: pass the
/// event's [DesignTokens] and the ground, hairline and header ink come from
/// its palette; pass nothing and you get exactly what the home has always
/// had. One box, two grounds, no second implementation.
// 64, THE PANEL'S TOP ROW (walk, Sep 28 2026): the desk stood in the event's
// column under a 44pt small-caps band, and Make it yours – in the SAME column –
// under the panel's own top row (a heavy title, round buttons, no hairline).
// One slot, two headers. Every pane now wears the panel's row.
const double kPaneHeaderHeight = 64;

/// The pane's own ground — a step off the surface behind it, in whichever
/// palette is in force.
Color paneGround(DesignTokens? t) => t?.surface ?? const Color(0xFFFAFAF9);

/// The pane's outline. A themed pane borrows the theme's border rather than
/// a black alpha, because a black hairline over a dark or saturated surface
/// is a smudge rather than an edge.
Color paneEdge(DesignTokens? t) =>
    t?.border ?? Colors.black.withValues(alpha: 0.06);

/// THE SECTION HEADER – the event panel's top row (`EventPanelPage`): the
/// heavy panel title and round buttons, no hairline under it.
///
/// ONE FIXED HEIGHT for every header, and it has to be fixed: sections carry
/// different actions, and a header sized to its contents puts titles on
/// different baselines the moment two panes stand one above the other.
Widget paneHeader(
  BuildContext context, {
  required String title,
  String? note,
  List<Widget> actions = const [],
  DesignTokens? tokens,
  // Stands in for the uppercase title when the pane's first control already
  // says what it is — a tab switch naming its own tabs, where a title beside
  // it would only spend a narrow header's width saying it twice. [title]
  // still names the pane for semantics.
  Widget? titleWidget,
}) {
  final cs = Theme.of(context).colorScheme;
  final noteInk = tokens?.textFaint ?? cs.outline;

  // THE BODY'S EDGES (owner, Sep 28 2026): the title and the last button
  // line up with the rows under them – the desk's switch and its Autopilot –
  // which stand 20 in. It was 16 and 12, and with the put-away gone Open no
  // longer ended where the row below it did.
  return Container(
    height: kPaneHeaderHeight,
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Row(
      children: [
        // ONE EXPANDED GROUP on the left, not Flexible + Spacer (owner, Sep 28
        // 2026: the desk's buttons stopped short of the switch's edge while
        // Make it yours's met it). Two flex-1 children split the spare width
        // in half, and the half a short title left unused sat empty after the
        // last button.
        Expanded(
          child: Row(
            children: [
              if (titleWidget != null)
                Flexible(child: Semantics(label: title, child: titleWidget))
              else
                Flexible(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: roleStyle(TextRole.panelTitle, tokens: tokens, house: context.house),
                    ),
                  ),
                ),
              if (note != null) ...[
                const SizedBox(width: 8),
                Text(note, style: roleStyle(TextRole.caption, tokens: tokens, color: noteInk, house: context.house)),
              ],
            ],
          ),
        ),
        if (actions.isNotEmpty) const SizedBox(width: 8),
        for (var i = 0; i < actions.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          actions[i],
        ],
      ],
    ),
  );
}

/// One pane: the ground, the hairline, the header, the body. [fill] makes it
/// take the height it is given rather than the height it wants.
Widget paneSection(
  BuildContext context, {
  required String title,
  required Widget child,
  String? note,
  List<Widget> actions = const [],
  bool fill = false,
  EdgeInsets? bodyPadding,
  DesignTokens? tokens,
  Widget? titleWidget,
}) {
  final header = paneHeader(
    context,
    title: title,
    note: note,
    actions: actions,
    tokens: tokens,
    titleWidget: titleWidget,
  );

  // A caller whose own child already carries the inset it is drawn against
  // passes ZERO — otherwise its content appears to stop short of its
  // container, and a scrolling one cannot reach the edges.
  final body = Padding(
    padding: bodyPadding ?? const EdgeInsets.fromLTRB(12, 10, 12, 12),
    child: child,
  );

  // A HUGGING PANE STILL HAS A CEILING (RENDER-PLAN part 3). Laid out as a
  // plain child, its body was measured with no height limit, so a list that
  // scrolls (a guest's "Just you" beside the event) grew to its whole length
  // and ran 68px past the share of the column it was given — at 1x, on a
  // 1280×900 window. Given a limit, the body may now take LESS and scroll;
  // it still hugs when it fits, and with no limit it is laid out as before.
  return Container(
    decoration: BoxDecoration(
      color: paneGround(tokens),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: paneEdge(tokens)),
    ),
    clipBehavior: Clip.antiAlias,
    child: fill
        ? Column(
            mainAxisSize: MainAxisSize.max,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [header, Expanded(child: body)],
          )
        : LayoutBuilder(
            builder: (context, c) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                if (c.maxHeight.isFinite) Flexible(child: body) else body,
              ],
            ),
          ),
  );
}
