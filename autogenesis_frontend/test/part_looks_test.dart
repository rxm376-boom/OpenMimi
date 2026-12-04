// COMPONENT-CONTRACT-PLAN §5, the later waves (Sep 24 2026): every platform
// part's presets, and the slots of the date vote and the next meeting card –
// and of the place vote, which took the date vote's (owner, Sep 25 2026).
//
// What is held here:
//   * the app's table of looks is the server's, name for name (the server
//     teaches the model, repairs the tree and checks the host's style door
//     from its own copy – two tables that drift give a host a look the
//     server drops, or a look the model writes that draws as the default);
//   * every look of every part still draws its core – the same facts, the
//     same buttons – so choosing a look never changes what the part does;
//   * the looks are really different (each is checked for the thing that
//     makes it itself), and every look of a part with slots draws them;
//   * the edit sheet's Look section offers each part's own looks and writes
//     the one tapped.

import 'support/backend_source.dart';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/part_looks.dart';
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

final _state = <String, dynamic>{
  'date_votes': [
    {'date': '2031-06-06', 'name': 'Ana', 'mine': true},
    {'date': '2031-06-06', 'name': 'Sam'},
    {'date': '2031-06-07', 'name': 'Jo'},
  ],
  'place_votes': [
    {'id': 'a', 'kind': 'option', 'place': 'Blue Bottle', 'address': '1 Main St', 'name': 'Ana'},
    {'id': 'b', 'kind': 'option', 'place': 'Harbour Inn', 'address': '', 'name': 'Sam'},
    {'kind': 'vote', 'option': 'a', 'name': 'Ana', 'mine': true},
    {'kind': 'vote', 'option': 'a', 'name': 'Sam'},
    {'kind': 'vote', 'option': 'b', 'name': 'Jo'},
  ],
  'guestbook': [
    {'id': 'g1', 'name': 'Ana', 'text': 'What a night', 'created_at': '2026-09-01T10:00:00Z'},
    {'id': 'g2', 'name': 'Sam', 'text': 'Thank you both', 'created_at': '2026-09-01T09:00:00Z'},
  ],
  'questions': [
    {'id': 'q1', 'question': 'Is there parking?', 'answer': 'Yes, round the back', 'answered': true},
  ],
  'stickers': [
    {'id': 's1', 'text': '🎉'},
    {'id': 's2', 'text': '🌟'},
  ],
  'weather': {'temp': '21', 'condition': 'Sunny spells', 'location': 'Brighton'},
  'air': {'aqi': '42', 'category': 'Good', 'city': 'Brighton'},
  'games': [
    {'home': 'Reds', 'away': 'Blues', 'home_score': '2', 'away_score': '1', 'status': 'FT'},
    {'home': 'Greens', 'away': 'Whites', 'home_score': '0', 'away_score': '0', 'status': 'Live'},
  ],
  'nowhere': <dynamic>[],
};

Future<List<(String, dynamic)>> _pump(
  WidgetTester tester,
  Map<String, dynamic> node, {
  double width = 420,
  bool host = true,
  bool editing = false,
  List<_Op>? ops,
}) async {
  final actions = <(String, dynamic)>[];
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 1400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: _page(node),
          state: {
            r'$state': _state,
            r'$local': {'__screen__': 'home'},
            r'$context': {
              'caller_id': 'tester',
              'is_owner': host,
              'is_host': host,
              'event': {
                'date': '2031-06-06',
                'lifecycle': 'recurring',
                'venue': 'The Anchor',
                'start_time': '19:00',
                'cadence': 'Every Friday',
              },
            },
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          editing: editing,
          onAction: (id, payload) => actions.add((id, payload)),
          onNodeOp: ops == null ? null : (op, path, _, [props]) => ops.add((op, path, props)),
        ),
      ),
    ),
  ));
  await tester.pump();
  return actions;
}

// ── the server's table, read from its source ────────────────────────────────

