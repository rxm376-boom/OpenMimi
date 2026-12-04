// lib/widgets/event_panel.dart
//
// THE EVENT PANEL — one chrome for every second layer inside an event.
//
// People was a centred dialog, Settings a full-screen page, Messages another
// dialog, the desk a bottom sheet, and anything opened from inside one of
// those stacked a further dialog on top. Five shapes for one kind of thing,
// and each owned its own idea of a header, a close button and a width.
//
// Now there is one:
//
//   * WIDE   a panel sliding in from the right, the side panes' own column
//            grown to full height — "Open" on a pane becomes that pane.
//   * NARROW a tall sheet from the bottom.
//
// Both carry the same header (back when there is somewhere to go back to,
// the title, the page's own actions, close) and wear the EVENT's palette,
// because everything inside an event is the event.
//
// A PANEL IS A STACK, NOT A PILE. `showEventPanel` called from inside a panel
// pushes a page onto that panel instead of opening a second one, so the
// access picker, Invite, the composer and every desk sub-flow slide in where
// the person already is, and back returns them to where they were. Callers
// never have to know whether they are already inside one — which is what lets
// any surface adopt the chrome without its callers changing.
//
// Confirmations ("Call it off?") stay ordinary dialogs. A question that needs
// an answer before anything else happens is a different object from a place
// you go.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../adaptive_modal.dart';
import '../renderer/design_tokens.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// Width at or above which a panel slides in from the right.
const double kEventPanelBreakpoint = 760;

/// The panel's width on a wide window.
const double kEventPanelWidth = 440;

/// Present [builder] (which should return an [EventPanelPage]) as the event
/// panel — or, when [context] is already inside one, push it onto that panel.
///
/// [tokens] is the event's palette. When omitted it is taken from the panel
/// this is opened from, then from the event screen currently showing
/// ([EventPanel.ambientTokens]), then a neutral fallback.
Future<T?> showEventPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  DesignTokens? tokens,
  String barrierLabel = 'Panel',
}) {
  // Inside a panel — or while one is open at all. A panel sits behind a modal
  // barrier, so anything asking for a panel while one is up was started from
  // inside it, even when the caller only holds the event screen's context
  // (the desk's intents run with that one). Either way it slides in on top of
  // what is showing, and back comes home.
  // (A panel that is on its way out — popped, still animating — is not open.)
  final live = _openPanels.where(
    (p) => p.mounted && (ModalRoute.of(p.context)?.isActive ?? false),
  );
  final navKey = EventPanelScope.find(context)?.navigatorKey ??
      (live.isEmpty ? null : live.last._nav);
  final nav = navKey?.currentState;
  if (nav != null) return nav.push<T>(_pageRoute<T>(builder));

  final t = tokens ??
      EventPanel.ambientTokens ??
      DesignTokens.fallback(Brightness.light);
  final size = MediaQuery.sizeOf(context);

  if (size.width >= kEventPanelBreakpoint) {
    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: true,
      barrierLabel: barrierLabel,
      barrierColor: Colors.black.withValues(alpha: 0.28),
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (routeCtx, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 12, 12, 12),
          child: Material(
            color: t.surface,
            elevation: 12,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(18),
            child: SizedBox(
              width: math.min(kEventPanelWidth, size.width - 32),
              height: double.infinity,
              child: _EventPanelFrame(
                tokens: t,
                root: builder,
                close: ([result]) => Navigator.of(routeCtx).pop(result),
              ),
            ),
          ),
        ),
      ),
      transitionBuilder: (ctx, anim, _, child) => SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
        child: child,
      ),
    );
  }

  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (routeCtx) => FractionallySizedBox(
      heightFactor: 0.94,
      child: Material(
        color: t.surface,
        clipBehavior: Clip.antiAlias,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        child: _EventPanelFrame(
          tokens: t,
          root: builder,
          close: ([result]) => Navigator.of(routeCtx).pop(result),
          grabber: true,
        ),
      ),
    ),
  );
}

/// Helpers for code running inside a panel page.
class EventPanel {
  EventPanel._();

  /// The palette of the event screen currently on show, for panels opened
  /// from a context that cannot see it (a State's own context, a service
  /// callback). The event screen sets it as it builds.
  static DesignTokens? ambientTokens;

  /// Leave the current page: back one page, or close the panel from its
  /// first page. Outside a panel it is an ordinary pop. Capture it BEFORE an
  /// await — the returned callback needs no context.
  static void Function([Object? result]) popper(BuildContext context) {
    final nav = Navigator.of(context);
    final scope = EventPanelScope.find(context);
    return ([result]) {
      if (scope != null && !nav.canPop()) {
        scope.close(result);
      } else {
        nav.pop(result);
      }
    };
  }

  /// Close the whole panel, whatever page is showing.
  static void close(BuildContext context, [Object? result]) {
    final scope = EventPanelScope.find(context);
    if (scope != null) {
      scope.close(result);
    } else {
      Navigator.of(context).maybePop(result);
    }
  }

