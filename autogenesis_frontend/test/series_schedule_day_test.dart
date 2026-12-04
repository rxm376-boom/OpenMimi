// A SERIES' RUN OF THE NIGHT CARRIES NO DATE.
//
// Walk, Journey 33 (Oct 3 2026): a monthly beer pong cup's schedule printed
// "THU, 5 NOV" over its four rows – right for November, and last month's
// date on December's page. One day's schedule on a repeating event is the
// same every round and its day is the round's (Next up says it), so it prints
// none. A one-off keeps its day, and a schedule across days keeps them all.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

void main() {
  Future<void> pump(WidgetTester tester, String lifecycle, List<String> ats) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  {'type': 'Agenda', 'data_source': r'$state.plan', 'date_field': 'at', 'title': 'title'},
                ],
              },
            },
            state: {
              r'$state': {
                'plan': [
                  for (final (i, at) in ats.indexed) {'title': 'Item $i', 'at': at},
                ],
              },
              r'$context': {
                'event': {'lifecycle': lifecycle},
              },
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, __) {},
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  testWidgets('a monthly series prints no day over its one night', (tester) async {
    await pump(tester, 'recurring', ['2026-11-05T19:30:00', '2026-11-05T20:00:00']);
    expect(find.text('Item 0'), findsOneWidget);
    expect(find.text('THU, 5 NOV'), findsNothing);
  });

  testWidgets('a one-off keeps its day', (tester) async {
    await pump(tester, 'dated', ['2026-11-05T19:30:00', '2026-11-05T20:00:00']);
    expect(find.text('THU, 5 NOV'), findsOneWidget);
  });

  testWidgets('a series whose schedule runs across days keeps them', (tester) async {
    await pump(tester, 'recurring', ['2026-11-05T19:30:00', '2026-11-06T10:00:00']);
    expect(find.text('THU, 5 NOV'), findsOneWidget);
    expect(find.text('FRI, 6 NOV'), findsOneWidget);
  });
  testWidgets('each Agenda row takes its color from the selected field', (tester) async {
    final tokens = DesignTokens.fromThemeBlock(null, Brightness.light);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: AstRenderer(
      ast: {'ui': {'type': 'Agenda', 'data_source': r'$state.plan', 'tone': 'progress',
        'tone_map': {'ready': 'success', '_default': 'warning'}}},
      state: {r'$state': {'plan': [
        {'title': 'Booked', 'progress': 'ready'}, {'title': 'Waitlisted', 'progress': 'pending'}
      ]}},
      tokens: tokens, onAction: (_, __) {},
    ))));
    await tester.pump();
    Color? rowColor(String title) => tester.widgetList<Container>(
      find.ancestor(of: find.text(title), matching: find.byType(Container)))
      .map((c) => c.decoration).whereType<BoxDecoration>()
      .map((d) => d.border).whereType<Border>()
      .firstWhere((b) => b.left.width == 4).left.color;
    expect(rowColor('Booked'), tokens.toneColor('success'));
    expect(rowColor('Waitlisted'), tokens.toneColor('warning'));
  });

}
