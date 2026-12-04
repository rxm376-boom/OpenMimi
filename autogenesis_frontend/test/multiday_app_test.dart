// MULTIDAY-PLAN — THE APP'S HALF OF EVENTS THAT RUN SEVERAL DAYS.
//
// The server projects the span (`last_day`, `span_day`, `range_label`,
// `over`) and the app reads it. These pin every surface that used to compare
// the START date with today, which is how a Fri–Sun weekend away left the
// home rail on Saturday, read "Yesterday" on its own page, and locked its
// date as a day gone by while everybody was still at the lake.
//
// Each rail test carries its own NEGATIVE CONTROL: the same row WITHOUT the
// server's answer reads the old way, so a green run means the new field is
// what moved the row – not that the rail failed to draw it.
//
// Run: `flutter test test/multiday_app_test.dart`

import 'support/backend_source.dart';
import 'dart:io';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/models/template.dart';
import 'package:autogenesis_frontend/models/user_profile.dart';
import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/event_context.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/create_app_dialog.dart';
import 'package:autogenesis_frontend/ui/event_rail.dart';
import 'package:autogenesis_frontend/ui/memories_grid.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';
import 'package:autogenesis_frontend/widgets/setup_facts_block.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

// ── days ────────────────────────────────────────────────────────────────────

DateTime _dayFrom(int offset) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day + offset);
}

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _day(int offset) => _iso(_dayFrom(offset));

String _pretty(DateTime d) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${days[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
}

/// A rail row as `build_summary` sends it. `status: ready` is load-bearing:
/// without it the row is an in-flight build and never meets the date rules.
Build _row(int id, String title, Map<String, dynamic> extra) => Build.fromJson({
      'id': id,
      'title': title,
      'role': 'owner',
      'status': 'ready',
      ...extra,
    });

/// A Fri–Sun weekend (three days) that started [startedDaysAgo] days ago, as
/// the server projects it on the viewer's today. `withServer: false` drops
/// the four span fields – the payload an older server sent.
Build _weekend({required int startedDaysAgo, bool withServer = true, String title = 'Lake Weekend'}) {
  final first = _dayFrom(-startedDaysAgo);
  final last = _dayFrom(-startedDaysAgo + 2);
  final n = startedDaysAgo + 1;
  final inSpan = n >= 1 && n <= 3;
  return _row(1, title, {
    'lifecycle': 'dated',
    'lifecycle_param': _iso(first),
    'lifecycle_next': _iso(first),
    'lifecycle_end': _iso(last),
    'start_time': '17:00',
    if (withServer) ...{
      'last_day': _iso(last),
      'span_day': inSpan ? [n, 3] : null,
      'range_label': '${_pretty(first)} – ${_pretty(last)}',
      'over': n > 3,
    },
  });
}

Future<void> _pumpRail(WidgetTester tester, List<Build> builds, {Size size = const Size(390, 1400), double scale = 1}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    builder: (ctx, nav) => MediaQuery(
      data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
      child: nav!,
    ),
    home: Scaffold(
      body: EventRail(builds: builds, onOpen: (_) {}, onCreate: () {}, showCreate: false),
    ),
  ));
  await tester.pump();
}

// ── the event's own service, for Settings and the renderer ──────────────────

class _WhenSvc extends BuildChannelService {
  _WhenSvc({required this.buildMap}) : super(socketClient: SocketClient.guest('multiday'), buildId: 1) {
    isOwner = true;
  }

  Map<String, dynamic> buildMap;
  final whens = <Map<String, String?>>[];
  final facts = <Map<String, dynamic>>[];

  @override
  Map<String, dynamic>? get build => buildMap;

  @override
  Map<String, dynamic>? get ast => const <String, dynamic>{};

  @override
  Map<String, dynamic> get eventDetails => const {'start_time': '17:00'};

  @override
  bool get isCancelled => false;

  @override
  String? get cancelledReason => null;

  @override
  String? get icsUrl => null;

  @override
  Future<Map<String, dynamic>?> shapeOptions() async => {
        'shape': 'dated',
        'fresh': true,
        'over': false,
        'retro': false,
        'moves': {'dated': 'same', 'recurring': 'in_place', 'tbd': 'group'},
        'cadences': const [],
      };

