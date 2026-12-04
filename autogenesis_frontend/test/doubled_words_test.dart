// THE TEMPLATE SWEEP (walk, Journeys 11–14): every template line was shown to
// its owner twice – the guest copy ("Where · The Foundry") and the owner's
// editor of the same words under it. The copy is now gated
// "!$context.is_owner", down to one row of a KeyValue; and an empty line's
// placeholder ("Add the address…") is the editor's, never a guest's.
//
// Run: `flutter test test/doubled_words_test.dart`

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _where = {
  'type': 'Section',
  'title': 'Where it is',
  'children': [
    {
      'type': 'KeyValue',
      'items': [
        {'label': 'Where', 'value': r'$state.place_line', 'visible_when': r'!$context.is_owner'},
        {'label': 'On the door', 'value': r'$state.door_line'},
      ],
    },
    {
      'type': 'EditInline',
      'bind': r'$state.place_line',
      'value': r'$state.place_line',
      'action_id': 'edit_place_line',
      'placeholder': 'The venue, not the street…',
      'visible_when': r'$context.is_owner',
    },
    {
      'type': 'EditInline',
      'bind': r'$state.wear_note',
      'value': r'$state.wear_note',
      'action_id': 'edit_wear_note',
      'placeholder': 'What to wear…',
    },
  ],
};

Future<void> _render(WidgetTester tester, {required bool owner, String place = 'The Foundry'}) async {
  final state = {'place_line': place, 'door_line': 'Ask for the list', 'wear_note': ''};
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'initial_screen': 'home',
              'state': state,
              'actions': {
                'edit_place_line': {'type': 'update_state', 'target': 'place_line', 'value_source': r'$action_payload.value', 'host_only': true},
                'edit_wear_note': {'type': 'update_state', 'target': 'wear_note', 'value_source': r'$action_payload.value', 'host_only': true},
              },
              'screens': {
                'home': {'type': 'Page', 'children': [_where]},
              },
            },
            state: {
              r'$state': state,
              r'$local': {'__screen__': 'home'},
              r'$context': {'caller_id': owner ? '1' : 'g', 'is_owner': owner, 'is_host': owner},
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, _) {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('the owner reads the line once – in the editor', (tester) async {
    await _render(tester, owner: true);
    expect(find.text('The Foundry'), findsOneWidget);
    expect(find.text('Where'), findsNothing);
    expect(find.text('Ask for the list'), findsOneWidget);
  });

  testWidgets('a guest reads it once – in the row, labelled', (tester) async {
    await _render(tester, owner: false);
    expect(find.text('The Foundry'), findsOneWidget);
    expect(find.text('Where'), findsOneWidget);
  });

  testWidgets("an empty line's placeholder is never a guest's", (tester) async {
    await _render(tester, owner: false);
    expect(find.text('What to wear…'), findsNothing);

    await _render(tester, owner: true);
    expect(find.text('What to wear…'), findsOneWidget);
  });
}