  /// Is this context inside a panel?
  static bool isIn(BuildContext context) => EventPanelScope.find(context) != null;
}

/// What a page inside a panel can reach: the panel's own page stack, how to
/// close it, and its palette.
class EventPanelScope extends InheritedWidget {
  const EventPanelScope({
    super.key,
    required this.navigatorKey,
    required this.close,
    required this.tokens,
    this.closeButton = true,
    required super.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final void Function([Object? result]) close;
  final DesignTokens tokens;

  /// Do this panel's pages draw a close button? False where the panel stands
  /// in the event's column and its toolbar button puts it away.
  final bool closeButton;

  /// For build methods: rebuilds when the panel's palette changes.
  static EventPanelScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EventPanelScope>();

  /// For callbacks: a lookup that registers no dependency.
  static EventPanelScope? find(BuildContext context) =>
      context.getInheritedWidgetOfExactType<EventPanelScope>();

  @override
  bool updateShouldNotify(EventPanelScope old) => tokens != old.tokens || closeButton != old.closeButton;
}

/// The Theme every panel wears: the event's accent and grounds.
ThemeData eventPanelTheme(DesignTokens t) {
  final scheme = ColorScheme.fromSeed(
    seedColor: t.accent,
    brightness: t.brightness,
  ).copyWith(surface: t.surface, onSurface: t.text, outlineVariant: t.border);

  // EVERY WORD IN THE EVENT'S FACE (owner, Sep 27 2026: everything inside an
  // event is the event's). Text a panel draws without a role – a field, a
  // chip, a dialog's line – takes the theme's face, and ThemeData's own
  // default is the platform's, so a row's words sat in the system face under
  // a heading in the event's.
  final face = t.inBodyFace(const TextStyle());

  return ThemeData(
    useMaterial3: true,
    fontFamily: face.fontFamily,
    fontFamilyFallback: face.fontFamilyFallback,
    colorScheme: scheme,
    scaffoldBackgroundColor: t.surface,
    canvasColor: t.surface,
    dividerColor: t.hairline,
    dividerTheme: DividerThemeData(color: t.hairline, space: 1, thickness: 1),
    checkboxTheme: mimiCheckboxTheme(tokens: t),
    radioTheme: mimiRadioTheme(tokens: t),
  );
}

class _EventPanelFrame extends StatefulWidget {
  const _EventPanelFrame({
    required this.tokens,
    required this.root,
    required this.close,
    this.grabber = false,
  });

  final DesignTokens tokens;
  final WidgetBuilder root;
  final void Function([Object? result]) close;
  final bool grabber;

  @override
  State<_EventPanelFrame> createState() => _EventPanelFrameState();
}

/// The panels on screen, oldest first.
final List<_EventPanelFrameState> _openPanels = [];

class _EventPanelFrameState extends State<_EventPanelFrame> {
  final GlobalKey<NavigatorState> _nav = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    _openPanels.add(this);
  }

  @override
  void dispose() {
    _openPanels.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;

    return Theme(
      data: eventPanelTheme(t),
      child: EventPanelScope(
        navigatorKey: _nav,
        close: widget.close,
        tokens: t,
        // SNACKBARS. A bottom sheet covers the event screen's own snackbar
        // slot, so the sheet carries a Scaffold registered with the app's
        // messenger (none of its own): feedback shows in the sheet, and a
        // message raised as it closes ("Saved") is still on the screen
        // underneath afterwards. A side panel leaves that slot in view, and a
        // second Scaffold there would show every snackbar twice.
        child: _maybeScaffold(
          grabber: widget.grabber,
          color: t.surface,
          body: Column(
            children: [
              if (widget.grabber)
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 2),
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: t.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              Expanded(
                // System back walks the panel's own stack before it closes
                // the panel.
                child: PopScope(
                  canPop: false,
                  onPopInvokedWithResult: (didPop, _) {
                    if (didPop) return;
                    final nav = _nav.currentState;
                    if (nav != null && nav.canPop()) {
                      nav.pop();
                    } else {
                      widget.close();
                    }
                  },
                  child: Navigator(
                    key: _nav,
                    onGenerateRoute: (_) => _pageRoute<void>(widget.root),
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

/// THE PANEL, STANDING IN PLACE rather than sliding in over the event
/// (ONE-PANEL-PLAN, owner Sep 26 2026): Make it yours stands in the event's
/// right-hand column on a wide window and at the foot of a device, and its
/// pages – Settings among them – are this panel's own stack. A page inside
/// pushes with [showEventPanel] exactly as it would inside a sliding panel,
/// so Settings and every sub-flow work unchanged; back walks the stack and
/// the pages' close button calls [close].
///
/// NOT listed among the open panels: a panel opened from the event screen
/// itself (People, Messages) is its own and must not land in this stack.
class EventPanelEmbed extends StatefulWidget {
  const EventPanelEmbed({
    super.key,
    required this.tokens,
    required this.root,
    required this.close,
    this.navigatorKey,
    this.observers = const [],
    this.closeButton = true,
  });

  final DesignTokens tokens;

  /// False in the event's column (owner, Sep 28 2026): what stands there is
  /// put away by its own toolbar button, so no page of it draws a close.
  final bool closeButton;

  /// The first page (an [EventPanelPage]).
  final WidgetBuilder root;

  /// The pages' close button: the host's way out of the whole panel.
  final void Function([Object? result]) close;

  /// For the owner of the embed to walk the stack (back to the first page).
  final GlobalKey<NavigatorState>? navigatorKey;

  final List<NavigatorObserver> observers;

  @override
  State<EventPanelEmbed> createState() => _EventPanelEmbedState();
}

class _EventPanelEmbedState extends State<EventPanelEmbed> {
  late final GlobalKey<NavigatorState> _nav = widget.navigatorKey ?? GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    return Theme(
      data: eventPanelTheme(t),
      child: EventPanelScope(
        navigatorKey: _nav,
        close: widget.close,
        tokens: t,
        closeButton: widget.closeButton,
        child: NavigatorPopHandler(
          // System back walks the stack; on the first page it is the event
          // screen's to handle (the panel's own close asks before leaving).
          onPopWithResult: (_) => _nav.currentState?.maybePop(),
          child: Navigator(
            key: _nav,
            observers: widget.observers,
            onGenerateRoute: (_) => _pageRoute<void>(widget.root),
          ),
        ),
      ),
    );
  }
}

/// Push [builder] as a page of the panel [context] is in – the same slide
/// [showEventPanel] gives a page pushed from inside a panel – with a route
/// [name] the panel's owner can read (which page is showing).
/// A panel's title on one line. A wide event face squeezed "Make it yours"
/// to "Make it yo…" at 390 (WALK-LOG Journey 40): a title that is a little
/// too wide shrinks to fit (down to three quarters), and only a longer one
/// still ends in "…".
class _FittingTitle extends StatelessWidget {
  final String text;
  final TextStyle style;
  const _FittingTitle(this.text, this.style);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, c) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: style),
            maxLines: 1,
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final width = painter.width;
          painter.dispose();
          final ratio = c.maxWidth.isFinite && width > 0 ? c.maxWidth / width : 1.0;
          final size = style.fontSize;
          final fitted = ratio < 1 && ratio >= 0.75 && size != null ? style.copyWith(fontSize: size * ratio * 0.98) : style;
          return Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: fitted);
        },
      );
}

/// A confirmation INSIDE an event, in the event's own colours – the Save
/// and Discard questions were house white over a dark event (WALK-LOG
/// Journey 39, Part 1 #11; "inside an event everything wears the event's
/// theme"). Outside an event, or before its tokens are known, the house
/// panel look ([fallback], `MimiPanelTheme` at the call sites).
class EventDialogTheme extends StatelessWidget {
  final Widget child;
  final Widget Function(Widget child) fallback;

  const EventDialogTheme({super.key, required this.child, required this.fallback});

  @override
  Widget build(BuildContext context) {
    final t = EventPanel.ambientTokens;
    if (t == null) return fallback(child);
    return HouseColors(palette: HousePalette.fromEvent(t), child: Theme(data: eventPanelTheme(t), child: child));
  }
}

Future<T?> pushEventPanelPage<T>(BuildContext context, WidgetBuilder builder, {String? name}) {
  final nav = EventPanelScope.find(context)?.navigatorKey.currentState ?? Navigator.of(context);
  return nav.push<T>(_pageRoute<T>(builder, name: name));
}

Widget _maybeScaffold({required bool grabber, required Color color, required Widget body}) =>
    grabber ? Scaffold(backgroundColor: color, body: body) : body;

Route<T> _pageRoute<T>(WidgetBuilder builder, {String? name}) => PageRouteBuilder<T>(
      settings: RouteSettings(name: name),
      transitionDuration: const Duration(milliseconds: 200),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (ctx, _, _) => builder(ctx),
      transitionsBuilder: (ctx, anim, secondary, child) {
        final t = EventPanelScope.maybeOf(ctx)?.tokens;
        return SlideTransition(
          position: Tween(begin: const Offset(1, 0), end: Offset.zero)
              .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
          child: ColoredBox(color: t?.surface ?? Colors.transparent, child: child),
        );
      },
    );

// ── THE HOUSE STYLE, IN THE EVENT'S COLOURS (DESIGN-SYSTEM.md) ─────────────
//
// Everything inside an event wears the event's theme, so these panels cannot
// use the platform palette in widgets/mimi_ui.dart. They use its SHAPES: a
// round back / close button on a quiet ground, a heavy title, section headings
// instead of small caps, rows with their icon in a circle, and one card per
// group. Every colour below comes from the event's DesignTokens.
//
// ONE COPY, EVERY CALLER. Each helper takes the tokens EXPLICITLY and accepts
// null: a surface drawn outside a panel (the desk's standing pane, Shareables
// pushed as its own route) passes its own tokens, and a surface with no event
// palette at all passes null and gets the PLATFORM house colours. That is what
// let the desk and Shareables drop their private copies of these.

/// The event's stand-in for the house BLUE INK: its accent, darkened, when
/// that still reads on the inset ground; otherwise its strongest text colour.
/// An accent is chosen for fills, and a pale one is not a text colour. The
/// rule is the page's own (`DesignTokens.inkOrText`, behind `accentInk`), so
/// the host tools and the page beside them give up on a pale accent at the
/// same point.
///
/// THE HOUSE (t null): every helper here takes [house], the house look to
/// draw in – pass `context.house`, so a platform surface built from these
/// pieces (Profile settings, the desk opened from the home) follows dark
/// mode. Without it, the light look.
Color eventPanelInk(DesignTokens? t, {HousePalette? house}) {
  if (t == null) return (house ?? HousePalette.light).ink;
  return t.inkOrText(t.accentStrong);
}

/// The event's stand-in for the house grey ground (circle buttons, dots).
Color eventPanelGround(DesignTokens? t, {HousePalette? house}) =>
    t?.surfaceInset ?? (house ?? HousePalette.light).circle;

/// The card surface: a step up from the panel in a dark theme. In a light
/// theme it is the panel's own white – an event's `surface` is pure white in
/// light mode whatever its surface family, so no blend can lift a card off
/// it – and the card is told apart by [eventPanelCardShadow] instead.
Color eventPanelCardColor(DesignTokens? t, {HousePalette? house}) => t == null
    ? (house ?? HousePalette.light).card
    : Color.alphaBlend(
        Colors.white.withValues(alpha: t.brightness == Brightness.dark ? 0.05 : 0.6),
        t.surface,
      );

Color eventPanelHairline(DesignTokens? t, {HousePalette? house}) =>
    t?.hairline ?? (house ?? HousePalette.light).hairline;

Color _faint(DesignTokens? t, HousePalette? house) => t?.textFaint ?? (house ?? HousePalette.light).faint;

/// A card's lift inside an event: the house card's soft shadow in a light
/// theme, none in a dark one (as in the house). DESIGN-SYSTEM rule 6 is a
/// frame with cards on it; in a light event the frame and the card are the
/// same white, and with no lift a card was a hairline drawn on the panel.
List<BoxShadow> eventPanelCardShadow(DesignTokens? t, {HousePalette? house}) =>
    t == null ? (house ?? HousePalette.light).cardShadow : (t.isDark ? const [] : HousePalette.light.cardShadow);

/// The card's frame, for a surface that builds its own container.
BoxDecoration eventPanelCardDecoration(DesignTokens? t, {HousePalette? house}) => t == null
    ? (house ?? HousePalette.light).cardDecoration()
    : BoxDecoration(
        color: eventPanelCardColor(t),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: eventPanelHairline(t)),
        boxShadow: eventPanelCardShadow(t),
      );

// THE HOUSE BUTTONS IN THE EVENT'S COLOURS. [compact] is the desk's density —
// 36 tall, 12.5 text — for buttons that sit inside a row rather than on a page.

//
// IN THE EVENT'S BODY FACE (RENDER-PLAN part 4) – the button text role
// (text_roles.dart). With no event it is the house buttons' brand face.
TextStyle _buttonText(DesignTokens? t, bool compact, FontWeight w, HousePalette? house) =>
    roleStyle(compact ? TextRole.buttonCompact : TextRole.button, tokens: t, house: house).copyWith(fontWeight: w);

/// The ONE main action on a page or row: the event's accent, its own ink.
ButtonStyle eventPanelPrimaryStyle(DesignTokens? t, {bool compact = false, double? height, HousePalette? house}) {
  final h = house ?? HousePalette.light;
  return FilledButton.styleFrom(
    backgroundColor: t?.accent ?? h.sky,
    foregroundColor: t?.onAccent ?? h.onSky,
    disabledBackgroundColor: t == null ? h.primaryOff : eventPanelGround(t),
    disabledForegroundColor: t == null ? h.primaryOffInk : _faint(t, h),
    elevation: 0,
    visualDensity: compact ? VisualDensity.compact : null,
    padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 18),
    minimumSize: Size(0, height ?? (compact ? 36 : 40)),
    shape: const StadiumBorder(),
    textStyle: _buttonText(t, compact, FontWeight.w800, h),
  ).copyWith(side: t == null ? h.offEdge : null);
}

/// An everyday action: a stadium on the event's quiet ground – in the house,
/// the pill (white with a hairline, dark ink).
ButtonStyle eventPanelPillStyle(DesignTokens? t, {bool compact = false, double? height, HousePalette? house}) {
  final h = house ?? HousePalette.light;
  final ground = t == null ? h.pill : eventPanelGround(t);
  return FilledButton.styleFrom(
    backgroundColor: ground,
    foregroundColor: t == null ? h.pillInk : eventPanelInk(t),
    disabledBackgroundColor: ground,
    disabledForegroundColor: _faint(t, h),
    elevation: 0,
    visualDensity: compact ? VisualDensity.compact : null,
    padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 16),
    minimumSize: Size(0, height ?? (compact ? 36 : 40)),
    shape: t == null ? StadiumBorder(side: BorderSide(color: h.pillEdge)) : const StadiumBorder(),
    textStyle: _buttonText(t, compact, FontWeight.w800, h),
  );
}

/// A quiet line ("Copy", "Show all"): ink, no ground.
ButtonStyle eventPanelLinkStyle(DesignTokens? t, {bool compact = false, EdgeInsets? padding, HousePalette? house}) =>
    TextButton.styleFrom(
      foregroundColor: eventPanelInk(t, house: house),
      visualDensity: compact ? VisualDensity.compact : null,
      padding: padding ??
          (compact
              ? const EdgeInsets.symmetric(horizontal: 6)
              : const EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
      shape: const StadiumBorder(),
      textStyle: _buttonText(t, compact, FontWeight.w700, house),
    );

/// THE DESTRUCTIVE ACTION — Call it off, Remove, Block, Delete, Take it down.
/// The house stadium in the platform's one error red, the same in every
/// event: a warning is a meaning, and meanings are not re-themed. It is still
/// only ever the confirming button inside a dialog, never a first tap.
ButtonStyle eventPanelDangerStyle({bool compact = false}) => mimiDangerStyle(compact: compact);

/// A row's leading icon, in a circle on the event's quiet ground — the same
/// dot EventPanelRow draws, for rows that carry their own trailing controls.
Widget eventPanelIconDot(DesignTokens? t, IconData icon, {Color? color, double size = 36, HousePalette? house}) =>
    Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: eventPanelGround(t, house: house), shape: BoxShape.circle),
      child: Icon(
        icon,
        size: size * 0.5,
        color: color ?? (t == null ? (house ?? HousePalette.light).circleInk : eventPanelInk(t)),
      ),
    );

