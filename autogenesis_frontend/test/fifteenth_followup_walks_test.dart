// The fifteenth follow-up walks (Oct 22 2026, Journeys 70–71): the app's half.
//
// F94 – a losing semifinalist withdrew and the old semifinal decided the new
// final: a result counts only between the two sides it names.
// F95 – a pair refused the last places joined the line as one person: the
// party goes with the place in line.
// F76 – a choir's song cards packed two to a phone row, status choices cut to
// initials: a card with a status switch is never a compact tile.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

import 'support/real_fonts.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<List<(String, dynamic)>> _pump(
  WidgetTester tester, {
  required List<Map<String, dynamic>> children,
  Map<String, dynamic> stateData = const {},
  Map<String, dynamic> rsvp = const {},
  bool host = false,
  double width = 390,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 2000);
  addTearDown(tester.view.reset);
  final sent = <(String, dynamic)>[];
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {'type': 'Page', 'children': children},
            },
          },
          state: {
            r'$state': stateData,
            r'$local': {'__screen__': 'home'},
            r'$rsvp': rsvp,
            r'$context': {
              'caller_id': host ? 'host' : 'g:riley',
              'is_host': host,
              'is_owner': host,
              'event': {'phase': 'before'},
            },
          },
          tokens: _tok,
          onAction: (id, payload) => sent.add((id, payload)),
        ),
      ),
    ),
  ));
  await tester.pump();
  return sent;
}

Map<String, dynamic> _bracket() => {
      'type': 'Bracket',
      'nid': 'b1',
      'entrants_source': r'$state.entrants',
      'results_source': r'$state.results',
      'advance_action': 'advance',
      'recorded_by': 'anyone',
    };

const _semi = {'match_id': 'r1m0', 'winner': 'Double Shot', 'loser': 'Lucky Dice', 'round': 1};

void main() {
  setUpAll(loadRealFonts);

  group('F94 – a result decides only the match it was played in', () {
    testWidgets('Lucky Dice withdraws: the final against Spare Change is still to play', (tester) async {
      final sent = await _pump(tester, stateData: {
        'entrants': ['Double Shot', 'Spare Change'],
        'results': [_semi],
      }, children: [_bracket()]);

      expect(find.text('Double Shot'), findsOneWidget, reason: 'reached the bracket');
      expect(find.byIcon(Icons.check_circle), findsNothing, reason: 'nobody has won the final');

      // Tapping a side records the real final, against whom, and for this pairing.
      await tester.tap(find.text('Spare Change'));
      await tester.pump();
      final p = sent.single.$2 as Map;
      expect(sent.single.$1, 'advance');
      expect(p['winner'], 'Spare Change');
      expect(p['loser'], 'Double Shot');
      expect(p['pairing'], 'r1m0|Double Shot|Spare Change');
    });

    testWidgets('Lucky Dice back: the semifinal stands again', (tester) async {
      await _pump(tester, stateData: {
        'entrants': ['Double Shot', 'Lucky Dice', 'Spare Change'],
        'results': [_semi],
      }, children: [_bracket()]);
      // Double Shot through the semifinal, Spare Change through on the bye –
      // and no champion: the final between them is still to play.
      expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
    });
  });

  testWidgets('F95 – a full pairs event: the place in line is for the pair', (tester) async {
    final sent = await _pump(tester, rsvp: {
      'open': true,
      'capacity': 6,
      'counts': {'going': 3, 'spots_left': 0},
      'waitlist': {'collection': 'waitlist', 'count': 0},
    }, children: [
      {'type': 'Rsvp', 'nid': 'r1', 'teams': 2},
    ]);
    expect(find.text('This event is full.'), findsOneWidget, reason: 'reached the full card');
    await tester.tap(find.text('Join the waitlist'));
    await tester.pump();
    final join = sent.singleWhere((s) => s.$1 == '__waitlist_join__').$2 as Map;
    expect((join['party'] as Map)['plus_ones'], 1);
  });

  testWidgets('F76 – song cards with a status switch take the full row', (tester) async {
    const songs = [
      {'id': 's1', 'title': 'Dona Nobis Pacem', 'status': 'Learning'},
      {'id': 's2', 'title': 'Lean on Me', 'status': 'Gig ready'},
    ];
    await _pump(tester, stateData: {'songs': songs}, children: [
      {
        'type': 'List',
        'nid': 'l1',
        'data_source': r'$state.songs',
        'iterator': 's',
        'template': {
          'type': 'Card',
          'children': [
            {'type': 'Text', 'content': r'$s.title'},
            {
              'type': 'StatusToggle',
              'value': r'$s.status',
              'options': ['Learning', 'Rusty', 'Gig ready'],
              'action_id': 'set_status',
            },
          ],
        },
      },
    ]);
    final a = tester.getRect(find.text('Dona Nobis Pacem'));
    final b = tester.getRect(find.text('Lean on Me'));
    expect(b.top, greaterThan(a.bottom), reason: 'one song per row, not two to a row');
    expect(find.text('Gig ready'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 2));
  });
}
