// THE HOUSE STYLE — one set of pieces every platform screen is built from.
//
// Taken from the Memories gallery (2026-09-13, owner: "my favorite vibe"),
// because it was the one screen that read as finished: a centred column, a
// brand-face title beside a round back button, pills for actions, one white
// card per group. The rules are written out in DESIGN-SYSTEM.md at the repo
// root; this file is them in code.
//
// COLOUR (HOUSE-PALETTE-PLAN, Sep 28 2026): neutral – white cards on a grey
// page, or near-black on darker in the account's dark mode – so the event
// covers are the only colour on a page. Every piece reads its colours from
// `context.house` (house_palette.dart); the constants below are the light
// look, for code that has no context.
//
// WHERE IT DOES NOT APPLY: an event page's own content wears the EVENT's
// theme, and the full-screen photo viewer stays black. Platform chrome inside
// an event uses these shapes in the event's tokens.
//
// Build a new screen from these rather than from whatever screen is nearby —
// copying the nearest screen is how every screen came to look different.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'word_fit.dart';

import '../renderer/design_tokens.dart';
import 'centered_content.dart';
import 'event_panel.dart' show eventPanelCardColor, eventPanelGround, eventPanelInk;
import 'house_palette.dart';
import 'mimi_wordmark.dart';
import 'text_roles.dart';

export 'house_palette.dart';
export 'mimi_wordmark.dart' show MimiBrand, kChromeButtonGround, kChromeButtonSize, mimiHeaderStyle, mimiAppTitleStyle;
export 'text_roles.dart';

// ── COLOUR ─────────────────────────────────────────────────────────────────

/// BLUE INK — a link and the lead card's day. The sky blue itself
/// (`MimiBrand.skyBlue`) is too pale to read as text on white, so it is kept
/// for FILLS and this deeper blue of the same family carries the words.
/// Buttons wear dark ink (HOUSE-PALETTE-PLAN). Light look; read
/// `context.house.ink`.
const Color kMimiInk = Color(0xFF2E7FA6);

/// Titles, and the muted line under a row. Light look; read `context.house`.
const Color kMimiText = Color(0xFF14171B);
const Color kMimiMuted = Color(0xFF666D74);

/// The third ink, under muted: a hint, a placeholder, a chevron, a note that
/// should not compete. (Sep 27 2026: five near-identical greys became this.)
const Color kMimiFaint = Color(0xFF8A9097);

/// The hairline on cards.
const Color kMimiHairline = Color(0xFFE5E7EA);

/// A field's edge, and a grabber: a step stronger than the hairline, so a
/// box you type in reads as one.
const Color kMimiField = Color(0xFFD0D4D8);

/// The ink on a sky-blue fill (the one main action on a screen).
const Color kMimiOnSky = kHouseOnSky;

/// The page ground behind every platform screen – flat and neutral (it was a
/// faint sky wash until HOUSE-PALETTE-PLAN).
BoxDecoration mimiWash(BuildContext context) => BoxDecoration(color: context.house.ground);

/// Narrow = a device-sized width. Gutters, title size and short labels key on it.
bool mimiNarrow(BuildContext context) => MediaQuery.sizeOf(context).width < 600;

double mimiGutter(BuildContext context) =>
    mimiNarrow(context) ? 16 : kChromeHorizontalPadding;

// ── THE FRAME ──────────────────────────────────────────────────────────────

/// A PLATFORM SCREEN: wash, centred column, the top row, the body, and an
/// optional pinned footer. The body gets the full column height; scroll inside
/// it.
class MimiScreen extends StatelessWidget {
  const MimiScreen({
    super.key,
    required this.title,
    required this.body,
    this.actions = const [],
    this.footer,
    this.onBack,
    this.backTooltip = 'Back',
    this.showBack = true,
    this.titleTrailing,
  });

  final String title;
  final Widget body;

  /// Right side of the top row — pills, a switch, a circle button.
  final List<Widget> actions;

  /// Pinned under the body on a hairline (e.g. Cancel + the main action).
  /// Laid out in the same centred column as everything else.
  final Widget? footer;

  /// Defaults to popping the route. Null `onBack` with a pop that is disabled
  /// is spelled by passing `() {}`.
  final VoidCallback? onBack;
  final String backTooltip;
  final bool showBack;

  /// A small quiet fact beside the title (a count, a save indicator).
  final Widget? titleTrailing;

  // A platform screen wears the account's house look (house_palette.dart).
  @override
  Widget build(BuildContext context) => HouseScope(child: Builder(builder: _frame));

  Widget _frame(BuildContext context) {
    final gutter = mimiGutter(context);

    return Scaffold(
      backgroundColor: context.house.ground,
      body: DecoratedBox(
        decoration: mimiWash(context),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: CenteredContent(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        MimiTopRow(
                          title: title,
                          actions: actions,
                          showBack: showBack,
                          onBack: onBack,
                          backTooltip: backTooltip,
                          titleTrailing: titleTrailing,
                        ),
                        Expanded(child: body),
                      ],
                    ),
                  ),
                ),
              ),
              if (footer != null)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.house.ground,
                    border: Border(top: BorderSide(color: context.house.hairline)),
                  ),
                  child: CenteredContent(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 14),
                      child: footer,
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

/// A ROW'S WORDS WITHOUT THE EMOJI IN FRONT (walk, Sep 28 2026): a message
/// title arrives as "🎉 Pickup Basketball is today", and every other row on
/// the surface is words. The emoji is the tile's to show, or nobody's.
String withoutLeadingEmoji(String text) {
  final m = RegExp(
    r'^\s*((?:[\u2190-\u21FF\u2300-\u23FF\u2600-\u27BF\u2B00-\u2BFF]|[\uD83C-\uD83E][\uDC00-\uDFFF])'
    r'(?:\uFE0F|[\uD83C-\uD83E][\uDC00-\uDFFF]|\u200D(?:[\u2600-\u27BF]|[\uD83C-\uD83E][\uDC00-\uDFFF]))*)\s+',
  ).firstMatch(text);
  return m == null ? text : text.substring(m.end);
}

