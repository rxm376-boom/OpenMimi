// A BYE ADVANCES A TEAM; AN UNPLAYED MATCH DOES NOT.
//
// The Bracket pads the field to a power of two with empty slots and moves a
// team past an empty one silently. In later rounds an empty slot also meant
// "that match isn't played yet", and the two were treated the same. Walk,
// Journey 33 (Oct 3 2026): three teams in a beer pong draw – the team with
// the bye went straight through the final and the banner crowned them before
// the semifinal was played.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

Widget _page(List<String> names, List<Map<String, String>> results) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  {
                    'type': 'Bracket',
                    'entrants_source': r'$state.entrants',
                    'results_source': r'$state.results',
                    'advance_action': 'advance',
                  },
                ],
              },
            },
            state: {
              r'$state': {
                'entrants': [for (final n in names) {'name': n}],
                'results': results,
              },
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, __) {},
          ),
        ),
      ),
    );

void main() {
  testWidgets('three teams: nobody is champion before the semifinal is played', (tester) async {
    await tester.pumpWidget(_page(['Mia', 'Theo', 'Sam'], const []));
    await tester.pump();
    expect(find.textContaining('🏆'), findsNothing);
  });

  testWidgets('three teams: the bye team waits in the final for the semifinal winner', (tester) async {
    await tester.pumpWidget(_page(['Mia', 'Theo', 'Sam'], const [
      {'match_id': 'r1m0', 'winner': 'Mia'},
    ]));
    await tester.pump();
    expect(find.textContaining('🏆'), findsNothing);
    // Mia (semifinal winner) and Sam (the bye) both stand in the final.
    expect(find.text('Mia'), findsNWidgets(2));
    expect(find.text('Sam'), findsNWidgets(2));
  });

  testWidgets('the final decided crowns its winner', (tester) async {
    await tester.pumpWidget(_page(['Mia', 'Theo', 'Sam'], const [
      {'match_id': 'r1m0', 'winner': 'Mia'},
      {'match_id': 'r2m0', 'winner': 'Sam'},
    ]));
    await tester.pump();
    expect(find.text('🏆 Sam'), findsOneWidget);
  });

  testWidgets('five teams: the empty match of two byes still passes nobody', (tester) async {
    await tester.pumpWidget(_page(['A', 'B', 'C', 'D', 'E'], const []));
    await tester.pump();
    expect(find.textContaining('🏆'), findsNothing);
  });
}
