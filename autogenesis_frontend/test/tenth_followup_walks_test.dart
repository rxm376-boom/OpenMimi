// The tenth follow-up walks (Oct 20 2026, Journeys 60–61): the app's half.
//
// F63 – a workshop's "What's included" could add and delete its ticks in
// Make it yours but never name one: the ListRow drew its title as plain
// text, and a row added and left blank showed guests an empty card.
// (F65, the pair's chip-in on the approvals sheet, is
// approvals_chip_in_test.dart.)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<List<(String, Object?)>> _pump(WidgetTester tester, {required bool editing, required List<Map<String, dynamic>> included}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 1600);
  addTearDown(tester.view.reset);
  final sent = <(String, Object?)>[];

  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {
                'type': 'Page',
                'children': [
                  {
                    'type': 'List',
                    'nid': 'l1',
                    'data_source': r'$state.included',
                    'iterator': 'inc',
                    'template': {'type': 'ListRow', 'title': r'$inc.label', 'icon': 'check'},
                  },
                ],
              },
            },
          },
          state: {
            r'$state': {'included': included},
            r'$local': {'__screen__': 'home'},
            r'$context': {
              'caller_id': 'host',
              'is_owner': editing,
              'is_host': editing,
              'event': {'phase': 'before', 'lifecycle': 'dated'},
            },
          },
          tokens: _tok,
          editing: editing,
          onAction: (id, payload) => sent.add((id, payload)),
        ),
      ),
    ),
  ));
  await tester.pump();
  return sent;
}

void main() {
  testWidgets('in Make it yours a row is named in place, by its own row', (tester) async {
    final sent = await _pump(tester, editing: true, included: [
      {'id': 'i1', 'label': 'All the clay you need'},
      {'id': 'i2', 'label': ''},
    ]);
    expect(find.text('All the clay you need'), findsOneWidget, reason: 'reached the list');
    // The blank row a host just added waits for its words.
    expect(find.text('Tap to edit'), findsOneWidget);

    await tester.tap(find.text('Tap to edit'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText).first, 'Aprons and tools');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    final write = sent.lastWhere((s) => s.$1 == '__owner_field_update__');
    final payload = write.$2! as Map;
    expect(payload['key'], 'included');
    expect(payload['value'], [
      {'id': 'i1', 'label': 'All the clay you need'},
      {'id': 'i2', 'label': 'Aprons and tools'},
    ]);
  });

  testWidgets('guests never see a row nobody named', (tester) async {
    await _pump(tester, editing: false, included: [
      {'id': 'i1', 'label': 'Fresh pasta, made together'},
      {'id': 'i2', 'label': ''},
    ]);
    expect(find.text('Fresh pasta, made together'), findsOneWidget);
    expect(find.text('Tap to edit'), findsNothing);
    expect(find.byType(Icon), findsNWidgets(1), reason: 'one tick, not an empty second card');
    // A guest's page plays its entrance; let it finish.
    await tester.pump(const Duration(seconds: 2));
  });
}
