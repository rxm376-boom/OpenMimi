// TIME-SHAPE-PLAN §3 — CHANGING WHAT KIND OF EVENT IT IS, BY HAND.
//
// Settings' When page, the fact chips' When sheet and Run it again all draw
// their choices from `shape_options`. These tests hand each one a server
// answer and check that it offers exactly the moves that answer allows, writes
// the change the server was shown, and says what happened after.
//
// Every "is absent" below is checked on a view tall enough that the lazy list
// builds the whole page, and each test proves it reached its page first — an
// absence on a page that never drew is a pass for the wrong reason.
//
// Run: `flutter test test/time_shape_settings_test.dart`

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';
import 'package:autogenesis_frontend/widgets/setup_facts_block.dart';
import 'package:autogenesis_frontend/widgets/time_shape_flows.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

String _day(int fromToday) {
  final now = DateTime.now();
  return isoDay(
    DateTime(now.year, now.month, now.day).add(Duration(days: fromToday)),
  );
}

/// A joined host's event, as far as Settings reads it. The real getters read
/// private fields, so each one Settings touches is overridden here.
class _ShapeSvc extends BuildChannelService {
  _ShapeSvc({required this.buildMap, required this.options})
    : super(socketClient: SocketClient.guest('time-shape'), buildId: 1) {
    isOwner = true;
  }

  Map<String, dynamic> buildMap;
  Map<String, dynamic>? options;

  final previewed = <Map<String, dynamic>>[];
  final applied = <Map<String, dynamic>>[];
  final forks = <Map<String, String?>>[];

  Map<String, dynamic> applyReply = const {'ok': true};

  @override
  Map<String, dynamic>? get build => buildMap;

  @override
  Map<String, dynamic>? get ast => const <String, dynamic>{};

  @override
  Map<String, dynamic> get eventDetails => const {'start_time': '19:00'};

  @override
  bool get isCancelled => false;

  @override
  String? get cancelledReason => null;

  @override
  String? get icsUrl => null;

  @override
  Future<Map<String, dynamic>?> shapeOptions() async => options;