/// Where the house turns wide: a top row's buttons keep their words from here
/// up, and a device's are icons (the event page's own `kWideBreakpoint`).
const double kHouseWide = 760;

/// THE TOP ROW — back, title, actions. 64 tall. Usable on its own by a screen
/// that already has its own Scaffold.
class MimiTopRow extends StatelessWidget {
  const MimiTopRow({
    super.key,
    required this.title,
    this.actions = const [],
    this.showBack = true,
    this.onBack,
    this.backTooltip = 'Back',
    this.titleTrailing,
  });

  final String title;
  final List<Widget> actions;
  final bool showBack;
  final VoidCallback? onBack;
  final String backTooltip;
  final Widget? titleTrailing;

  @override
  Widget build(BuildContext context) {
    final back = [
      if (showBack) ...[
        MimiCircleButton(
          icon: Icons.arrow_back,
          tooltip: backTooltip,
          onPressed: onBack ?? () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: 14),
      ],
    ];
    final acts = [
      for (var i = 0; i < actions.length; i++) ...[
        if (i > 0) const SizedBox(width: 10),
        actions[i],
      ],
    ];
    // ONE LINE, ALWAYS – it is a toolbar (WALK-LOG journey 6, owner). When
    // the actions beside the title would leave it less than its longest word
    // at full size – the width below which WordFit shrinks it – the pills drop
    // their words and keep their icons, the label staying as the tooltip and
    // the name a screen reader says. Memories' two pills at 375 wide used to
    // leave "Memories" 35px, shrunk to an unreadable 8px. At the very largest
    // text, icons that still do not fit scale down in place.
    final titleRow = Row(
      children: [
        Flexible(child: MimiTitle(title)),
        if (titleTrailing != null) ...[
          const SizedBox(width: 10),
          titleTrailing!,
        ],
      ],
    );
    Widget bar(List<Widget> children) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        );
    // A DEVICE IS ICONS ONLY (owner, Sep 27 2026: "none of the buttons should
    // have a label on non-wide"). Memories wore "Add past event" and "Photos &
    // files" at 654 while the home beside it was icons. The words come back at
    // the house's wide width, and only while the title keeps its room.
    final device = MediaQuery.sizeOf(context).width < kHouseWide;
    return _TopRowLayout(
      titleNeeds: widestWordWidth(context, title, mimiTitleStyle(context)),
      back: back.isEmpty ? null : back.first,
      title: titleRow,
      actions: acts.isEmpty ? null : (device ? _IconsOnly(child: bar(acts)) : bar(acts)),
      iconsOnly: acts.isEmpty ? null : _IconsOnly(child: bar(acts)),
    );
  }
}

/// Inside it, a [MimiPill] with an icon draws as the icon alone.
class _IconsOnly extends InheritedWidget {
  const _IconsOnly({required super.child});

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_IconsOnly>() != null;

  @override
  bool updateShouldNotify(_IconsOnly oldWidget) => false;
}

enum _TopRowSlot { back, title, actions, iconsOnly }

/// Back, title and actions on one line: the actions with their words when the
/// title keeps its full size beside them, otherwise as icons. A layout rather
/// than a LayoutBuilder because the choice turns on how wide the actions ARE,
/// which only laying them out can say.
class _TopRowLayout extends SlottedMultiChildRenderObjectWidget<_TopRowSlot, RenderBox> {
  const _TopRowLayout({required this.titleNeeds, required this.title, this.back, this.actions, this.iconsOnly});

  final double titleNeeds;
  final Widget? back;
  final Widget title;
  final Widget? actions;
  final Widget? iconsOnly;

  @override
  Iterable<_TopRowSlot> get slots => _TopRowSlot.values;

  @override
  Widget? childForSlot(_TopRowSlot slot) => switch (slot) {
        _TopRowSlot.back => back,
        _TopRowSlot.title => title,
        _TopRowSlot.actions => actions,
        _TopRowSlot.iconsOnly => iconsOnly,
      };

  @override
  SlottedRenderObjectElement<_TopRowSlot, RenderBox> createElement() => _TopRowElement(this);

  @override
  _RenderTopRow createRenderObject(BuildContext context) => _RenderTopRow(titleNeeds);

  @override
  void updateRenderObject(BuildContext context, _RenderTopRow renderObject) {
    renderObject.titleNeeds = titleNeeds;
  }
}

/// The action row that is not on screen is offstage, as an [IndexedStack]'s
/// other children are – so a finder, like a person, sees only the one shown.
class _TopRowElement extends SlottedRenderObjectElement<_TopRowSlot, RenderBox> {
  _TopRowElement(super.widget);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    final hidden = (renderObject as _RenderTopRow)._hidden;
    visitChildren((child) {
      if (hidden == null || child.renderObject != hidden) visitor(child);
    });
  }
}

class _RenderTopRow extends RenderBox with SlottedContainerRenderObjectMixin<_TopRowSlot, RenderBox> {
  _RenderTopRow(this._titleNeeds);

  // 64 is a floor, not a fixed height: at a large font the title is taller
  // than 64 and was clipped (RENDER-PLAN part 2).
  static const double _minLine = 64;
  static const double _backGap = 14;
  static const double _actionsGap = 10;

  double _titleNeeds;
  set titleNeeds(double v) {
    if (v == _titleNeeds) return;
    _titleNeeds = v;
    markNeedsLayout();
  }

  // Which of the two action rows is on screen; the other is laid out and
  // never painted, hit or read out.
  RenderBox? _shown;

  RenderBox? get _back => childForSlot(_TopRowSlot.back);
  RenderBox? get _title => childForSlot(_TopRowSlot.title);

