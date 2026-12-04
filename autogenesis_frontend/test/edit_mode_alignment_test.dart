// EDIT MODE DRAWS THE PAGE GUESTS SEE (walk, Journeys 11 and 13): on a
// device, edit mode set the opening's date line and countdown at the left
// edge while guests saw them centred – the host edited a layout nobody gets.
//
// Run: `flutter test test/edit_mode_alignment_test.dart`

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/renderer_clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

// The potluck exemplar's opening, as it ships.
const _opening = {
  'type': 'Band',
  'background': 'accent',
  'pad_y': 'loose',
  'children': [
    {
      'type': 'Flex',
      'direction': 'column',
      'gap': 'snug',
      'align': 'center',
      'children': [
        {'type': 'Overline', 'content': 'Potluck', 'tone': 'neutral', 'align': 'center'},
        {'type': 'EditInline', 'value': r'$state.event_name', 'action_id': 'edit_event_name', 'variant': 'display', 'align': 'center'},
        {'type': 'Text', 'content': 'Saturday, Nov 21 · 4 PM', 'size': 'lg', 'tone': 'neutral', 'align': 'center'},
        {'type': 'Countdown', 'to': '2026-11-21', 'label': 'until we eat', 'tone': 'neutral', 'align': 'center'},
      ],
    },
  ],
};

Future<void> _render(WidgetTester tester, {required bool editing}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: RendererClock(at: DateTime(2026, 11, 12), child: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'initial_screen': 'home',
              'state': {'event_name': 'Friendsgiving'},
              'actions': {
                'edit_event_name': {'type': 'update_state', 'target': 'event_name', 'value_source': r'$action_payload.value', 'host_only': true},
              },
              'screens': {
                'home': {
                  'type': 'Page',
                  'children': [_opening],
                },
              },
            },
            state: {
              r'$state': {'event_name': 'Friendsgiving'},
              r'$local': {'__screen__': 'home'},
              r'$context': {'caller_id': '1', 'is_owner': true, 'is_host': true},
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            editing: editing,
            onAction: (_, _) {},
            onNodeOp: editing ? (_, _, _, [_]) {} : null,
          ),
        )),
      ),
    ),
  );
  await tester.pump();
}

double _centreX(WidgetTester tester, Finder f) => tester.getCenter(f.first).dx;

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets('the date line and the countdown sit where guests see them', (tester) async {
    await _render(tester, editing: false);
    final guestDate = _centreX(tester, find.text('Saturday, Nov 21 · 4 PM'));
    final guestCount = _centreX(tester, find.textContaining('until we eat'));

    await _render(tester, editing: true);
    final editDate = _centreX(tester, find.text('Saturday, Nov 21 · 4 PM'));
    final editCount = _centreX(tester, find.textContaining('until we eat'));

    expect((editDate - guestDate).abs(), lessThan(24), reason: 'the date line moved');
    expect((editCount - guestCount).abs(), lessThan(24), reason: 'the countdown moved');
    expect(tester.takeException(), isNull);
  });
}
