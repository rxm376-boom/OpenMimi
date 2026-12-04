// lib/widgets/house_palette.dart
//
// THE HOUSE PALETTE (HOUSE-PALETTE-PLAN, owner, Sep 28 2026) – every colour
// the platform's own screens draw in, in two looks: the default (white cards
// on a neutral grey page, draft 3) and dark mode (near-black cards on a darker
// page, draft 1). With neutral surfaces the event covers are the only colour
// on the page; sky blue is left for the wordmark, the lead card's day, blue
// links, the chosen count and the one main button's fill.
//
// WHO GETS WHICH. Dark mode is an ACCOUNT-level switch (Profile settings),
// off by default, never read from the device. It reaches a widget only
// through [HouseScope], which every platform screen installs (`MimiScreen`,
// the home, `MimiPanelTheme`, the house sheets). Everything reads its colours
// with `context.house`; the `kMimi…` constants in mimi_ui.dart stay as the
// light values, for code with no context.
//
// THE EVENT WALL. Everything inside an event wears the event's theme (owner),
// so the house's dark look must never reach into one. An event screen marks
// itself with [EventWallScope]; a [HouseScope] under one – or on any route
// opened from inside an event (a sheet, the You screen from the event's
// profile door) – draws the light look, exactly as before dark mode existed.
// [HouseRouteLedger] is what knows which routes sit above an event.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../renderer/design_tokens.dart';
import '../theme/theme_provider.dart';
import 'event_panel.dart' show eventPanelCardColor, eventPanelCardShadow, eventPanelInk;
import 'mimi_ui.dart' show mimiCheckboxTheme, mimiRadioTheme;
import 'mimi_wordmark.dart';

/// Every house colour, one look's worth. Read it with `context.house`.
@immutable
class HousePalette {
  const HousePalette._({
    required this.dark,
    required this.ground,
    required this.card,
    required this.hairline,
    required this.divider,
    required this.text,
    required this.body,
    required this.muted,
    required this.faint,
    required this.field,
    required this.ink,
    required this.circle,
    required this.circleInk,
    required this.pill,
    required this.pillEdge,
    required this.pillInk,
    required this.primaryOff,
    required this.primaryOffInk,
    required this.track,
    required this.segment,
    required this.segmentInk,
    required this.count,
    required this.countInk,
    required this.soft,
    required this.coverEdge,
    required this.danger,
    required this.dangerGround,
    required this.good,
    required this.goodGround,
    required this.headsUp,
    required this.headsUpGround,
    required this.cardShadow,
    this.sky = MimiBrand.skyBlue,
    this.onSky = kHouseOnSky,
  });

  /// THE HOUSE PIECES IN AN EVENT'S COLOURS – for a platform surface opened
  /// from inside an event (the message sheet from the People panel), which
  /// must wear the event's theme like everything else in there. The pieces
  /// read `context.house` as usual and get the event's surfaces, inks and
  /// accent; the status colours keep their meanings.
  factory HousePalette.fromEvent(DesignTokens t) {
    final base = t.isDark ? darkLook : light;
    final card = eventPanelCardColor(t);
    final ink = eventPanelInk(t);
    return HousePalette._(
      dark: t.isDark,
      ground: t.surface,
      card: card,
      hairline: t.hairline,
      divider: t.hairline,
      text: t.textStrong,
      body: t.text,
      muted: t.textMuted,
      faint: t.textFaint,
      field: t.border,
      ink: ink,
      circle: t.surfaceInset,
      circleInk: ink,
      pill: t.surfaceInset,
      pillEdge: t.surfaceInset,
      pillInk: ink,
      primaryOff: t.surfaceInset,
      primaryOffInk: t.textFaint,
      track: t.surfaceInset,
      segment: card,
      segmentInk: ink,
      count: card,
      countInk: ink,
      soft: t.accentSoft,
      coverEdge: base.coverEdge,
      danger: base.danger,
      dangerGround: base.dangerGround,
      good: base.good,
      goodGround: base.goodGround,
      headsUp: base.headsUp,
      headsUpGround: base.headsUpGround,
      cardShadow: eventPanelCardShadow(t),
      sky: t.accent,
      onSky: t.onAccent,
    );
  }

  /// True for dark mode.
  final bool dark;

  /// The page behind everything.
  final Color ground;

  /// A card, a sheet, a dialog.
  final Color card;

  /// A card's edge.
  final Color hairline;

  /// Between rows inside a card.
  final Color divider;

  /// Titles and row titles.
  final Color text;

  /// Reading text.
  final Color body;

  /// The line under a row's title.
  final Color muted;

  /// Hints, placeholders, chevrons.
  final Color faint;

  /// A field's edge, a grabber.
  final Color field;