  @override
  Future<Map<String, dynamic>> previewFactChange(
    Map<String, dynamic> change, {
    String door = 'settings',
  }) async {
    previewed.add(change);
    return {
      'ok': true,
      'change': change,
      'confirm': {
        'title': 'Make it repeat every Saturday?',
        'body':
            'The day becomes the first round – everyone stays on, and its photos stay with it.',
        'ok': 'Make it repeat',
        'lines': [
          {
            'key': 'shape',
            'label': 'How often',
            'from': 'One day',
            'to': 'Repeats every Saturday',
          },
        ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> applyFactChange(
    Map<String, dynamic> change, {
    Future<bool> Function(String kind, int votes)? confirmVoteRemoval,
    String door = 'settings',
    bool stage = false,
  }) async {
    applied.add(change);
    return applyReply;
  }

  @override
  Future<Map<String, dynamic>?> forkPeople() async => null;

  final whens = <Map<String, String?>>[];

  @override
  Future<String?> setWhen({
    String? date,
    String? cadence,
    String? nextDate,
    String? endsOn,
    String? deadline,
    bool stage = false,
  }) async {
    whens.add({'date': date, 'cadence': cadence, 'next_date': nextDate, 'ends_on': endsOn});
    return null;
  }

  @override
  Future<Map<String, dynamic>?> forkEvent({
    String people = 'none',
    String? lifecycle,
    String? lifecycleParam,
    String door = 'settings',
    bool waitlist = false,
    String stock = 'full',
    String lots = 'unsold',
  }) async {
    forks.add({
      'people': people,
      'lifecycle': lifecycle,
      'lifecycle_param': lifecycleParam,
    });
    return {
      'build': {'title': 'Book club'},
      'invited': 0,
      'skipped': 0,
    };
  }
}

Map<String, dynamic> _pastDated({bool retro = false}) => {
  'shape': 'dated',
  'fresh': false,
  'over': true,
  'retro': retro,
  'moves': {
    'dated': 'same',
    'recurring': 'in_place',
    // goal was here and left the platform with UX-AUDIT-9 (Sep 20 2026).
    // 	bd is the copy move this file drives now.
    'tbd': 'clone',
  },
  'cadences': [
    {
      'cadence': 'weekly:sat',
      'label': 'Weekly on Saturday',
      'phrase': 'every Saturday',
    },
    {
      'cadence': 'monthly:12',
      'label': 'Monthly on the 12th',
      'phrase': 'on the 12th of every month',
    },
  ],
};

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(390, 2400),
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: Scaffold(body: child),
    ),
  );
  await tester.pump();
}

Widget _opener(void Function(BuildContext ctx) open) => Builder(
  builder: (ctx) => Center(
    child: TextButton(onPressed: () => open(ctx), child: const Text('open')),
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _openWhen(WidgetTester tester, _ShapeSvc svc) async {
  await _pump(
    tester,
    _opener(
      (ctx) => showEventSettingsSection(ctx, svc, EventSettingsSection.when),
    ),
  );
  await tester.tap(find.text('open'));
  await _settle(tester);
  // Reached the page: its own heading and the Time section at the bottom.
  expect(find.text('How often'), findsOneWidget);
  expect(find.text('Time'), findsOneWidget);
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  group('Settings · When', () {
    testWidgets(
      'a past one-day event offers Run it again and Make it repeat instead of a date',
      (tester) async {
        final day = _day(-4);
        final svc = _ShapeSvc(
          buildMap: {
            'id': 1,
            'lifecycle': 'dated',
            'lifecycle_param': day,
            'lifecycle_next': day,
          },
          options: _pastDated(),
        );
        await _openWhen(tester, svc);

        expect(find.text('${longDay(day)} already happened.'), findsOneWidget);
        // The row in the kind card and the pill that replaces the date.
        expect(find.text('Make it repeat'), findsNWidgets(2));
        expect(find.text('Run it again'), findsOneWidget);
        // Different occasions are copies. (A second copy row read 'Run it
        // again as a goal' until that shape was removed — UX-AUDIT-9, Sep 20
        // 2026.)
        expect(find.text('Run it again, day to be picked'), findsOneWidget);
        // No date to move, and no vote on a day that is over.
        expect(find.text('Pick the date'), findsNothing);
        expect(find.text('Let the group pick the day'), findsNothing);
        expect(find.textContaining('Reminders count down again'), findsNothing);
      },
    );

    testWidgets('an event added as a past one keeps its date editable', (
      tester,
    ) async {
      final day = _day(-30);
      final svc = _ShapeSvc(
        buildMap: {
          'id': 1,
          'lifecycle': 'dated',
          'lifecycle_param': day,
          'lifecycle_next': day,
        },
        options: _pastDated(retro: true),
      );
      await _openWhen(tester, svc);

      expect(find.textContaining('already happened'), findsNothing);
      expect(find.textContaining('Reminders count down again'), findsOneWidget);
    });

    testWidgets(
      'Make it repeat confirms in the server words, writes the shape, and names the first round',
      (tester) async {
        final day = _day(-4);
        final svc = _ShapeSvc(
          buildMap: {
            'id': 1,
            'lifecycle': 'dated',
            'lifecycle_param': day,
            'lifecycle_next': day,
          },
          options: _pastDated(),
        )..applyReply = {'ok': true, 'round_closed': day, 'rebuilding': true};
        await _openWhen(tester, svc);

        await tester.tap(find.text('Make it repeat').first);
        await _settle(tester);
        // The rhythms come from the server, the day's own weekday first.
        expect(find.text('Weekly on Saturday'), findsOneWidget);
        await tester.tap(find.text('Next'));
        await _settle(tester);

        expect(svc.previewed.single, {
          'shape': {'to': 'recurring', 'cadence': 'weekly:sat'},
        });
        expect(find.text('Make it repeat every Saturday?'), findsOneWidget);
        expect(
          find.text('How often: One day → Repeats every Saturday'),
          findsOneWidget,
        );

        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Make it repeat'),
          ),
        );
        await _settle(tester);

        expect(svc.applied.single, {
          'shape': {'to': 'recurring', 'cadence': 'weekly:sat'},
        });
        expect(
          find.textContaining('${longDay(day)} is now the first round.'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Mimi is updating the event to match'),
          findsOneWidget,
        );
        // The capped snack bar's own timer.
        await tester.pump(const Duration(seconds: 6));
      },
    );

    testWidgets(
      'a copy move opens Run it again saying what the copy will be, and forks with that shape',
      (tester) async {
        final day = _day(-4);
        final svc = _ShapeSvc(
          buildMap: {
            'id': 1,
            'lifecycle': 'dated',
            'lifecycle_param': day,
            'lifecycle_next': day,
          },
          options: _pastDated(),
        );
        await _openWhen(tester, svc);

        await tester.tap(find.text('Run it again, day to be picked'));
        await _settle(tester);
        expect(find.text('Run it again, day to be picked?'), findsOneWidget);
        expect(find.textContaining('on your home as an event where everyone picks the day'), findsOneWidget);

        await tester.tap(find.text('Nobody'));
        await tester.pump();
        await tester.tap(find.text('Make a copy'));
        await _settle(tester);
        expect(svc.forks.single, {
          'people': 'none',
          'lifecycle': 'tbd',
          'lifecycle_param': null,
        });
        // The confirmation's tail is per shape (`time_shape_flows.dart`'s
        // `where` switch): a `tbd` copy says what the host has to do next,
        // where the retired `goal` this test used to drive fell to the bare
        // full stop. Asserting the tail is what proves the copy carried the
        // shape rather than just landing on the home.
        expect(
          find.textContaining(
            'Copied – "Book club" is on your home, ready for everyone to pick the day.',
          ),
          findsOneWidget,
        );
        // The capped snack bar's own timer.
        await tester.pump(const Duration(seconds: 6));
      },
    );

    testWidgets(
      'a series that already ended shows its end and can keep going',
      (tester) async {
        final end = _day(-10);
        final svc = _ShapeSvc(
          buildMap: {
            'id': 1,
            'lifecycle': 'recurring',
            'lifecycle_param': 'weekly:thu',
            'lifecycle_label': 'Weekly · Thu',
            'lifecycle_end': end,
            'ended': true,
          },
          options: {
            'shape': 'recurring',
            'fresh': false,
            'over': true,
            'retro': false,
            'moves': {
              'dated': 'clone',
              'recurring': 'same',
              'tbd': 'clone',
            },
            'cadences': const [],
          },
        );
        await _openWhen(tester, svc);

        expect(find.textContaining('It ended on'), findsOneWidget);
        // A value row's ✕ since Sep 27 2026.
        expect(find.byTooltip('Keep going'), findsOneWidget);
        // Nothing left to make the last one.
        expect(find.text('Make the next one the last'), findsNothing);
      },
    );

    testWidgets('a running series can make its next meeting the last', (
      tester,
    ) async {
      final next = _day(3);
      final svc = _ShapeSvc(
        buildMap: {
          'id': 1,
          'lifecycle': 'recurring',
          'lifecycle_param': 'weekly:thu',
          'lifecycle_label': 'Weekly · Thu',
          'lifecycle_next': next,
        },
        options: {
          'shape': 'recurring',
          'fresh': false,
          'over': false,
          'retro': false,
          'moves': {
            'dated': 'clone',
            'recurring': 'same',
            'tbd': 'group',
          },
          'cadences': const [],
        },
      );
      await _openWhen(tester, svc);

      await tester.tap(find.text('Make the next one the last'));
      await _settle(tester);
      expect(svc.previewed.single, {'ends_on': next});
    });

    // WALK (Sep 23 2026): a night called off from inside this sheet moved the
    // series on to the next one, and Save – still holding the day it opened
    // with – wrote that called-off day back as the next meeting.
    testWidgets('a date that moved while the sheet was open is not written back', (
      tester,
    ) async {
      final svc = _ShapeSvc(
        buildMap: {
          'id': 1,
          'lifecycle': 'recurring',
          'lifecycle_param': 'monthly:last',
          'lifecycle_label': 'Monthly · last day',
          'lifecycle_next': _day(7),
        },
        options: {
          'shape': 'recurring',
          'fresh': false,
          'over': false,
          'retro': false,
          'moves': {'dated': 'clone', 'recurring': 'same', 'tbd': 'group'},
          'cadences': const [],
        },
      );
      await _openWhen(tester, svc);

      // The night is called off: the server's next one is a month on.
      svc.buildMap = {...svc.buildMap, 'lifecycle_next': _day(38)};
      await tester.tap(find.text('Save'));
      await _settle(tester);

      expect(svc.whens.where((w) => w['next_date'] != null), isEmpty,
          reason: 'the host never picked a day – the old one went back on');
      // The save's own snackbar.
      await tester.pump(const Duration(seconds: 10));
    });

    // WALK (Sep 23 2026): "One day · Saturday, Oct 10" stayed on the kind
    // card after another day was picked below it.
    testWidgets('the kind card follows the day picked below it', (tester) async {
      final saved = _day(20);
      final picked = DateTime.now().add(const Duration(days: 3));
      final svc = _ShapeSvc(
        buildMap: {
          'id': 1,
          'lifecycle': 'dated',
          'lifecycle_param': saved,
          'lifecycle_next': saved,
          'lifecycle_label': longDay(saved),
        },
        options: {
          'shape': 'dated',
          'fresh': false,
          'over': false,
          'retro': false,
          'moves': {'dated': 'same', 'recurring': 'in_place', 'tbd': 'group'},
          'cadences': const [],
        },
      );
      await _openWhen(tester, svc);
      expect(find.text(longDay(saved)), findsWidgets, reason: 'reached the kind card');

      // The date is a value row since Sep 27 2026.
      await tester.tap(find.byKey(const ValueKey('when-date')));
      await _settle(tester);
      // The picker's typed-date mode: the calendar grid may not show the day.
      await tester.tap(find.byIcon(Icons.edit_outlined).last);
      await _settle(tester);
      await tester.enterText(
        find.byType(TextField).last,
        '${picked.month.toString().padLeft(2, '0')}/${picked.day.toString().padLeft(2, '0')}/${picked.year}',
      );
      await tester.tap(find.text('OK'));
      await _settle(tester);

      expect(find.text(longDay(isoDay(picked))), findsWidgets);
      expect(find.text(longDay(saved)), findsNothing, reason: 'the saved day still showed');
    });

    testWidgets('a co-host sees what the event is and no moves', (
      tester,
    ) async {
      final day = _day(-4);
      final svc =
          _ShapeSvc(
              buildMap: {
                'id': 1,
                'lifecycle': 'dated',
                'lifecycle_param': day,
                'lifecycle_next': day,
              },
              options: _pastDated(),
            )
            ..isOwner = false
            ..capabilityContext = {'is_host': true};
      await _openWhen(tester, svc);

      expect(find.text('One day'), findsOneWidget);
      expect(find.text('Make it repeat'), findsNothing);
      expect(find.text('Run it again, day to be picked'), findsNothing);
    });
  });

  group('fact chips · When sheet', () {
    Future<void> openSheet(
      WidgetTester tester,
      Map<String, dynamic>? options, {
      String value = '2026-10-03',
    }) async {
      await _pump(
        tester,
        Material(
          child: SetupFactsBlock(
            facts: [
              {
                'key': 'when',
                'kind': 'when',
                'shape': 'dated',
                'value': value,
                'label': 'The day',
              },
            ],
            onEdit: (_, _) async {},
            allowShapeChange: false,
            loadShapeOptions: () async => options,
          ),
        ),
        size: const Size(390, 844),
      );
      await tester.tap(find.text('The day'));
      await _settle(tester);
      expect(find.text('When'), findsOneWidget);
    }

    testWidgets('a fresh event offers every shape', (tester) async {
      await openSheet(tester, {
        'shape': 'dated',
        'fresh': true,
        'over': false,
        'retro': false,
        'moves': {
          'dated': 'same',
          'recurring': 'in_place',
          'tbd': 'group',
        },
        'cadences': const [],
      });
      expect(find.text('One day'), findsOneWidget);
      expect(find.text('It repeats'), findsOneWidget);
      expect(find.text('The group picks'), findsOneWidget);
    });

    testWidgets(
      'an event people know keeps the day and the vote, and points to Settings for repeats',
      (tester) async {
        await openSheet(tester, {
          'shape': 'dated',
          'fresh': false,
          'over': false,
          'retro': false,
          'moves': {
            'dated': 'same',
            'recurring': 'in_place',
            'tbd': 'group',
          },
          'cadences': const [],
        });
        expect(find.text('One day'), findsOneWidget);
        expect(find.text('The group picks'), findsOneWidget);
        expect(find.text('It repeats'), findsNothing);
        expect(
          find.text('To make it a regular thing, open Settings, under When.'),
          findsOneWidget,
        );
      },
    );

    testWidgets('a past day does not move from the chip', (tester) async {
      await openSheet(tester, _pastDated(), value: _day(-4));
      expect(find.textContaining('That day already happened'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
    });

    testWidgets('with no answer the flag still decides', (tester) async {
      await openSheet(tester, null);
      expect(find.text('It repeats'), findsNothing);
      expect(find.text('Save'), findsOneWidget);
    });
  });
}