DesignTokens _tokensOf(BuildContext context) =>
    EventPanelScope.maybeOf(context)?.tokens ??
    DesignTokens.fallback(Theme.of(context).brightness);

/// A round button on the event's quiet ground — back, close, icon actions.
/// Reads the panel's palette; pass [tokens] when drawn outside a panel.
class EventPanelCircleButton extends StatelessWidget {
  const EventPanelCircleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.tokens,
    this.size = 38,
  });

  final IconData icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final DesignTokens? tokens;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = tokens ?? _tokensOf(context);
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: size * 0.5),
      style: IconButton.styleFrom(
        backgroundColor: eventPanelGround(t, house: context.house),
        foregroundColor: eventPanelInk(t, house: context.house),
        disabledBackgroundColor: eventPanelGround(t, house: context.house),
        fixedSize: Size.square(size),
        minimumSize: Size.square(size),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

/// THE EMPTY STATE inside an event (walk, Sep 28 2026): the house's
/// `MimiEmptyState` in the event's colours – icon circle, heading, the muted
/// line under it.
class EventPanelEmpty extends StatelessWidget {
  const EventPanelEmpty({super.key, required this.icon, required this.title, this.line, this.tokens});

  final IconData icon;
  final String title;
  final String? line;
  final DesignTokens? tokens;

  @override
  Widget build(BuildContext context) {
    final t = tokens ?? _tokensOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          eventPanelIconDot(t, icon, size: 56, house: context.house),
          const SizedBox(height: 12),
          Text(title, textAlign: TextAlign.center, style: roleStyle(TextRole.section, tokens: t, house: context.house)),
          if (line != null) ...[
            const SizedBox(height: 4),
            Text(line!, textAlign: TextAlign.center, style: roleStyle(TextRole.rowLine, tokens: t, house: context.house)),
          ],
        ],
      ),
    );
  }
}

