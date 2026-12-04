// ROUND-DAY-PLAN — the rail for a day that is not fixed.
//
// A series whose day changes each round, with this round's day still to be
// set, IS on this week: it belongs on the spine, at the end of the round's
// days, labelled THIS WEEK – not in NO DATE YET with the events nobody has
// dated, and never under a day it is not on. A one-off whose host will
// announce the date stays in NO DATE YET and says so.
//
// Each test can produce the known-bad answer: the first one asserts the row
// is NOT under the undated header, which is exactly where it would land
// without the open-round branch (no next date, a recurring shape).

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/ui/event_rail.dart';

import 'support/real_fonts.dart';

Build row(int id, String title, Map<String, dynamic> extra) => Build.fromJson({
      'id': id,
      'title': title,
      'role': 'owner',
      // Without `status` the row reads as in-flight (see event_rail_undated_test).
      'status': 'ready',
      ...extra,
    });

Future<void> pumpRail(WidgetTester tester, List<Build> builds) async {
  tester.view.physicalSize = const Size(390, 520);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: Scaffold(
        body: RepaintBoundary(
          key: const Key('rail'),
          child: EventRail(builds: builds, onOpen: (_) {}, onCreate: () {}, showCreate: false),
        ),
      ),
    ),
  );
  await tester.pump();
}

// RENDER AND LOOK, only when ROUND_OFF_SHOTS names a folder.
Future<void> shot(WidgetTester tester, String name) async {
  final dir = Platform.environment['ROUND_OFF_SHOTS'];
  if (dir == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('rail')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

String isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final sunday = today.add(Duration(days: 7 - today.weekday));

  testWidgets('an open round sits on the spine under THIS WEEK, not in NO DATE YET', (tester) async {
    await pumpRail(tester, [
      // An ordinary event earlier in the week, so the render shows the round
      // row in its place on the spine after it.
      row(9, 'Trivia', {
        'lifecycle': 'dated',
        'lifecycle_param': isoDay(today.add(const Duration(days: 1))),
        'lifecycle_next': isoDay(today.add(const Duration(days: 1))),
        'start_time': '19:00',
      }),
      row(10, 'Wine Tasting', {
        'lifecycle': 'tbd',
        'lifecycle_param': 'dated',
        'lifecycle_next': null,
        'day_by': 'host',
        'day_tba': 'date',
      }),
      row(1, 'Karaoke Night', {
        'lifecycle': 'recurring',
        'lifecycle_param': 'weekly:any',
        'lifecycle_label': 'Weekly · day varies',
        'lifecycle_next': null,
        'day_by': 'host',
        'day_tba': 'week',
        'round_ends': isoDay(sunday),
      }),
    ]);

    await shot(tester, 'rail_open_round');
    expect(find.text('Karaoke Night'), findsOneWidget);
    expect(find.text('THIS'), findsOneWidget);
    expect(find.text('WEEK'), findsOneWidget);
    // The announced one-off is the only row saying NO DATE (draft A: the
    // date block of a Later row) – the round is not, and it sits above it.
    const undated = 'NO\nDATE';
    expect(find.text(undated), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Karaoke Night')).dy,
      lessThan(tester.getTopLeft(find.text(undated)).dy),
    );
    expect(find.textContaining('Day to be announced'), findsOneWidget);
  });

  testWidgets('with the guests voting, the row says so', (tester) async {
    await pumpRail(tester, [
      row(2, 'Book Club', {
        'lifecycle': 'recurring',
        'lifecycle_param': 'monthly:any',
        'lifecycle_next': null,
        'day_by': 'guests',
        'day_tba': 'month',
        'round_ends': isoDay(DateTime(today.year, today.month + 1, 0)),
      }),
    ]);

    expect(find.text('MONTH'), findsOneWidget);
    expect(find.textContaining('Voting on the day'), findsOneWidget);
  });

  testWidgets('once the round has its day, it sits on that day like any event', (tester) async {
    final day = today.add(const Duration(days: 2));
    await pumpRail(tester, [
      row(3, 'Karaoke Night', {
        'lifecycle': 'recurring',
        'lifecycle_param': 'weekly:any',
        'lifecycle_next': isoDay(day),
        'day_by': 'host',
        'day_tba': null,
        'round_ends': null,
      }),
    ]);

    expect(find.text('THIS'), findsNothing);
    expect(find.textContaining('Day to be announced'), findsNothing);
  });

  testWidgets('a one-off whose host will announce the date stays in NO DATE YET and says so', (tester) async {
    await pumpRail(tester, [
      row(4, 'Wine Tasting', {
        'lifecycle': 'tbd',
        'lifecycle_param': 'dated',
        'lifecycle_next': null,
        'day_by': 'host',
        'day_tba': 'date',
      }),
    ]);

    // Alone on the rail it is the lead card, which says it where its date
    // would be (draft A, Sep 24 2026).
    expect(find.text('No date yet'), findsOneWidget);
    expect(find.text('Date to be announced'), findsOneWidget);
    expect(find.text('THIS'), findsNothing);
  });

  // WALK, Journey 16: the day after October's round, November's open round
  // read "THIS MONTH". The round is named by its own window.
  group('the open round is named by its own window', () {
    Build trivia() => row(9, 'Trivia', {
          'lifecycle': 'dated',
          'lifecycle_param': isoDay(today.add(const Duration(days: 1))),
          'lifecycle_next': isoDay(today.add(const Duration(days: 1))),
          'start_time': '19:00',
        });
    Build series(String cadence, String tba, DateTime ends) => row(5, 'Shoreline Saturday', {
          'lifecycle': 'recurring',
          'lifecycle_param': cadence,
          'lifecycle_next': null,
          'day_by': 'host',
          'day_tba': tba,
          'round_ends': isoDay(ends),
        });

    testWidgets("next month's round says NEXT MONTH", (tester) async {
      await pumpRail(tester, [trivia(), series('monthly:any', 'month', DateTime(today.year, today.month + 2, 0))]);
      expect(find.text('NEXT'), findsOneWidget);
      expect(find.text('MONTH'), findsOneWidget);
      expect(find.text('THIS'), findsNothing);
    });

    testWidgets('a round further out names its month', (tester) async {
      final ends = DateTime(today.year, today.month + 3, 0);
      const months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
      await pumpRail(tester, [trivia(), series('monthly:any', 'month', ends)]);
      expect(find.text('IN'), findsOneWidget);
      expect(find.text(months[ends.month - 1]), findsOneWidget);
    });

    testWidgets("a week that hasn't started says NEXT WEEK", (tester) async {
      await pumpRail(tester, [trivia(), series('weekly:any', 'week', sunday.add(const Duration(days: 7)))]);
      expect(find.text('NEXT'), findsOneWidget);
      expect(find.text('WEEK'), findsOneWidget);
    });
  });
}
