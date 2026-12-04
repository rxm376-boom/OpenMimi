// COMPONENT-CONTRACT-PLAN §4 (Sep 24 2026): the RSVP's presets and slots.
// The core – the answer buttons, the lists, every step – is the same card in
// every look; only the frame moves. Slots draw the host's own blocks inside it.
//
// The looks themselves are checked by eye:
//   RENDER=1 flutter test test/rsvp_presets_test.dart --update-goldens

import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

Map<String, dynamic> _page(Map<String, dynamic> rsvpNode) => {
      'initial_screen': 'home',
      'state': <String, dynamic>{},
      'screens': {
        'home': {
          'type': 'Page',
          'children': [rsvpNode],
        },
      },
    };

const _rsvp = {
  'open': true,
  'counts': {'going': 2, 'headcount': 3, 'maybe': 1, 'no': 0, 'not_responded': 0},
  'going': [
    {'key': 'a', 'name': 'Ana', 'plus_ones': 1},
    {'key': 'b', 'name': 'Sam', 'plus_ones': 0},
  ],
  'maybe': [
    {'key': 'c', 'name': 'Jo', 'plus_ones': 0},
  ],
};

const _slots = {
  'header': [
    {'type': 'Text', 'content': 'A HEADER LINE'},
  ],
  'aside': [
    {'type': 'Text', 'content': 'An aside line'},
  ],
  'footer': [
    {'type': 'Text', 'content': 'A footer line'},
  ],
};

Future<void> _pump(WidgetTester tester, Map<String, dynamic> node, {double width = 420}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 1100);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: _page(node),
          state: {
            r'$state': <String, dynamic>{},
            r'$local': {'__screen__': 'home'},
            r'$context': {'caller_id': 'tester', 'is_owner': false, 'is_host': false},
            r'$rsvp': _rsvp,
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          editing: false,
          onAction: (_, __) {},
        ),
      ),
    ),
  ));
  await tester.pump();
}

double _top(WidgetTester tester, Finder f) => tester.getTopLeft(f.first).dy;

void main() {
  group('every preset keeps the core', () {
    for (final preset in ['card', 'compact', 'poster', 'list']) {
      testWidgets('$preset still answers', (tester) async {
        await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'preset': preset});
        expect(find.text('Going'), findsOneWidget);
        expect(find.text('Maybe'), findsOneWidget);
        expect(find.text("Can't"), findsOneWidget);
      });
    }
  });

  testWidgets('the poster sets the question large', (tester) async {
    await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'preset': 'poster'});
    final poster = tester.widget<Text>(find.text('Can you make it?')).style!.fontSize!;
    await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'preset': 'card'});
    final card = tester.widget<Text>(find.text('Can you make it?')).style!.fontSize!;
    expect(poster, greaterThan(card));
  });

  testWidgets("the list preset leads with who's coming", (tester) async {
    await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'preset': 'list'});
    expect(_top(tester, find.textContaining('Ana')), lessThan(_top(tester, find.text('Going'))));

    // The card keeps them under the answer, and shows them once.
    await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'preset': 'card'});
    expect(_top(tester, find.textContaining('Ana')), greaterThan(_top(tester, find.text('Going'))));
  });

  testWidgets('an older "layout": "compact" is the compact preset', (tester) async {
    await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'layout': 'compact'});
    // A guest's compact card has no title – the banner is the title.
    expect(find.text('Can you make it?'), findsNothing);
    await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'preset': 'compact'});
    expect(find.text('Can you make it?'), findsNothing);
    // And an unknown preset is the card.
    await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'preset': 'banner'});
    expect(find.text('Can you make it?'), findsOneWidget);
  });

  group('slots', () {
    for (final preset in ['card', 'compact', 'poster', 'list']) {
      testWidgets('every slot draws in $preset, in its place', (tester) async {
        await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'preset': preset, 'slots': _slots});
        final header = _top(tester, find.text('A HEADER LINE'));
        final aside = _top(tester, find.text('An aside line'));
        final footer = _top(tester, find.text('A footer line'));
        final going = _top(tester, find.text('Going'));
        expect(header, lessThan(going));
        // Narrow: the aside sits under the answer.
        expect(aside, greaterThan(going));
        expect(footer, greaterThan(aside));
      });
    }

    testWidgets('on a wide screen the aside sits beside the answer', (tester) async {
      await _pump(tester, {'type': 'Rsvp', 'preset': 'card', 'slots': _slots}, width: 900);
      final aside = tester.getTopLeft(find.text('An aside line'));
      final going = tester.getTopLeft(find.text('Going'));
      expect(aside.dx, greaterThan(going.dx));
    });

    testWidgets('no slots, nothing extra', (tester) async {
      await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?'});
      expect(find.text('A HEADER LINE'), findsNothing);
    });
  });

  group('render and look', () {
    final skip = Platform.environment['RENDER'] != '1';
    setUpAll(() async {
      GoogleFonts.config.allowRuntimeFetching = false;
      if (!skip) await loadRealFonts();
    });

    for (final preset in ['card', 'compact', 'poster', 'list']) {
      testWidgets('draw $preset', (tester) async {
        await _pump(
          tester,
          {
            'type': 'Rsvp',
            'title': 'Can you make it?',
            'preset': preset,
            'slots': {
              'header': [
                {'type': 'Text', 'content': 'The Harvest Supper'},
              ],
              'footer': [
                {'type': 'Text', 'content': 'Bring a jumper – we eat outside.'},
              ],
            },
          },
          width: 390,
        );
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/rsvp_preset_$preset.png'));
      }, skip: skip);
    }
  });
}