  Iterable<RenderBox> get _visible => [_back, _title, _shown].whereType<RenderBox>();

  RenderBox? get _hidden {
    final full = childForSlot(_TopRowSlot.actions);
    final icons = childForSlot(_TopRowSlot.iconsOnly);
    return identical(_shown, icons) ? full : icons;
  }

  // One pass for real layout and for dry layout, so the two cannot disagree.
  Size _run(BoxConstraints constraints, Size Function(RenderBox, BoxConstraints) size, {bool place = false}) {
    final w = constraints.maxWidth.isFinite ? constraints.maxWidth : constraints.minWidth;
    final back = _back;
    final title = _title;
    final backSize = back == null ? Size.zero : size(back, const BoxConstraints());
    final lead = back == null ? 0.0 : backSize.width + _backGap;

    // Both action rows are laid out every time, the hidden one too, so
    // nothing in it is ever left without a size.
    RenderBox? shown = childForSlot(_TopRowSlot.actions);
    final icons = childForSlot(_TopRowSlot.iconsOnly);
    var actionsSize = Size.zero;
    if (shown != null) {
      actionsSize = size(shown, BoxConstraints(maxWidth: math.max(0, w - lead)));
      // The title keeps what it needs where it can; the icons take the rest
      // and scale down only when even that is too little.
      final room = math.max(w - lead - math.min(_titleNeeds, (w - lead) / 2) - _actionsGap, 0.0);
      final iconsSize = icons == null ? Size.zero : size(icons, BoxConstraints(maxWidth: room));
      if (icons != null && w - lead - actionsSize.width - _actionsGap < _titleNeeds) {
        shown = icons;
        actionsSize = iconsSize;
      }
    }
    final besideWidth = w - lead - (shown == null ? 0 : actionsSize.width + _actionsGap);
    final titleSize = title == null ? Size.zero : size(title, BoxConstraints.tightFor(width: math.max(0.0, besideWidth)));

    final line = [_minLine, backSize.height, titleSize.height, actionsSize.height].reduce(math.max);
    if (place) {
      _shown = shown;
      void at(RenderBox? child, Offset o) {
        if (child != null) (child.parentData! as BoxParentData).offset = o;
      }

      at(back, Offset(0, (line - backSize.height) / 2));
      at(title, Offset(lead, (line - titleSize.height) / 2));
      at(shown, Offset(w - actionsSize.width, (line - actionsSize.height) / 2));
    }
    return constraints.constrain(Size(w, line));
  }

  @override
  void performLayout() {
    size = _run(constraints, (child, c) {
      child.layout(c, parentUsesSize: true);
      return child.size;
    }, place: true);
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _run(constraints, (child, c) => child.getDryLayout(c));

  double _sumWidth(double height, double Function(RenderBox, double) of) =>
      [_back, _title, childForSlot(_TopRowSlot.actions)]
          .whereType<RenderBox>()
          .fold(0.0, (sum, child) => sum + of(child, height)) +
      _backGap +
      _actionsGap;

  @override
  double computeMinIntrinsicWidth(double height) => _sumWidth(height, (c, h) => c.getMinIntrinsicWidth(h));

  @override
  double computeMaxIntrinsicWidth(double height) => _sumWidth(height, (c, h) => c.getMaxIntrinsicWidth(h));

  @override
  double computeMinIntrinsicHeight(double width) => computeDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  double computeMaxIntrinsicHeight(double width) => computeMinIntrinsicHeight(width);

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in _visible) {
      context.paintChild(child, offset + (child.parentData! as BoxParentData).offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final child in _visible) {
      final o = (child.parentData! as BoxParentData).offset;
      final hit = result.addWithPaintOffset(
        offset: o,
        position: position,
        hitTest: (r, p) => child.hitTest(r, position: p),
      );
      if (hit) return true;
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) => _visible.forEach(visitor);
}

// ── TYPE ───────────────────────────────────────────────────────────────────

/// The screen title's style: brand face, heavy, 32 (22 on a device).
///
/// A STEP ABOVE THE COLUMNS (owner, Sep 28 2026): at 26 a screen's name
/// ("New event") read as the same level as its columns' titles ("Describe
/// it", 22, the same face and weight). The gap is size, not colour.
TextStyle mimiTitleStyle(BuildContext context, {double? size}) {
  final narrow = mimiNarrow(context);
  final style = roleStyle(TextRole.title, narrow: narrow, house: context.house);
  return style.copyWith(fontSize: size ?? (narrow ? null : MimiType.screenTitle));
}

/// The screen title: brand face, heavy, 32 (22 on a device).
class MimiTitle extends StatelessWidget {
  const MimiTitle(this.text, {super.key, this.size});

  final String text;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final style = mimiTitleStyle(context, size: size);
    // Words stay whole at any text size (word_fit.dart, RENDER-PLAN part 3).
    return WordFit(
      text: text,
      style: style,
      child: Text(
        text,
        // One line at 1x; at a large font the top row grows (its 64 is a
        // floor), so "New event" takes a second line instead of "New ev…"
        // (RENDER-PLAN part 2).
        maxLines: MediaQuery.textScalerOf(context).scale(1).ceil(),
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
  }
}

/// A heading inside a screen. [chapter] (26) for a year or a major break;
/// otherwise a section (17). Brand face either way — never small grey caps.
class MimiHeading extends StatelessWidget {
  const MimiHeading(this.text, {super.key, this.chapter = false, this.hint, this.size});

  final String text;
  final bool chapter;

  /// Between a section (17) and a chapter (26): a COLUMN's title on the wide
  /// home ("Your events", "Waiting on you", "Alerts"), one step over the
  /// day headings inside it.
  final double? size;

  /// A muted phrase after the heading on the same baseline.
  final String? hint;