/// ONE CARD per group of rows, rows split by hairlines — never a bordered box
/// per row. Dividers are drawn between [children]. Reads the panel's palette;
/// pass [tokens] when drawn outside a panel, or [platform] for no event at all.
class EventPanelCard extends StatelessWidget {
  const EventPanelCard({
    super.key,
    required this.children,
    this.padding = EdgeInsets.zero,
    this.divided = true,
    this.indent = 64,
    this.tokens,
    this.platform = false,
  });

  /// Where the hairline starts: 64 lines up with rows that lead with an icon
  /// dot; pass 0 for rows that do not.
  final double indent;

  final List<Widget> children;
  final EdgeInsets padding;

  /// Hairlines between children. False for a card holding free-form content.
  final bool divided;

  final DesignTokens? tokens;

  /// No event palette: draw in the platform house colours.
  final bool platform;

  @override
  Widget build(BuildContext context) {
    final DesignTokens? t = platform ? null : (tokens ?? _tokensOf(context));
    return Container(
      width: double.infinity,
      decoration: eventPanelCardDecoration(t, house: context.house),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                // Full width over a group's label, none under it
                // ([MimiGroupLabel]).
                if (i > 0 && divided && mimiCardHairline(children, i, indent) != null)
                  Divider(height: 1, thickness: 1, indent: mimiCardHairline(children, i, indent), color: eventPanelHairline(t, house: context.house)),
                children[i],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One page of a panel: the header and a body.
///
/// [scroll] (the default) puts [child] in a padded scroll view — right for a
/// form or a list of sections. Pass false when the body manages its own
/// height (a chat, a tabbed list); it then fills the page.
class EventPanelPage extends StatelessWidget {
  const EventPanelPage({
    super.key,
    required this.title,
    required this.child,
    this.titleWidget,
    this.actions = const [],
    this.scroll = true,
    this.padding = const EdgeInsets.fromLTRB(20, 16, 20, 28),
    this.footer,
    this.headerOverContent = false,
    this.closable = true,
  });

  final String title;

  /// Stands in for the title text (a tab switch that names itself).
  final Widget? titleWidget;

  /// The page's own actions, right of the title (Save, Send, an add button).
  final List<Widget> actions;
  final Widget child;
  final bool scroll;
  final EdgeInsets padding;

  /// Pinned under the body (a composer, a primary button).
  final Widget? footer;

  /// The top row floats OVER the body instead of above it, so a page that
  /// opens on artwork (the person card's colour band) runs that artwork to the
  /// panel's top edge with back and close sitting on it. Same row, same
  /// buttons; the body starts at the very top and owns that space.
  final bool headerOverContent;

  /// False on a page that stands as a pane nobody dismisses (People in a
  /// guest's column beside a wide event): no close button.
  final bool closable;

  @override
  Widget build(BuildContext context) {
    final scope = EventPanelScope.maybeOf(context);
    final t = scope?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness);
    final canBack = ModalRoute.of(context)?.canPop ?? false;

    final body = scroll
        ? SingleChildScrollView(padding: padding, child: child)
        : child;

    // THE HOUSE TOP ROW in the event's colours: round back, heavy title,
    // actions, round close. No hairline under it — the space does the work.
    final topRow = Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          if (canBack) ...[
            EventPanelCircleButton(
              icon: Icons.arrow_back,
              tooltip: 'Back',
              onPressed: () => Navigator.of(context).pop(),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Semantics(
              header: true,
              label: title,
              child: titleWidget == null
                  ? _FittingTitle(title, roleStyle(TextRole.panelTitle, tokens: t, house: context.house))
                  : Align(alignment: Alignment.centerLeft, child: titleWidget),
            ),
          ),
          for (final a in actions) ...[const SizedBox(width: 8), a],
          if (closable && (scope?.closeButton ?? true)) ...[
            const SizedBox(width: 8),
            EventPanelCircleButton(
              icon: Icons.close,
              tooltip: 'Close',
              onPressed: () => EventPanel.close(context),
            ),
          ],
        ],
      ),
    );

    return Material(
      color: t.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (headerOverContent)
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(child: body),
                  Positioned(top: 0, left: 0, right: 0, child: topRow),
                ],
              ),
            )
          else ...[
            topRow,
            Expanded(child: body),
          ],
          if (footer != null) footer!,
        ],
      ),
    );
  }
}

