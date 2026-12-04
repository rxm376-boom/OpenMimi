// A page's segmented control is the platform's one switch (DESIGN-SYSTEM.md,
// pattern 4), and its words are never cut, and never shrunk alone (the walk,
// Journey 65: a run club's five pace groups read "All p…" on a 390 device).
// At normal text it takes equal shares while every label fits one, else each
// segment its own width, else the whole row drawn smaller by one factor. At
// large text the words keep their size and the row scrolls, the chosen one
// in view.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

import 'support/real_fonts.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

const _paces = [
  {'value': 'all', 'label': 'All paces'},
  {'value': 'Easy', 'label': 'Easy'},
  {'value': 'Steady', 'label': 'Steady'},
  {'value': 'Tempo', 'label': 'Tempo'},
  {'value': 'Long run', 'label': 'Long run'},
];

const _many = [
  {'value': 'a', 'label': 'All paces'},
  {'value': 'b', 'label': 'Recovery jog'},
  {'value': 'c', 'label': 'Easy'},
  {'value': 'd', 'label': 'Steady'},
  {'value': 'e', 'label': 'Tempo'},
  {'value': 'f', 'label': 'Long run'},
];

Future<List<Map>> _pump(WidgetTester tester, {required List<Map<String, String>> options, String current = 'all', double width = 390, double scale = 1}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.reset);
  final sent = <Map>[];
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: Scaffold(
      body: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {
                'type': 'Page',
                'children': [
                  {'type': 'SegmentedControl', 'nid': 's1', 'bind': r'$local.pace_filter', 'options': options},
                ],
              },
            },
          },
          state: {
            r'$state': const <String, dynamic>{},
            r'$local': {'__screen__': 'home', 'pace_filter': current},
            r'$context': const {'event': {'phase': 'before'}},
          },
          tokens: _tok,
          onAction: (id, payload) {
            if (id == '__input_update__' && payload is Map) sent.add(payload);
          },
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump();
  return sent;
}

// Is the label laid out narrower than its own words need (cut)? Laid-out
// size, before any scale the row is drawn at.
bool _cut(WidgetTester tester, String label) {
  final text = tester.widget<Text>(find.text(label));
  final style = DefaultTextStyle.of(tester.element(find.text(label))).style.merge(text.style);
  final tp = TextPainter(
    text: TextSpan(text: label, style: style),
    textScaler: MediaQuery.textScalerOf(tester.element(find.text(label))),
    textDirection: TextDirection.ltr,
  )..layout();
  return tester.getSize(find.text(label)).width + 0.5 < tp.width;
}

// Every label whole, all in view, one drawn size (`getRect` is the drawn box,
// so a row drawn smaller reads smaller – the same for every label).
void _allWholeInViewOneSize(WidgetTester tester, List<Map<String, String>> options) {
  final heights = <double>[];
  for (final p in options) {
    expect(find.text(p['label']!), findsOneWidget, reason: 'reached the switch');
    expect(_cut(tester, p['label']!), isFalse, reason: '${p['label']} is drawn whole');
    final r = tester.getRect(find.text(p['label']!));
    expect(r.left, greaterThanOrEqualTo(0));
    expect(r.right, lessThanOrEqualTo(390), reason: '${p['label']} is in view');
    heights.add(r.height);
  }
  final spread = heights.reduce((a, b) => a > b ? a : b) - heights.reduce((a, b) => a < b ? a : b);
  expect(spread, lessThan(0.5), reason: 'one size');
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('five pace groups on a 390 device: every word whole, in view, one size', (tester) async {
    await _pump(tester, options: _paces);
    expect(find.byType(SingleChildScrollView), findsNothing);
    _allWholeInViewOneSize(tester, _paces);
    expect(tester.takeException(), isNull);
  });

  testWidgets('six long choices on a 390 device: whole and in view, drawn smaller together', (tester) async {
    await _pump(tester, options: _many);
    _allWholeInViewOneSize(tester, _many);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap writes the choice', (tester) async {
    final sent = await _pump(tester, options: _many);
    await tester.tap(find.text('Tempo'));
    await tester.pump();
    expect(sent.last['value'], 'e');
  });

  testWidgets('two short choices share the width equally', (tester) async {
    await _pump(tester, options: const [
      {'value': 'all', 'label': 'All'},
      {'value': 'mine', 'label': 'Mine'},
    ]);
    final a = tester.getRect(find.ancestor(of: find.text('All'), matching: find.byType(AnimatedContainer)).first);
    final b = tester.getRect(find.ancestor(of: find.text('Mine'), matching: find.byType(AnimatedContainer)).first);
    expect((a.width - b.width).abs(), lessThan(1), reason: 'equal shares');
    expect(a.width + b.width, greaterThan(300));
  });

  for (final scale in [2.0, 3.1]) {
    testWidgets('at ${scale}x the words keep their size, the row scrolls, the chosen one in view', (tester) async {
      await _pump(tester, options: _paces, scale: scale, current: 'Long run');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      for (final p in _paces) {
        expect(_cut(tester, p['label']!), isFalse, reason: '${p['label']} at ${scale}x');
      }
      final r = tester.getRect(find.text('Long run'));
      expect(r.right, lessThanOrEqualTo(390));
      expect(r.left, greaterThanOrEqualTo(0));
      expect(tester.takeException(), isNull);
    });
  }
}
