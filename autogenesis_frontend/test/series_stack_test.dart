// A SERIES LOOKS LIKE A STACK (owner, Sep 25 2026). In the memories gallery a
// repeating event with two or more closed rounds is one tile drawn as layered
// cards; a one-off, and a series with a single round so far, stay one card.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/ui/memories_grid.dart';
import 'package:autogenesis_frontend/ui/memories_screen.dart';

Build _oneOff(int id, String title) => Build.fromJson({
      'id': id,
      'title': title,
      'lifecycle': 'dated',
      'lifecycle_param': '2026-08-01',
      'lifecycle_next': '2026-08-01',
      'role': 'owner',
    });

Build _series(int id, String title, int rounds) => Build.fromJson({
      'id': id,
      'title': title,
      'lifecycle': 'recurring',
      'lifecycle_param': 'weekly:thu',
      'lifecycle_next': '2026-10-01',
      'role': 'owner',
      'rounds_closed': rounds,
      'last_round_on': '2026-09-24',
    });

void main() {
  test('only a series with two or more rounds is layered', () {
    expect(MemoriesGrid.layeredRounds(_oneOff(1, 'Dinner')), 0);
    expect(MemoriesGrid.layeredRounds(_series(2, 'New club', 1)), 0);
    expect(MemoriesGrid.layeredRounds(_series(3, 'Book club', 6)), 6);
  });

  testWidgets('the gallery draws the layers on the series and nowhere else', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1000, 1400);
    addTearDown(tester.view.reset);
    final handle = tester.ensureSemantics();

    final events = [_series(3, 'Book club', 6), _series(2, 'New club', 1), _oneOff(1, 'Dinner')];
    await tester.pumpWidget(MaterialApp(
      home: MemoriesScreen(
        events: events,
        artFor: (_) => null,
        onNeedArt: (_) {},
        onOpen: (_) {},
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('series-layer-3-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('series-layer-3-2')), findsOneWidget);
    for (final id in [1, 2]) {
      expect(find.byKey(ValueKey('series-layer-$id-1')), findsNothing);
      expect(find.byKey(ValueKey('series-layer-$id-2')), findsNothing);
    }
    // The stack is said as well as drawn.
    expect(find.bySemanticsLabel(RegExp('6 rounds')), findsOneWidget);

    // The layers peek out ABOVE the picture, and every tile's picture sits at
    // the same height, so a row mixing a series and one-offs stays level.
    final back = tester.getRect(find.byKey(const ValueKey('series-layer-3-2')));
    final club = tester.getRect(find.text('Book club'));
    final dinner = tester.getRect(find.text('Dinner'));
    expect(back.top, lessThan(club.top));
    expect(club.top, dinner.top);
    handle.dispose();
  });
}
