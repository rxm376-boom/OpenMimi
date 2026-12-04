// A series' NextUp card – its round line. (This file also pinned the NextUp at
// the head of the platform's phase sort; the platform sorts nothing any more,
// COMPONENT-CONTRACT-PLAN §2, so the tree's own order is the page's.)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

Map<String, dynamic> _nextUp() => {'type': 'NextUp', 'nid': 'n1', 'title': 'Next practice'};

// WALK (Sep 23 2026): the round line on a series whose only past is a
// called-off night – which takes no round number.
Future<void> _pumpRound(WidgetTester tester, {required int round, required bool past}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1600);
  addTearDown(tester.view.reset);
  final next = DateTime.now().add(const Duration(days: 20));
  final iso = '${next.year}-${next.month.toString().padLeft(2, '0')}-${next.day.toString().padLeft(2, '0')}';
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [_nextUp()],
              },
            },
            state: {
              r'$context': {
                'event': {
                  'lifecycle': 'recurring',
                  'date': iso,
                  'has_epochs': true,
                  'round': round,
                  'round_label': 'Meeting',
                  'round_reset': 'next_day',
                  'has_past_rounds': past,
                },
              },
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, __) {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('a called-off night alone still opens the past', (tester) async {
    await _pumpRound(tester, round: 1, past: true);
    expect(find.textContaining('past meetings'), findsOneWidget);

    await _pumpRound(tester, round: 1, past: false);
    expect(find.textContaining('Meeting 1'), findsOneWidget, reason: 'reached the round line');
    expect(find.textContaining('past meetings'), findsNothing);
  });
}
