// EVERY HOST EDITS THE PAGE (owner, Sep 26 2026, UX-AUDIT-12 H3; Oct 2 2026:
// "make sure that what should be cohost editable is"). The server took any
// host in edit mode from Sep 26, but the renderer's edit tools still asked
// `is_owner`, so a co-host in edit mode could not open a word, a list's rows
// (a menu's dishes) or a picture. They ask "a host" now; a guest, and anybody
// outside edit mode, gets the page as it reads.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _ast = <String, dynamic>{
  'initial_screen': 'home',
  'screens': {
    'home': {
      'type': 'Page',
      'nid': 'page',
      'children': [
        {'type': 'Text', 'nid': 't1', 'content': r'$state.line'},
        {
          'type': 'List',
          'nid': 'l1',
          'data_source': r'$state.menu',
          'iterator': 'dish',
          'template': {'type': 'Text', 'content': r'$dish.name'},
        },
      ],
    },
  },
  'state': <String, dynamic>{},
};

const _owner = {'is_owner': true, 'is_host': true};
const _cohost = {'is_owner': false, 'is_host': true};
const _guest = {'is_owner': false, 'is_host': false};

Future<void> _pump(WidgetTester tester, Map<String, dynamic> who, {bool editing = true}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(400, 1200);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: _ast,
          state: {
            r'$context': who,
            r'$state': {
              'line': 'A dinner for',
              'menu': [
                {'id': 'd1', 'name': 'Ribeye'},
              ],
            },
          },
          tokens: DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light),
          editing: editing,
          onAction: (_, _) {},
        ),
      ),
    ),
  ));
  await tester.pump(const Duration(seconds: 1));
}

Future<bool> _opensEditor(WidgetTester tester) async {
  await tester.tap(find.text('A dinner for'));
  await tester.pump();
  await tester.pump();
  return find.byType(TextField).evaluate().isNotEmpty;
}

void main() {
  for (final (who, ctx) in [('the owner', _owner), ('a co-host', _cohost)]) {
    testWidgets('in edit mode $who opens the words and edits the list\'s rows', (tester) async {
      await _pump(tester, ctx);
      expect(find.text('Add'), findsOneWidget, reason: 'the rows are editable: an Add row');
      expect(await _opensEditor(tester), isTrue, reason: 'a tap opens the words');
    });
  }

  testWidgets('a guest in the same state gets the page as it reads', (tester) async {
    await _pump(tester, _guest);
    expect(find.text('Add'), findsNothing);
    expect(await _opensEditor(tester), isFalse);
  });

  testWidgets('outside edit mode a co-host reads it too', (tester) async {
    await _pump(tester, _cohost, editing: false);
    expect(find.text('Add'), findsNothing);
    expect(await _opensEditor(tester), isFalse);
  });
}