  @override
  Future<String?> setWhen({String? date, String? cadence, String? nextDate, String? endsOn, String? deadline, bool stage = false}) async {
    whens.add({'date': date, 'cadence': cadence, 'next_date': nextDate, 'ends_on': endsOn, 'deadline': deadline});
    return null;
  }

  @override
  Future<Map<String, dynamic>> applyFactChange(
    Map<String, dynamic> change, {
    Future<bool> Function(String kind, int votes)? confirmVoteRemoval,
    String door = 'settings',
    bool stage = false,
  }) async {
    facts.add(change);
    return const {'ok': true};
  }

  @override
  Future<String?> setEventDetails(Map<String, dynamic> details, {String? door, bool stage = false}) async => null;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _openWhen(WidgetTester tester, _WhenSvc svc, {Size size = const Size(390, 2400), double scale = 1}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    builder: (ctx, nav) => MediaQuery(
      data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
      child: nav!,
    ),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => Center(
          child: TextButton(
            onPressed: () => showEventSettingsSection(ctx, svc, EventSettingsSection.when),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.tap(find.text('open'));
  await _settle(tester);
  expect(find.text('How often'), findsOneWidget, reason: 'reached the When page');
}

Future<void> _tapShown(WidgetTester tester, Finder f) async {
  expect(f, findsWidgets);
  await tester.ensureVisible(f.last);
  await tester.pump();
  await tester.tap(f.last, warnIfMissed: false);
  await _settle(tester);
}

// ── the page's NextUp ───────────────────────────────────────────────────────

Future<void> _pumpNextUp(WidgetTester tester, Map<String, dynamic> event) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: const {
            'ui': {
              'type': 'Page',
              'children': [
                {'type': 'NextUp', 'nid': 'n1', 'title': 'The weekend'},
              ],
            },
          },
          state: {
            r'$context': {'event': event},
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          onAction: (_, __) {},
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  // ── the one rule ──────────────────────────────────────────────────────────

  group('Build.hasHappened reads the platform', () {
    test('day two of a weekend is not over, and the day after the last is', () {
      expect(_weekend(startedDaysAgo: 1).hasHappened(), isFalse);
      expect(_weekend(startedDaysAgo: 2).hasHappened(), isFalse, reason: 'the last day is still today');
      expect(_weekend(startedDaysAgo: 3).hasHappened(), isTrue);
    });

    test('NEGATIVE CONTROL: without the server answer, day two reads the old way', () {
      // This is the defect the pass removes; it must still be what an old
      // payload gets, or the test above would pass for the wrong reason.
      expect(_weekend(startedDaysAgo: 1, withServer: false).hasHappened(), isTrue);
    });

    test("the device's own day holds tonight's dinner when the server's day has turned", () {
      // West of Greenwich the server's UTC day turns in the evening, so it
      // can already say `over` on the day itself.
      final dinner = _row(2, 'Dinner', {
        'lifecycle': 'dated',
        'lifecycle_next': _day(0),
        'over': true,
      });
      expect(dinner.hasHappened(), isFalse);
      expect(dinner.isOnToday(), isTrue);
    });

    test('a one-day event is unchanged either way', () {
      final yesterday = _row(3, 'Party', {'lifecycle': 'dated', 'lifecycle_next': _day(-1), 'over': true});
      final today = _row(4, 'Party', {'lifecycle': 'dated', 'lifecycle_next': _day(0), 'over': false});
      final tomorrow = _row(5, 'Party', {'lifecycle': 'dated', 'lifecycle_next': _day(1), 'over': false});
      expect(yesterday.hasHappened(), isTrue);
      expect(today.hasHappened(), isFalse);
      expect(today.isOnToday(), isTrue);
      expect(tomorrow.isOnToday(), isFalse);
    });

    test('the memories wall follows the same rule', () {
      expect(_weekend(startedDaysAgo: 1).inMemories(), isFalse);
      expect(_weekend(startedDaysAgo: 4).inMemories(), isTrue);
    });

    test('the span fields parse, and a malformed span_day is no count at all', () {
      final b = _weekend(startedDaysAgo: 1);
      expect(b.isMultiDay, isTrue);
      expect(b.spanDayNumber, 2);
      expect(b.spanDayCount, 3);
      final bad = _row(6, 'x', {'lifecycle': 'dated', 'lifecycle_next': _day(0), 'span_day': ['2', 3]});
      expect(bad.spanDay, isNull);
    });
  });

  // ── the home rail ─────────────────────────────────────────────────────────

  group('the home rail', () {
    // One event on the rail is the LEAD card (draft A, Sep 24 2026), which
    // says its day above its title – "Today" – where a row of the Later card
    // would say TODAY in its date block.
    testWidgets('a Fri–Sun weekend sits under TODAY on Saturday, saying Day 2 of 3', (tester) async {
      await _pumpRail(tester, [_weekend(startedDaysAgo: 1)]);

      expect(find.text('Lake Weekend'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
      final first = _dayFrom(-1);
      final last = _dayFrom(1);
      final range = MemoriesGrid.shortRange(first, last, weekdays: true);
      // The count leads, then the range; the first day's clock is gone on
      // day two.
      expect(find.text('Day 2 of 3 · $range'), findsOneWidget);
      expect(find.textContaining('5:00'), findsNothing);
    });

    testWidgets('NEGATIVE CONTROL: the same weekend without the server answer leaves the rail', (tester) async {
      await _pumpRail(tester, [_weekend(startedDaysAgo: 1, withServer: false)]);
      expect(find.text('Lake Weekend'), findsNothing);
      expect(find.text('Today'), findsNothing);
    });

    testWidgets('on its Sunday it is still under TODAY, as Day 3 of 3', (tester) async {
      await _pumpRail(tester, [_weekend(startedDaysAgo: 2)]);
      expect(find.text('Today'), findsOneWidget);
      expect(find.textContaining('Day 3 of 3'), findsOneWidget);
    });

    testWidgets('after Sunday it drops behind the memories door, by `over`', (tester) async {
      await _pumpRail(tester, [_weekend(startedDaysAgo: 3)]);
      expect(find.text('Lake Weekend'), findsNothing);
    });

    testWidgets('before it starts it sits on its first day with the range and the clock', (tester) async {
      final first = _dayFrom(5);
      final last = _dayFrom(7);
      await _pumpRail(tester, [
        _row(1, 'Lake Weekend', {
          'lifecycle': 'dated',
          'lifecycle_next': _iso(first),
          'last_day': _iso(last),
          'range_label': '${_pretty(first)} – ${_pretty(last)}',
          'over': false,
          'start_time': '17:00',
        }),
      ]);
      expect(find.text('Today'), findsNothing);
      expect(find.textContaining(MemoriesGrid.shortRange(first, last, weekdays: true)), findsOneWidget);
      expect(find.textContaining('Day '), findsNothing);
    });

    testWidgets('a one-day event today still reads as it always did', (tester) async {
      await _pumpRail(tester, [
        _row(1, 'Taco Night', {'lifecycle': 'dated', 'lifecycle_next': _day(0), 'over': false, 'start_time': '19:30'}),
      ]);
      expect(find.text('Today'), findsOneWidget);
      expect(find.textContaining('7:30'), findsOneWidget);
      expect(find.textContaining('Day '), findsNothing);
    });

    testWidgets('mid-span at 320 px and 3.1x text draws without an overflow', (tester) async {
      await _pumpRail(tester, [_weekend(startedDaysAgo: 1, title: 'Lake weekend at the cabin with everyone from school')],
          size: const Size(320, 1400), scale: 3.1);
      expect(tester.takeException(), isNull);
      expect(find.text('Today'), findsOneWidget);
    });
  });

  // ── the memories wall ─────────────────────────────────────────────────────

  group('the memories wall label', () {
    test('a weekend is its range, a night is its day', () {
      final first = DateTime(2026, 10, 3);
      expect(MemoriesGrid.shortRange(first, DateTime(2026, 10, 5)), '3–5 Oct');
      expect(MemoriesGrid.shortRange(DateTime(2026, 9, 30), DateTime(2026, 10, 2)), '30 Sep – 2 Oct');
      expect(MemoriesGrid.shortRange(first, DateTime(2026, 10, 5), weekdays: true), 'Sat 3 – Mon 5 Oct');
      final weekend = _row(1, 'x', {
        'lifecycle': 'dated',
        'lifecycle_next': '2026-10-03',
        'last_day': '2026-10-05',
        'over': true,
      });
      expect(MemoriesGrid.tileDay(weekend), '3–5 Oct');
      final night = _row(2, 'x', {'lifecycle': 'dated', 'lifecycle_next': '2026-10-03', 'over': true});
      expect(MemoriesGrid.tileDay(night), '3 Oct');
    });
  });

  // ── $context.event ────────────────────────────────────────────────────────

  group(r'$context.event twin', () {
    test('end_date and days mirror the server', () {
      final several = eventContextFrom(build: {
        'lifecycle': 'dated',
        'lifecycle_next': '2026-10-03',
        'lifecycle_param': '2026-10-03',
        'last_day': '2026-10-05',
      });
      expect(several['end_date'], '2026-10-05');
      expect(several['days'], 3);

      final one = eventContextFrom(build: {'lifecycle': 'dated', 'lifecycle_next': '2026-10-03'});
      expect(one['end_date'], '');
      expect(one['days'], 1);

      // No date at all: the server's `span_length || 1`.
      expect(eventContextFrom(build: {'lifecycle': 'tbd'})['days'], 1);
      // Across a daylight-saving change (Europe and the US both move in
      // that window): still counted as calendar days.
      expect(spanDays('2026-10-24', '2026-11-02'), 10);
    });

    test("every key the server's for_build projects is one the client projects", () {
      // The server's own drift guard (event_context_test.exs) runs this from
      // the other side under `mix test`; this is the half the app can run.
      final src = File('$backendSourceRoot/lib/autogenesis/event_context.ex');
      if (!src.existsSync()) {
        markTestSkipped('server source not beside the app');
        return;
      }
      final text = src.readAsStringSync();
      final start = text.indexOf('def for_build(%{} = build, viewer_key) do');
      expect(start, greaterThan(0), reason: 'found for_build');
      final rest = text.substring(start);
      final end = rest.indexOf(RegExp(r'\n  defp? ', multiLine: true), 10);
      final body = end > 0 ? rest.substring(0, end) : rest;
      final server = RegExp(r'^\s*"([a-z_]+)" =>', multiLine: true).allMatches(body).map((m) => m.group(1)!).toSet();

      // The declared lists, which the server's keys_test holds against the map.
      final lists = RegExp(r'@(declared|gated)_keys ~w\(([^)]*)\)').allMatches(text);
      for (final m in lists) {
        server.addAll(m.group(2)!.split(RegExp(r'\s+')).where((k) => k.isNotEmpty));
      }

      expect(server, containsAll(['end_date', 'days', 'date', 'title']), reason: 'the scan read the server');
      final client = eventContextFrom(build: const {}).keys.toSet();
      expect(server.difference(client), isEmpty);
    });
  });

  // ── the page's NextUp ─────────────────────────────────────────────────────

  group('NextUp', () {
    testWidgets('mid-span says Day 2 of 3 and the range, never Yesterday', (tester) async {
      final first = _dayFrom(-1);
      final last = _dayFrom(1);
      await _pumpNextUp(tester, {
        'date': _iso(first),
        'end_date': _iso(last),
        'days': 3,
        'lifecycle': 'dated',
        'start_time': '17:00',
      });
      expect(find.text('Day 2 of 3'), findsOneWidget);
      expect(find.text('Yesterday'), findsNothing);
      expect(find.text('${_pretty(first)} – ${_pretty(last)}'), findsOneWidget);
    });

    testWidgets('after the last day it says when it ended', (tester) async {
      await _pumpNextUp(tester, {
        'date': _day(-4),
        'end_date': _day(-2),
        'days': 3,
        'lifecycle': 'dated',
      });
      expect(find.text('Ended 2 days ago'), findsOneWidget);
    });

    testWidgets('before it, it counts down to the first day', (tester) async {
      await _pumpNextUp(tester, {
        'date': _day(3),
        'end_date': _day(5),
        'days': 3,
        'lifecycle': 'dated',
      });
      expect(find.text('In 3 days'), findsOneWidget);
    });

    testWidgets('NEGATIVE CONTROL: a one-day event yesterday still says Yesterday', (tester) async {
      await _pumpNextUp(tester, {'date': _day(-1), 'end_date': '', 'days': 1, 'lifecycle': 'dated'});
      expect(find.text('Yesterday'), findsOneWidget);
    });
  });

  // ── Settings → When ───────────────────────────────────────────────────────

  group('Settings · When · Last day', () {
    testWidgets('a one-day event sets a last day and Save sends ends_on', (tester) async {
      final first = _dayFrom(10);
      final svc = _WhenSvc(buildMap: {
        'id': 1,
        'lifecycle': 'dated',
        'lifecycle_param': _iso(first),
        'lifecycle_next': _iso(first),
        'last_day': null,
        'over': false,
      });
      await _openWhen(tester, svc);

      await _tapShown(tester, find.byKey(const ValueKey('when-last-day')));
      expect(find.byType(DatePickerDialog), findsOneWidget, reason: 'the last-day picker opened');
      await _tapShown(tester, find.text('OK'));

      final last = DateTime(first.year, first.month, first.day + 2);
      expect(find.text('Last day · ${_pretty(last)}'), findsOneWidget);
      expect(find.textContaining('Runs 3 days'), findsOneWidget);

      await _tapShown(tester, find.text('Save'));
      expect(svc.facts, isEmpty, reason: 'the first day did not move');
      expect(svc.whens.single['ends_on'], _iso(last));
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a weekend shows its last day and Just one day clears it', (tester) async {
      final first = _dayFrom(10);
      final last = _dayFrom(12);
      final svc = _WhenSvc(buildMap: {
        'id': 1,
        'lifecycle': 'dated',
        'lifecycle_param': _iso(first),
        'lifecycle_next': _iso(first),
        'lifecycle_end': _iso(last),
        'last_day': _iso(last),
        'range_label': '${_pretty(first)} – ${_pretty(last)}',
        'over': false,
      });
      await _openWhen(tester, svc);
      expect(find.text('Last day · ${_pretty(last)}'), findsOneWidget);

      await _tapShown(tester, find.byTooltip('Just one day'));
      expect(find.text('Last day · Just one day'), findsOneWidget);
      await _tapShown(tester, find.text('Save'));
      expect(svc.whens.single['ends_on'], '');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('an unchanged weekend saves no end at all', (tester) async {
      final first = _dayFrom(10);
      final last = _dayFrom(12);
      final svc = _WhenSvc(buildMap: {
        'id': 1,
        'lifecycle': 'dated',
        'lifecycle_param': _iso(first),
        'lifecycle_next': _iso(first),
        'last_day': _iso(last),
        'over': false,
      });
      await _openWhen(tester, svc);
      await _tapShown(tester, find.text('Save'));
      expect(svc.whens, isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('day two of a weekend is not locked as a day gone by', (tester) async {
      final first = _dayFrom(-1);
      final last = _dayFrom(1);
      final svc = _WhenSvc(buildMap: {
        'id': 1,
        'lifecycle': 'dated',
        'lifecycle_param': _iso(first),
        'lifecycle_next': _iso(first),
        'last_day': _iso(last),
        'span_day': [2, 3],
        'over': false,
      });
      await _openWhen(tester, svc);
      expect(find.textContaining('already happened'), findsNothing);
      expect(find.text('Last day · ${_pretty(last)}'), findsOneWidget);
    });

    testWidgets('the last-day row holds at 320 px and 3.1x text', (tester) async {
      final first = _dayFrom(10);
      final last = _dayFrom(12);
      final svc = _WhenSvc(buildMap: {
        'id': 1,
        'lifecycle': 'dated',
        'lifecycle_param': _iso(first),
        'lifecycle_next': _iso(first),
        'last_day': _iso(last),
        'over': false,
      });
      await _openWhen(tester, svc, size: const Size(320, 6000), scale: 3.1);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byTooltip('Just one day'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  // ── the wait screen's form ────────────────────────────────────────────────

  group('wait-screen form · Last day', () {
    // Rows as `SetupFacts.form/2` sends them.
    Map<String, dynamic> whenRow(String first) => {
          'key': 'when',
          'group': 'when',
          'kind': 'when',
          'shape': 'dated',
          'name': 'When',
          'value': first,
          'label': first,
          'prompt': 'Add a day',
        };
    Map<String, dynamic> dateRow(String key, String name, String prompt, {String? value, String? label}) => {
          'key': key,
          'group': 'when',
          'kind': 'date',
          'name': name,
          'prompt': prompt,
          'value': value,
          'label': label,
        };

    Future<List<(String, FactEdit)>> pumpForm(WidgetTester tester, List<Map<String, dynamic>> form) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 1400);
      addTearDown(tester.view.reset);
      final edits = <(String, FactEdit)>[];
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SetupFactsForm(form: form, onEdit: (key, edit) async => edits.add((key, edit))),
          ),
        ),
      ));
      await tester.pump();
      return edits;
    }

    testWidgets('picking a Last day saves the dated time shape with ends_on, not an RSVP deadline', (tester) async {
      final first = _dayFrom(10);
      final edits = await pumpForm(tester, [
        whenRow(_iso(first)),
        dateRow('last_day', 'Last day', 'One day'),
        dateRow('rsvp_by', 'RSVP by', 'No deadline'),
      ]);

      await _tapShown(tester, find.text('Last day'));
      await _tapShown(tester, find.text('Pick a day'));
      expect(find.byType(DatePickerDialog), findsOneWidget);
      // The picker offers two days after the first – a weekend.
      await _tapShown(tester, find.text('OK'));

      final last = DateTime(first.year, first.month, first.day + 2);
      expect(edits, hasLength(1));
      expect(edits.single.$1, 'last_day');
      expect(edits.single.$2.timeShape, {'lifecycle': 'dated', 'param': _iso(first), 'ends_on': _iso(last)});
      expect(edits.single.$2.details, isNull, reason: 'the RSVP deadline was not touched');
    });

    testWidgets('"One day" clears it', (tester) async {
      final first = _dayFrom(10);
      final last = _dayFrom(12);
      final edits = await pumpForm(tester, [
        whenRow(_iso(first)),
        dateRow('last_day', 'Last day', 'One day', value: _iso(last), label: 'Sun · 3 days'),
      ]);
      await _tapShown(tester, find.text('Last day'));
      await _tapShown(tester, find.text('One day'));
      expect(edits.single.$1, 'last_day');
      expect(edits.single.$2.clear, ['last_day']);
      expect(edits.single.$2.timeShape, isNull);
    });

    testWidgets('RSVP by still saves the RSVP deadline', (tester) async {
      final edits = await pumpForm(tester, [
        whenRow(_day(10)),
        dateRow('rsvp_by', 'RSVP by', 'No deadline'),
      ]);
      await _tapShown(tester, find.text('RSVP by'));
      await _tapShown(tester, find.text('Pick a day'));
      await _tapShown(tester, find.text('OK'));
      expect(edits.single.$2.details, {'rsvp_deadline': _day(7)});
    });

    testWidgets('a date row this app does not know saves nothing', (tester) async {
      // The old fallthrough: every unrecognised date row wrote rsvp_deadline.
      final edits = await pumpForm(tester, [
        whenRow(_day(10)),
        dateRow('some_new_day', 'Some new day', 'None yet'),
      ]);
      await _tapShown(tester, find.text('Some new day'));
      await _tapShown(tester, find.text('Pick a day'));
      await _tapShown(tester, find.text('OK'));
      expect(edits, isEmpty);
    });
  });

  // ── the create sheet ──────────────────────────────────────────────────────

  // THE SENTENCE SHEET ASKS NO WHEN (owner, Sep 26 2026): the chips came off
  // it, so "Several days" is the GALLERY lane's now – an occasion that does
  // not declare its own time, where the same chips and span row still are.
  group('create · Several days', () {
    FakeUserChannel user() => FakeUserChannel()
      ..profile = UserProfile(id: 1, email: 'host@example.com', username: 'host');

    AppTemplate occasion() => AppTemplate(
          slug: 'lake-weekend',
          title: 'Lake weekend',
          icon: '🏕️',
          description: 'A weekend away with the old crew – rides, rooms and a plan for each day.',
        );

    Future<Future<CreateAppRequest?> Function()> openCreate(WidgetTester tester, {Size size = const Size(390, 1600), double scale = 1, bool sentence = false}) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      CreateAppRequest? got;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        builder: (ctx, nav) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
          child: nav!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: TextButton(
                onPressed: () async {
                  got = await showDialog<CreateAppRequest>(
                    context: ctx,
                    builder: (_) => CreateAppDialog(svc: user(), onUseTemplate: (_) {}, detailsFor: sentence ? null : occasion()),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      return () async => got;
    }

    testWidgets('picks a first and a last day and sends the dated declaration with ends_on', (tester) async {
      final result = await openCreate(tester);
      await tester.pump();
      await tester.tap(find.text('open'));
      await _settle(tester);

      expect(find.text('Several days'), findsOneWidget, reason: 'the fourth chip is there');
      await _tapShown(tester, find.text('Several days'));
      // First day: the picker opens on its own and offers a week out.
      expect(find.byType(DatePickerDialog), findsOneWidget, reason: 'first-day picker');
      await _tapShown(tester, find.text('OK'));
      // …and walks straight on to the last day, two days after.
      expect(find.byType(DatePickerDialog), findsOneWidget, reason: 'last-day picker');
      await _tapShown(tester, find.text('OK'));

      final first = _dayFrom(7);
      final last = DateTime(first.year, first.month, first.day + 2);
      expect(find.text('From · ${first.month}/${first.day}/${first.year}'), findsOneWidget);
      expect(find.text('Until · ${last.month}/${last.day}/${last.year}'), findsOneWidget);

      await _tapShown(tester, find.text('Create event'));

      final req = await result();
      expect(req, isNotNull, reason: 'the sheet submitted');
      expect(req!.timeShape, {'lifecycle': 'dated', 'param': _iso(first), 'ends_on': _iso(last)});
      FunnelClient.instance.detach();
    });

    testWidgets('One day after Several days keeps the day and drops the last day', (tester) async {
      final result = await openCreate(tester);
      await tester.pump();
      await tester.tap(find.text('open'));
      await _settle(tester);

      await _tapShown(tester, find.text('Several days'));
      await _tapShown(tester, find.text('OK'));
      await _tapShown(tester, find.text('OK'));
      await _tapShown(tester, find.text('One day'));
      // One day opens its own picker; keep the day it already holds.
      await _tapShown(tester, find.text('OK'));

      await _tapShown(tester, find.text('Create event'));
      final req = await result();
      expect(req!.timeShape, {'lifecycle': 'dated', 'param': _day(7)});
      FunnelClient.instance.detach();
    });

    // What the sentence sheet is now: the box, an example with a day in it,
    // the line that says the when goes in the sentence – and nothing
    // declared, so intake reads it.
    testWidgets('the sentence sheet asks no When: the line says to put it in the sentence', (tester) async {
      final result = await openCreate(tester, sentence: true);
      await tester.pump();
      await tester.tap(find.text('open'));
      await _settle(tester);

      expect(find.text('Say what it is and when – Mimi fills in the rest.'), findsOneWidget);
      for (final chip in ['One day', 'Several days', 'Repeats']) {
        expect(find.text(chip), findsNothing, reason: '$chip is off the sentence sheet');
      }
      expect(find.textContaining('this Saturday at 7'), findsOneWidget, reason: 'the example carries a day');

      await tester.enterText(find.byType(TextField).first, 'Halloween party at mine on the 31st from 8');
      await tester.pump();
      await _tapShown(tester, find.byIcon(Icons.auto_awesome));
      final req = await result();
      expect(req, isNotNull);
      expect(req!.timeShape, isNull, reason: 'nothing declared – the sentence carries the when');
      expect(req.prompt, 'Halloween party at mine on the 31st from 8');
      FunnelClient.instance.detach();
    });

    testWidgets('the span row holds at 320 px and 3.1x text', (tester) async {
      // Flutter's OWN date picker header overflows at 3.1x on a 320 px
      // device (its `_DatePickerHeader`, not a Mimi layout – the One day
      // chip meets the same picker). Those reports are set aside by where
      // they come from; ANY other layout error fails the test.
      final ours = <String>[];
      final orig = FlutterError.onError;
      FlutterError.onError = (details) {
        // The deep form carries the render object's creator chain, which is
        // where the picker's own widgets are named.
        final text = details.toDiagnosticsNode().toStringDeep();
        if (text.contains('_DatePickerHeader') || text.contains('DatePickerDialog')) return;
        ours.add(text.split('\n').take(40).join('\n'));
      };
      addTearDown(() => FlutterError.onError = orig);

      await openCreate(tester, size: const Size(320, 4000), scale: 3.1);
      await tester.pump();
      await tester.tap(find.text('open'));
      await _settle(tester);
      await _tapShown(tester, find.text('Several days'));
      await _tapShown(tester, find.text('OK'));
      await _tapShown(tester, find.text('OK'));
      expect(find.byType(DatePickerDialog), findsNothing, reason: 'both pickers closed');
      expect(find.textContaining('Until '), findsOneWidget);
      await tester.ensureVisible(find.textContaining('Until '));
      await tester.pump();
      FlutterError.onError = orig;
      expect(ours, isEmpty, reason: ours.join('\n\n'));
      FunnelClient.instance.detach();
    });
  });
}