/// A section label inside a panel page — the one style every page uses.
class EventPanelSection extends StatelessWidget {
  const EventPanelSection(this.label, {super.key, this.trailing});

  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = EventPanelScope.maybeOf(context)?.tokens ??
        DesignTokens.fallback(Theme.of(context).brightness);

    // A house section heading (17, heavy) in the event's own heading face —
    // not the small grey caps every page used to open its groups with.
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: roleStyle(TextRole.section, tokens: t, house: context.house),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// A tappable row with an icon, a title, an optional value and a chevron —
/// the panel's one way to say "there is more behind this".
///
/// A VALUE ROW (DESIGN-SYSTEM pattern 3) is this row with the current answer
/// as its [subtitle]: "RSVP deadline · None", tap to pick. Leave [icon] out on
/// a card whose rows have none (`EventPanelCard(indent: 0)`).
class EventPanelRow extends StatelessWidget {
  const EventPanelRow({
    super.key,
    this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.trailing,
    this.subtitleColor,
    this.titleColor,
    this.iconColor,
    this.tokens,
    this.platform = false,
  }) : addRow = false;

  /// AN "ADD …" ROW (pattern 4): an optional thing, closed until asked for –
  /// a plus in the dot and the words in ink. [subtitle] says what is there
  /// now ("Free", "No limit").
  const EventPanelRow.add({
    super.key,
    required this.title,
    this.subtitle,
    this.icon = Icons.add,
    this.onTap,
    this.tokens,
    this.platform = false,
  })  : addRow = true,
        trailing = null,
        subtitleColor = null,
        titleColor = null,
        iconColor = null;

