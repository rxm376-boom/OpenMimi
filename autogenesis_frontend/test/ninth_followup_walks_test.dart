// The ninth follow-up walks (Oct 12 2026, Journeys 58–59): the app's half.
//
// F62 – a reading circle's host footer on a 390 device: "Meeting 2 · resets
// when the host starts the next one · past meetings" beside Start next
// meeting and Change broke into syllables, because the line went beside the
// buttons at any width of 280 or more without asking how wide they were.
// (F56, the approvals sheet, is approvals_chip_in_test.dart.)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

import 'support/real_fonts.dart';

Future<void> _pumpFooter(WidgetTester tester, {required double width, double textScale = 1.0}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 1600);
  addTearDown(tester.view.reset);
  final next = DateTime.now().add(const Duration(days: 12));
  final iso = '${next.year}-${next.month.toString().padLeft(2, '0')}-${next.day.toString().padLeft(2, '0')}';
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  {'type': 'NextUp', 'nid': 'n1', 'title': 'Next meeting'},
                ],
              },
            },
            state: {
              r'$context': {
                'is_host': true,
                'is_owner': true,
                'event': {
                  'lifecycle': 'recurring',
                  'date': iso,
                  'cadence': 'Monthly',
                  'has_epochs': true,
                  'round': 2,
                  'round_label': 'Meeting',
                  'round_reset': 'manual',
                  'has_past_rounds': true,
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
  setUpAll(loadRealFonts);

  final line = find.textContaining('Meeting 2 ·');
  final start = find.text('Start next meeting');

  for (final scale in [1.0, 2.0]) {
    testWidgets('on a 390 device at ${scale}x the buttons go under the line, which keeps its words', (tester) async {
      await _pumpFooter(tester, width: 390, textScale: scale);
      expect(line, findsOneWidget, reason: 'reached the host footer');
      expect(start, findsOneWidget);

      final lineBox = tester.getRect(line);
      expect(tester.getRect(start).top, greaterThanOrEqualTo(lineBox.bottom - 1), reason: 'the button sits under the line');
      // Full reading width: the line spans most of the card, never a sliver.
      expect(lineBox.width, greaterThan(200));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('at desktop width the buttons stay beside the line', (tester) async {
    await _pumpFooter(tester, width: 1280);
    expect(line, findsOneWidget);
    final lineBox = tester.getRect(line);
    final startBox = tester.getRect(start);
    expect(startBox.left, greaterThan(lineBox.left));
    expect((startBox.center.dy - lineBox.center.dy).abs(), lessThan(24), reason: 'one row');
  });
}
