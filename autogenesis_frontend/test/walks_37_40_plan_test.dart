// WALKS-37-40-PLAN (Oct 7 2026): the app's halves of the four problems
// decided after the review of Journeys 37–40 – a seat for every head and the
// question every person in a party answers, a shop's buyers on Run it again,
// and the surprise. Each fails on the code before the pass.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/asks_editor.dart';
import 'package:autogenesis_frontend/widgets/page_banners.dart';
import 'package:autogenesis_frontend/widgets/run_it_again_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _ShopSvc extends BuildChannelService {
  _ShopSvc() : super(socketClient: SocketClient.guest('shop'), buildId: 1);

  @override
  Future<Map<String, dynamic>?> forkPeople() async => {
        'came': {'count': 0, 'unreachable': 0, 'available': false, 'rule': ''},
        'yes': {'count': 0, 'unreachable': 0, 'available': true, 'rule': ''},
        'none': {'count': 0, 'unreachable': 0, 'available': true, 'rule': ''},
        'ordered': {'count': 4, 'unreachable': 0, 'available': true, 'rule': 'Everyone who placed an order.'},
        'waitlist': {'count': 0, 'unreachable': 0, 'available': false, 'rule': ''},
      };
}

Future<void> _seating(WidgetTester tester, {required int party}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1200);
  addTearDown(tester.view.reset);
  final seats = [
    {'id': 's0', 'table_id': 't1', 'name': 'Ana', 'user_id': 'ana', 'party': 1},
    {'id': 's1', 'table_id': 't1', 'name': 'Marta', 'user_id': 'marta', 'party': 2},
  ];
  final tables = [
    {'id': 't1', 'name': 'Table 1', 'seats': 4},
  ];
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'ui': {
              'type': 'Page',
              'children': [
                {
                  'type': 'SeatingChart',
                  'title': 'The room',
                  'data_source': r'$state.tables',
                  'fills_source': r'$state.seats',
                  'key_field': 'table_id',
                  'label_field': 'name',
                  'capacity_field': 'seats',
                  'who_field': 'name',
                  'qty_field': 'party',
                  'claim_action': 'take_seat',
                },
              ],
            },
          },
          state: {
            r'$state': {'tables': tables, 'seats': seats},
            'tables': tables,
            'seats': seats,
            r'$context': {'caller_id': 'zed', 'caller_party': party},
          },
          tokens: DesignTokens.fallback(Brightness.light),
          onAction: (_, _) {},
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  group('a seat for every head (§2)', () {
    testWidgets('Marta +1 fills two chairs, and a party of three is told it will not fit', (tester) async {
      await _seating(tester, party: 3);
      expect(find.text('3 of 4 seated'), findsOneWidget);
      expect(find.text('3/4'), findsOneWidget);
      expect(find.text('Marta +1'), findsOneWidget);
      expect(find.text('Not enough seats for 3'), findsOneWidget);
      expect(find.text('Take a seat'), findsNothing);
    });

    testWidgets('one person still fits the last chair', (tester) async {
      await _seating(tester, party: 1);
      expect(find.widgetWithText(FilledButton, 'Take a seat'), findsOneWidget);
    });

    test(r'$context.caller_party is 1 + the plus-ones on a going answer', () {
      final svc = BuildChannelService(socketClient: SocketClient.guest('party'), buildId: 1);
      expect(svc.contextMap()['caller_party'], 1);
      svc.rsvp = {
        'mine': {'status': 'going', 'plus_ones': 2},
      };
      expect(svc.contextMap()['caller_party'], 3);
      svc.rsvp = {
        'mine': {'status': 'maybe', 'plus_ones': 2},
      };
      expect(svc.callerParty, 1);
    });
  });

  testWidgets('a question can be asked of everyone coming – a +1 answers too (§2)', (tester) async {
    tester.view.physicalSize = const Size(1280, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    List<Map<String, dynamic>>? saved;
    final tok = DesignTokens.fallback(Brightness.light);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => saved = await showAsksEditor(context, tok, [
              {'key': 'main', 'label': 'Main course', 'kind': 'text'},
            ]),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('asks-who-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asks-who-0-each')));
    await tester.pumpAndSettle();
    // Still the guest's own question: they can be made to answer it.
    expect(find.text('They have to answer this one'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(saved!.single['each'], true);
    expect(saved!.single.containsKey('answered_by'), isFalse);
  });

  testWidgets("the catch-up card asks Joe's main too, and sends it as the party's (§2)", (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1600);
    addTearDown(tester.view.reset);
    final sent = <(String, Map)>[];
    const main = {'key': 'main', 'label': 'Main', 'kind': 'choice', 'options': ['Fish', 'Beef'], 'each': true};
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  {'type': 'Rsvp', 'title': 'Coming?', 'needs': false},
                ],
              },
            },
            state: {
              r'$rsvp': {
                'open': true,
                'counts': {'going': 1, 'maybe': 0, 'no': 0, 'headcount': 2},
                'going': const [],
                'maybe': const [],
                'no': const [],
                'mine': {
                  'status': 'going',
                  'plus_ones': 1,
                  'guests': ['Joe'],
                },
                'asks': {
                  'asked': true,
                  'questions': [main],
                  // Marta answered for herself; Joe's is what is missing.
                  'mine': {'main': 'Fish'},
                  'missing': ['main'],
                },
              },
            },
            tokens: DesignTokens.fallback(Brightness.light),
            onAction: (id, payload) => sent.add((id, payload)),
          ),
        ),
      ),
    ));
    await tester.pump();

    await tester.tap(find.widgetWithText(TextButton, 'Answer'));
    await tester.pumpAndSettle();
    expect(find.text('Joe – Main'), findsOneWidget);

    // The second "Beef" is Joe's.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Beef').last);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pump();

    final (id, payload) = sent.last;
    expect(id, '__rsvp_answer__');
    expect(payload['answers'], {
      'main': 'Fish',
      '_party': [
        {'main': 'Beef'},
      ],
    });
  });

  testWidgets("Run it again on a shop offers the people who ordered, not who came (§4)", (tester) async {
    tester.view.physicalSize = const Size(1280, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final svc = _ShopSvc();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showRunItAgainSheet(context, svc),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('4 people who ordered'), findsOneWidget);
    expect(find.textContaining('who came'), findsNothing);
    // Nobody said yes on a shop, so that answer is not offered either.
    expect(find.textContaining('who said yes'), findsNothing);
  });

  testWidgets("the line above a surprise's page names the person, never the address (§5)", (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SurpriseBanner(name: 'Elena'))));
    expect(find.text("Shh – it's a surprise. Don't share this link with Elena."), findsOneWidget);
  });
}