  final IconData? icon;

  /// Drawn as an "Add …" row: the words in ink, no chevron.
  final bool addRow;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;

  /// A subtitle that needs attention ("Add a place") says so in colour.
  final Color? subtitleColor;

  /// A destructive row (Call it off).
  final Color? titleColor;
  final Color? iconColor;

  /// The event's palette, for a row drawn OUTSIDE a panel (no EventPanelScope
  /// to read it from). Inside a panel, leave it null.
  final DesignTokens? tokens;

  /// No event at all – a house screen (New event): the house colours.
  final bool platform;

  @override
  Widget build(BuildContext context) {
    final DesignTokens? t = platform
        ? null
        : (tokens ?? EventPanelScope.maybeOf(context)?.tokens ?? DesignTokens.fallback(Theme.of(context).brightness));

    // The house row: icon in a circle on the event's quiet ground, a bold
    // title, a muted line. Group rows in an EventPanelCard.
    final dotInk = iconColor ?? (t == null ? context.house.circleInk : eventPanelInk(t));
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
        child: Row(
          children: [
            if (icon != null) ...[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(color: eventPanelGround(t, house: context.house), shape: BoxShape.circle),
                child: Icon(icon, size: 18, color: dotInk),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: roleStyle(TextRole.rowTitle, tokens: t, color: titleColor ?? (addRow ? eventPanelInk(t, house: context.house) : null), house: context.house),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: roleStyle(TextRole.rowLine, tokens: t, color: subtitleColor, house: context.house),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null)
              trailing!
            else if (onTap != null && !addRow)
              Icon(Icons.chevron_right, size: 20, color: t?.textFaint ?? context.house.faint),
          ],
        ),
      ),
    );
  }
}

