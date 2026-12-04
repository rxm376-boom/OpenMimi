// UX-AUDIT (Sep 18 2026) — the renderer's half of the fixes, pinned where a
// guest would see them.
//
//   H1  a KeyValue row with nothing to say is not drawn (a "When" beside a
//       blank read as broken);
//   L1  a Countdown whose day has passed draws nothing (no "3 · days ago"
//       under "until we start");
//   M4  the held-back address, as one sentence in the viewer's own clock;
//   M5  the platform's drop sits INSIDE the page's memories section, under
//       its own words, rather than as a block of its own;
//   H3  a failed connection says so and offers Try again.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/event_context.dart';
import 'package:autogenesis_frontend/widgets/cant_connect.dart';
import 'package:autogenesis_frontend/widgets/memory_drop.dart';

Future<void> _render(WidgetTester tester, List<Map<String, dynamic>> children, {Map<String, dynamic> state = const {}}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 2400);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {'type': 'Page', 'children': children},
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, __) {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('H1: a KeyValue row with nothing in it is not drawn', (tester) async {
    await _render(tester, [
      {
        'type': 'KeyValue',
        'items': [
          {'label': 'When', 'value': r'$context.event.when'},
          {'label': 'Where', 'value': r'$context.event.venue'},
        ],
      },
    ], state: {
      r'$context': {
        'event': {'when': '', 'venue': "Rosa's"},
      },
    });

    expect(find.text('Where'), findsOneWidget);
    expect(find.text("Rosa's"), findsOneWidget);
    expect(find.text('When'), findsNothing, reason: 'an empty When row was drawn beside a blank');
  });

  testWidgets('L1: a Countdown stands down once its day has passed', (tester) async {
    final past = DateTime.now().subtract(const Duration(days: 3));
    final ahead = DateTime.now().add(const Duration(days: 5));
    String iso(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    await _render(tester, [
      {'type': 'Countdown', 'to': iso(past), 'label': 'until we start'},
    ]);
    expect(find.textContaining('ago'), findsNothing);
    expect(find.textContaining('until we start'), findsNothing);

    await _render(tester, [
      {'type': 'Countdown', 'to': iso(ahead), 'label': 'until we start'},
    ]);
    expect(find.textContaining('until we start'), findsOneWidget, reason: 'a coming day must still count down');
  });

  testWidgets('walk: on the day a counting label drops, a name stays', (tester) async {
    final now = DateTime.now();
    final today = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    for (final label in ['until tacos', 'days until tacos', '']) {
      await _render(tester, [
        {'type': 'Countdown', 'to': today, 'label': label},
      ]);
      expect(find.text('Today'), findsOneWidget);
      expect(find.textContaining('until'), findsNothing, reason: '"Today" over "$label"');
      expect(find.text('today'), findsNothing, reason: 'a second "today" under "Today"');
    }

    await _render(tester, [
      {'type': 'Countdown', 'to': today, 'label': '🎂 Birthday'},
    ]);
    expect(find.text('🎂 Birthday'), findsOneWidget, reason: 'a name still reads under "Today"');
  });

  test('M4: the held-back address says what unlocks it', () {
    expect(lockedLine('rsvp', ''), 'The address shows once you answer.');
    expect(lockedLine('approval', ''), 'The address shows once the host lets you in.');
    expect(lockedLine('', ''), '');
    final line = lockedLine('reveal', '2026-10-10T17:00:00Z');
    expect(line, startsWith('The address shows '));
    expect(line, isNot(contains('2026-10-10T')), reason: 'the raw instant leaked into the sentence');
  });

  testWidgets('M5: the drop sits inside the memories section, under its own words', (tester) async {
    await _render(tester, [
      {
        'type': 'Section',
        'title': 'Can you make it?',
        'children': [
          {'type': 'Text', 'content': 'Answer here.'},
        ],
      },
      {
        'type': 'Section',
        'title': 'The room',
        'role': 'memories',
        'children': [
          {'type': 'Text', 'content': 'Everyone who came, as it actually looked.'},
          // What the starting pages keep beside the photos: a file shelf.
          {
            'type': 'AttachmentList',
            'data_source': r'$state.shelf',
            'empty': {'title': 'The shelf is below.'},
          },
        ],
      },
    ], state: {
      r'$memories': {'on': true, 'can_add': true, 'items': <Map<String, dynamic>>[]},
    });

    expect(find.byType(MemoryDrop), findsOneWidget, reason: 'the drop appeared twice, or not at all');

    final words = tester.getTopLeft(find.text('Everyone who came, as it actually looked.')).dy;
    final drop = tester.getTopLeft(find.byType(MemoryDrop)).dy;
    final shelf = tester.getTopLeft(find.text('The shelf is below.')).dy;
    expect(drop, greaterThan(words), reason: 'the drop sits under the section’s opening words');
    expect(drop, lessThan(shelf), reason: 'and above what else the section keeps');
  });

  testWidgets('H3: a failed connection offers Try again, and it tries', (tester) async {
    var tries = 0;
    await tester.pumpWidget(MaterialApp(home: CantConnectScreen(onRetry: () => tries++)));

    expect(find.text("Can't reach the event right now"), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    await tester.tap(find.text('Try again'));
    expect(tries, 1);

    // And by itself, after the first quiet wait.
    await tester.pump(Duration(seconds: CantConnectScreen.delayFor(0) + 1));
    expect(tries, greaterThanOrEqualTo(1));
  });

  // Walk, Journey 34: an event opened from Memories whose join timed out drew
  // the exception's own words in red. It is this screen now, and an event
  // opened FROM somewhere has a way back; a link's first screen has none.
  testWidgets('H3: opened from somewhere, the screen has a way back', (tester) async {
    var backs = 0;
    await tester.pumpWidget(MaterialApp(home: CantConnectScreen(onRetry: () {}, onBack: () => backs++)));
    await tester.tap(find.byType(BackButton));
    expect(backs, 1);
    expect(find.textContaining('Exception'), findsNothing);

    await tester.pumpWidget(MaterialApp(home: CantConnectScreen(onRetry: () {})));
    expect(find.byType(BackButton), findsNothing);
  });
}