  /// Blue text: a link, the lead card's day.
  final Color ink;

  /// A round button or icon dot ON A CARD, and its ink.
  final Color circle;
  final Color circleInk;

  /// A pill, and a round button standing ON THE PAGE: its fill, edge and ink.
  final Color pill;
  final Color pillEdge;
  final Color pillInk;

  /// The one main button while it cannot be pressed: the pill's ground, with
  /// [pillEdge] around it, and faint words.
  final Color primaryOff;
  final Color primaryOffInk;

  /// The switch: its track, the chosen side and that side's words.
  final Color track;
  final Color segment;
  final Color segmentInk;

  /// A count on an unchosen segment.
  final Color count;
  final Color countInk;

  /// A chosen or highlighted ground (was the sky-blue `softBlue`).
  final Color soft;

  /// The thin inner edge on every cover and thumbnail, so a pale cover keeps
  /// its shape on a white card.
  final Color coverEdge;

  /// The status colours – meanings – with the ground under each. Dark mode
  /// has its own values: today's red is 2.7:1 on a dark card. A FILL (a badge,
  /// the destructive button) keeps [kHouseDangerFill] in both looks.
  final Color danger;
  final Color dangerGround;
  final Color good;
  final Color goodGround;
  final Color headsUp;
  final Color headsUpGround;

  /// A card's lift: the softest shadow in light, none in dark.
  final List<BoxShadow> cardShadow;

  /// Sky blue: the wordmark, the chosen count, the main button's fill (an
  /// event's accent, in [HousePalette.fromEvent]).
  final Color sky;

  /// The ink on a sky fill.
  final Color onSky;

  Brightness get brightness => dark ? Brightness.dark : Brightness.light;

  /// The house panel's ground (was `MimiPanelTheme.background`).
  Color get panel => ground;