/// A YES/NO SETTING (DESIGN-SYSTEM patterns 3 and 6): the words on the left,
/// the switch on the right, the whole row a tap target. Group them in an
/// [EventPanelCard]. There is no other on/off control on the platform – no
/// bare switch outside a card, no leading switch, no checkbox standing in for
/// a setting.
class EventPanelSwitchRow extends StatelessWidget {
  const EventPanelSwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
    this.tokens,
    this.platform = false,
    this.subtitleColor,
  });

  final String title;
  final String? subtitle;

  /// A line that needs attention says so in colour (a heads-up).
  final Color? subtitleColor;
  final bool value;

  /// Null draws it read-only.
  final ValueChanged<bool>? onChanged;
  final IconData? icon;

  /// The event's palette when drawn outside a panel.
  final DesignTokens? tokens;

  /// No event at all: the house colours.
  final bool platform;

  @override
  Widget build(BuildContext context) {
    final DesignTokens? t = platform ? null : (tokens ?? EventPanelScope.maybeOf(context)?.tokens);
    final muted = t?.textMuted ?? context.house.muted;
    return Semantics(
      toggled: value,
      enabled: onChanged != null,
      label: title,
      excludeSemantics: true,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: InkWell(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
          child: Row(
            children: [
              if (icon != null) ...[
                eventPanelIconDot(t, icon!, house: context.house),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house)),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!, style: roleStyle(TextRole.rowLine, tokens: t, color: subtitleColor ?? muted, house: context.house)),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              MimiToggle(value: value, onChanged: onChanged, tokens: t),
            ],
          ),
        ),
      ),
    );
  }
}

/// One answer to a question drawn by [EventPanelChoice].
class PanelOption<T> {
  const PanelOption(this.value, this.label, {this.meaning, this.enabled = true, this.key, this.icon});

  final T value;
  final String label;

  /// Drawn in its dot on the answer's row in the list.
  final IconData? icon;

  /// What picking it means, said under the control once it is picked.
  final String? meaning;

  /// Offered but not pickable now (the reason belongs in [meaning] or the
  /// line the caller draws).
  final bool enabled;
  final Key? key;
}

/// THE CONTROL FOLLOWS THE SHAPE OF THE QUESTION (DESIGN-SYSTEM pattern 3).
/// Give it the options and it picks: two or three SHORT answers are the one
/// switch, with the chosen answer's meaning under it; anything longer or
/// more is a value row – the answer and its meaning – that opens the list.
/// Never a chip per answer, never a card per answer.
///
/// [onClear] offers "not set" again when the question allows it ("How people
/// get there" can go back to unsaid) – a quiet link under the switch, or the
/// last line of the list.
class EventPanelChoice<T> extends StatelessWidget {
  const EventPanelChoice({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    required this.question,
    this.onClear,
    this.clearLabel = 'Not set',
    this.tokens,
    this.platform = false,
    this.rowKey,
  });

  final List<PanelOption<T>> options;
  final T? value;
  final ValueChanged<T>? onChanged;

  /// The question, for the list's title and a screen reader.
  final String question;
  final VoidCallback? onClear;
  final String clearLabel;
  final DesignTokens? tokens;
  final bool platform;

  /// Finds the value row (the long form).
  final Key? rowKey;

