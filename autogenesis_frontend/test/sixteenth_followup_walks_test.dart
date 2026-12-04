// The sixteenth follow-up walks (Oct 22 2026, Journeys 72–73): the app's half.
//
// F13 – a London guest of a 6 PM Chicago writing club read "Sun, Nov 1 ·
// 6 PM–7:15 PM" on the date card; their calendar said Monday at midnight.
// F14 – a pair let in off the line came in without the mains they chose: the
// answers go with the place in line.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/event_context.dart';

import 'support/real_fonts.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<List<(String, dynamic)>> _pump(
  WidgetTester tester, {
  required List<Map<String, dynamic>> children,
  Map<String, dynamic> event = const {},
  Map<String, dynamic> rsvp = const {},
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 2000);
  addTearDown(tester.view.reset);
  final sent = <(String, dynamic)>[];
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {'type': 'Page', 'children': children},
            },
          },
          state: {
            r'$state': const {},
            r'$local': {'__screen__': 'home'},
            r'$rsvp': rsvp,
            r'$context': {
              'caller_id': 'g:avery',
              'is_host': false,
              'is_owner': false,
              'event': {'phase': 'before', ...event},
            },
          },
          tokens: _tok,
          onAction: (id, payload) => sent.add((id, payload)),
        ),
      ),
    ),
  ));
  await tester.pump();
  return sent;
}

void main() {
  setUpAll(loadRealFonts);

  group('F13 – the next one in the viewer\'s own clock', () {
    // Built from this machine's own clock, so the test holds in any zone: the
    // instant is local midnight on Monday, and the host's clock says 6 PM
    // the evening before.
    final local = DateTime(2026, 11, 2, 0, 0);
    final startsAt = local.toUtc().toIso8601String();

    test('their day, both ends, and the host\'s start beside them', () {
      expect(viewerClock(startsAt, '2026-11-01', '18:00', '19:15', 'America/Chicago'), {
        'viewer_date': '2026-11-02',
        'viewer_start': '00:00',
        'viewer_end': '01:15',
        'host_clock': '6 PM in Chicago',
      });
    });

    test('nothing when the viewer\'s clock agrees, or the event has none', () {
      final same = DateTime(2026, 11, 1, 18, 0).toUtc().toIso8601String();
      expect(viewerClock(same, '2026-11-01', '18:00', '19:15', 'America/Chicago'), isEmpty);
      expect(viewerClock('', '2026-11-01', '18:00', '19:15', 'America/Chicago'), isEmpty);
    });

    testWidgets('the date card reads Monday, 12 AM–1:15 AM, with 6 PM in Chicago', (tester) async {
      final clock = viewerClock(startsAt, '2026-11-01', '18:00', '19:15', 'America/Chicago');
      await _pump(tester, event: {
        'date': '2026-11-01',
        'lifecycle': 'recurring',
        'cadence': 'Weekly · Sun',
        'start_time': '18:00',
        'end_time': '19:15',
        ...clock,
      }, children: [
        {'type': 'NextUp', 'nid': 'n1'},
      ]);
      expect(find.text('Next up'), findsOneWidget, reason: 'reached the card');
      expect(find.text('2'), findsOneWidget, reason: "the spine is the viewer's day");
      expect(find.text('Mon'), findsOneWidget);
      expect(find.textContaining('12 AM–1:15 AM your time'), findsOneWidget);
      expect(find.textContaining('6 PM in Chicago'), findsOneWidget);
      expect(find.textContaining('6 PM–7:15 PM'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('F14 – the answers a pair gave wait in line with them', (tester) async {
    const main = {'key': 'main', 'label': 'Main', 'kind': 'choice', 'options': ['Fish', 'Beef'], 'each': true};
    const asks = {
      'asked': true,
      'questions': [main],
    };
    const rsvp = [
      {'type': 'Rsvp', 'nid': 'r1', 'needs': false},
    ];
    // Two places left: the pair says Going and picks a main each…
    await _pump(tester, rsvp: {
      'open': true,
      'capacity': 6,
      'counts': {'going': 2, 'spots_left': 2},
      'waitlist': {'collection': 'waitlist', 'count': 0},
      'asks': asks,
    }, children: rsvp);
    await tester.tap(find.text('Going').first);
    await tester.pump();
    await tester.tap(find.byTooltip('One more guest'));
    await tester.pump();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Fish').first);
    await tester.pump();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Beef').last);
    await tester.pump();
    // …and the last places went a moment before: the card is full.
    final sent = await _pump(tester, rsvp: {
      'open': true,
      'capacity': 6,
      'counts': {'going': 3, 'spots_left': 0},
      'waitlist': {'collection': 'waitlist', 'count': 0},
      'asks': asks,
    }, children: rsvp);
    expect(find.text('This event is full.'), findsOneWidget, reason: 'reached the full card');
    await tester.tap(find.text('Join the waitlist'));
    await tester.pump();
    final party = (sent.singleWhere((s) => s.$1 == '__waitlist_join__').$2 as Map)['party'] as Map;
    expect(party['plus_ones'], 1);
    expect(party['answers'], {
      'main': 'Fish',
      '_party': [
        {'main': 'Beef'},
      ],
    });
  });
}
