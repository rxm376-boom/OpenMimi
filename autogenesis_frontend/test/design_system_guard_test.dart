// THE DESIGN SYSTEM'S GUARD (DESIGN-SYSTEM.md, Sep 27 2026).
//
// The house kit (text_roles.dart, mimi_ui.dart, event_panel.dart) names every
// text size and colour the platform's own screens use. What made screens
// drift before was that nothing stopped a new one picking its own numbers.
// This test does: it counts, per file, the literal font sizes and literal
// colours written OUTSIDE the kit, and holds each file to its count in
// design_system_baseline.json.
//
// A RATCHET, NOT A BIG BANG. Over a thousand literals were already there on
// the day it landed; they stay allowed and are moved onto roles screen by
// screen. So:
//   * a file with MORE than its count fails – use a role (roleStyle, RoleLabel)
//     or a kit colour instead of a number;
//   * a file with FEWER than its count also fails, saying to lower its count –
//     so a screen that moved onto the roles can never quietly drift back;
//   * a new file starts at zero.
//
// After moving a screen onto the roles, refresh the counts with:
//   flutter test test/design_system_guard_test.dart --dart-define=UPDATE_DESIGN_BASELINE=true
//
// NOT COUNTED: the renderer (lib/renderer/) – an event page's own content is
// drawn from the AST and the event's DesignTokens, not the house kit – and
// the kit files themselves, which are where the numbers are supposed to live.
//
// A SECOND RATCHET (HOUSE-PALETTE-PLAN, Sep 28 2026): the house has two looks
// now – light and the account's dark mode – so a platform screen reads its
// colours from `context.house`. The fixed light constants (`kMimiText`,
// `kChromeButtonGround`, `MimiPanelTheme.background`, …) and bare
// `Colors.white` / `Colors.black` draw light whatever the account says. They
// are counted per file against house_palette_baseline.json the same way:
// more fails, fewer asks for the count to come down. White ink on a photo or
// a red fill is fine and stays counted; a new card, text or ground is not.
//
// A THIRD RATCHET, OVER THE RENDERER (DESIGN-SYSTEM.md, "The event page",
// Sep 30 2026): an event page's words and icons must read on whatever theme
// the host picks. Inside a text or icon style (Icon, TextStyle, bodyStyle,
// headingStyle, statValueStyle, _glyph) the renderer draws the accent as
// `accentInk`, a tone as `toneInk`, and the ink on a fill as `onAccent` /
// `onTone` / `DesignTokens.inkOn` – never the raw accent, a raw tone or bare
// white, which a pale accent or a light fill turns invisible. Each renderer
// file is held to its count of those in renderer_ink_baseline.json. White on
// a photo or a scrim is right and stays counted.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _baselinePath = 'test/design_system_baseline.json';
const _houseBaselinePath = 'test/house_palette_baseline.json';
const _inkBaselinePath = 'test/renderer_ink_baseline.json';
const _update = bool.fromEnvironment('UPDATE_DESIGN_BASELINE');

/// The kit: where the numbers belong.
const _kit = {
  'lib/widgets/text_roles.dart',
  'lib/widgets/mimi_ui.dart',
  'lib/widgets/mimi_wordmark.dart',
  'lib/widgets/event_panel.dart',
  'lib/widgets/mimi_panel_theme.dart',
  'lib/widgets/house_palette.dart',
};

// The fixed light colours, and bare white and black.
final _fixedHouse = RegExp(
  r'\bkMimi(?:Ink|Text|Muted|Faint|Hairline|Field|Danger|DangerGround|Good|GoodGround|HeadsUp|HeadsUpGround)\b'
  r'|\bkChromeButtonGround\b|MimiPanelTheme\.(?:background|border|ink|softBlue)\b|\bColors\.(?:white|black)\b',
);

int fixedHouseColoursIn(String source) =>
    _fixedHouse.allMatches(source).where((m) {
      // An import's `show` list names them without drawing anything.
      final lineStart = source.lastIndexOf('\n', m.start) + 1;
      return !source.substring(lineStart, m.start).trimLeft().startsWith('import ');
    }).length;

Map<String, int> _scanHouse() {
  final out = <String, int>{};
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
    final path = f.path.replaceAll('\\', '/');
    if (!path.endsWith('.dart')) continue;
    if (path.startsWith('lib/renderer/')) continue;
    if (_kit.contains(path)) continue;
    final n = fixedHouseColoursIn(f.readAsStringSync());
    if (n > 0) out[path] = n;
  }
  return out;
}