  @override
  Widget build(BuildContext context) {
    // A chapter is the title's size; a column title sits between the two.
    final house = context.house;
    final style = chapter || size != null
        ? roleStyle(TextRole.title, house: house).copyWith(fontSize: size)
        : roleStyle(TextRole.section, house: house);
    final head = Text(text, style: style);
    // Words stay whole at any text size (word_fit.dart, RENDER-PLAN part 3).
    if (hint == null) return WordFit(text: text, style: style, child: head);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        head,
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            hint!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: roleStyle(TextRole.caption, house: house).copyWith(fontSize: 13),
          ),
        ),
      ],
    );
  }
}

// ── CONTROLS ───────────────────────────────────────────────────────────────

/// A ROUND BUTTON with a dark-ink icon. Back, and any icon-only action.
///
/// Where it stands decides its look (HOUSE-PALETTE-PLAN, fix 1): ON THE PAGE
/// – a top row, a column title – it is the pill's white with a hairline, since
/// a grey circle on the grey page all but vanished (1.03:1). ON A CARD – a
/// row's ··· or ✕ – pass [onCard] for the grey circle.
class MimiCircleButton extends StatelessWidget {
  const MimiCircleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.onCard = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// Drawn on a card: the grey circle instead of the page's white one.
  final bool onCard;

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    final ground = onCard ? h.circle : h.pill;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 19),
      style: IconButton.styleFrom(
        backgroundColor: ground,
        foregroundColor: onCard ? h.circleInk : h.pillInk,
        disabledBackgroundColor: ground,
        disabledForegroundColor: h.faint,
        side: onCard ? BorderSide.none : BorderSide(color: h.pillEdge),
        fixedSize: const Size.square(kChromeButtonSize),
        minimumSize: const Size.square(kChromeButtonSize),
        padding: EdgeInsets.zero,
      ),
    );
  }
}

/// A COLUMN'S TITLE on a two-column house screen – home, You, New event
/// (owner, Sep 27 2026: the columns are UNFRAMED, one style for a column's
/// name everywhere). The heading at the column size, [after] right beside
/// the words (Mimi's star on Needs you), and the column's own actions at its
/// right end ("Community … Find people"). One line height whatever the
/// actions, so two columns' titles share a baseline. Small caps on a band
/// are a FRAME's label and stay on the one framed tool, the event's desk.
class MimiColumnTitle extends StatelessWidget {
  const MimiColumnTitle(this.text, {super.key, this.after, this.hint, this.actions = const []});

  final String text;
  final Widget? after;

  /// A muted phrase after the words ("14 coming up").
  final String? hint;
  final List<Widget> actions;

  /// Clears the tallest action (a 38 pill), so a title with one and a title
  /// without sit on the same line.
  static const double lineHeight = 44;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: lineHeight),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(child: MimiHeading(text, size: MimiType.panelTitle, hint: hint)),
                if (after != null) ...[const SizedBox(width: 10), after!],
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// AN EVERYDAY ACTION — white pill with a hairline, dark ink, brand face
/// (dark mode: the card's near-black). Most buttons.
class MimiPill extends StatelessWidget {
  const MimiPill({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;

  /// The pill's look here, for a button that cannot be a [MimiPill].
  static ButtonStyle styleOf(BuildContext context) {
    final h = context.house;
    return FilledButton.styleFrom(
      backgroundColor: h.pill,
      foregroundColor: h.pillInk,
      disabledBackgroundColor: h.pill,
      disabledForegroundColor: h.faint,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      minimumSize: const Size(0, kChromeButtonSize),
      shape: StadiumBorder(side: BorderSide(color: h.pillEdge)),
    );
  }

  @override
  Widget build(BuildContext context) {
    // In a crowded top row the pill is its icon (`MimiTopRow`).
    if (icon != null && _IconsOnly.of(context)) {
      return MimiCircleButton(icon: icon!, tooltip: label, onPressed: onPressed);
    }
    final style = styleOf(context);
    final text = Text(label, style: roleStyle(TextRole.button));
    if (icon == null) {
      return FilledButton(onPressed: onPressed, style: style, child: text);
    }
    return FilledButton.icon(
      onPressed: onPressed,
      style: style,
      icon: Icon(icon, size: 18),
      label: text,
    );
  }
}

/// THE ONE MAIN ACTION on a screen — sky-blue fill, dark ink, in both looks
/// (the one sky fill a screen keeps). Disabled it falls back to a grey ground
/// so "not yet" is visibly different from "go", instead of a washed-out blue.
class MimiPrimaryButton extends StatelessWidget {
  const MimiPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.large = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;

  /// The footer size (48 tall) rather than the toolbar size (38).
  final bool large;

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    final style = FilledButton.styleFrom(
      backgroundColor: h.sky,
      foregroundColor: h.onSky,
      disabledBackgroundColor: h.primaryOff,
      disabledForegroundColor: h.primaryOffInk,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      minimumSize: Size(0, large ? 48 : kChromeButtonSize),
      shape: const StadiumBorder(),
    // Not yet pressable, it is the pill's shape: white with a hairline, so
    // it still reads as a button on the page.
    ).copyWith(side: h.offEdge);
    final base = roleStyle(TextRole.button);
    final text = Text(label, style: large ? base.copyWith(fontSize: 15) : base);
    if (icon == null) {
      return FilledButton(onPressed: onPressed, style: style, child: text);
    }
    return FilledButton.icon(
      onPressed: onPressed,
      style: style,
      icon: Icon(icon, size: large ? 19 : 18),
      label: text,
    );
  }
}

/// The one error red. A warning is a meaning, so it never takes an event's
/// or the brand's colours. Light look: read `context.house.danger`, and use
/// [kHouseDangerFill] for a red FILL with white ink.
const Color kMimiDanger = StatusColours.danger;

/// The ground under an error line or banner, with [kMimiDanger] on it.
const Color kMimiDangerGround = Color(0xFFFDE7E9);

/// THE STATUS COLOURS – meanings, so the same in every event and never
/// re-themed (Sep 27 2026: named; each was written out by hand in a dozen
/// places). Good: done, on track, "Auto". Heads-up: needs a look, not wrong.
const Color kMimiGood = StatusColours.good;
const Color kMimiGoodGround = Color(0xFFE7F5EA);
const Color kMimiHeadsUp = StatusColours.headsUp;
const Color kMimiHeadsUpGround = Color(0xFFFFF1E3);

/// A MARK ON A PHOTO – a handle or a badge that has to read on any picture:
/// dark glass under a white glyph.
const Color kMimiScrim = Color(0x99000000);

/// THE DESTRUCTIVE ACTION — Call it off, Remove, Block, Delete, Take it down.
/// The house stadium in error red with white ink. Only ever the CONFIRMING
/// button inside a dialog; the first tap that opens the dialog is an ordinary
/// row or link.
ButtonStyle mimiDangerStyle({bool compact = false, HousePalette house = HousePalette.light}) => FilledButton.styleFrom(
      backgroundColor: kHouseDangerFill,
      foregroundColor: Colors.white,
      disabledBackgroundColor: house.primaryOff,
      disabledForegroundColor: house.primaryOffInk,
      elevation: 0,
      visualDensity: compact ? VisualDensity.compact : null,
      padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 18),
      minimumSize: Size(0, compact ? 36 : kChromeButtonSize),
      shape: const StadiumBorder(),
      textStyle: roleStyle(compact ? TextRole.buttonCompact : TextRole.button),
    ).copyWith(side: house.offEdge);

