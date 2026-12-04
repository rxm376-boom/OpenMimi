// COMPONENT-CONTRACT-PLAN §4 (owner, Sep 24 2026) — A SERIES IN THE MEMORIES
// GALLERY: one tile; opening it lays the rounds out big, to swipe or pick;
// a round opens its own Memories page, filled from what its reset kept.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/round_state.dart';
import 'package:autogenesis_frontend/widgets/series_rounds_screen.dart';

Map<String, dynamic> _live() => {
      r'$state': {'attendance': 99, 'standing': 'live'},
      r'$context': {
        'event': {'page': 'before', 'phase': 'before', 'round': 5},
      },
      r'$memories': {
        'on': true,
        'can_add': true,
        'items': [
          {'id': 'a', 'at': '2026-09-05T20:00:00Z'},
          {'id': 'b', 'at': '2026-09-11T20:00:00Z'},
          {'id': 'c', 'at': '2026-09-19T20:00:00Z'},
          {'id': 'undated'},
        ],
      },
    };

final _view = {
  'round': 2,
  'date': '2026-09-10',
  'from': '2026-09-04T09:00:00Z',
  'to': '2026-09-11T09:00:00Z',
  'state': {'attendance': 7},
  'collections': {
    'picks': [
      {'title': 'Dune'},
    ],
  },
};

Map<String, dynamic> _memory() => {
      'round_label': 'Week',
      'rounds': [
        {'round': 3, 'date': '2026-09-17', 'count': 9},
        {'round': 2, 'date': '2026-09-10', 'count': 7},
        {'round': null, 'date': '2026-09-03', 'off': 'weather'},
        {'round': 1, 'date': '2026-08-27', 'count': 5},
      ],
      'media': const [],
    };

void main() {
  group('a past round\'s state', () {
    test('its page is Memories, its records lie over the live ones', () {
      final s = stateForRound(_live(), _view);
      final ev = (s[r'$context'] as Map)['event'] as Map;
      expect(ev['page'], 'after');
      expect(ev['phase'], 'after');
      expect(ev['round'], 2);
      expect((s[r'$state'] as Map)['attendance'], 7);
      expect((s[r'$state'] as Map)['picks'], [
        {'title': 'Dune'},
      ]);
      // What the round did not keep is the live event's.
      expect((s[r'$state'] as Map)['standing'], 'live');
    });

    test('the drop shows that round\'s photos only, and takes no new ones', () {
      final m = stateForRound(_live(), _view)[r'$memories'] as Map;
      expect([for (final i in m['items'] as List) (i as Map)['id']], ['a']);
      expect(m['can_add'], isFalse);
    });

    test('a viewer the gate does not admit gets the live records, still on Memories', () {
      final s = stateForRound(_live(), {'round': 2, 'date': '2026-09-10', 'state': {}, 'collections': {}});
      expect((s[r'$state'] as Map)['attendance'], 99);
      expect(((s[r'$context'] as Map)['event'] as Map)['page'], 'after');
    });

    test('the live state is never touched', () {
      final live = _live();
      stateForRound(live, _view);
      expect((live[r'$state'] as Map)['attendance'], 99);
      expect(((live[r'$context'] as Map)['event'] as Map)['page'], 'before');
    });
  });

  group('the rounds, laid out', () {
    Future<List<String>> pump(WidgetTester tester) async {
      final opened = <String>[];
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: SeriesRoundsScreen(
          title: 'Thursday Run Club',
          memory: _memory(),
          onOpenRound: opened.add,
          onOpenLive: () {},
        ),
      ));
      await tester.pumpAndSettle();
      return opened;
    }

    testWidgets('every round that happened is a tile, in the event\'s own word', (tester) async {
      await pump(tester);
      expect(find.text('Week 3'), findsOneWidget);
      // A called-off week is not a memory to open.
      expect(find.textContaining('Week 1 ·', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('weather'), findsNothing);
    });

    testWidgets('swiping moves through them, and tapping one opens it', (tester) async {
      final opened = await pump(tester);
      await tester.drag(find.byKey(const ValueKey('series-rounds-pager')), const Offset(-360, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Week 2'));
      expect(opened, ['2026-09-10']);
    });

    testWidgets('a round can be picked from the row underneath', (tester) async {
      final opened = await pump(tester);
      await tester.ensureVisible(find.textContaining('Week 1 ·'));
      await tester.tap(find.textContaining('Week 1 ·'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Week 1'));
      expect(opened, ['2026-08-27']);
    });
  });
}
