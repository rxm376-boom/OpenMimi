// MULTIDAY-PLAN §4 and §5, on the device: "Which days?" day chips on the
// RSVP card, and a DatePoll candidate that is a weekend rather than a day.
// Real fonts, at the smallest device width and at iOS's largest text (3.1x),
// because a chip row or a range label that cannot hold there is the defect
// this suite exists to catch. Each test also pins what the tap SENDS – the
// days threaded through were dropped once before, for transport, for weeks.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

import 'support/real_fonts.dart';

typedef _Sent = List<(String, Map<String, dynamic>)>;

final _where = <String>[];

/// Nothing overflowed or threw; on failure, says where.
void _holds(WidgetTester tester) {
  final ex = tester.takeException();
  expect(ex, isNull, reason: 'at ${_where.join(', ')}');
}

Future<_Sent> _pump(
  WidgetTester tester,
  Map<String, dynamic> node,
  Map<String, dynamic> state, {
  Size size = const Size(320, 1600),
  double scale = 3.1,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final sent = <(String, Map<String, dynamic>)>[];
  // Keep WHERE each layout error came from, so a failure names the line.
  _where.clear();
  final orig = FlutterError.onError;
  FlutterError.onError = (details) {
    final m = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(details.toString());
    _where.add(m?.group(0) ?? '${details.exception}');
    orig?.call(details);
  };
  addTearDown(() => FlutterError.onError = orig);
  await tester.pumpWidget(
    MaterialApp(
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: nav!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [node],
              },
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (id, payload) => sent.add((id, payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{})),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return sent;
}

Map<String, dynamic> _rsvp({List<int>? mine, String? status, bool asked = true, String? label}) => {
      'open': true,
      'counts': {'going': 3, 'maybe': 0, 'no': 0, 'headcount': 4},
      'going': const [],
      'maybe': const [],
      'no': const [],
      'mine': status == null ? null : {'status': status, 'plus_ones': 0, 'note': ''},
      'days': {
        'asked': asked,
        'label': label ?? 'Which days?',
        'days': [
          {'n': 1, 'date': '2026-10-02', 'label': 'Fri 2', 'going': 3, 'headcount': 4},
          {'n': 2, 'date': '2026-10-03', 'label': 'Sat 3', 'going': 3, 'headcount': 4},
          {'n': 3, 'date': '2026-10-04', 'label': 'Sun 4', 'going': 1, 'headcount': 1},
        ],
        'line': '4 on Fri 2 · 4 on Sat 3 · 1 on Sun 4',
        'mine': mine,
        'people': const [],
      },
    };

void main() {
  setUpAll(loadRealFonts);

  group('"Which days?" on the RSVP card', () {
    // DAYS-AND-SLOTS-PLAN §A2: a day at its own limit is a place in line,
    // never a seat – shown full, off by default, and waited for on a tap.
    Map<String, dynamic> fullSat() {
      final r = _rsvp();
      final days = Map<String, dynamic>.from(r['days'] as Map);
      days['days'] = [
        for (final d in (days['days'] as List))
          if ((d as Map)['n'] == 2) {...d, 'capacity': 4, 'left': 0, 'full': true} else d,
      ];
      return {...r, 'days': days, 'waitlist': {'collection': '__rsvp_waitlist__', 'count': 0, 'mine': null, 'rows': const []}};
    }

    testWidgets('a full day: off by default, waited for on a tap, and the wait rides the answer', (tester) async {
      final sent = await _pump(tester, {'type': 'Rsvp'}, {r'$rsvp': fullSat()}, size: const Size(390, 1600), scale: 1.0);
      await tester.tap(find.text('Going'));
      await tester.pump();

      expect(find.text('Sat 3 · full'), findsOneWidget);
      final full = tester.widget<FilterChip>(find.byKey(const ValueKey('rsvp-day-full-2')));
      expect(full.selected, isFalse);

      await tester.tap(find.byKey(const ValueKey('rsvp-day-full-2')));
      await tester.pump();
      expect(find.text('Sat 3 · wait for a spot'), findsOneWidget);
      expect(find.textContaining("You'll go on the waitlist for Sat 3"), findsOneWidget);

      await tester.ensureVisible(find.text("I'm in"));
      await tester.tap(find.text("I'm in"));
      await tester.pump();

      final set = sent.where((s) => s.$1 == '__rsvp_set__').toList();
      expect(set.single.$2['days'], [1, 3]);
      final wait = sent.where((s) => s.$1 == '__waitlist_join__').toList();
      expect(wait.single.$2['days'], [2]);
      _holds(tester);
    });

    testWidgets('only the full day wanted: a place in line and no seat', (tester) async {
      final sent = await _pump(tester, {'type': 'Rsvp'}, {r'$rsvp': fullSat()}, size: const Size(390, 1600), scale: 1.0);
      await tester.tap(find.text('Going'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('rsvp-day-full-2')));
      await tester.pump();
      for (final d in ['Fri 2', 'Sun 4']) {
        await tester.ensureVisible(find.widgetWithText(FilterChip, d));
        await tester.tap(find.widgetWithText(FilterChip, d));
        await tester.pump();
      }
      await tester.ensureVisible(find.text("I'm in"));
      await tester.tap(find.text("I'm in"));
      await tester.pump();

      expect(sent.where((s) => s.$1 == '__rsvp_set__'), isEmpty);
      expect(sent.where((s) => s.$1 == '__waitlist_join__').single.$2['days'], [2]);
    });

    testWidgets('Going opens the day chips, all on; a day comes off and rides the answer', (tester) async {
      final sent = await _pump(tester, {'type': 'Rsvp', 'title': 'Coming?'}, {r'$rsvp': _rsvp()});
      _holds(tester);

      await tester.tap(find.text('Going'));
      await tester.pump();
      _holds(tester);

      expect(find.text('Which days?'), findsOneWidget);
      for (final d in ['Fri 2', 'Sat 3', 'Sun 4']) {
        final chip = tester.widget<FilterChip>(find.ancestor(of: find.text(d), matching: find.byType(FilterChip)));
        expect(chip.selected, isTrue, reason: '$d is on by default – the default is the whole event');
      }

      await tester.ensureVisible(find.text('Sat 3'));
      await tester.tap(find.widgetWithText(FilterChip, 'Sat 3'));
      await tester.pump();
      await tester.ensureVisible(find.text("I'm in"));
      await tester.tap(find.text("I'm in"));
      await tester.pump();

      final set = sent.where((s) => s.$1 == '__rsvp_set__').toList();
      expect(set, hasLength(1));
      expect(set.single.$2['status'], 'going');
      expect(set.single.$2['days'], [1, 3]);
      _holds(tester);
    });

    testWidgets('somebody going sees their days on their own line; Edit reopens the chips with their pick', (tester) async {
      final sent = await _pump(tester, {'type': 'Rsvp'}, {r'$rsvp': _rsvp(mine: [1, 2], status: 'going')});
      _holds(tester);
      expect(find.textContaining('You: Going · Fri 2, Sat 3'), findsOneWidget);
      expect(find.byType(FilterChip), findsNothing);

      await tester.ensureVisible(find.text('Edit'));
      await tester.tap(find.text('Edit'));
      await tester.pump();
      _holds(tester);
      bool on(String d) =>
          tester.widget<FilterChip>(find.ancestor(of: find.text(d), matching: find.byType(FilterChip))).selected;
      expect([on('Fri 2'), on('Sat 3'), on('Sun 4')], [true, true, false]);

      await tester.ensureVisible(find.text('Sun 4'));
      await tester.tap(find.widgetWithText(FilterChip, 'Sun 4'));
      await tester.pump();
      await tester.ensureVisible(find.text("I'm in"));
      await tester.tap(find.text("I'm in"));
      await tester.pump();

      final set = sent.where((s) => s.$1 == '__rsvp_set__').toList();
      expect(set.single.$2['days'], [1, 2, 3]);
    });

    testWidgets('the last day cannot come off – none of the days is a "no"', (tester) async {
      await _pump(tester, {'type': 'Rsvp'}, {r'$rsvp': _rsvp(mine: [2], status: 'going')});
      await tester.ensureVisible(find.text('Edit'));
      await tester.tap(find.text('Edit'));
      await tester.pump();
      final sat = find.ancestor(of: find.text('Sat 3'), matching: find.byType(FilterChip));
      expect(tester.widget<FilterChip>(sat).selected, isTrue);

      await tester.ensureVisible(find.text('Sat 3'));
      await tester.tap(find.widgetWithText(FilterChip, 'Sat 3'));
      await tester.pump();
      expect(tester.widget<FilterChip>(sat).selected, isTrue);
    });

    testWidgets('the host\'s own words head the chips, and the per-day counts show to everyone', (tester) async {
      await _pump(tester, {'type': 'Rsvp'}, {r'$rsvp': _rsvp(label: 'Which nights are you in?')});
      expect(find.text('4 on Fri 2 · 4 on Sat 3 · 1 on Sun 4'), findsOneWidget);
      await tester.tap(find.text('Going'));
      await tester.pump();
      expect(find.text('Which nights are you in?'), findsOneWidget);
      expect(find.text('Which days?'), findsNothing);
      _holds(tester);
    });

    testWidgets('not asked (one day, or the prop off): no chips, no line, and Maybe never carries days', (tester) async {
      final sent = await _pump(tester, {'type': 'Rsvp'}, {r'$rsvp': _rsvp(asked: false)});
      expect(find.text('Which days?'), findsNothing);
      expect(find.byType(FilterChip), findsNothing);
      expect(find.textContaining('on Fri 2'), findsNothing);

      await tester.tap(find.text('Maybe'));
      await tester.pump();
      final set = sent.where((s) => s.$1 == '__rsvp_set__').toList();
      expect(set.single.$2.containsKey('days'), isFalse);
    });
  });

  group('a DatePoll weekend', () {
    Map<String, dynamic> poll() => {
          'type': 'DatePoll',
          'collection': 'date_votes',
          'options': ['2026-10-09', '2026-10-02/2026-10-04', '2026-10-30/2026-11-01', '2026-10-01/2026-12-30', 'soon'],
        };

    testWidgets('a range reads like a day with both ends, votes like any option, and an over-long one is not offered', (tester) async {
      final sent = await _pump(tester, poll(), {r'$state': {'date_votes': const []}});
      _holds(tester);

      expect(find.text('Fri – Sun · Oct 2 – 4'), findsOneWidget);
      expect(find.text('Fri – Sun · Oct 30 – Nov 1'), findsOneWidget);
      expect(find.text('Fri · Oct 9'), findsOneWidget);
      // 91 days is past the platform's ceiling, and "soon" is not a date.
      expect(find.textContaining('Dec'), findsNothing);
      expect(find.text('soon'), findsNothing);
      expect(find.text('Tap to vote – you can pick more than one.'), findsOneWidget);

      await tester.tap(find.text('Fri – Sun · Oct 2 – 4'));
      await tester.pump();
      final vote = sent.where((s) => s.$1 == '__date_poll_vote__').toList();
      expect(vote.single.$2['date'], '2026-10-02/2026-10-04');
      expect(vote.single.$2['on'], isTrue);
    });

    testWidgets('a vote on a range counts on the range row', (tester) async {
      await _pump(tester, poll(), {
        r'$state': {
          'date_votes': [
            {'date': '2026-10-02/2026-10-04', 'name': 'Ana', 'mine': false},
            {'date': '2026-10-02/2026-10-04', 'name': 'Bo', 'mine': true},
          ],
        },
      });
      expect(find.text('2'), findsOneWidget);
      // Ours is the ticked row.
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      _holds(tester);
    });

    testWidgets('the host\'s rows, with Lock in beside each range, hold at 320px and 3.1x', (tester) async {
      await _pump(tester, poll(), {r'$state': {'date_votes': const []}, r'$context': {'is_host': true}});
      _holds(tester);
      expect(find.text('Lock in'), findsNWidgets(3));
    });

    testWidgets('the host\'s lock-in on a range says how many days it makes, and sends the range', (tester) async {
      final sent = await _pump(tester, poll(), {r'$state': {'date_votes': const []}, r'$context': {'is_host': true, 'is_owner': true}},
          size: const Size(390, 1600), scale: 1.0);
      final lock = find.text('Lock in');
      expect(lock, findsWidgets);
      // Rows are sorted: the Oct 2 weekend is first.
      await tester.tap(lock.first);
      await tester.pumpAndSettle();
      expect(find.text('Lock in these dates?'), findsOneWidget);
      expect(find.textContaining('3-day event, Fri – Sun · Oct 2 – 4'), findsOneWidget);
      await tester.tap(find.text('Lock it in'));
      await tester.pumpAndSettle();
      final locked = sent.where((s) => s.$1 == '__date_poll_lock__').toList();
      expect(locked.single.$2['date'], '2026-10-02/2026-10-04');
    });
  });
}
