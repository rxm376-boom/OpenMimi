// lib/widgets/text_roles.dart
//
// THE TEXT ROLES (DESIGN-SYSTEM.md, Sep 27 2026) – every size, weight and face
// the platform's own chrome draws words in, named once.
//
// Before these, each screen picked its own numbers: over a thousand literal
// font sizes across the frontend, and nine different ones inside the house kit
// itself. Screens drifted because nothing said which size a row title IS. Now
// a surface asks for a ROLE and gets the size, the weight and the face.
//
// ONE CALL, BOTH HOMES. [tokens] null draws the house (the brand face for
// titles, labels and buttons; the platform face for reading text). An event's
// tokens draw the same role in THAT event's faces – its heading font for
// titles and sections, its body font for everything else – because everything
// inside an event is the event, host tools included (owner, Sep 27 2026).
// Small caps take the body face even inside an event: an event's heading
// font can be a script or a condensed display face, and at 11pt in capitals
// those stop being letters.
//
// Not for an event page's own content – the renderer draws that from the AST
// and its DesignTokens roles.

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'mimi_ui.dart';

enum TextRole {
  /// A screen's name in its top row: 26, 22 on a device ([narrow]).
  title,

  /// A panel's or sheet's name in its top row: 22.
  panelTitle,

  /// A section's heading: 17, heavy. Never small caps.
  section,

  /// SMALL CAPS, for exactly two things: a pane's label on the frame
  /// ("Describe it", "Mimi's Desk") and a group's name inside a card (a day
  /// in Coming up). Draw it with [RoleLabel], which does the capitals.
  label,

  /// A row's bold first line.
  rowTitle,

  /// The muted line under a row's title.
  rowLine,

  /// Reading text: an explanation, a message, a paragraph in a panel.
  body,

  /// The smallest muted text: a note under a field, a timestamp.
  caption,

  /// A button's words: 13.5, heavy.
  button,

  /// A button inside a row, and a switch inside a row: 12.5, heavy.
  buttonCompact,
}

/// THE TYPE SCALE – the roles' sizes, named, for a `TextStyle` that has to
/// stay const or that keeps a weight or colour of its own. Every size the
/// platform draws is one of these (Sep 27 2026: they replaced thirty-odd
/// literal sizes, snapped to the nearest step). Sizes above [title] belong
/// to artwork and the landing hero, not to chrome.
abstract final class MimiType {
  /// A count in a badge, a chip's small word.
  static const double micro = 11;

  /// Small caps ([TextRole.label]).
  static const double label = 11.5;

  /// A note, a time, "guests hear this" ([TextRole.caption]).
  static const double caption = 12;

  /// The muted line under a row's title ([TextRole.rowLine]).
  static const double rowLine = 12.5;

  /// Reading text, button words ([TextRole.body], [TextRole.button]).
  static const double body = 13.5;

  /// A row's bold first line ([TextRole.rowTitle]).
  static const double rowTitle = 14.5;

  /// Text a person writes or reads at length: a field, a message.
  static const double lead = 15;

  /// A section's heading ([TextRole.section]).
  static const double section = 17;

  /// A dialog's heading, a big number on a card.
  static const double heading = 20;

  /// A panel's or sheet's name ([TextRole.panelTitle]).
  static const double panelTitle = 22;

  /// A screen's name ([TextRole.title]).
  static const double title = 26;

  /// A screen's name in its top row on a wide screen (`mimiTitleStyle`) – a
  /// step above the columns' titles ([panelTitle]).
  static const double screenTitle = 32;
}

/// The style for [role] – the house's with no [tokens], else the event's.
/// [color] replaces the role's own colour; buttons take theirs from the
/// button style, so they have none. [house] is the house look to draw in
/// with no tokens (`context.house`: dark mode on a platform screen); without
/// it, the light look.
TextStyle roleStyle(TextRole role, {DesignTokens? tokens, Color? color, bool narrow = false, HousePalette? house}) {
  final t = tokens;
  final h = house ?? HousePalette.light;
  final strong = t?.textStrong ?? h.text;
  final text = t?.text ?? h.text;
  final reads = t?.text ?? h.body;
  final muted = t?.textMuted ?? h.muted;

  // Titles and sections: the event's heading face, or the brand face.
  TextStyle heading(TextStyle s) => t == null ? mimiHeaderStyle(s) : t.inHeadingFace(s);
  // Reading text: the event's body face, or the platform face.
  TextStyle reading(TextStyle s) => t == null ? s : t.inBodyFace(s);
  // Labels and buttons: the event's body face, or the brand face.
  TextStyle chrome(TextStyle s) => t == null ? mimiHeaderStyle(s) : t.inBodyFace(s);

  return switch (role) {
    TextRole.title => heading(TextStyle(
        fontSize: narrow ? MimiType.panelTitle : MimiType.title,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        color: color ?? strong,
      )),
    TextRole.panelTitle => heading(TextStyle(
        fontSize: MimiType.panelTitle,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        color: color ?? strong,
      )),
    TextRole.section => heading(TextStyle(
        fontSize: MimiType.section,
        fontWeight: FontWeight.w800,
        letterSpacing: 0,
        color: color ?? strong,
      )),
    TextRole.label => chrome(TextStyle(
        fontSize: MimiType.label,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.6,
        color: color ?? muted,
      )),
    TextRole.rowTitle => reading(TextStyle(
        fontSize: MimiType.rowTitle,
        fontWeight: FontWeight.w700,
        height: 1.3,
        color: color ?? text,
      )),
    TextRole.rowLine => reading(TextStyle(
        fontSize: MimiType.rowLine,
        height: 1.3,
        color: color ?? muted,
      )),
    TextRole.body => reading(TextStyle(
        fontSize: MimiType.body,
        height: 1.4,
        color: color ?? reads,
      )),
    TextRole.caption => reading(TextStyle(
        fontSize: MimiType.caption,
        height: 1.3,
        color: color ?? muted,
      )),
    TextRole.button => chrome(TextStyle(
        fontSize: MimiType.body,
        fontWeight: FontWeight.w800,
        color: color,
      )),
    TextRole.buttonCompact => chrome(TextStyle(
        fontSize: MimiType.rowLine,
        fontWeight: FontWeight.w800,
        color: color,
      )),
  };
}

/// THE SMALL-CAPS LABEL – a pane's label on the frame, or a group's name
/// inside a card. The words are written in sentence case and drawn in
/// capitals here, so a screen reader says "Tomorrow", not "T-O-M-O-R-R-O-W".
class RoleLabel extends StatelessWidget {
  const RoleLabel(this.text, {super.key, this.tokens, this.color, this.maxLines});

  final String text;
  final DesignTokens? tokens;
  final Color? color;
  final int? maxLines;

  @override
  Widget build(BuildContext context) => Semantics(
        label: text,
        excludeSemantics: true,
        child: Text(
          text.toUpperCase(),
          maxLines: maxLines,
          overflow: maxLines == null ? null : TextOverflow.ellipsis,
          style: roleStyle(TextRole.label, tokens: tokens, color: color, house: context.house),
        ),
      );
}

/// THE SPACING STEPS – today's gaps, named (Sep 27 2026). The skeleton's
/// spacing is the owner's and is kept exactly; these only give the values it
/// already uses a name, so a new surface picks a step instead of a number.
abstract final class MimiSpace {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
}

/// THE CORNERS. A card is 18, a field 12, a pill or switch a full stadium.
const double kMimiCardRadius = 18;
const double kMimiFieldRadius = 12;
