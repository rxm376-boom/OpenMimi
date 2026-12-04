// COMPONENT-CONTRACT-PLAN §4 (Sep 24 2026): the host's door onto the RSVP's
// look and slots in edit mode – the Look section's presets, and an add area
// in each slot that asks the palette for a block there.

import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

typedef _Op = (String op, List<Object> path, Map<String, dynamic>? props);

Map<String, dynamic> _page(Map<String, dynamic> node) => {
      'initial_screen': 'home',
      'state': <String, dynamic>{},
      'screens': {
        'home': {
          'type': 'Page',
          'children': [node],
        },
      },
    };

const _rsvp = {
  'open': true,
  'counts': {'going': 1, 'headcount': 1, 'maybe': 0, 'no': 0, 'not_responded': 0},
  'going': [
    {'key': 'a', 'name': 'Ana', 'plus_ones': 0},
  ],
};

Future<List<_Op>> _render(WidgetTester tester, Map<String, dynamic> node, {bool editing = true}) async {
  final ops = <_Op>[];
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1200);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: _page(node),
          state: {
            r'$state': <String, dynamic>{},
            r'$local': {'__screen__': 'home'},
            r'$context': {'caller_id': '1', 'is_owner': true, 'is_host': true},
            r'$rsvp': _rsvp,
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          editing: editing,
          onAction: (_, _) {},
          onNodeOp: (op, path, _, [props]) => ops.add((op, path, props)),
        ),
      ),
    ),
  ));
  await tester.pump();
  return ops;
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    if (Platform.environment['RENDER'] == '1') await loadRealFonts();
  });

  testWidgets('the Look section offers the presets and writes the one tapped', (tester) async {
    final ops = await _render(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'layout': 'compact'});
    // Touch edit mode: select the block, then its Style op.
    // (Its title – "Going" would answer rather than select.)
    await tester.tap(find.text('Can you make it?').first, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final style = find.byTooltip('Style RSVP');
    expect(style, findsWidgets, reason: 'the docked toolbar offered Style');
    await tester.tap(style.first, warnIfMissed: false);
    await tester.pumpAndSettle();

    for (final words in ['Card', 'Compact', 'Poster', 'Names first']) {
      expect(find.text(words), findsOneWidget, reason: words);
    }
    // The old two chips are gone.
    expect(find.text('Just the buttons'), findsNothing);
    // An older "layout": "compact" shows as the compact preset, selected.
    expect(tester.widget<Text>(find.text('Compact')).style!.fontWeight, FontWeight.w600);
    expect(tester.widget<Text>(find.text('Card')).style!.fontWeight, FontWeight.w400);

    // RENDER=1 flutter test test/rsvp_look_edit_test.dart --update-goldens
    if (Platform.environment['RENDER'] == '1') {
      await tester.ensureVisible(find.text('Poster'));
      await tester.pumpAndSettle();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/rsvp_look_sheet.png'));
    }

    await tester.ensureVisible(find.text('Poster'));
    await tester.tap(find.text('Poster'));
    await tester.pumpAndSettle();
    expect(ops.any((o) => o.$1 == 'set_style' && o.$3?['preset'] == 'poster'), isTrue);
  });

  testWidgets("each slot has its own add area, addressed inside the part", (tester) async {
    final ops = await _render(tester, {'type': 'Rsvp', 'title': 'Can you make it?'});
    for (final words in ['Add above the question', 'Add beside the answer', 'Add under the card']) {
      expect(find.text(words), findsOneWidget, reason: words);
    }
    await tester.ensureVisible(find.text('Add above the question'));
    await tester.tap(find.text('Add above the question'), warnIfMissed: false);
    await tester.pump();
    final add = ops.where((o) => o.$1 == 'add_into').toList();
    expect(add, isNotEmpty);
    expect(add.last.$2.sublist(add.last.$2.length - 3), ['slots', 'header', 0]);
    expect(add.last.$3?['slot'], 'header');
  });

  testWidgets('a block already in a slot is addressable where it lives', (tester) async {
    final ops = await _render(tester, {
      'type': 'Rsvp',
      'title': 'Can you make it?',
      'slots': {
        'footer': [
          {'type': 'Text', 'content': 'Bring a jumper'},
        ],
      },
    });
    // The footer's add area comes after the block already there.
    await tester.ensureVisible(find.text('Add under the card'));
    await tester.tap(find.text('Add under the card'), warnIfMissed: false);
    await tester.pump();
    final add = ops.where((o) => o.$1 == 'add_into').toList();
    expect(add.last.$2.sublist(add.last.$2.length - 3), ['slots', 'footer', 1]);
  });

  testWidgets('outside edit mode there is nothing to add', (tester) async {
    await _render(tester, {'type': 'Rsvp', 'title': 'Can you make it?'}, editing: false);
    expect(find.text('Add above the question'), findsNothing);
  });
}
