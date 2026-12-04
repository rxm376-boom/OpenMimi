import 'package:flutter/material.dart';

import 'mimi_ui.dart';
import 'word_fit.dart';

/// Mimi's visual language for platform-owned management surfaces.
///
/// Mini-apps keep their generated themes; account, community, and notification
/// panels use this stable palette so they always feel like Mimi chrome. It is
/// a platform surface, so it wears the account's house look (dark mode or not,
/// `HouseScope`) – and the light look when opened from inside an event.
class MimiPanelTheme extends StatelessWidget {
  /// The light look's panel colours, for code with no context. Read
  /// `context.house` (`ground`, `hairline`, `text`, `soft`) instead.
  static const background = Color(0xFFF3F4F6);
  static const border = Color(0xFFE5E7EA);
  static const ink = Color(0xFF14171B);
  static const softBlue = Color(0xFFE8EAED);

  final Widget child;

  const MimiPanelTheme({super.key, required this.child});

  @override
  Widget build(BuildContext context) => HouseScope(child: Builder(builder: _themed));

  Widget _themed(BuildContext context) {
    final h = context.house;
    final base = Theme.of(context);
    final scheme = ColorScheme.fromSeed(
      seedColor: h.faint,
      brightness: h.brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
    ).copyWith(
      primary: h.sky,
      onPrimary: h.onSky,
      primaryContainer: h.soft,
      onPrimaryContainer: h.text,
      secondary: h.ink,
      onSecondary: h.card,
      surface: h.card,
      onSurface: h.text,
      onSurfaceVariant: h.muted,
      surfaceContainerLowest: h.card,
      surfaceContainerLow: h.card,
      surfaceContainer: h.card,
      surfaceContainerHigh: h.card,
      surfaceContainerHighest: h.circle,
      surfaceTint: Colors.transparent,
      outline: h.faint,
      outlineVariant: h.hairline,
      error: h.danger,
    );

    // The panel wears the HOUSE look no matter what theme it opens inside.
    // Copying the ambient theme carried a dark app's near-white
    // textTheme/iconTheme onto Mimi's light panel — the "washed-out titles"
    // bug: dialog titles and unstyled Texts inherited white-ish ink. Re-ink
    // every inherited text and icon style to the panel's own palette so build
    // theming can never bleed into platform chrome.
    final onSurface = h.text;
    final iconInk = h.body;

    return Theme(
      data: base.copyWith(
        brightness: h.brightness,
        colorScheme: scheme,
        textTheme: base.textTheme.apply(
          bodyColor: onSurface,
          displayColor: onSurface,
          decorationColor: onSurface,
        ),
        primaryTextTheme: base.primaryTextTheme.apply(
          bodyColor: onSurface,
          displayColor: onSurface,
          decorationColor: onSurface,
        ),
        iconTheme: base.iconTheme.copyWith(color: iconInk),
        primaryIconTheme: base.primaryIconTheme.copyWith(color: iconInk),
        listTileTheme: base.listTileTheme.copyWith(
          textColor: onSurface,
          iconColor: iconInk,
        ),
        dialogTheme: base.dialogTheme.copyWith(
          backgroundColor: h.card,
          surfaceTintColor: Colors.transparent,
          titleTextStyle: base.textTheme.titleLarge?.copyWith(
            color: onSurface,
          ),
          contentTextStyle: base.textTheme.bodyMedium?.copyWith(
            color: onSurface,
          ),
        ),
        bottomSheetTheme: base.bottomSheetTheme.copyWith(
          backgroundColor: h.card,
          modalBackgroundColor: h.card,
          surfaceTintColor: Colors.transparent,
          dragHandleColor: h.field,
        ),
        popupMenuTheme: base.popupMenuTheme.copyWith(color: h.card, surfaceTintColor: Colors.transparent),
        scaffoldBackgroundColor: h.ground,
        canvasColor: h.ground,
        cardColor: h.card,
        dividerColor: h.divider,
        cardTheme: CardThemeData(
          color: h.card,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: const BorderRadius.all(Radius.circular(16)),
            side: BorderSide(color: h.hairline),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: h.card,
          hintStyle: TextStyle(color: h.faint),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: h.field),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: h.field),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: h.sky, width: 2),
          ),
        ),
        chipTheme: base.chipTheme.copyWith(
          backgroundColor: h.card,
          selectedColor: h.soft,
          side: BorderSide(color: h.hairline),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
        textSelectionTheme: TextSelectionThemeData(cursorColor: h.ink, selectionHandleColor: h.ink),
        progressIndicatorTheme: ProgressIndicatorThemeData(
          color: h.sky,
        ),
        // THE HOUSE STYLE'S BUTTONS (DESIGN-SYSTEM.md), set here so every
        // panel inherits them without touching each call site. A text button
        // is a link (blue ink); an outlined button is an everyday action in
        // the pill's dark ink; the one main action (a FilledButton) is a
        // sky-blue stadium with dark ink that falls back to grey when disabled.
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(foregroundColor: h.ink),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: h.pillInk,
            side: BorderSide(color: h.pillEdge),
            shape: const StadiumBorder(),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: h.sky,
            foregroundColor: h.onSky,
            disabledBackgroundColor: h.primaryOff,
            disabledForegroundColor: h.primaryOffInk,
            elevation: 0,
            shape: const StadiumBorder(),
          ).copyWith(side: h.offEdge),
        ),
      ),
      child: child,
    );
  }
}

/// Shared title treatment for Mimi-owned overlay panels.
class MimiPanelTitle extends StatelessWidget {
  final String title;
  final IconData icon;
  final double fontSize;

  const MimiPanelTitle({
    super.key,
    required this.title,
    required this.icon,
    this.fontSize = 24,
  });

  // THE HOUSE TITLE (DESIGN-SYSTEM.md): the brand face, heavy, no icon bubble.
  // The bubble sat where the back button sits on every full screen and read
  // as a second control; [icon] is kept on the constructor so the sixteen
  // callers need no change, and still labels the title for semantics.
  @override
  Widget build(BuildContext context) {
    final style = mimiHeaderStyle(
      TextStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
        color: context.house.text,
      ),
    );
    return Semantics(
      header: true,
      // Words stay whole at any text size (word_fit.dart, RENDER-PLAN part 3):
      // "Communit / y" at iOS's 3.1x.
      child: WordFit(
        text: title,
        style: style,
        // SCREEN-BOUND, NOT LAYOUT-BOUND. `AlertDialog` measures its title,
        // content and actions through an IntrinsicWidth, and a LayoutBuilder
        // cannot answer an intrinsic query. Debug throws mid-layout – the
        // dialog never appears and leaves a render box that cannot be
        // hit-tested – while release compiles the assert out and answers 0, so
        // the title measures as nothing. Three dialogs wear this title (Find
        // people, "Save your changes?", "Add custom alert"). `screenBound`
        // measures against the device instead: no layout pass, safe under an
        // intrinsic query anywhere (word_fit.dart says exactly this).
        screenBound: true,
        child: Text(
          title,
          // RENDER-PLAN part 2: one line cut "Create a new event" to "Create a
          // new ev…" on a 320px phone. A sheet title has no fixed height to
          // keep, so it takes a second line (more at a large font) before an
          // ellipsis ever eats a word.
          maxLines: (2 * MediaQuery.textScalerOf(context).scale(1)).ceil(),
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      ),
    );
  }
}
