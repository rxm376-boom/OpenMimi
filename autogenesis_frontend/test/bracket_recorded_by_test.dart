// WHO RECORDS A WINNER (TOURNAMENT-AND-MONEY-RULINGS §2, Oct 3 2026).
//
// Walk, Journey 33: at a bar's beer pong night anybody could tap any winner,
// and Mia crowned herself from her own device. A Bracket's `recorded_by` –
// the two sides playing and the hosts by default, anyone, or hosts only –
// decides who gets the tap (the server holds the same line:
// Autogenesis.BracketGate).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

void main() {
  const entrants = [
    {'name': 'Mia', 'user_id': 'guest:mia'},
    {'name': 'Theo', 'user_id': 'guest:theo'},
    {'name': 'Sam', 'user_id': 'guest:sam'},
    {'name': 'Rae', 'user_id': 'guest:rae'},
  ];

  Future<void> pump(WidgetTester tester, {String? mode, String caller = '', bool host = false}) async {
    await tester.pumpWidget(MaterialApp(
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
                    if (mode != null) 'recorded_by': mode,
                  },
                ],
              },
            },
            state: {
              r'$state': {'entrants': entrants, 'results': const []},
              r'$context': {'caller_id': caller, 'is_host': host},
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, __) {},
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  bool tappable(WidgetTester tester, String name) =>
      find.ancestor(of: find.text(name).first, matching: find.byType(InkWell)).evaluate().isNotEmpty;

  testWidgets('by default a player can tap their own match and not the other', (tester) async {
    await pump(tester, caller: 'guest:mia');
    expect(tappable(tester, 'Mia'), isTrue);
    expect(tappable(tester, 'Theo'), isTrue);
    expect(tappable(tester, 'Sam'), isFalse);
    expect(tappable(tester, 'Rae'), isFalse);
    expect(find.text('The two sides playing tap the winner – or a host.'), findsOneWidget);
  });

  testWidgets('a host can tap every match', (tester) async {
    await pump(tester, caller: 'user:carla', host: true);
    expect(tappable(tester, 'Mia'), isTrue);
    expect(tappable(tester, 'Sam'), isTrue);
  });

  testWidgets('anyone, and hosts only (a mirrored pair)', (tester) async {
    await pump(tester, mode: 'anyone', caller: 'guest:mia');
    expect(tappable(tester, 'Sam'), isTrue);
    expect(find.textContaining('tap the winner'), findsNothing);

    await pump(tester, mode: 'hosts', caller: 'guest:mia');
    expect(tappable(tester, 'Mia'), isFalse);
    expect(find.text('The hosts record the winners.'), findsOneWidget);
  });
}
