// WALK-LOG journey 7: on a device, in a phase tab, "↖ Section" outlined the
// section and its toolbar never came up, so the per-tab move arrows could not
// be reached. On the declared tree the same steps worked.

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

Future<void> _pump(WidgetTester tester, String tab) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 1600);
  addTearDown(tester.view.reset);

  Map<String, dynamic> section(String nid, String title, List<Map<String, dynamic>> kids) => {
        'type': 'Section',
        'nid': nid,
        'title': title,
        'children': kids,
      };

  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {
                'type': 'Page',
                'children': [
                  section('room', 'The room', [
                    {'type': 'Text', 'nid': 't1', 'content': 'Everyone who came'},
                  ]),
                  section('snaps', 'Movie Snaps', [
                    {'type': 'Image', 'nid': 'i1', 'src': 'https://x.test/a.png', 'aspect': 'wide'},
                  ]),
                ],
              },
            },
          },
          state: {
            r'$state': <String, dynamic>{},
            r'$local': {'__screen__': 'home'},
            r'$context': {
              'caller_id': 'tester',
              'is_owner': true,
              'is_host': true,
              'event': {'phase': 'before', 'lifecycle': 'dated'},
            },
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          editing: true,
          phaseTab: tab,
          onAction: (_, _) {},
          onNodeOp: (_, _, _, [_]) {},
        ),
      ),
    ),
  ));
  await tester.pump();
}

Future<void> _selectSectionThroughItsPicture(WidgetTester tester) async {
  await tester.tap(find.byType(CachedNetworkImage).first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(find.byTooltip('Style picture'), findsWidgets, reason: 'the picture is selected first');
  await tester.tap(find.text('Section').first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  for (final tab in ['', 'after']) {
    testWidgets('"↖ Section" brings up the section\'s toolbar (tab: "${tab.isEmpty ? 'Your order' : tab}")', (tester) async {
      await _pump(tester, tab);
      await _selectSectionThroughItsPicture(tester);
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Style section'), findsWidgets);
      expect(find.byTooltip('Move up'), findsWidgets);
    });
  }

  // WALK-LOG journey 7: the style sheet's TONE row was the token names
  // (accent, success, warning, danger…), with no colour on any of them.
  testWidgets('the TONE chips are colours in the host\'s words', (tester) async {
    await _pump(tester, '');
    await _selectSectionThroughItsPicture(tester);
    await tester.tap(find.byTooltip('Style section').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('TONE'));
    for (final words in ['Event colour', 'Green', 'Amber', 'Red', 'Blue', 'Grey', 'Soft']) {
      // findsWidgets: BACKGROUND offers "Event colour" too.
      expect(find.text(words), findsWidgets, reason: words);
    }
    // …and the rest of the sheet is in words too (a section's SPACING was
    // tight / snug / normal / relaxed / loose).
    for (final token in ['accent', 'success', 'warning', 'danger', 'info', 'neutral', 'muted', 'snug', 'relaxed', 'loose']) {
      expect(find.text(token), findsNothing, reason: token);
    }
    expect(find.text('Roomy'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('every style value reads as a word a host would use', () {
    expect(styleChipWords('background', 'accent-soft'), 'Soft event colour');
    expect(styleChipWords('variant', 'ghost'), 'No border');
    expect(styleChipWords('variant', 'danger'), 'Red');
    expect(styleChipWords('justify', 'between'), 'Spread to the edges');
    expect(styleChipWords('size', 'xl'), 'Extra large');
    expect(styleChipWords('direction', 'row'), 'Side by side');
    // Unlisted: itself, capitalised – never blank.
    expect(styleChipWords('aspect', 'portrait'), 'Portrait');
    expect(styleChipWords('columns', '3'), '3');
  });
}
