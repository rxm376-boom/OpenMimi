// THE NEEDS PRIVACY SENTENCE AND THE "REMEMBER" SWITCH ARE TWO THINGS.
//
// The Going step tells a guest who sees their dietary and access needs, and
// offers to remember them. Laid out side by side in one muted style, a
// device-width card wrapped the two into one line, and the walk of Sep 22
// read "It never appears on the Remember guest list." The label now sits on
// a line of its own, beside its switch, below the sentence – and says what it
// keeps. A link guest has no next events on file, so they get no switch.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

import 'support/real_fonts.dart';

const _sentence = 'Only the hosts see this. It never appears on the guest list.';

Map<String, dynamic> _state({String callerId = '42'}) => {
      r'$rsvp': {
        'open': true,
        'counts': {'going': 0, 'maybe': 0, 'no': 0, 'headcount': 0},
        'going': const [],
        'maybe': const [],
        'no': const [],
        'mine': null,
        'needs': {
          'vocabulary': [
            {'group': 'dietary', 'key': 'vegetarian', 'label': 'Vegetarian'},
            {'group': 'dietary', 'key': 'vegan', 'label': 'Vegan'},
            {'group': 'access', 'key': 'step_free', 'label': 'Step-free access'},
          ],
        },
      },
      r'$context': {'owner_name': 'Sam', 'caller_id': callerId},
    };

const _label = 'Use these for my next events';

Future<void> _openGoing(WidgetTester tester, Map<String, dynamic> state, {double scale = 1.0}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(375, 2400);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto'),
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
                    {'type': 'Rsvp', 'title': 'Can you make it?'},
                  ],
                },
              },
              state: state,
              tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
              onAction: (_, __) {},
            ),
          ),
        ),
      ));
  await tester.pump();
  await tester.tap(find.text('Going').first);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void main() {
  setUpAll(loadRealFonts);

  for (final scale in [1.0, 2.0]) {
    testWidgets('an account: the sentence ends before the switch label starts (text ×$scale)', (tester) async {
      await _openGoing(tester, _state(), scale: scale);
      final sentence = tester.getRect(find.text(_sentence));
      final label = tester.getRect(find.text(_label));
      expect(label.top, greaterThanOrEqualTo(sentence.bottom),
          reason: 'the switch label is read as part of the sentence');
      expect(find.byType(Switch), findsOneWidget);
    });
  }

  testWidgets('a link guest has no next events on file, so no switch', (tester) async {
    await _openGoing(tester, _state(callerId: 'tok-abc'));
    expect(find.text(_sentence), findsOneWidget);
    expect(find.text(_label), findsNothing);
    expect(find.byType(Switch), findsNothing);
  });
}