/// A QUIET LINK — blue ink, no ground. For "Cancel", "Set this up later",
/// and one-line doors that change what a screen is.
class MimiLink extends StatelessWidget {
  const MimiLink({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final style = TextButton.styleFrom(
      foregroundColor: context.house.ink,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      shape: const StadiumBorder(),
    );
    // A link is the button's words one weight lighter: it has no ground to
    // carry it, and at full weight a row of links shouts.
    final textStyle = roleStyle(TextRole.button).copyWith(fontWeight: FontWeight.w700);
    if (icon == null) {
      return TextButton(
        onPressed: onPressed,
        style: style,
        child: Text(label, style: textStyle),
      );
    }
    return TextButton.icon(
      onPressed: onPressed,
      style: style,
      icon: Icon(icon, size: 17),
      label: Text(label, style: textStyle),
    );
  }
}

/// THE YES/NO SWITCH – the one on/off control (DESIGN-SYSTEM.md pattern 3: a
/// yes/no is a switch on its row), on the house's screens, in the host tools
/// and on an event page alike. On: the accent's track (sky in the house) with
/// its own ink for the thumb. Off: the quiet ground with a faint thumb. No
/// outline. Until Sep 30 2026 there were three looks: the accent track, the
/// desk's darker ink track, and the stock Material switch – on the page's
/// Toggle, beside the host tools' switch on the same event.
///
/// [tokens] draws it in an event's colours (null: the house's). [tone] is a
/// page Toggle's own status tone ("success", "danger"…) in place of the
/// accent.
class MimiToggle extends StatelessWidget {
  const MimiToggle({super.key, required this.value, required this.onChanged, this.tokens, this.tone});

  final bool value;
  final ValueChanged<bool>? onChanged;
  final DesignTokens? tokens;
  final String? tone;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final h = context.house;
    final toned = t != null && tone != null && tone != 'accent';
    return Switch(
      value: value,
      onChanged: onChanged,
      activeTrackColor: t == null ? h.sky : (toned ? t.toneColor(tone) : t.accent),
      activeThumbColor: t == null ? Colors.white : (toned ? t.onTone(tone) : t.onAccent),
      inactiveTrackColor: eventPanelGround(t, house: h),
      inactiveThumbColor: t?.textFaint ?? h.faint,
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    );
  }
}

/// THE CHECKBOX AND THE RADIO – the same colours as [MimiToggle]: chosen,
/// the accent (sky in the house) with its own ink for the tick; not chosen,
/// a faint edge. Installed on every theme a control draws under (the house's
/// `houseTheme`, `eventPanelTheme`, the event screen's), so a stock checkbox
/// or radio anywhere follows; an event page's own Checkbox / RadioGroup read
/// them directly with their [tone]. Until Sep 30 2026 each took a colour
/// Material derived from the accent – not the accent – or a hand-set one.
CheckboxThemeData mimiCheckboxTheme({DesignTokens? tokens, String? tone, HousePalette house = HousePalette.light}) {
  final (fill, ink, faint) = _choiceColours(tokens, tone, house);
  return CheckboxThemeData(
    fillColor: WidgetStateProperty.resolveWith((s) {
      if (!s.contains(WidgetState.selected)) return Colors.transparent;
      return s.contains(WidgetState.disabled) ? faint : fill;
    }),
    checkColor: WidgetStatePropertyAll(ink),
    side: WidgetStateBorderSide.resolveWith(
      (s) => BorderSide(color: s.contains(WidgetState.selected) ? Colors.transparent : faint, width: 1.5),
    ),
  );
}

RadioThemeData mimiRadioTheme({DesignTokens? tokens, String? tone, HousePalette house = HousePalette.light}) {
  final (fill, _, faint) = _choiceColours(tokens, tone, house);
  return RadioThemeData(
    fillColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.selected) && !s.contains(WidgetState.disabled) ? fill : faint,
    ),
  );
}

(Color, Color, Color) _choiceColours(DesignTokens? t, String? tone, HousePalette h) {
  if (t == null) return (h.sky, h.onSky, h.faint);
  final toned = tone != null && tone != 'accent';
  return (toned ? t.toneColor(tone) : t.accent, toned ? t.onTone(tone) : t.onAccent, t.textFaint);
}

