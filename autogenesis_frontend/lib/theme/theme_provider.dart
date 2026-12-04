import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/mimi_wordmark.dart' show MimiBrand;

/// PLATFORM-level appearance only (the shell: home, profile, chrome).
/// Per-APP theming is OWNER-OWNED and lives in each app's AST theme —
/// edited in Edit Mode (vibe presets, theme tokens, per-node styles) and
/// rendered identically for every viewer. The per-viewer per-build override
/// layer was removed deliberately; don't reintroduce it here.
class ThemeProvider extends ChangeNotifier {
  // Seed the platform ColorScheme from the Mimi brand sky-blue, NOT Material's
  // Colors.blue — ColorScheme.fromSeed(Colors.blue) resolves to an indigo/violet
  // primary that reads as "purple" and off-brand on chrome/CTA pages. Sky-blue
  // keeps every derived primary in the Mimi blue family.
  //
  // HOUSE-PALETTE-PLAN (Sep 28 2026): nothing seeds the house from this any
  // more – the house is neutral (`houseTheme` in house_palette.dart). No
  // screen offers the choice; it is kept as plumbing.
  Color _globalThemeColor = MimiBrand.skyBlue;

  Color get globalThemeColor => _globalThemeColor;

  /// DARK MODE (HOUSE-PALETTE-PLAN part 2): the ACCOUNT's switch, set in
  /// Profile settings and pushed with the profile, so it follows the person to
  /// every device. The device's own light/dark setting is never read, and an
  /// account that never set it is light. The copy kept on the device only
  /// saves a light flash between launch and the profile arriving; the
  /// account's value always wins, and signing out clears it.
  bool _darkMode = false;

  // Set once the account's value has been applied: the device's copy, read
  // a moment later, must not undo it.
  bool _accountSaid = false;

  bool get darkMode => _darkMode;

  static const _darkKey = 'house_dark_mode';

  static const List<Color> availableThemes = [
    Colors.blue,
    Colors.purple,
    Colors.green,
    Colors.orange,
    Colors.pink,
    Colors.teal,
    Colors.red,
    Colors.indigo,
    Colors.brown,
  ];

  /// [darkMode] starts with the account's value already known (tests).
  ThemeProvider({bool? darkMode}) {
    if (darkMode != null) {
      _darkMode = darkMode;
      _accountSaid = true;
    }
    _loadThemes();
  }

  Future<void> _loadThemes() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final globalColorVal = prefs.getInt('theme_color_global');
      if (globalColorVal != null) _globalThemeColor = Color(globalColorVal);
      if (!_accountSaid) _darkMode = prefs.getBool(_darkKey) ?? false;
    } catch (_) {
      // Appearance preferences are optional on startup.
      return;
    }
    notifyListeners();
  }

  Future<void> setGlobalTheme(Color color) async {
    _globalThemeColor = color;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('theme_color_global', color.value);
  }

  /// Follow the account's dark-mode value (the profile's `dark_mode`).
  Future<void> setDarkMode(bool on) async {
    _accountSaid = true;
    if (on != _darkMode) {
      _darkMode = on;
      notifyListeners();
    }
    // Kept even when unchanged, so the next launch starts in the account's look.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_darkKey, on);
  }
}
