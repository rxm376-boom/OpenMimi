// TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1, Oct 3 2026).
//
// Walk, Journey 33: a beer pong night is played in teams of two, and the RSVP,
// the draw and the bracket were three lists that never met. On a team RSVP the
// Going step is the team – a name and the teammates, named – the room and the
// price read per team, and a bracket drawing the RSVP shows the going teams.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

void main() {
  Future<List<(String, Map)>> pump(WidgetTester tester, List<Map<String, dynamic>> children,
      {Map<String, dynamic> rsvp = const {}, String cost = ''}) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1800);
    addTearDown(tester.view.reset);
    final sent = <(String, Map)>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {'type': 'Page', 'children': children},
            },
            state: {
              r'$rsvp': rsvp,
              r'$state': {'results': const []},
              r'$context': {
                'caller_id': 'guest:mia',
                'event': {'cost': cost},
              },
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (id, payload) => sent.add((id, payload)),
          ),
        ),
      ),
    ));
    await tester.pump();
    return sent;
  }

  Map<String, dynamic> rsvp({List<Map<String, dynamic>> going = const [], int spotsLeft = 6}) => {
        'open': true,
        'capacity': 32,
        'counts': {'going': going.length, 'maybe': 0, 'no': 0, 'headcount': going.length * 2, 'spots_left': spotsLeft},
        'going': going,
        'maybe': const [],
        'no': const [],
        'mine': null,
        'plus_ones_max': 10,
        'guests': {'asked': true, 'required': true, 'name_max': 60},
      };

  testWidgets('the Going step is the team: a name and the teammate, and the team goes as one', (tester) async {
    final sent = await pump(tester, [
      {'type': 'Rsvp', 'title': 'In?', 'teams': 2},
    ], rsvp: rsvp());

    await tester.tap(find.text('Going').first);
    await tester.pumpAndSettle();

    expect(find.text('Your team'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('rsvp-team-name')), 'Cup Runneth Over');
    await tester.enterText(find.byKey(const ValueKey('rsvp-teammate-0')), 'Kit');
    await tester.pump();

    final send = find.text("We're in");
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();

    final answer = sent.lastWhere((s) => s.$1 == '__rsvp_set__').$2;
    expect(answer['team'], 'Cup Runneth Over');
    expect(answer['guests'], ['Kit']);
    expect(answer['plus_ones'], 1);
  });

  testWidgets('room and price read per team', (tester) async {
    await pump(tester, [
      {'type': 'Rsvp', 'title': 'In?', 'teams': 2},
    ], rsvp: rsvp(spotsLeft: 8), cost: '5');

    expect(find.textContaining('Room for 4 more teams', findRichText: true), findsWidgets);
    expect(find.textContaining('per team', findRichText: true), findsWidgets);
  });

  testWidgets("a bracket drawing the RSVP shows the going teams by their team's name", (tester) async {
    await pump(tester, [
      {'type': 'Bracket', 'from_rsvp': true, 'results_source': r'$state.results', 'advance_action': 'advance'},
    ], rsvp: rsvp(going: [
      {'key': 'guest:mia', 'name': 'Mia', 'team': 'Cup Runneth Over', 'guests': ['Kit'], 'plus_ones': 1},
      {'key': 'guest:theo', 'name': 'Theo', 'team': 'Theo & Ana', 'guests': ['Ana'], 'plus_ones': 1},
    ]));

    expect(find.text('Cup Runneth Over'), findsOneWidget);
    expect(find.text('Theo & Ana'), findsOneWidget);
    // Mia's team plays this match, so Mia can record it.
    expect(find.ancestor(of: find.text('Cup Runneth Over'), matching: find.byType(InkWell)), findsWidgets);
  });
}