class MimiSegment<T> {
  const MimiSegment(this.value, this.label, {this.icon, this.glyph, this.count = 0, this.dim = false, this.key, this.enabled = true, this.urgent = false});

  /// The count is things WAITING ON YOU: drawn in the one needs-you red,
  /// chosen or not, and in every event – the same red the desk's star wears
  /// outside it (walk, Sep 28 2026: red on the star, the event's accent on
  /// the tab, for one number). A status colour keeps its meaning.
  final bool urgent;

  /// Offered but not pickable now – drawn faint, not tappable.
  final bool enabled;
  final T value;
  final String label;
  final IconData? icon;

  /// Drawn in place of [icon] – the Mimi star on the side that asks Mimi.
  final Widget? glyph;

  /// A number after the label, in a chip – the desk's "Needs you 4".
  final int count;

  /// Drawn quieter while not chosen – a tab with nothing in it.
  final bool dim;

  /// For finding one segment ("page-switch-after").
  final Key? key;
}

/// THE SWITCH – the ONE control for choosing between views or positions
/// (DESIGN-SYSTEM.md rule 4): a quiet track, the chosen side lifted onto the
/// card colour, its words in ink. Every switch on the platform is this one –
/// Memories' Photos | Files, New event's Describe | Browse, the page switch in
/// Make it yours, the desk's three tabs, a job's Off · Ask me · Handle it.
/// Until Sep 27 2026 there were five hand-built copies, and they had drifted
/// into three looks (one filled black).
///
/// [tokens] draws it in an event's colours (null: the house's). [compact] is
/// the density for a switch inside a row. [expand] shares the full width; at
/// a large text size an expanded switch keeps every label whole and scrolls
/// sideways rather than shrinking one label to a third of the others.
class MimiSwitch<T> extends StatelessWidget {
  const MimiSwitch({
    super.key,
    required this.value,
    required this.segments,
    required this.onChanged,
    this.expand = false,
    this.compact = false,
    this.tokens,
  });

  final T value;
  final List<MimiSegment<T>> segments;

  /// Null draws the switch read-only: the chosen side still shows, quieter.
  final ValueChanged<T>? onChanged;

  /// Segments share the full width instead of hugging their labels.
  final bool expand;

  /// Inside a row: smaller words, a slimmer track.
  final bool compact;

  /// The event's palette; null for the house colours.
  final DesignTokens? tokens;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final h = context.house;
    final ground = t == null ? h.track : eventPanelGround(t);
    final lift = t == null ? h.segment : eventPanelCardColor(t);
    final ink = t == null ? h.segmentInk : eventPanelInk(t);
    final idle = t == null ? h.muted : t.textMuted;
    final faint = t == null ? h.faint : t.textFaint;
    // An unchosen count sits on its own grey chip in the house (the drafts).
    final countGround = t == null ? h.count : lift;
    final countInk = t == null ? h.countInk : ink;
    final enabled = onChanged != null;
    final words = roleStyle(compact ? TextRole.buttonCompact : TextRole.button, tokens: t);
    final scaler = MediaQuery.textScalerOf(context);

    // WORDS ARE NEVER CUT, AND NEVER SHRUNK ALONE (RENDER-PLAN part 2; the
    // walk, Journey 65). An expanded switch takes equal shares while every
    // label fits one; else each segment takes the width its label needs; and
    // when even that is too wide, every label shrinks by the SAME amount
    // (`_SegmentsRow`). At large text the words keep their size and the row
    // scrolls, the chosen one in view. Shrinking each to fit its equal share
    // drew "Needs you" at a third of the size of "Done", and cutting drew a
    // run club's "All paces" as "All p…" on a 390 device.
    final big = expand && scaler.scale(1) > 1.5;

    Widget frame(bool fit, bool scroll) {
      Widget seg(MimiSegment<T> s) {
        final on = s.value == value;
        final live = enabled && s.enabled;
        final fg = on ? (enabled ? ink : idle) : (live ? idle : faint);
        final label = Text(
          s.label,
          maxLines: 1,
          overflow: fit ? null : TextOverflow.ellipsis,
          style: words.copyWith(color: fg),
        );
        final content = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (s.glyph != null) ...[
              s.glyph!,
              const SizedBox(width: 6),
            ] else if (s.icon != null) ...[
              Icon(s.icon, size: compact ? 14 : 16, color: fg),
              const SizedBox(width: 6),
            ],
            if (fit) label else Flexible(child: label),
            if (s.count > 0) ...[
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: s.urgent ? kHouseDangerFill : (on ? (t?.accent ?? h.sky) : countGround),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${s.count}',
                  style: words.copyWith(
                    fontSize: 11,
                    color: s.urgent ? Colors.white : (on ? (t?.onAccent ?? h.onSky) : countInk),
                  ),
                ),
              ),
            ],
          ],
        );
        final tap = (on || !live) ? null : () => onChanged!(s.value);
        final child = KeyedSubtree(
          key: s.key,
          child: Semantics(
            button: true,
            selected: on,
            enabled: live,
            label: s.count > 0 ? '${s.label}, ${s.count}' : s.label,
            excludeSemantics: true,
            onTap: tap,
            child: MouseRegion(
              cursor: tap == null ? MouseCursor.defer : SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: tap,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  alignment: Alignment.center,
                  // The words set the height, so it grows with the text size
                  // and nothing is ever clipped: 38 at 1x, 32 compact.
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 10 : 14,
                    vertical: compact ? 5 : 7,
                  ),
                  decoration: BoxDecoration(
                    color: on ? lift : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: on
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.08),
                              blurRadius: 6,
                              offset: const Offset(0, 1),
                            ),
                          ]
                        : const [],
                  ),
                  child: Opacity(
                    opacity: s.dim && !on ? 0.55 : 1,
                    child: fit ? FittedBox(fit: BoxFit.scaleDown, child: content) : content,
                  ),
                ),
              ),
            ),
          ),
        );
        return child;
      }

      final Widget row = fit
          ? _SegmentsRow(children: [for (final s in segments) seg(s)])
          : Row(mainAxisSize: MainAxisSize.min, children: [for (final s in segments) seg(s)]);
      return Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: ground,
          borderRadius: BorderRadius.circular(scroll ? 28 : 999),
        ),
        child: scroll ? _SwitchScroll(selected: segments.indexWhere((s) => s.value == value), child: row) : row,
      );
    }

    return frame(expand && !big, big);
  }
}