Map<String, ({String fallback, List<String> looks, List<String> slots})> _serverTable() {
  final src = File('$backendSourceRoot/lib/autogenesis/component_reference.ex').readAsStringSync();
  final start = src.indexOf('  @part_contracts %{');
  final end = src.indexOf('\n  }\n', start);
  expect(start, greaterThan(0), reason: 'the server table moved – this test reads it by name');
  final block = src.substring(start, end);
  final out = <String, ({String fallback, List<String> looks, List<String> slots})>{};
  final entry = RegExp(r'"(\w+)" => %\{\s*default: "(\w+)",\s*presets: \[(.*?)\],\s*slots: \[(.*?)\]\s*\}', dotAll: true);
  for (final m in entry.allMatches(block)) {
    final names = RegExp(r'\{"(\w+)", "').allMatches(m.group(3)!).map((x) => x.group(1)!).toList();
    final slots = RegExp(r'\{"(\w+)", "').allMatches(m.group(4)!).map((x) => x.group(1)!).toList();
    out[m.group(1)!] = (fallback: m.group(2)!, looks: names, slots: slots);
  }
  return out;
}

void main() {
  // Real glyph widths: every look is also checked for overflow, and a test
  // with no fonts draws each glyph twice as wide as a device does.
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  test("the app's looks are the server's, name for name", () {
    final server = _serverTable();
    // The negative control: a parser that silently matched nothing would pass
    // an empty table against an empty table.
    expect(server.length, greaterThanOrEqualTo(13));
    expect(server['Rsvp']!.looks, ['card', 'compact', 'poster', 'list']);

    expect(kPartContracts.keys.toSet(), server.keys.toSet());
    for (final type in server.keys) {
      final app = kPartContracts[type]!;
      expect(app.ids, server[type]!.looks, reason: type);
      expect(app.fallback, server[type]!.fallback, reason: type);
      expect(app.slots, server[type]!.slots, reason: type);
      for (final l in app.looks) {
        expect(l.label.trim(), isNotEmpty, reason: '$type ${l.id}');
      }
    }
  });

  test('partPreset reads the preset, the older layout, then the default', () {
    expect(partPreset({'type': 'NextUp', 'preset': 'ticket'}), 'ticket');
    expect(partPreset({'type': 'NextUp', 'preset': 'calendar'}), 'card');
    expect(partPreset({'type': 'NextUp'}), 'card');
    expect(partPreset({'type': 'ProfileHeader', 'layout': 'polaroid'}), 'polaroid');
    expect(partPreset({'type': 'ProfileHeader', 'layout': 'polaroid', 'preset': 'split'}), 'split');
    expect(partPreset({'type': 'Rsvp', 'layout': 'compact'}), 'compact');
    expect(partPreset({'type': 'Text', 'preset': 'card'}), '');
  });

  group('the date vote', () {
    const node = {
      'type': 'DatePoll',
      'collection': 'date_votes',
      'options': ['2031-06-06', '2031-06-07'],
      'title': 'Which Friday?',
    };
    for (final look in kPartContracts['DatePoll']!.ids) {
      testWidgets('$look keeps the vote: the days, the counts, the lock-in, the tap', (tester) async {
        final actions = await _pump(tester, {...node, 'preset': look});
        expect(find.text('Which Friday?'), findsOneWidget);
        expect(find.text('Lock in'), findsNWidgets(2));
        expect(find.text('2'), findsWidgets);
        // A day still votes.
        final day = look == 'calendar' ? find.text('7') : find.textContaining('Jun 7');
        await tester.tap(day.first);
        await tester.pump();
        expect(actions.any((a) => a.$1 == '__date_poll_vote__'), isTrue, reason: look);
      });
    }

    testWidgets('each look is itself', (tester) async {
      await _pump(tester, {...node, 'preset': 'calendar'});
      expect(find.text('JUN'), findsNWidgets(2), reason: 'a calendar tile per day');
      await _pump(tester, {...node, 'preset': 'poster'});
      expect(find.textContaining('leads with 2'), findsOneWidget);
      await _pump(tester, {...node, 'preset': 'list'});
      expect(find.text('JUN'), findsNothing);
      expect(find.textContaining('leads with'), findsNothing);
    });

    for (final look in kPartContracts['DatePoll']!.ids) {
      testWidgets('$look draws every slot, in its place', (tester) async {
        await _pump(tester, {
          ...node,
          'preset': look,
          'slots': {
            'header': [
              {'type': 'Text', 'content': 'A HEADER LINE'},
            ],
            'aside': [
              {'type': 'Text', 'content': 'An aside line'},
            ],
            'footer': [
              {'type': 'Text', 'content': 'A footer line'},
            ],
          },
        });
        final top = tester.getTopLeft(find.text('Which Friday?')).dy;
        expect(tester.getTopLeft(find.text('A HEADER LINE')).dy, lessThan(top));
        expect(tester.getTopLeft(find.text('An aside line')).dy, greaterThan(top));
        expect(tester.getTopLeft(find.text('A footer line')).dy, greaterThan(tester.getTopLeft(find.text('An aside line')).dy));
      });
    }
  });

  group('the place vote', () {
    const node = {'type': 'PlaceVote', 'collection': 'place_votes', 'title': 'Where to?'};
    for (final look in kPartContracts['PlaceVote']!.ids) {
      testWidgets('$look keeps the vote: the places, the counts, the lock-in, the tap', (tester) async {
        final actions = await _pump(tester, {...node, 'preset': look});
        expect(tester.takeException(), isNull, reason: look);
        expect(find.text('Where to?'), findsOneWidget);
        expect(find.text('Blue Bottle'), findsOneWidget);
        expect(find.text('Lock in'), findsNWidgets(2));
        expect(find.text('2'), findsWidgets);
        // A place still votes.
        await tester.tap(find.text('Harbour Inn'));
        await tester.pump();
        expect(actions.any((a) => a.$1 == '__place_vote_vote__'), isTrue, reason: look);
      });
    }

    testWidgets('each look is itself', (tester) async {
      await _pump(tester, {...node, 'preset': 'cards'});
      // A tile per place, each with its own pin; the question keeps its own.
      expect(find.byIcon(Icons.place_outlined), findsNWidgets(3), reason: 'a pin on the question and one per tile');
      await _pump(tester, {...node, 'preset': 'poster'});
      expect(find.textContaining('Blue Bottle leads with 2'), findsOneWidget);
      await _pump(tester, {...node, 'preset': 'list'});
      expect(find.byIcon(Icons.place_outlined), findsOneWidget);
      expect(find.textContaining('leads with'), findsNothing);
    });

    for (final look in kPartContracts['PlaceVote']!.ids) {
      testWidgets('$look draws every slot, in its place', (tester) async {
        await _pump(tester, {
          ...node,
          'preset': look,
          'slots': {
            'header': [
              {'type': 'Text', 'content': 'A HEADER LINE'},
            ],
            'aside': [
              {'type': 'Text', 'content': 'An aside line'},
            ],
            'footer': [
              {'type': 'Text', 'content': 'A footer line'},
            ],
          },
        });
        final top = tester.getTopLeft(find.text('Where to?')).dy;
        expect(tester.getTopLeft(find.text('A HEADER LINE')).dy, lessThan(top));
        expect(tester.getTopLeft(find.text('An aside line')).dy, greaterThan(top));
        expect(tester.getTopLeft(find.text('A footer line')).dy, greaterThan(tester.getTopLeft(find.text('An aside line')).dy));
      });
    }
  });

  group('the next meeting card', () {
    const node = {'type': 'NextUp'};
    for (final look in kPartContracts['NextUp']!.ids) {
      testWidgets('$look keeps the facts and the host button', (tester) async {
        final actions = await _pump(tester, {...node, 'preset': look});
        expect(find.textContaining('The Anchor'), findsWidgets, reason: look);
        expect(find.textContaining('In '), findsWidgets, reason: 'the countdown in $look');
        await tester.tap(find.text('Change'));
        await tester.pump();
        expect(actions.any((a) => a.$1 == '__next_up_edit__'), isTrue, reason: look);
      });

      testWidgets('$look draws every slot', (tester) async {
        await _pump(tester, {
          ...node,
          'preset': look,
          'slots': {
            'header': [
              {'type': 'Text', 'content': 'A HEADER LINE'},
            ],
            'footer': [
              {'type': 'Text', 'content': 'A footer line'},
            ],
          },
        });
        final facts = tester.getTopLeft(find.textContaining('The Anchor').first).dy;
        expect(tester.getTopLeft(find.text('A HEADER LINE')).dy, lessThan(facts));
        expect(tester.getTopLeft(find.text('A footer line')).dy, greaterThan(facts));
      });
    }

    testWidgets('each look is itself', (tester) async {
      await _pump(tester, {'type': 'NextUp', 'preset': 'banner'});
      expect(find.text('NEXT UP'), findsOneWidget);
      await _pump(tester, {'type': 'NextUp', 'preset': 'line'});
      expect(find.textContaining('Next up · '), findsOneWidget, reason: 'one line');
      await _pump(tester, {'type': 'NextUp', 'preset': 'card'});
      expect(find.text('NEXT UP'), findsNothing);
      expect(find.text('JUN'), findsOneWidget, reason: 'the date spine');
    });
  });

  group('the parts with presets only', () {
    final cases = <String, (Map<String, dynamic>, List<String>)>{
      'Guestbook': ({'type': 'Guestbook', 'collection': 'guestbook'}, ['Sign the guestbook', 'What a night', 'Thank you both']),
      'QABox': ({'type': 'QABox', 'collection': 'questions'}, ['Ask', 'Is there parking?', 'Yes, round the back']),
      'StickerWall': ({'type': 'StickerWall', 'collection': 'stickers'}, ['Leave a sticker', '🎉', '🌟']),
      'PayButton': ({'type': 'PayButton', 'link': 'https://paypal.me/sam', 'amount': 12, 'label': 'Pay for dinner'}, ['Pay for dinner']),
      'Countdown': ({'type': 'Countdown', 'to': '2031-06-06'}, ['days']),
      'ProfileHeader': ({'type': 'ProfileHeader', 'name': 'Sam Rivers', 'tagline': 'Suppers at mine'}, ['Sam Rivers']),
      'WeatherCard': ({'type': 'WeatherCard', 'data_source': r'$state.weather'}, ['Sunny spells', '21']),
      'AirQualityCard': ({'type': 'AirQualityCard', 'data_source': r'$state.air'}, ['Good', '42']),
      'Scoreboard': ({'type': 'Scoreboard', 'data_source': r'$state.games'}, ['Reds', 'Blues', 'Greens']),
    };
    for (final MapEntry(key: type, value: (node, words)) in cases.entries) {
      for (final look in kPartContracts[type]!.ids) {
        testWidgets('$type in $look keeps what it shows', (tester) async {
          await _pump(tester, {...node, 'preset': look});
          for (final w in words) {
            expect(find.textContaining(w), findsWidgets, reason: '$type $look: $w');
          }
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('each look is itself', (tester) async {
      // A guestbook's open look rules the notes apart; the card does not.
      await _pump(tester, {'type': 'Guestbook', 'collection': 'guestbook', 'preset': 'open'});
      expect(find.byType(Divider), findsOneWidget);
      await _pump(tester, {'type': 'Guestbook', 'collection': 'guestbook', 'preset': 'card'});
      expect(find.byType(Divider), findsNothing);

      // The pay link is words to tap, not a button.
      await _pump(tester, {'type': 'PayButton', 'link': 'https://paypal.me/sam', 'label': 'Pay for dinner', 'preset': 'link'});
      expect(find.byType(FilledButton), findsNothing);
      expect(find.textContaining('→'), findsOneWidget);
      await _pump(tester, {'type': 'PayButton', 'link': 'https://paypal.me/sam', 'label': 'Pay for dinner', 'preset': 'button'});
      expect(find.byType(FilledButton), findsOneWidget);

      // The countdown's one line says the number in words.
      await _pump(tester, {'type': 'Countdown', 'to': '2031-06-06', 'preset': 'line'});
      expect(find.textContaining(RegExp(r'^\d+ days to go$')), findsOneWidget);

      // One line a match: both teams on one line.
      await _pump(tester, {'type': 'Scoreboard', 'data_source': r'$state.games', 'preset': 'rows'});
      expect(find.textContaining(RegExp(r'Blues 1 – 2 Reds')), findsOneWidget);
    });

    testWidgets('the map: its look sets its height, a declared height still wins', (tester) async {
      double height(String look, {num? declared}) {
        final box = tester.getSize(find.ancestor(of: find.text('No locations'), matching: find.byType(Container)).first);
        return box.height;
      }

      final heights = <String, double>{};
      for (final look in kPartContracts['Map']!.ids) {
        await _pump(tester, {'type': 'Map', 'markers': r'$state.nowhere', 'preset': look});
        heights[look] = height(look);
      }
      expect(heights, {'card': 280.0, 'wide': 180.0, 'tall': 440.0});

      await _pump(tester, {'type': 'Map', 'markers': r'$state.nowhere', 'preset': 'tall', 'height': 200});
      expect(height('tall'), 200.0);
    });
  });

  // RENDER AND LOOK – every look drawn at a device's width, to be checked by
  // eye (a green test has never found a look that reads badly):
  //   RENDER=1 flutter test test/part_looks_test.dart --update-goldens
  group('render and look', () {
    final skip = Platform.environment['RENDER'] != '1';
    final slots = {
      'header': [
        {'type': 'Text', 'content': 'The Harvest Supper'},
      ],
      'footer': [
        {'type': 'Text', 'content': 'Bring a jumper – we eat outside.'},
      ],
    };
    final nodes = <String, Map<String, dynamic>>{
      'DatePoll': {'type': 'DatePoll', 'collection': 'date_votes', 'options': ['2031-06-06', '2031-06-07', '2031-06-13'], 'title': 'Which Friday?', 'slots': slots},
      'PlaceVote': {'type': 'PlaceVote', 'collection': 'place_votes', 'title': 'Where should we eat?', 'slots': slots},
      'NextUp': {'type': 'NextUp', 'slots': slots},
      'Guestbook': {'type': 'Guestbook', 'collection': 'guestbook'},
      'QABox': {'type': 'QABox', 'collection': 'questions', 'title': 'Ask the hosts'},
      'StickerWall': {'type': 'StickerWall', 'collection': 'stickers'},
      'PayButton': {'type': 'PayButton', 'link': 'https://paypal.me/sam', 'amount': 12, 'label': 'Pay for dinner'},
      'Countdown': {'type': 'Countdown', 'to': '2031-06-06'},
      'ProfileHeader': {'type': 'ProfileHeader', 'name': 'Sam Rivers', 'tagline': 'Suppers at mine'},
      'WeatherCard': {'type': 'WeatherCard', 'data_source': r'$state.weather'},
      'AirQualityCard': {'type': 'AirQualityCard', 'data_source': r'$state.air'},
      'Scoreboard': {'type': 'Scoreboard', 'data_source': r'$state.games'},
    };
    for (final MapEntry(key: type, value: node) in nodes.entries) {
      for (final look in kPartContracts[type]!.ids) {
        testWidgets('draw $type $look', (tester) async {
          await _pump(tester, {...node, 'preset': look}, width: 390);
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/part_${type.toLowerCase()}_$look.png'));
        }, skip: skip);
      }
    }
  });

  group('edit mode', () {
    // A part's title is the host's to retype in edit mode (Oct 10 2026), as a
    // section's is, so a vote is selected from the icon beside its title.
    Future<void> openStyle(WidgetTester tester, String anchorText, String noun, {Finder? select}) async {
      await tester.tap((select ?? find.text(anchorText)).first, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final style = find.byTooltip('Style $noun');
      expect(style, findsWidgets, reason: 'the docked toolbar offered Style');
      await tester.tap(style.first, warnIfMissed: false);
      await tester.pumpAndSettle();
    }

    testWidgets("the Look section offers the date vote's own looks and writes the one tapped", (tester) async {
      final ops = <_Op>[];
      await _pump(tester, {'type': 'DatePoll', 'collection': 'date_votes', 'options': ['2031-06-06'], 'title': 'Which Friday?'},
          editing: true, ops: ops);
      await openStyle(tester, 'Which Friday?', 'date poll', select: find.byIcon(Icons.event_available));
      expect(find.text('LOOK'), findsOneWidget);
      for (final l in kPartContracts['DatePoll']!.looks) {
        expect(find.text(l.label), findsOneWidget, reason: l.label);
      }
      // Not another part's looks.
      expect(find.text('Names first'), findsNothing);
      await tester.ensureVisible(find.text('Calendar'));
      await tester.tap(find.text('Calendar'));
      await tester.pumpAndSettle();
      expect(ops.any((o) => o.$1 == 'set_style' && o.$3?['preset'] == 'calendar'), isTrue);
    });

    // LLM-CALLS-PLAN E: every block that shows text offers a font – on a
    // block that is not Heading, Text or Overline, its titles and numbers.
    testWidgets('the style sheet offers the date vote a font for its titles and numbers', (tester) async {
      final ops = <_Op>[];
      await _pump(tester, {'type': 'DatePoll', 'collection': 'date_votes', 'options': ['2031-06-06'], 'title': 'Which Friday?'},
          editing: true, ops: ops);
      await openStyle(tester, 'Which Friday?', 'date poll', select: find.byIcon(Icons.event_available));
      expect(find.text('FONT – TITLES AND NUMBERS'), findsOneWidget);
    });

    testWidgets("the date vote's slots each have an add area in its own words", (tester) async {
      final ops = <_Op>[];
      await _pump(tester, {'type': 'DatePoll', 'collection': 'date_votes', 'options': ['2031-06-06'], 'title': 'Which Friday?'},
          editing: true, ops: ops);
      for (final words in ['Add above the question', 'Add beside the days', 'Add under the vote']) {
        expect(find.text(words), findsOneWidget, reason: words);
      }
      await tester.ensureVisible(find.text('Add beside the days'));
      await tester.tap(find.text('Add beside the days'), warnIfMissed: false);
      await tester.pump();
      final add = ops.where((o) => o.$1 == 'add_into').toList();
      expect(add.last.$2.sublist(add.last.$2.length - 3), ['slots', 'aside', 0]);
    });

    testWidgets("the place vote's Look section offers its own looks, and its slots their own add areas", (tester) async {
      final ops = <_Op>[];
      await _pump(tester, {'type': 'PlaceVote', 'collection': 'place_votes', 'title': 'Where to?'}, editing: true, ops: ops);
      for (final words in ['Add above the question', 'Add beside the places', 'Add under the vote']) {
        expect(find.text(words), findsOneWidget, reason: words);
      }
      await openStyle(tester, 'Where to?', 'place vote', select: find.byIcon(Icons.place_outlined));
      expect(find.text('LOOK'), findsOneWidget);
      for (final l in kPartContracts['PlaceVote']!.looks) {
        expect(find.text(l.label), findsOneWidget, reason: l.label);
      }
      await tester.ensureVisible(find.text('Cards'));
      await tester.tap(find.text('Cards'));
      await tester.pumpAndSettle();
      expect(ops.any((o) => o.$1 == 'set_style' && o.$3?['preset'] == 'cards'), isTrue);
    });

    testWidgets('a part with presets only has a Look section and no add areas', (tester) async {
      final ops = <_Op>[];
      await _pump(tester, {'type': 'Guestbook', 'collection': 'guestbook', 'title': 'Our guestbook'}, editing: true, ops: ops);
      expect(find.textContaining('Add above'), findsNothing);
      await openStyle(tester, 'Our guestbook', 'guestbook');
      for (final l in kPartContracts['Guestbook']!.looks) {
        expect(find.text(l.label), findsWidgets, reason: l.label);
      }
      await tester.ensureVisible(find.text('Notes'));
      await tester.tap(find.text('Notes'));
      await tester.pumpAndSettle();
      expect(ops.any((o) => o.$1 == 'set_style' && o.$3?['preset'] == 'notes'), isTrue);
    });
  });
}
