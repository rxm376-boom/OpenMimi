// The seventh and eighth follow-up walks (Oct 11–12 2026, Journeys 54–57 –
// Loom & Light, Paper & Pine, Sable Studio's awards, Northline Café's
// prediction club; MANUAL-LIFECYCLE-AUDIT-2026-10-09's last two sections):
// the app's half.
//
//   F48 – a link guest's ballot drew no nominee pickers at all.
//   F51 – one nameless winner: results group by the person, named by a field.
//   F53 – "$opt.value" over plain strings drew blank buttons that sent null,
//         and a List written with "row" stacked them.
//   F54 – the app's score_picks twin: blanks never score, ungraded picks
//         are not counted.
//   And the header's Back is said once.
import 'support/backend_source.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/state_resolver.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';

Widget _page(List<Map<String, dynamic>> children, Map<String, dynamic> state,
        {void Function(String, dynamic)? onAction}) =>
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {'type': 'Page', 'children': children},
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: onAction ?? (_, _) {},
          ),
        ),
      ),
    );

void main() {
  group('F53 – the choices are the strings themselves', () {
    test(r'$opt.value on a plain-string row is the string; nothing else is', () {
      final s = <String, dynamic>{r'$opt': 'Home'};
      expect(StateResolver.resolve(r'$opt', s), 'Home');
      expect(StateResolver.resolve(r'$opt.value', s), 'Home');
      expect(StateResolver.resolve(r'$opt.name', s), isNull);
      expect(StateResolver.resolve(r'$opt.value', <String, dynamic>{r'$opt': const ['a']}), isNull);
    });

    testWidgets('a List of strings written with "row" lays its buttons side by side, and a tap sends the string',
        (tester) async {
      final sent = <dynamic>[];
      await tester.pumpWidget(_page([
        {
          'type': 'List',
          'nid': 'opts',
          'data_source': r'$state.opts',
          'iterator': 'opt',
          'direction': 'row',
          'template': {
            'type': 'Button',
            'label': r'$opt.value',
            'action_id': 'make_pick',
            'action_payload': {'choice': r'$opt.value'},
          },
        },
      ], {
        r'$state': {
          'opts': ['Home', 'Draw', 'Away'],
        },
      }, onAction: (id, p) {
        if (id == 'make_pick') sent.add(p);
      }));
      await tester.pumpAndSettle();

      final home = tester.getCenter(find.text('Home'));
      final away = tester.getCenter(find.text('Away'));
      expect(home.dy, away.dy, reason: 'one row, not a stack');
      expect(home.dx < away.dx, isTrue);

      await tester.tap(find.text('Draw'));
      await tester.pumpAndSettle();
      expect(sent.single, {'choice': 'Draw'});
    });
  });

  group("F53 – the pool's own fixture card, on a device", () {
    testWidgets('Home, Draw and Away are labelled buttons in one row, and a tap picks the string', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final pool = jsonDecode(File('$backendSourceRoot/priv/templates/prediction-pool.json').readAsStringSync()) as Map<String, dynamic>;
      final ast = Map<String, dynamic>.from(pool['ast'] as Map);
      final sent = <dynamic>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AstRenderer(
              ast: ast,
              state: {
                r'$state': {
                  'current_round': {'id': 'r1', 'name': 'Round 1', 'status': 'open'},
                  'round_is_open': true,
                  'ballot_graded': [
                    {
                      'id': 'q1',
                      'text': 'Northline Rovers vs Lakeside Athletic',
                      'options': ['Home', 'Draw', 'Away'],
                      'answer': '',
                    },
                  ],
                },
                r'$context': const {'caller_id': 'guest:aria', 'is_host': false},
              },
              tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
              onAction: (id, p) {
                if (id == 'make_pick') sent.add(p);
              },
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final home = tester.getCenter(find.text('Home'));
      final away = tester.getCenter(find.text('Away'));
      expect(home.dy, away.dy);
      await tester.tap(find.text('Away'));
      await tester.pumpAndSettle();
      expect(sent.single, {'question_id': 'q1', 'choice': 'Away'});
    });
  });

  group('F51 – a board grouped by the person, named by a field', () {
    testWidgets('two nominees who share a name stay two rows, and no id is shown', (tester) async {
      final votes = [
        {'nominee_id': 'p:1', 'nominee_name': 'Alex', 'category': 'MVP'},
        {'nominee_id': 'p:1', 'nominee_name': 'Alex', 'category': 'MVP'},
        {'nominee_id': 'p:2', 'nominee_name': 'Alex', 'category': 'MVP'},
        {'nominee_id': 'p:3', 'nominee_name': 'Theo', 'category': 'MVP'},
      ];
      await tester.pumpWidget(_page([
        {
          'type': 'Leaderboard',
          'nid': 'lb',
          'source': r'$state.votes',
          'group_by': 'nominee_id',
          'label_by': 'nominee_name',
          'sort': 'value_desc',
        },
      ], {
        r'$state': {'votes': votes},
      }));
      await tester.pumpAndSettle();

      expect(find.text('Alex'), findsNWidgets(2));
      expect(find.text('Theo'), findsOneWidget);
      expect(find.textContaining('p:'), findsNothing);
    });
  });

  group('F54 – score_picks in the app agrees with the server', () {
    test('a blank never scores, and a pick on an unanswered or removed question is not counted', () {
      final svc = BuildChannelService(socketClient: SocketClient.guest('f54'), buildId: 54);
      final rows = svc.computeDerivationForTest(
        {'from': 'score_picks', 'source': 'picks', 'answer_source': 'questions'},
        {
          'questions': [
            {'id': 'q1', 'answer': ''},
            {'id': 'q2', 'answer': 'Home'},
          ],
          'picks': [
            {'question_id': 'q1', 'choice': null, 'player_id': 'a', 'player_name': 'Aria'},
            {'question_id': 'q2', 'choice': null, 'player_id': 'a', 'player_name': 'Aria'},
            {'question_id': 'gone', 'choice': 'Home', 'player_id': 'a', 'player_name': 'Aria'},
            {'question_id': 'q2', 'choice': 'Home', 'player_id': 'r', 'player_name': 'Rowan'},
          ],
        },
      ) as List;

      expect(rows, [
        {'key': 'r', 'name': 'Rowan', 'score': 1, 'total': 1},
        {'key': 'a', 'name': 'Aria', 'score': 0, 'total': 1},
      ]);
    });
  });

  group('F48 – the link guest can pick a nominee', () {
    test("the guest page hands the renderer the event's people", () {
      final src = File('lib/ui/guest_event_screen.dart').readAsStringSync();
      expect(src, contains('onListMembers: () => svc.listMembers()'));
    });
  });

  group('a shop asks for a real name (owner, Oct 12 2026)', () {
    Future<List<dynamic>> seeded(WidgetTester tester, String callerName) async {
      final writes = <dynamic>[];
      await tester.pumpWidget(_page([
        {
          'type': 'ContactCapture',
          'nid': 'cc',
          'fields': [
            {'bind': r'$local.buyer_name', 'label': 'Name', 'from': 'caller_name', 'required': true},
          ],
        },
      ], {
        r'$context': {'caller_name': callerName},
        r'$local': <String, dynamic>{},
      }, onAction: (id, p) {
        if (id == '__input_update__') writes.add(p);
      }));
      await tester.pumpAndSettle();
      return writes;
    }

    testWidgets('"Guest" is never filled in as the name; a real name is', (tester) async {
      expect(await seeded(tester, 'Guest'), isEmpty);
      expect(await seeded(tester, 'Eden Quinn'), [
        {'bind': r'$local.buyer_name', 'value': 'Eden Quinn'},
      ]);
    });
  });

  group("the header's Back is said once", () {
    testWidgets('"Back" reads as Back, and a named one as Back to it', (tester) async {
      final handle = tester.ensureSemantics();
      String? fired;
      await tester.pumpWidget(_page([
        {'type': 'PageHeader', 'nid': 'ph', 'title': 'Two seats at the wheel', 'back': 'Back'},
      ], const {
        r'$local': {
          '__screen_stack__': ['board'],
        },
      }, onAction: (id, _) => fired = id));
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Back'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Back to')), findsNothing);

      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      expect(fired, '__back__');
      handle.dispose();
    });
  });
}
