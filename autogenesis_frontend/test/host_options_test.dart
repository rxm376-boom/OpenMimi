// THE HOST GETS THE OPTION (owner, Oct 10 2026): the app's half.
//
//   * a part's own title is tapped and retyped in edit mode, written back as
//     the block's prop through the one block writer (set_style);
//   * the block's Settings and Words groups follow the design system – a
//     yes/no is a switch row, two or three answers the switch, more a value
//     row that opens its list – and write through set_style;
//   * a slot board for people going, and a full RSVP with no waiting list.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

typedef _Op = (String op, List<Object> path, Map<String, dynamic>? props);

Future<void> _pump(
  WidgetTester tester,
  Map<String, dynamic> node, {
  Map<String, dynamic> stateKeys = const {},
  Map<String, dynamic> context = const {},
  Map<String, dynamic>? rsvp,
  bool host = true,
  bool editing = false,
  List<_Op>? ops,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'state': <String, dynamic>{},
            'screens': {
              'home': {
                'type': 'Page',
                'children': [node],
              },
            },
          },
          state: {
            r'$state': stateKeys,
            r'$local': {'__screen__': 'home'},
            r'$context': {'caller_id': 'guest:casey', 'is_owner': host, 'is_host': host, ...context},
            if (rsvp != null) r'$rsvp': rsvp,
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          editing: editing,
          onAction: (_, _) {},
          onNodeOp: ops == null ? null : (op, path, _, [props]) => ops.add((op, path, props)),
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  group("a part's own title, retyped in place", () {
    testWidgets('tap the waitlist title in edit mode and the new words go to the block', (tester) async {
      final ops = <_Op>[];
      await _pump(tester, {'type': 'Waitlist', 'nid': 'n_wait', 'collection': 'waiting'}, editing: true, ops: ops);

      await tester.tap(find.text('Waitlist').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'The line for the salon');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final style = ops.where((o) => o.$1 == 'set_style').toList();
      expect(style, isNotEmpty, reason: 'the title wrote through the block writer');
      expect(style.last.$3?['title'], 'The line for the salon');
      expect(style.last.$3?['nid'], 'n_wait');
    });

    testWidgets('outside edit mode it is the plain title', (tester) async {
      final ops = <_Op>[];
      await _pump(tester, {'type': 'Waitlist', 'nid': 'n_wait', 'collection': 'waiting'}, ops: ops);
      await tester.tap(find.text('Waitlist').first, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(ops, isEmpty);
    });
  });

  group('a slot board for people going', () {
    final board = {
      'type': 'SlotBoard',
      'data_source': r'$state.slots',
      'book_action': 'take',
      'who_key': 'who',
      'going_only': true,
    };
    final slots = [
      {'id': 's1', 'label': '4:30 PM', 'available': true, 'who': ''},
    ];

    testWidgets('someone waiting sees the times without Book, and why', (tester) async {
      await _pump(tester, board, stateKeys: {'slots': slots}, host: false, rsvp: {
        'mine': {'status': 'waiting'},
      });
      expect(find.text('4:30 PM'), findsOneWidget);
      expect(find.text('Book'), findsNothing);
      expect(find.text('Booking is for people who are going – answer Going first.'), findsOneWidget);
    });

    testWidgets('someone going books', (tester) async {
      await _pump(tester, board, stateKeys: {'slots': slots}, host: false, rsvp: {
        'mine': {'status': 'going'},
      });
      expect(find.text('Book'), findsOneWidget);
    });
  });

  group("the block's settings, in the design system's controls", () {
    Future<void> openStyle(WidgetTester tester, String anchorText, String noun) async {
      await tester.tap(find.text(anchorText).first, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final style = find.byTooltip('Style $noun');
      expect(style, findsWidgets, reason: 'the docked toolbar offered Style');
      await tester.tap(style.first, warnIfMissed: false);
      await tester.pumpAndSettle();
    }

    testWidgets("a slot board: a value row for four answers, a switch row for a yes/no, the words as rows", (tester) async {
      final ops = <_Op>[];
      await _pump(
        tester,
        {
          'type': 'SlotBoard',
          'nid': 'n_slots',
          'data_source': r'$state.slots',
          'book_action': 'take',
          'who_key': 'who',
        },
        stateKeys: {
          'slots': [
            {'id': 's1', 'label': '4:30 PM', 'available': true, 'who': ''},
          ],
        },
        editing: true,
        ops: ops,
      );
      await openStyle(tester, '4:30 PM', 'sign-up list');

      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Words'), findsOneWidget);
      // Four answers: a value row showing the answer in force.
      await tester.ensureVisible(find.text('Each person can book'));
      expect(find.text('Any number'), findsOneWidget);
      // A yes/no: a switch row.
      expect(find.text('Only people going can book'), findsOneWidget);
      await tester.tap(find.text('Only people going can book'));
      await tester.pumpAndSettle();
      expect(ops.where((o) => o.$1 == 'set_style').last.$3?['going_only'], true);

      // The words a host never sees on the board while editing.
      await tester.ensureVisible(find.text('Book button'));
      expect(find.text('Cancel button'), findsOneWidget);
      await tester.tap(find.text('Book button'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Reserve');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(ops.where((o) => o.$1 == 'set_style').last.$3?['book_label'], 'Reserve');
    });
  });
}
