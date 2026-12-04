// A BUTTON'S SUBMIT TAKES FOCUS OUT OF THE FIELD, SO THE CLEAR LANDS.
//
// A bound text field adopts a new value from state only while nobody is in
// it – a shared field's server echo must never yank the caret mid-word. But
// tapping a page button never took focus away, so the clear an action makes
// after a submit (`clear_bind`) arrived while the field was still focused and
// was ignored. The walk of Sep 22 claimed "salsa verde" on a taco night's
// bring list: the claim landed and the words stayed in the box, one more tap
// from a second claim. A page button now drops focus as it fires, as a submit
// does on a device (the keyboard goes away).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

class _Page extends StatefulWidget {
  const _Page();
  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  final local = <String, dynamic>{'what': ''};
  final fired = <String>[];

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          body: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  {'type': 'TextInput', 'bind': r'$local.what', 'placeholder': 'So nobody doubles up'},
                  {'type': 'Button', 'label': "I'm bringing it", 'action_id': 'bring_it'},
                ],
              },
            },
            state: {r'$local': Map<String, dynamic>.from(local)},
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (id, payload) {
              if (id == '__input_update__' && payload is Map) {
                final bind = '${payload['bind']}'.replaceFirst(RegExp(r'^\$?local\.'), '');
                setState(() => local[bind] = payload['value']);
                return;
              }
              fired.add(id);
              // The reply: the sequence's clear_bind emptied the draft.
              if (id == 'bring_it') setState(() => local['what'] = '');
            },
          ),
        ),
      );
}

void main() {
  testWidgets('the draft clears after the button fires, though the field had focus', (tester) async {
    await tester.pumpWidget(const _Page());

    await tester.enterText(find.byType(TextField), 'salsa verde');
    await tester.pump();
    expect(tester.state<_PageState>(find.byType(_Page)).local['what'], 'salsa verde');
    expect(tester.testTextInput.hasAnyClients, isTrue, reason: 'the field should still have focus');

    await tester.tap(find.text("I'm bringing it"));
    await tester.pumpAndSettle();

    expect(tester.state<_PageState>(find.byType(_Page)).fired, ['bring_it']);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty,
        reason: 'the claimed words stayed in the box');
  });
}