void _ratchet(Map<String, int> now, String baselinePath, String overWhy) {
  if (_update) {
    final sorted = Map.fromEntries(now.entries.toList()..sort((a, b) => a.key.compareTo(b.key)));
    File(baselinePath).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(sorted)}\n');
    return;
  }
  final base = (jsonDecode(File(baselinePath).readAsStringSync()) as Map).map((k, v) => MapEntry('$k', (v as num).toInt()));
  final over = <String>[];
  final under = <String>[];
  for (final path in {...now.keys, ...base.keys}) {
    final have = now[path] ?? 0;
    final allowed = base[path] ?? 0;
    if (have > allowed) over.add('$path: $have, allowed $allowed');
    if (have < allowed) under.add('$path: $have, baseline says $allowed');
  }
  expect(over, isEmpty, reason: overWhy);
  expect(under, isEmpty,
      reason: 'Fewer than the baseline – good. Lower the counts so they stay down: '
          'flutter test test/design_system_guard_test.dart --dart-define=UPDATE_DESIGN_BASELINE=true');
}

// A colour that may not read as ink: the raw accent (not accentInk, a soft or
// band ground, or a tint), a raw tone, bare white.
final _unreadInk = RegExp(r'\b(?:tok|t|tokens)\.accent\b(?![\w.])|\b(?:tok|t|tokens)\.toneColor\(|\bColors\.white\b(?![\w.])');

// The styles that draw words and icons.
const _inkStyles = {'Icon', 'TextStyle', 'bodyStyle', 'headingStyle', 'statValueStyle', '_glyph'};

/// The name of the call whose parentheses hold [pos] – `tok.bodyStyle` reads
/// as `bodyStyle` – or '' when [pos] sits in a list, a map or a block first.
String enclosingCall(String src, int pos) {
  var depth = 0;
  for (var i = pos - 1; i >= 0; i--) {
    final c = src[i];
    if (c == ')' || c == ']' || c == '}') {
      depth++;
    } else if (c == '(' || c == '[' || c == '{') {
      if (depth > 0) {
        depth--;
        continue;
      }
      if (c != '(') return '';
      var j = i - 1;
      while (j >= 0 && RegExp(r'[\w$]').hasMatch(src[j])) {
        j--;
      }
      return src.substring(j + 1, i);
    }
  }
  return '';
}

int unreadInkIn(String source) =>
    _unreadInk.allMatches(source).where((m) => _inkStyles.contains(enclosingCall(source, m.start))).length;

Map<String, int> _scanInk() {
  final out = <String, int>{};
  for (final f in Directory('lib/renderer').listSync(recursive: true).whereType<File>()) {
    final path = f.path.replaceAll('\\', '/');
    if (!path.endsWith('.dart') || path.endsWith('design_tokens.dart')) continue;
    final n = unreadInkIn(f.readAsStringSync());
    if (n > 0) out[path] = n;
  }
  return out;
}

// A font size whose value holds a digit – `fontSize: 13`, `fontSize: big ? 15
// : 13` – but not `fontSize: size`, which is a role's number passed along.
final _rawSize = RegExp(r'fontSize:[^,\n)]*\d');
final _rawColour = RegExp(r'Color\(0x[0-9A-Fa-f]{8}\)|Color\.from(?:ARGB|RGBO)\(');

int literalsIn(String source) => _rawSize.allMatches(source).length + _rawColour.allMatches(source).length;

Map<String, int> _scan() {
  final out = <String, int>{};
  for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
    final path = f.path.replaceAll('\\', '/');
    if (!path.endsWith('.dart')) continue;
    if (path.startsWith('lib/renderer/')) continue;
    if (_kit.contains(path)) continue;
    final n = literalsIn(f.readAsStringSync());
    if (n > 0) out[path] = n;
  }
  return out;
}

