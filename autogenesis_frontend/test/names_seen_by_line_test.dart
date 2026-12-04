// WHO WILL SEE A NAME (Sep 16 2026). The server says, per people list and per
// action that writes a name into one, who will see the names
// ($context.names_seen_by, Autogenesis.GuestNames.audiences/2). The page says
// it under the list and under the button a guest adds themselves with – and
// stays quiet where it would tell nobody anything.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

Future<void> _pump(
  WidgetTester tester,
  List<Map<String, dynamic>> children,
  Map<String, dynamic> namesSeenBy, {
  Map<String, dynamic> extraState = const {},
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 2000);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {'type': 'Page', 'children': children},
            },
            state: {
              r'$context': {'names_seen_by': namesSeenBy},
              ...extraState,
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, __) {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Map<String, dynamic> _seen({
  String guestList = 'everyone',
  Map<String, String> lists = const {},
  Map<String, String> actions = const {},
}) =>
    {'guest_list': guestList, 'lists': lists, 'actions': actions};

const _addMe = {'type': 'Button', 'label': 'Add me', 'action_id': 'join'};

void main() {
  testWidgets('the button that adds your name says who will see it', (tester) async {
    await _pump(tester, [_addMe], _seen(actions: {'join': 'hosts'}));
    expect(find.text('Add me'), findsOneWidget);
    expect(find.text('Only the hosts will see your name.'), findsOneWidget);
  });

  testWidgets('negative control: an open list on an open event says nothing', (tester) async {
    await _pump(tester, [_addMe], _seen(actions: {'join': 'everyone'}));
    expect(find.textContaining('will see your name'), findsNothing);
  });

  testWidgets('everyone on a closed event is worth saying', (tester) async {
    await _pump(tester, [_addMe], _seen(guestList: 'hosts', actions: {'join': 'everyone'}));
    expect(find.text('Everyone at the event will see your name.'), findsOneWidget);
  });

  testWidgets('a people list says it once, and the buttons in its rows do not', (tester) async {
    await _pump(
      tester,
      [
        {
          'type': 'List',
          'data_source': r'$state.dishes',
          'template': {
            'type': 'Card',
            'children': [
              {'type': 'Text', 'content': r'$item.dish'},
              {'type': 'Button', 'label': "I'll bring it", 'action_id': 'join'},
            ],
          },
        },
      ],
      _seen(guestList: 'answered', lists: {'dishes': 'answered'}, actions: {'join': 'answered'}),
      extraState: {
        r'$state': {
          'dishes': [
            {'id': 'd1', 'dish': 'Lasagne'},
            {'id': 'd2', 'dish': 'Salad'},
          ],
        },
      },
    );
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining('Lasagne', findRichText: true), findsOneWidget);
    expect(find.textContaining("I'll bring it", findRichText: true), findsNWidgets(2));
    expect(find.text("The hosts and guests who've answered see the names here."), findsOneWidget);
    expect(find.textContaining('will see your name'), findsNothing);
  });
}
