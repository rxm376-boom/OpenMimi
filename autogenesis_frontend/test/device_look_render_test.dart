// RENDER-AND-LOOK for RENDER-PLAN: the components fixed for small phones and
// large fonts, drawn where they used to overflow, in real fonts, to look at.
// Skipped in an ordinary run — draw with:
//   RENDER=1 flutter test test/device_look_render_test.dart --update-goldens

import 'support/backend_source.dart';
import 'dart:convert';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

final _skip = Platform.environment['RENDER'] != '1';

Future<void> _page(WidgetTester tester, String slug, String screen, Size size, double scale, bool owner,
    {Map<String, dynamic>? inline, Map<String, dynamic> context = const {}, Map<String, dynamic> extraState = const {}}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final ast = inline ??
      (jsonDecode(File('$backendSourceRoot/priv/templates/$slug.json').readAsStringSync())['ast'] as Map)
          .cast<String, dynamic>();
  // RENDER-PLAN part 4: the look the server gives the template, not defaults.
  final themes = (jsonDecode(File('test/support/template_themes.json').readAsStringSync()) as Map)['templates'] as Map;
  if (ast['theme'] == null && themes[slug] is Map) ast['theme'] = Map<String, dynamic>.from(themes[slug] as Map);
  final state = {...(ast['state'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{}, ...extraState};
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(fontFamily: 'Roboto'),
    home: Builder(
      builder: (ctx) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: SingleChildScrollView(
            child: AstRenderer(
              ast: ast,
              state: {
                ...state,
                r'$state': {...state},
                r'$local': {'__screen__': screen},
                r'$context': {
                  'caller_id': 'tester-1',
                  'caller_name': 'Tester',
                  'is_owner': owner,
                  'is_host': owner,
                  'role': owner ? 'owner' : 'member',
                  ...context,
                },
                ...extraState.containsKey(r'$rsvp') ? {r'$rsvp': extraState[r'$rsvp']} : const <String, dynamic>{},
              },
              tokens: DesignTokens.fromThemeBlock((ast['theme'] as Map?)?.cast<String, dynamic>(), Brightness.light),
              editing: false,
              onAction: (_, __) {},
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  while (tester.takeException() != null) {}
}

void main() {
  setUpAll(() async {
    // Real fonts are registered under google_fonts' own names; never fetch.
    GoogleFonts.config.allowRuntimeFetching = false;
    if (!_skip) await loadRealFonts();
  });

  for (final (slug, screen, size, scale, owner) in [
    ('run-club', 'home', const Size(360, 1600), 1.5, true), // weather loading line
    ('game-night', 'classics', const Size(360, 1100), 2.0, true), // game header
    ('camping-weekend', 'camp', const Size(360, 1600), 1.5, true), // pills
    ('shift-board', 'home', const Size(320, 1600), 1.0, true), // list rows
    // RENDER-PLAN part 2, at iOS's largest text (390 × 3.1x):
    ('band-practice', 'home', const Size(390, 5200), 3.1, true), // round line + host buttons
    ('match-day', 'manage', const Size(390, 5200), 3.1, true), // stage row badge + advance
    ('carpool-crew', 'crew', const Size(390, 5200), 3.1, true), // field + button row stacks
  ]) {
    final tag = scale > 3 ? '_a11y' : '';
    // (Template pages; the narrow-column heading is drawn below.)
    testWidgets('$slug $screen$tag', skip: _skip, (tester) async {
      await _page(tester, slug, screen, size, scale, owner);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/device_${slug}_$screen$tag.png'));
    });
  }

  // EVENT-PAGE-PLAN §3: the shells' new opening – the phase eyebrow, the
  // host's name and the ONE answer, compact, inside the banner – as a guest
  // and as the host, on a small device and at iOS's largest text.
  const eventContext = {
    'owner_name': 'Priya',
    'event': {
      'phase': 'before',
      'lifecycle': 'dated',
      'when': 'Saturday, Nov 28 · 4 PM',
      'venue': "Priya's place",
      'date': '2026-11-28',
    },
  };
  const rsvp = {
    'open': true,
    'counts': {'going': 12, 'headcount': 14, 'maybe': 3, 'no': 1, 'not_responded': 4},
    'going': [
      {'key': 'a', 'name': 'Ana', 'plus_ones': 1},
      {'key': 'b', 'name': 'Sam', 'plus_ones': 0},
    ],
    'maybe': [
      {'key': 'c', 'name': 'Jo', 'plus_ones': 0},
    ],
  };
  for (final (tag, size, scale, owner) in [
    ('guest', const Size(375, 900), 1.0, false),
    ('host', const Size(375, 900), 1.0, true),
    ('guest_a11y', const Size(390, 3600), 3.1, false),
  ]) {
    testWidgets('shell-gathering opening $tag', skip: _skip, (tester) async {
      await _page(tester, 'shell-gathering', 'home', size, scale, owner,
          context: eventContext,
          extraState: {'event_name': 'Friendsgiving', r'$rsvp': rsvp});
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/device_shell_gathering_$tag.png'));
    });
  }

  // RENDER-PLAN part 4: a long word in a two-column grid at iOS's largest
  // text — measured at its column's real width, not the screen's.
  testWidgets('long word heading in a narrow column', skip: _skip, (tester) async {
    await _page(tester, 'long-word-grid', 'ui', const Size(390, 900), 3.1, false, inline: {
      'theme': {'accent': '#DC2626', 'style': 'soft', 'surface': 'paper'},
      'state': {},
      'screens': {
        'ui': {
          'type': 'Page',
          'children': [
            {
              'type': 'Grid',
              'columns': 2,
              'children': [
                {'type': 'Card', 'children': [{'type': 'Heading', 'level': 1, 'content': 'Friendsgiving'}]},
                {'type': 'Card', 'children': [{'type': 'Heading', 'level': 1, 'content': 'Housewarming'}]},
              ],
            },
          ],
        },
      },
      'initial_screen': 'ui',
    });
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/device_long_word_grid_a11y.png'));
  });
}
