// THE PLACE VOTE IS A PLATFORM PRIMITIVE (owner, Sep 25 2026): one PlaceVote
// node, drawn by the platform, every tap a reserved __place_vote_*__ intent.
// What these pin: the places read off the rows in vote order with the
// viewer's own pick ticked, a tap votes (and a tap on yours takes it back),
// the host alone gets Lock in – confirmed first – and whoever put a place up
// can take it off. Real fonts, at 320px and iOS's largest text.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

import 'support/real_fonts.dart';

typedef _Sent = List<(String, Map<String, dynamic>)>;

Future<_Sent> _pump(
  WidgetTester tester,
  Map<String, dynamic> state, {
  Size size = const Size(320, 1600),
  double scale = 3.1,
  bool search = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final sent = <(String, Map<String, dynamic>)>[];
  await tester.pumpWidget(
    MaterialApp(
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: nav!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  {'type': 'PlaceVote', 'collection': 'place_votes', 'empty': {'title': 'Nowhere on the list yet'}},
                ],
              },
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onPlaceSearch: search ? (q) async => const <Map<String, dynamic>>[] : null,
            onAction: (id, payload) => sent.add((id, payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{})),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return sent;
}

List<Map<String, dynamic>> _rows({String? myPick}) => [
      {'id': 'a', 'kind': 'option', 'place': 'Blue Bottle', 'address': '1 Main St, Springfield', 'name': 'Ana', 'mine': false},
      {'id': 'b', 'kind': 'option', 'place': 'The Anchor and Hope, a pub with a back room', 'address': '', 'name': 'Bo', 'mine': true},
      {'kind': 'vote', 'option': 'b', 'name': 'Ana', 'mine': myPick == 'b'},
      {'kind': 'vote', 'option': 'b', 'name': 'Cy', 'mine': false},
      {'kind': 'vote', 'option': 'a', 'name': 'Di', 'mine': myPick == 'a'},
    ];

void main() {
  setUpAll(loadRealFonts);

  testWidgets('the places in vote order, the viewer\'s pick ticked, and nothing overflows at 320 and 3.1x', (tester) async {
    await _pump(tester, {r'$state': {'place_votes': _rows(myPick: 'a')}});
    expect(tester.takeException(), isNull);
    expect(find.text('Where should we go?'), findsOneWidget);
    // The Anchor leads with 2, so it is first.
    final anchor = tester.getTopLeft(find.text('The Anchor and Hope, a pub with a back room')).dy;
    final bottle = tester.getTopLeft(find.text('Blue Bottle')).dy;
    expect(anchor, lessThan(bottle));
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.text('Lock in'), findsNothing, reason: 'a guest never locks in');
  });

  testWidgets('a tap votes; a tap on your own pick takes it back', (tester) async {
    final sent = await _pump(tester, {r'$state': {'place_votes': _rows(myPick: 'a')}}, size: const Size(390, 1600), scale: 1);
    await tester.tap(find.text('The Anchor and Hope, a pub with a back room'));
    await tester.pump();
    await tester.tap(find.text('Blue Bottle'));
    await tester.pump();
    final votes = sent.where((s) => s.$1 == '__place_vote_vote__').map((s) => s.$2).toList();
    expect(votes, [
      {'collection': 'place_votes', 'option': 'b', 'on': true},
      {'collection': 'place_votes', 'option': 'a', 'on': false},
    ]);
  });

  testWidgets('whoever put a place up can take it off, after saying so', (tester) async {
    final sent = await _pump(tester, {r'$state': {'place_votes': _rows()}}, size: const Size(390, 1600), scale: 1);
    // Only Bo's own place carries the ×.
    expect(find.byTooltip('Take it off the list'), findsOneWidget);
    await tester.tap(find.byTooltip('Take it off the list'));
    await tester.pumpAndSettle();
    expect(find.text('Take it off the list?'), findsOneWidget);
    await tester.tap(find.text('Take it off'));
    await tester.pumpAndSettle();
    expect(sent.where((s) => s.$1 == '__place_vote_remove__').single.$2, {'collection': 'place_votes', 'option': 'b'});
  });

  testWidgets('the host locks one in, confirmed first, and holds at 320 and 3.1x', (tester) async {
    await _pump(tester, {r'$state': {'place_votes': _rows()}, r'$context': {'is_host': true}});
    expect(tester.takeException(), isNull);
    expect(find.text('Lock in'), findsNWidgets(2));

    final sent = await _pump(tester, {r'$state': {'place_votes': _rows()}, r'$context': {'is_host': true}}, size: const Size(390, 1600), scale: 1);
    await tester.tap(find.text('Lock in').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Lock in The Anchor'), findsOneWidget);
    await tester.tap(find.text('Lock it in'));
    await tester.pumpAndSettle();
    final lock = sent.where((s) => s.$1 == '__place_vote_lock__').single.$2;
    expect(lock['option'], 'b');
    expect(lock['collection'], 'place_votes');
  });

  testWidgets('empty, it says so; with a place search, a guest can put somewhere up', (tester) async {
    await _pump(tester, {r'$state': {'place_votes': const []}}, search: true);
    expect(tester.takeException(), isNull);
    expect(find.text('Nowhere on the list yet'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Put a place up…'), findsOneWidget);

    await _pump(tester, {r'$state': {'place_votes': const []}});
    expect(find.byType(TextField), findsNothing, reason: 'no place search here (a preview), so no field');
  });
}