  /// Short enough to sit side by side in the switch.
  bool get _fitsSwitch {
    if (options.length > 3) return false;
    final limit = options.length == 2 ? 22 : 13;
    return options.every((o) => o.label.length <= limit);
  }

  PanelOption<T>? get _chosen {
    for (final o in options) {
      if (o.value == value) return o;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final DesignTokens? t = platform ? null : (tokens ?? EventPanelScope.maybeOf(context)?.tokens);
    final chosen = _chosen;
    final muted = t?.textMuted ?? context.house.muted;

    if (_fitsSwitch) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          MimiSwitch<T?>(
            value: value,
            expand: true,
            tokens: t,
            onChanged: onChanged == null ? null : (v) => onChanged!(v as T),
            segments: [
              for (final o in options)
                MimiSegment<T?>(o.value, o.label, key: o.key, enabled: o.enabled),
            ],
          ),
          if (chosen?.meaning != null || (onClear != null && chosen != null))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(chosen?.meaning ?? '', style: roleStyle(TextRole.caption, tokens: t, color: muted, house: context.house)),
                  ),
                  if (onClear != null && chosen != null)
                    TextButton(
                      style: eventPanelLinkStyle(t, compact: true, house: context.house),
                      onPressed: onChanged == null ? null : onClear,
                      child: Text(clearLabel),
                    ),
                ],
              ),
            ),
        ],
      );
    }

    return EventPanelCard(
      tokens: t,
      platform: t == null,
      indent: 0,
      children: [
        EventPanelRow(
          key: rowKey,
          tokens: t,
          platform: t == null,
          title: chosen?.label ?? clearLabel,
          subtitle: chosen?.meaning,
          onTap: onChanged == null
              ? null
              : () => pickPanelOption<T>(
                    context,
                    question: question,
                    options: options,
                    value: value,
                    onPicked: (v) => onChanged?.call(v),
                    onClear: onClear,
                    clearLabel: clearLabel,
                    tokens: t,
                  ),
        ),
      ],
    );
  }
}

/// THE LIST BEHIND A VALUE ROW (DESIGN-SYSTEM pattern 3): one row per answer,
/// a tick on the one in force, and [onClear]'s "not set" as the last line
/// when the question allows it. Tapping an answer closes the list and hands
/// it to [onPicked].
///
/// Inside a panel it is a page pushed onto that panel. Anywhere else – a
/// house sheet, a dialog standing in front of a panel – it is a sheet above
/// whatever is showing: pushed onto the panel from a dialog, it would open
/// BEHIND the dialog.
Future<void> pickPanelOption<T>(
  BuildContext context, {
  required String question,
  required List<PanelOption<T>> options,
  required T? value,
  required ValueChanged<T> onPicked,
  VoidCallback? onClear,
  String clearLabel = 'Not set',
  DesignTokens? tokens,
}) async {
  const none = Object();
  final inPanel = EventPanelScope.find(context) != null;

  final icons = options.any((o) => o.icon != null);
  Widget list(BuildContext ctx, DesignTokens? pt) => EventPanelCard(
        indent: icons ? 64 : 0,
        tokens: pt,
        platform: pt == null,
        children: [
          for (final o in options)
            EventPanelRow(
              key: o.key,
              tokens: pt,
              platform: pt == null,
              icon: icons ? (o.icon ?? Icons.circle_outlined) : null,
              title: o.label,
              subtitle: o.meaning,
              titleColor: o.enabled ? null : (pt?.textFaint ?? context.house.faint),
              onTap: o.enabled ? () => Navigator.of(ctx).pop(o) : null,
              trailing: o.value == value
                  ? Icon(Icons.check_rounded, size: 20, color: eventPanelInk(pt, house: context.house))
                  : const SizedBox(width: 20),
            ),
          if (onClear != null)
            EventPanelRow(
              tokens: pt,
              platform: pt == null,
              title: clearLabel,
              titleColor: pt?.textMuted ?? context.house.muted,
              onTap: () => Navigator.of(ctx).pop(none),
              trailing: value == null
                  ? Icon(Icons.check_rounded, size: 20, color: eventPanelInk(pt, house: context.house))
                  : const SizedBox(width: 20),
            ),
        ],
      );

  final Object? picked = inPanel
      ? await showEventPanel<Object>(
          context: context,
          tokens: tokens,
          builder: (ctx) => EventPanelPage(
            title: question,
            child: list(ctx, EventPanelScope.maybeOf(ctx)?.tokens ?? tokens),
          ),
        )
      : await showAdaptiveSheet<Object>(
          context: context,
          backgroundColor: tokens?.surface ?? context.house.ground,
          builder: (ctx) => SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    header: true,
                    child: Text(question, style: roleStyle(TextRole.panelTitle, tokens: tokens, house: context.house)),
                  ),
                  const SizedBox(height: 14),
                  list(ctx, tokens),
                ],
              ),
            ),
          ),
        );
  if (picked is PanelOption<T>) {
    onPicked(picked.value);
  } else if (identical(picked, none)) {
    onClear?.call();
  }
}