/// An expanded switch's segments in one row (see [MimiSwitch]): equal shares
/// while every segment fits one, else each its own width with the room left
/// shared in proportion, else every segment narrowed by the same factor –
/// each segment draws its words in a scale-down FittedBox, so the factor is
/// one size for every label. Real layout and real intrinsics (an
/// IntrinsicHeight holds the Messages switch), never a LayoutBuilder.
class _SegmentsRow extends MultiChildRenderObjectWidget {
  const _SegmentsRow({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSegmentsRow();
}

class _SegmentsParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderSegmentsRow extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _SegmentsParentData>, RenderBoxContainerDefaultsMixin<RenderBox, _SegmentsParentData> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _SegmentsParentData) child.parentData = _SegmentsParentData();
  }

  List<RenderBox> get _kids {
    final out = <RenderBox>[];
    for (var c = firstChild; c != null; c = childAfter(c)) {
      out.add(c);
    }
    return out;
  }

  /// Each segment's width for [maxWidth], and the one factor the row is
  /// drawn at (1 unless even their own widths are too wide).
  (List<double>, double) _plan(double maxWidth) {
    final kids = _kids;
    final natural = [for (final k in kids) k.getMaxIntrinsicWidth(double.infinity)];
    if (!maxWidth.isFinite || kids.isEmpty) return (natural, 1.0);
    final total = natural.fold<double>(0, (a, b) => a + b);
    final share = maxWidth / kids.length;
    if (total <= 0 || natural.every((w) => w <= share)) return ([for (final _ in kids) share], 1.0);
    // Its own width, and the room left in proportion.
    if (total <= maxWidth) return ([for (final w in natural) w * maxWidth / total], 1.0);
    // Short of room: every segment at its own width, the row drawn smaller –
    // words, padding and all, by one factor.
    return (natural, maxWidth / total);
  }

  double _scale = 1;

  @override
  double computeMinIntrinsicWidth(double height) => 0;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _kids.fold<double>(0, (a, k) => a + k.getMaxIntrinsicWidth(double.infinity));

  double _height(double width, double Function(RenderBox, double) of) {
    final (w, scale) = _plan(width);
    final kids = _kids;
    var h = 0.0;
    for (var i = 0; i < kids.length; i++) {
      h = math.max(h, of(kids[i], w[i]));
    }
    return h * scale;
  }

  @override
  double computeMinIntrinsicHeight(double width) => _height(width, (k, w) => k.getMinIntrinsicHeight(w));

  @override
  double computeMaxIntrinsicHeight(double width) => _height(width, (k, w) => k.getMaxIntrinsicHeight(w));

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final (w, scale) = _plan(constraints.maxWidth);
    final kids = _kids;
    var h = 0.0;
    for (var i = 0; i < kids.length; i++) {
      h = math.max(h, kids[i].getDryLayout(BoxConstraints.tightFor(width: w[i])).height);
    }
    return constraints.constrain(Size(w.fold<double>(0, (a, b) => a + b) * scale, h * scale));
  }

  @override
  void performLayout() {
    final (w, scale) = _plan(constraints.maxWidth);
    _scale = scale;
    final kids = _kids;
    var h = 0.0;
    for (var i = 0; i < kids.length; i++) {
      kids[i].layout(BoxConstraints.tightFor(width: w[i]), parentUsesSize: true);
      h = math.max(h, kids[i].size.height);
    }
    var x = 0.0;
    for (var i = 0; i < kids.length; i++) {
      (kids[i].parentData! as _SegmentsParentData).offset = Offset(x, (h - kids[i].size.height) / 2);
      x += w[i];
    }
    size = constraints.constrain(Size(x * scale, h * scale));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_scale == 1) {
      defaultPaint(context, offset);
      return;
    }
    context.pushTransform(needsCompositing, offset, Matrix4.diagonal3Values(_scale, _scale, 1), defaultPaint);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_scale != 1) transform.scale(_scale, _scale, 1.0);
    super.applyPaintTransform(child, transform);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_scale == 1) return defaultHitTestChildren(result, position: position);
    return result.addWithPaintTransform(
      transform: Matrix4.diagonal3Values(_scale, _scale, 1),
      position: position,
      hitTest: (r, p) => defaultHitTestChildren(r, position: p),
    );
  }
}

/// The crowded switch's sideways scroll, which keeps the chosen segment in
/// view – on the first frame and whenever the choice moves.
class _SwitchScroll extends StatefulWidget {
  const _SwitchScroll({required this.selected, required this.child});

  final int selected;
  final Widget child;

  @override
  State<_SwitchScroll> createState() => _SwitchScrollState();
}

class _SwitchScrollState extends State<_SwitchScroll> {
  final _controller = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(animate: false));
  }

  @override
  void didUpdateWidget(_SwitchScroll old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected) WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(animate: true));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _reveal({required bool animate}) {
    if (!mounted || !_controller.hasClients || widget.selected < 0) return;
    final row = context.findRenderObject();
    RenderBox? target;
    var i = 0;
    void visit(RenderObject o) {
      if (target != null) return;
      if (o is RenderFlex) {
        o.visitChildren((c) {
          if (i++ == widget.selected && c is RenderBox) target = c;
        });
        return;
      }
      o.visitChildren(visit);
    }

    if (row != null) visit(row);
    final t = target;
    if (t == null || !t.hasSize) return;
    final parentData = t.parentData;
    if (parentData is! FlexParentData) return;
    final left = parentData.offset.dx;
    final view = _controller.position.viewportDimension;
    final goal = (left + t.size.width / 2 - view / 2).clamp(0.0, _controller.position.maxScrollExtent);
    if (animate) {
      _controller.animateTo(goal, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    } else {
      _controller.jumpTo(goal);
    }
  }

  @override
  Widget build(BuildContext context) =>
      SingleChildScrollView(controller: _controller, scrollDirection: Axis.horizontal, child: widget.child);
}

