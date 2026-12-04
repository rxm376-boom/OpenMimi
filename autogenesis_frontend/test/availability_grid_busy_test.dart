// WHAT GREYS A DAY ON THE AVAILABILITY GRID DEPENDS ON WHAT IT IS CHOOSING.
//
// The grid's columns are bare weekdays. The server sends a dated
// commitment's weekday too, and the grid matched on the weekday alone, so one
// Saturday party greyed "Sat" on every grid for six months (walk, Sep 22 – the
// same rule the RSVP card's clash line had). Now:
//
//   * a REPEATING event's grid picks a standing slot, so only a weekly
//     commitment (no date) collides with it;
//   * a ONE-OFF's grid picks an evening in the days ahead, so a dated
//     commitment counts only inside the coming week.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

const _tokens = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime _today() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

List<Map<String, dynamic>> _commitments() {
  final soon = _today().add(const Duration(days: 3));
  final far = _today().add(const Duration(days: 30));
  final weekly = _today().add(const Duration(days: 5));
  return [
    {'date': _iso(soon), 'dow': _tokens[soon.weekday - 1], 'title': 'Soon party'},
    {'date': _iso(far), 'dow': _tokens[far.weekday - 1], 'title': 'Far party'},
    {'date': null, 'dow': _tokens[weekly.weekday - 1], 'title': 'Book club'},
  ];
}

Future<void> _pump(WidgetTester tester, String lifecycle) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'ui': {
              'type': 'Page',
              'children': [
                {
                  'type': 'AvailabilityGrid',
                  'data_source': r'$state.marks',
                  'days': _days,
                  'mark_action': 'mark',
                  'unmark_action': 'unmark',
                },
              ],
            },
          },
          state: {
            r'$state': {'marks': <dynamic>[]},
            'marks': <dynamic>[],
            r'$commitments': _commitments(),
            r'$context': {
              'caller_id': '42',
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

void main() {
  testWidgets('a one-off: a party this week counts, one next month does not', (tester) async {
    await _pump(tester, 'dated');
    expect(find.textContaining("You're at Soon party"), findsOneWidget);
    expect(find.textContaining('Far party'), findsNothing);
    expect(find.textContaining("You're at Book club"), findsOneWidget);
  });

  testWidgets('a repeating event: only another standing slot collides', (tester) async {
    await _pump(tester, 'recurring');
    expect(find.textContaining('Soon party'), findsNothing);
    expect(find.textContaining('Far party'), findsNothing);
    expect(find.textContaining("You're at Book club"), findsOneWidget);
  });
}