  /// The edge a filled button wears while it cannot be pressed ([primaryOff]).
  WidgetStateProperty<BorderSide?> get offEdge => WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.disabled) ? BorderSide(color: pillEdge) : BorderSide.none,
      );

  /// A row under the pointer: the faintest wash of the ink.
  Color get hover => dark ? const Color(0x0AFFFFFF) : const Color(0x06000000);

  /// The one card look: fill, hairline and lift.
  BoxDecoration cardDecoration({double radius = 18}) => BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: hairline),
        boxShadow: cardShadow,
      );

  /// DRAFT 3, the default look.
  static const HousePalette light = HousePalette._(
    dark: false,
    ground: Color(0xFFF3F4F6),
    card: Color(0xFFFFFFFF),
    hairline: Color(0xFFE5E7EA),
    divider: Color(0xFFECEEF0),
    text: Color(0xFF14171B),
    body: Color(0xFF2E3439),
    muted: Color(0xFF666D74),
    faint: Color(0xFF8A9097),
    field: Color(0xFFD0D4D8),
    ink: Color(0xFF2E7FA6),
    circle: Color(0xFFF0F1F3),
    circleInk: Color(0xFF2E3439),
    pill: Color(0xFFFFFFFF),
    pillEdge: Color(0xFFE5E7EA),
    pillInk: Color(0xFF14171B),
    // The pill's white with its hairline (the button draws the edge): a grey
    // fill was all but invisible on the grey page (owner's screenshot of New
    // event, Sep 28 2026).
    primaryOff: Color(0xFFFFFFFF),
    primaryOffInk: Color(0xFF8A9097),
    track: Color(0xFFE8EAED),
    segment: Color(0xFFFFFFFF),
    segmentInk: Color(0xFF14171B),
    count: Color(0xFFDDE0E4),
    countInk: Color(0xFF2E3439),
    soft: Color(0xFFE8EAED),
    coverEdge: Color(0x0F000000),
    danger: StatusColours.danger,
    dangerGround: Color(0xFFFDE7E9),
    good: StatusColours.good,
    goodGround: Color(0xFFE7F5EA),
    headsUp: StatusColours.headsUp,
    headsUpGround: Color(0xFFFFF1E3),
    cardShadow: [
      BoxShadow(color: Color(0x0A101820), blurRadius: 2, offset: Offset(0, 1)),
      BoxShadow(color: Color(0x0A101820), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  /// DRAFT 1, dark mode.
  static const HousePalette darkLook = HousePalette._(
    dark: true,
    ground: Color(0xFF0C0D0F),
    card: Color(0xFF17181B),
    hairline: Color(0xFF222428),
    divider: Color(0xFF25272C),
    text: Color(0xFFF5F6F7),
    body: Color(0xFFD9DCE0),
    muted: Color(0xFF9EA3AA),
    faint: Color(0xFF737980),
    field: Color(0xFF3A3D43),
    ink: Color(0xFF87CEEB),
    circle: Color(0xFF232529),
    circleInk: Color(0xFFEDEFF1),
    pill: Color(0xFF17181B),
    pillEdge: Color(0xFF26292E),
    pillInk: Color(0xFFEDEFF1),
    primaryOff: Color(0xFF17181B),
    primaryOffInk: Color(0xFF737980),
    // A shade off the card, so a switch inside a card still shows its track
    // (the draft only drew one on the page).
    track: Color(0xFF1D1F23),
    segment: Color(0xFF2A2D32),
    segmentInk: Color(0xFFFFFFFF),
    count: Color(0xFF26292E),
    countInk: Color(0xFFD9DCE0),
    soft: Color(0xFF2A2D32),
    coverEdge: Color(0x14FFFFFF),
    danger: StatusColours.dangerDark,
    dangerGround: Color(0xFF3A1F1E),
    good: StatusColours.goodDark,
    goodGround: Color(0xFF1C2B21),
    headsUp: StatusColours.headsUpDark,
    headsUpGround: Color(0xFF33271A),
    cardShadow: [],
  );

  /// The palette in effect here: the look of the nearest [HouseScope], light
  /// where there is none.
  static HousePalette of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HouseColors>()?.palette ?? light;
}

/// The ink on a sky fill – the same in both looks.
const Color kHouseOnSky = Color(0xFF0B1220);

/// The error red as a FILL, with white ink on it – a badge, the destructive
/// button. The same in both looks: white on it reads either way.
const Color kHouseDangerFill = StatusColours.danger;

extension HouseOf on BuildContext {
  /// The house colours here (see [HousePalette]).
  HousePalette get house => HousePalette.of(this);
}

/// Carries a [HousePalette] down the tree. An [InheritedTheme], so a sheet or
/// dialog opened from a house screen keeps its look.
class HouseColors extends InheritedTheme {
  const HouseColors({super.key, required this.palette, required super.child});

  final HousePalette palette;

  @override
  Widget wrap(BuildContext context, Widget child) => HouseColors(palette: palette, child: child);

  @override
  bool updateShouldNotify(HouseColors oldWidget) => !identical(palette, oldWidget.palette);
}

/// A PLATFORM SCREEN'S LOOK: the account's (dark mode or not), unless this is
/// inside an event, where it is always the light look. Installs the palette
/// and, for dark mode, a Material theme to match, so a stock switch, field or
/// dialog on a house screen follows too.
class HouseScope extends StatelessWidget {
  const HouseScope({super.key, required this.child, this.palette});

  final Widget child;

  /// Forces a look (tests, and the device render passes).
  final HousePalette? palette;

  static bool _accountDark(BuildContext context) {
    try {
      return context.select<ThemeProvider, bool>((t) => t.darkMode);
    } on ProviderNotFoundException {
      return false;
    }
  }

  /// Whether this spot is inside an event: under an event screen, or on a
  /// route opened from one.
  static bool walled(BuildContext context) =>
      EventWall.inside(context) || HouseRouteLedger.instance.aboveAnEvent(ModalRoute.of(context));

  @override
  Widget build(BuildContext context) {
    // Inside an event, a platform piece keeps what it was given there – the
    // event's colours (`HousePalette.fromEvent`), else the light look – and
    // never the account's dark mode.
    final p = palette ??
        (walled(context)
            ? (context.dependOnInheritedWidgetOfExactType<HouseColors>()?.palette ?? HousePalette.light)
            : (_accountDark(context) ? HousePalette.darkLook : HousePalette.light));
    final colours = HouseColors(palette: p, child: child);
    // The app's own theme is already the light house theme (main.dart).
    if (!p.dark) return colours;
    return Theme(data: houseTheme(p), child: colours);
  }
}

/// The Material theme for a house look: stock widgets (a Switch, a text
/// field, a dialog, a bottom sheet, a menu) in the palette's colours, and no
/// hue in any surface.
ThemeData houseTheme(HousePalette p) {
  final scheme = ColorScheme.fromSeed(
    seedColor: p.faint,
    brightness: p.brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
  ).copyWith(
    primary: p.sky,
    onPrimary: p.onSky,
    primaryContainer: p.soft,
    onPrimaryContainer: p.text,
    secondary: p.ink,
    onSecondary: p.card,
    secondaryContainer: p.soft,
    onSecondaryContainer: p.text,
    surface: p.card,
    onSurface: p.text,
    onSurfaceVariant: p.muted,
    surfaceContainerLowest: p.card,
    surfaceContainerLow: p.card,
    surfaceContainer: p.card,
    surfaceContainerHigh: p.card,
    surfaceContainerHighest: p.circle,
    surfaceTint: Colors.transparent,
    outline: p.field,
    outlineVariant: p.hairline,
    error: p.danger,
    errorContainer: p.dangerGround,
    onErrorContainer: p.danger,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);
  final fieldBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: p.field),
  );
  return base.copyWith(
    scaffoldBackgroundColor: p.ground,
    canvasColor: p.card,
    cardColor: p.card,
    dividerColor: p.divider,
    dividerTheme: DividerThemeData(color: p.divider, space: 1, thickness: 1),
    textTheme: base.textTheme.apply(bodyColor: p.text, displayColor: p.text),
    iconTheme: base.iconTheme.copyWith(color: p.body),
    listTileTheme: base.listTileTheme.copyWith(textColor: p.text, iconColor: p.body),
    dialogTheme: base.dialogTheme.copyWith(backgroundColor: p.card, surfaceTintColor: Colors.transparent),
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: p.card,
      modalBackgroundColor: p.card,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: p.field,
    ),
    popupMenuTheme: base.popupMenuTheme.copyWith(color: p.card, surfaceTintColor: Colors.transparent),
    cardTheme: CardThemeData(
      color: p.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(16)),
        side: BorderSide(color: p.hairline),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      hintStyle: TextStyle(color: p.faint),
      border: fieldBorder,
      enabledBorder: fieldBorder,
      focusedBorder: fieldBorder.copyWith(borderSide: BorderSide(color: p.sky, width: 2)),
    ),
    textSelectionTheme: TextSelectionThemeData(cursorColor: p.ink, selectionHandleColor: p.ink),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.sky),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: p.ink)),
    checkboxTheme: mimiCheckboxTheme(house: p),
    radioTheme: mimiRadioTheme(house: p),
  );
}

