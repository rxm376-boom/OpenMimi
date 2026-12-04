// WALK (Sep 22 2026) – the "Make it yours" look tiles drew a blank band on the
// web: the band's entrance fade stuck at nothing inside the tile until
// something redrew it. A thumbnail does not animate, and neither does a page
// on a device set to reduce motion.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';
import 'package:autogenesis_frontend/widgets/vibe_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _ast = <String, dynamic>{
  'initial_screen': 'home',
  'screens': {
    'home': {
      'type': 'Page',
      'children': [
        {
          'type': 'Band',
          'nid': 'b1',
          'background': 'accent',
          'children': [
            {'type': 'Text', 'nid': 't1', 'content': 'Band words'},
          ],
        },
      ],
    },
  },
  'state': <String, dynamic>{},
};

const _theme = <String, dynamic>{'mode': 'light', 'accent': '#DC2626'};

/// Every FadeTransition under [root], at the value it is showing right now.
List<double> _fades(WidgetTester tester, Finder root) => tester
    .widgetList<FadeTransition>(find.descendant(of: root, matching: find.byType(FadeTransition)))
    .map((f) => f.opacity.value)
    .toList();

void main() {
  testWidgets('a look tile draws its band at once – no entrance fade', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: VibeTile(id: 'retro-diner', theme: _theme, ast: _ast, state: const {}, selected: false, onTap: () {}),
        ),
      ),
    ));
    // ONE frame: no time for a fade to run.
    final fades = _fades(tester, find.byType(VibeTile));
    expect(fades, isNotEmpty, reason: 'the band should be drawn through its entrance fade');
    expect(fades, everyElement(1.0));
  });

  testWidgets('…and it ignores the page\'s artwork, drawing the look', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MotifScope(
          hero: null,
          motif: null,
          cover: 'https://example.invalid/cover.jpg',
          heroHeight: 240,
          child: Center(
            child: VibeTile(id: 'retro-diner', theme: _theme, ast: _ast, state: const {}, selected: false, onTap: () {}),
          ),
        ),
      ),
    ));
    await tester.pump();
    // A masthead would put the cover picture behind the band.
    expect(find.descendant(of: find.byType(VibeTile), matching: find.byType(Image)), findsNothing);
  });

  testWidgets('on the page, reduce motion shows the band at once too', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Scaffold(
          body: SingleChildScrollView(
            child: AstRenderer(
              ast: _ast,
              state: const {},
              tokens: DesignTokens.fromThemeBlock(_theme, Brightness.light),
            ),
          ),
        ),
      ),
    ));
    final fades = _fades(tester, find.byType(AstRenderer));
    expect(fades, isNotEmpty);
    expect(fades, everyElement(1.0));
  });

  testWidgets('without reduce motion the page still fades its band in', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: _ast,
            state: const {},
            tokens: DesignTokens.fromThemeBlock(_theme, Brightness.light),
          ),
        ),
      ),
    ));
    expect(_fades(tester, find.byType(AstRenderer)), contains(lessThan(1.0)));
    await tester.pumpAndSettle();
    expect(_fades(tester, find.byType(AstRenderer)), everyElement(1.0));
  });
}