void main() {
  test('the counter counts what it says, and only that', () {
    expect(literalsIn('TextStyle(fontSize: 13, color: Color(0xFF17242C))'), 2);
    expect(literalsIn('TextStyle(fontSize: compact ? 12.5 : 13.5)'), 1);
    expect(literalsIn('TextStyle(fontSize: size)'), 0, reason: 'a size passed along is not a literal');
    expect(literalsIn("roleStyle(TextRole.rowTitle, tokens: t)"), 0);
    expect(literalsIn('Color.fromARGB(255, 1, 2, 3)'), 1);
    expect(fixedHouseColoursIn('Text(style: TextStyle(color: kMimiMuted))'), 1);
    expect(fixedHouseColoursIn('Container(color: Colors.white)'), 1);
    expect(fixedHouseColoursIn('color: context.house.muted'), 0, reason: 'the palette read is the point');
    expect(fixedHouseColoursIn("import 'mimi_ui.dart' show kMimiText, kMimiDanger;"), 0, reason: 'an import draws nothing');
    expect(fixedHouseColoursIn('Colors.whiteSmoke'), 0);
    expect(unreadInkIn("Text('x', style: tok.bodyStyle('sm', color: tok.accent))"), 1);
    expect(unreadInkIn('Icon(Icons.star, color: on ? tok.toneColor(tone) : tok.textFaint)'), 1);
    expect(unreadInkIn('TextStyle(color: Colors.white, fontSize: 12)'), 1);
    expect(unreadInkIn("Text('x', style: tok.bodyStyle('sm', color: tok.accentInk))"), 0);
    expect(unreadInkIn('BoxDecoration(color: tok.accent, border: Border.all(color: tok.toneColor(t)))'), 0,
        reason: 'a fill or an edge keeps the accent');
    expect(unreadInkIn('TextStyle(color: tok.accent.withOpacity(0.5))'), 0);
    expect(unreadInkIn('Icon(Icons.x, color: Colors.white70)'), 0);
  });

  test('no event-page text or icon draws in a colour that may not read past its count', () {
    expect(Directory('lib/renderer/ast_renderer').existsSync(), isTrue, reason: 'run from autogenesis_frontend/');
    final now = _scanInk();
    _ratchet(
      now,
      _inkBaselinePath,
      'An event page drew words or an icon in the raw accent, a raw tone or bare white, which a pale '
          'accent or a light fill makes unreadable. Use tok.accentInk / tok.toneInk(tone) for ink on the '
          "page's surfaces, tok.onAccent / tok.onTone(tone) / DesignTokens.inkOn(fill) for ink on a fill.",
    );
  });

  test('no platform screen draws in the fixed light colours past its count', () {
    expect(Directory('lib/widgets').existsSync(), isTrue, reason: 'run from autogenesis_frontend/');
    final now = _scanHouse();
    expect(now.length, greaterThan(20), reason: 'the scan reached the screens');
    _ratchet(
      now,
      _houseBaselinePath,
      'A screen drew in a fixed light colour. Read it from the house palette instead '
          '(context.house.text / .muted / .card / .ground … in house_palette.dart), so it follows '
          "the account's dark mode – and, inside an event, the event.",
    );
  });

  test('no platform screen picks its own text size or colour past its count', () {
    // Run from the package root, as `flutter test` does – a scan from the
    // wrong folder finds nothing and would pass for the wrong reason.
    expect(Directory('lib/widgets').existsSync(), isTrue, reason: 'run from autogenesis_frontend/');
    final now = _scan();
    expect(now.length, greaterThan(20), reason: 'the scan reached the screens');

    if (_update) {
      final sorted = Map.fromEntries(now.entries.toList()..sort((a, b) => a.key.compareTo(b.key)));
      File(_baselinePath).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(sorted)}\n');
      return;
    }

    final base = (jsonDecode(File(_baselinePath).readAsStringSync()) as Map).map((k, v) => MapEntry('$k', (v as num).toInt()));
    final over = <String>[];
    final under = <String>[];
    for (final path in {...now.keys, ...base.keys}) {
      final have = now[path] ?? 0;
      final allowed = base[path] ?? 0;
      if (have > allowed) over.add('$path: $have literal sizes/colours, allowed $allowed');
      if (have < allowed) under.add('$path: $have, baseline says $allowed');
    }
    expect(over, isEmpty,
        reason: 'A screen picked its own number. Use a text role (roleStyle / RoleLabel in '
            'text_roles.dart) or a kit colour (mimi_ui.dart, event_panel.dart) instead.');
    expect(under, isEmpty,
        reason: 'Fewer literals than the baseline – good. Lower the counts so they stay down: '
            'flutter test test/design_system_guard_test.dart --dart-define=UPDATE_DESIGN_BASELINE=true');
  });
}