/// THE WALL'S MARK: an event screen's content sits under one. A
/// [HouseScope] below it draws the light look.
class EventWall extends InheritedTheme {
  const EventWall({super.key, required super.child});

  static bool inside(BuildContext context) => context.getInheritedWidgetOfExactType<EventWall>() != null;

  @override
  Widget wrap(BuildContext context, Widget child) => EventWall(child: child);

  @override
  bool updateShouldNotify(EventWall oldWidget) => false;
}

/// Put around an event screen's content: marks it with [EventWall] and tells
/// [HouseRouteLedger] that its route is an event, so every route opened from
/// it counts as inside the event.
class EventWallScope extends StatefulWidget {
  const EventWallScope({super.key, required this.child});

  final Widget child;

  @override
  State<EventWallScope> createState() => _EventWallScopeState();
}

class _EventWallScopeState extends State<EventWallScope> {
  Route<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (!identical(route, _route)) {
      if (_route != null) HouseRouteLedger.instance.unmarkEvent(_route!);
      _route = route;
      if (route != null) HouseRouteLedger.instance.markEvent(route);
    }
  }

  @override
  void dispose() {
    if (_route != null) HouseRouteLedger.instance.unmarkEvent(_route!);
    super.dispose();
  }

  // The light look underneath, whatever sits above: nothing the house draws
  // in here takes the account's dark mode, even an event drawn inside a
  // platform screen.
  @override
  Widget build(BuildContext context) =>
      EventWall(child: HouseColors(palette: HousePalette.light, child: widget.child));
}

/// The root navigator's routes in order, and which of them are events – so a
/// route can tell whether it was opened from inside an event. Attached to the
/// app's `MaterialApp.navigatorObservers`.
class HouseRouteLedger extends NavigatorObserver {
  HouseRouteLedger._();

  static final HouseRouteLedger instance = HouseRouteLedger._();

  final List<Route<dynamic>> _stack = [];
  final Set<Route<dynamic>> _events = {};

  void markEvent(Route<dynamic> route) => _events.add(route);

  void unmarkEvent(Route<dynamic> route) => _events.remove(route);

  /// True when an event's route lies beneath [route].
  bool aboveAnEvent(Route<dynamic>? route) {
    if (route == null || _events.isEmpty) return false;
    final i = _stack.indexOf(route);
    if (i < 0) return false;
    for (var j = 0; j < i; j++) {
      if (_events.contains(_stack[j])) return true;
    }
    return false;
  }

  void _drop(Route<dynamic> route) {
    _stack.remove(route);
    _events.remove(route);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // A navigator torn down whole (a signed-out swap, a test) reports no
    // pops; its routes are no longer active, so they go here.
    _stack.removeWhere((r) => !r.isActive);
    _events.removeWhere((r) => !r.isActive);
    _stack.add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _drop(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _drop(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final i = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (oldRoute != null) _events.remove(oldRoute);
    if (newRoute == null) {
      if (i >= 0) _stack.removeAt(i);
    } else if (i >= 0) {
      _stack[i] = newRoute;
    } else {
      _stack.add(newRoute);
    }
  }
}
