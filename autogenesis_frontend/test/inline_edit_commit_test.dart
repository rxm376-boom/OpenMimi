// Walk, Oct 1 2026 – a host's words written into a block in edit mode were
// shown in the open box and never saved: the inline editor saved only on
// Return or a tap outside it. Escape, a tap on another open field (text
// fields share one tap group, so that tap is not "outside") and a style sheet
// opened from the block's toolbar all left the words stranded. Leaving the
// field now saves them, once.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _ast() => {
      'initial_screen': 'home',
      'screens': {
        'home': {
          'type': 'Page',
          'nid': 'page',
          'children': [
            {'type': 'Text', 'nid': 't1', 'content': r'$state.line'},
          ],
        },
      },
      'state': <String, dynamic>{},
    };

final _tokens = DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light);

Future<List<List<Object?>>> _pump(WidgetTester tester) async {
  final actions = <List<Object?>>[];
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: _ast(),
          state: const {
            r'$context': {'is_owner': true},
            r'$state': {'line': 'A dinner for'},
          },
          tokens: _tokens,
          editing: true,
          onAction: (id, payload) => actions.add([id, payload]),
        ),
      ),
    ),
  ));
  await tester.pump(const Duration(seconds: 1));
  return actions;
}

List<Object?> _saves(List<List<Object?>> actions) =>
    actions.where((a) => a[0] == '__owner_field_update__').map((a) => a[1]).toList();

Future<void> _openAndType(WidgetTester tester, String words) async {
  await tester.tap(find.text('A dinner for'));
  await tester.pump();
  await tester.pump();
  expect(find.byType(TextField), findsOneWidget, reason: 'the tap opened the inline editor');
  await tester.enterText(find.byType(TextField), words);
  await tester.pump();
}

void main() {
  testWidgets('leaving the field saves the words', (tester) async {
    final actions = await _pump(tester);
    await _openAndType(tester, 'is turning thirty');
    expect(_saves(actions), isEmpty, reason: 'typing alone writes nothing');

    // Focus goes elsewhere without Return or a tap outside – Escape, another
    // open field, a sheet.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    expect(_saves(actions), [
      {'key': 'line', 'value': 'is turning thirty'},
    ]);
  });

  testWidgets('Return saves once – leaving afterwards does not save again', (tester) async {
    final actions = await _pump(tester);
    await _openAndType(tester, 'is turning thirty');

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    expect(_saves(actions), [
      {'key': 'line', 'value': 'is turning thirty'},
    ]);
  });
}