// ── SURFACES ───────────────────────────────────────────────────────────────

/// ONE CARD per group: white with a hairline and the lightest lift (dark
/// mode: near-black, no lift). Rows inside are split by dividers, never
/// separately bordered — a card holding bordered boxes is the "cards in
/// cards" look this replaces.
class MimiCard extends StatelessWidget {
  const MimiCard({super.key, required Widget this.child, this.padding = const EdgeInsets.all(18)})
      : rows = null,
        indent = 0;

  /// Rows with a divider between each, edge to edge inside the card.
  const MimiCard.rows({super.key, required List<Widget> this.rows, this.indent = 64})
      : padding = EdgeInsets.zero,
        child = null;

  final Widget? child;
  final List<Widget>? rows;
  final double indent;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    final list = rows;
    final content = list == null
        ? child!
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < list.length; i++) ...[
                if (i > 0 && mimiCardHairline(list, i, indent) != null)
                  Divider(height: 1, thickness: 1, indent: mimiCardHairline(list, i, indent), color: h.divider),
                list[i],
              ],
            ],
          );
    return Container(
      width: double.infinity,
      decoration: h.cardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(padding: padding, child: content),
      ),
    );
  }
}

/// A GROUP'S NAME INSIDE A CARD – a day, "If it happens", "Add to Plans":
/// the third of the three levels (DESIGN-SYSTEM pattern 1). A column is ONE
/// card (owner, Sep 28 2026, desk-rundown-drafts.html draft A): its groups
/// are these labels, never section headings over cards of their own. The
/// card draws a full-width hairline over the label and none under it, so a
/// group reads as one run. [tokens] draws it in an event's colours.
class MimiGroupLabel extends StatelessWidget {
  const MimiGroupLabel(this.text, {super.key, this.tokens, this.trailing});

  final String text;
  final DesignTokens? tokens;

  /// The group's main action, on its title (Sep 29 2026: "Add" on the
  /// desk's alerts and automations – a main action rides the title, never
  /// a row of the list).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => trailing == null
      ? Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
          child: RoleLabel(text, tokens: tokens),
        )
      : Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 0),
          child: Row(
            children: [
              Expanded(child: RoleLabel(text, tokens: tokens)),
              trailing!,
            ],
          ),
        );
}

/// Where the hairline before row [i] of a card starts: full width over a
/// [MimiGroupLabel], none under one, [indent] between two rows.
double? mimiCardHairline(List<Widget> rows, int i, double indent) {
  if (rows[i - 1] is MimiGroupLabel) return null;
  if (rows[i] is MimiGroupLabel) return 0;
  return indent;
}

/// An icon in the grey circle — the mark every row and door wears.
/// THE HOUSE EMPTY STATE (walk, Sep 28 2026 – there were four: an icon circle
/// with a heading, a bare icon and a line, a row in a card, a bare icon with a
/// heading). The grey icon circle, a heading, the muted line under it, centred;
/// [action] under them when there is a way forward. Inside an event it is
/// `EventPanelEmpty`, the same shape in the event's colours.
class MimiEmptyState extends StatelessWidget {
  const MimiEmptyState({super.key, required this.icon, required this.title, this.line, this.action});

  final IconData icon;
  final String title;
  final String? line;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MimiIconDot(icon, size: 56),
          const SizedBox(height: 12),
          MimiHeading(title),
          if (line != null) ...[
            const SizedBox(height: 4),
            Text(
              line!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: MimiType.rowLine, height: 1.4, color: context.house.muted),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 12), action!],
        ],
      ),
    );
  }
}

class MimiIconDot extends StatelessWidget {
  const MimiIconDot(this.icon, {super.key, this.size = 36});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: h.circle, shape: BoxShape.circle),
      child: Icon(icon, size: size * 0.5, color: h.circleInk),
    );
  }
}

/// A ROW on a card: icon dot, bold title, muted line, then a badge, a
/// trailing widget, or a chevron when it goes somewhere.
class MimiRow extends StatelessWidget {
  const MimiRow({
    super.key,
    required this.title,
    this.icon,
    this.lead,
    this.subtitle,
    this.badge = 0,
    this.trailing,
    this.onTap,
    this.quiet = false,
  });

  final String title;
  final IconData? icon;

  /// An empty state's row: the title in the muted ink, as the desk's own
  /// empty rows draw it.
  final bool quiet;

  /// Stands in for the icon dot – the Mimi star on a row that is Mimi's.
  final Widget? lead;
  final String? subtitle;
  final int badge;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final h = context.house;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            if (lead != null) ...[
              lead!,
              const SizedBox(width: 14),
            ] else if (icon != null) ...[
              MimiIconDot(icon!),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: roleStyle(TextRole.rowTitle, house: h, color: quiet ? h.muted : null)),
                  if (subtitle != null)
                    Text(subtitle!, style: roleStyle(TextRole.rowLine, house: h)),
                ],
              ),
            ),
            if (badge > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: const BoxDecoration(
                  color: kHouseDangerFill,
                  borderRadius: BorderRadius.all(Radius.circular(999)),
                ),
                child: Text(
                  '$badge',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              trailing!,
            ] else if (onTap != null) ...[
              const SizedBox(width: 6),
              Icon(Icons.chevron_right, size: 18, color: h.faint),
            ],
          ],
        ),
      ),
    );
  }
}
