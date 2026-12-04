// PLAY-IT-THROUGH-PLAN (Sep 21 2026) – "How your event runs". What these pin:
// each panel is drawn at ITS phase and ITS moment (not the device's), a
// notification is worded exactly as the server sent it and survives large
// text, and the surface's controls go back through Coming up's own door.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/renderer_clock.dart';
import 'package:autogenesis_frontend/renderer/state_resolver.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/device_notification.dart';
import 'package:autogenesis_frontend/widgets/play_it_through.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('run'), buildId: 7);

  final calls = <String>[];
  int reads = 0;

  /// What a re-read returns, when a test needs the run to have changed.
  Map<String, dynamic> Function()? next;

  @override
  Future<Map<String, dynamic>?> playRun({String door = 'edit_bar'}) async {
    reads++;
    calls.add('read:$door');
    return (next ?? _run)();
  }

  @override
  Future<String?> mimiIntent(String op, String key, {String? words, bool always = false, String? door, DateTime? at}) async {
    calls.add('intent:$op:$key');
    doors.add(door);
    return null;
  }

  final doors = <String?>[];

  /// Why a guest's copy differs from the host's (none: no Guest view).
  List<String> diffs = const [];

  @override
  List<String> get guestViewDifferences => diffs;
}

final _now = DateTime.utc(2026, 11, 2, 15);

String _iso(DateTime d) => d.toUtc().toIso8601String();

Map<String, dynamic> _run({bool calm = true}) => {
      'available': true,
      'event_name': 'Friendsgiving',
      'example_date': false,
      'made': '2026-11-02',
      'event_day': '2026-11-21',
      'last_day': null,
      'from': _iso(DateTime.utc(2026, 11, 2)),
      'to': _iso(DateTime.utc(2026, 11, 24, 23, 59)),
      'now': _iso(_now),
      'tabs': ['before', 'after'],
      'phases': [
        {'phase': 'before', 'from': '2026-11-02', 'to': '2026-11-20', 'label': 'Mon Nov 2 – Fri Nov 20'},
        {'phase': 'after', 'from': '2026-11-21', 'to': '2026-11-24', 'label': 'Sat Nov 21 – Tue Nov 24'},
      ],
      'items': [
        {
          'key': 'arc:d1:2026-11-21',
          'job': 'arc',
          'lane': 'guests',
          'state': 'planned',
          'title': 'Friendsgiving is tomorrow',
          'words': 'Friendsgiving is tomorrow!',
          'audience': 'everyone coming',
          'by': 'countdown',
          'at': _iso(DateTime.utc(2026, 11, 20, 10)),
          'label': 'Fri Nov 20, 10 AM',
          'changed': 'New words',
          'can': ['stop', 'edit'],
          'looks': {
            'push': {'title': 'Friendsgiving', 'body': 'Friendsgiving is tomorrow! 4 PM at 12 Maple St.'},
            'email': {'from': 'Mimi', 'subject': 'Friendsgiving: Friendsgiving is tomorrow!', 'preview': 'Friendsgiving is tomorrow!'},
            'as': 'Someone who\'s coming',
          },
        },
        {
          'key': 'you:arc:d1:2026-11-21',
          'job': 'heads_up',
          'lane': 'you',
          'state': 'planned',
          'title': 'Your heads-up',
          'words': 'Friendsgiving is tomorrow – blast a reminder?',
          'audience': 'you',
          'by': 'mimi',
          'at': _iso(DateTime.utc(2026, 11, 20, 10)),
          'label': 'Fri Nov 20, 10 AM',
          'can': [],
          'looks': {
            'push': {'title': 'Friendsgiving', 'body': 'Friendsgiving is tomorrow – blast a reminder?'},
          },
        },
        {
          'key': 'phase:after:2026-11-21',
          'lane': 'page',
          'state': 'planned',
          'title': 'The event switches to Memories',
          'at': _iso(DateTime.utc(2026, 11, 21)),
        },
      ],
      'gone': [],
      'if_only': [
        {'job': 'waitlist', 'when': 'A seat opens', 'then': 'Mimi asks you before letting the next person in'},
      ],
      'totals': {'guests': 1, 'you': 1, 'maybe': 0, 'phases': 2, 'memory_label': 'Sun Nov 22'},
      'calm': calm,
      'asks': calm ? 0 : 2,
      'maybe_asks': 1,
    };

/// Two more messages on the host's lane: an "only if it happens" one, and one
/// a few minutes after the heads-up – close enough to share its dot.
Map<String, dynamic> _busyRun() {
  final run = _run();
  final items = <Map<String, dynamic>>[for (final i in run['items'] as List) Map<String, dynamic>.from(i as Map)];
  run['items'] = items;
  items.addAll([
    {
      'key': 'example:waitlist',
      'job': 'waitlist',
      'lane': 'you',
      'state': 'example',
      'title': 'A seat opens',
      'words': 'Mimi asks you before letting the next person in',
      'audience': 'you',
      'by': 'mimi',
      'at': _iso(DateTime.utc(2026, 11, 16, 12)),
      'label': 'Mon Nov 16, 12 PM',
      'can': [],
    },
    {
      'key': 'send:9',
      'job': 'yours',
      'lane': 'you',
      'state': 'planned',
      'title': 'Your note',
      'words': 'Pick up the chairs.',
      'audience': 'you',
      'by': 'you',
      'at': _iso(DateTime.utc(2026, 11, 20, 10, 5)),
      'label': 'Fri Nov 20, 10:05 AM',
      'can': [],
    },
  ]);
  items.sort((a, b) => '${a['at']}'.compareTo('${b['at']}'));
  return run;
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('a panel is drawn at its own phase and moment', () {
    test('the panel state answers for its phase and clock, and never touches the page\'s own', () {
      final base = <String, dynamic>{
        r'$context': {
          'event': {'phase': 'before', 'title': 'Friendsgiving'},
        },
        'count': 3,
      };
      final at = DateTime.utc(2026, 11, 22, 12);
      final s = phasePanelState(base, 'after', at);

      final ev = (s[r'$context'] as Map)['event'] as Map;
      expect(ev['phase'], 'after');
      // The page picks the Memories screen (COMPONENT-CONTRACT-PLAN §1).
      expect(ev['page'], 'after');
      expect(ev.containsKey('section_placements'), isFalse);
      expect(ev['title'], 'Friendsgiving');
      expect(s[kRendererNowKey], at.millisecondsSinceEpoch);
      // The page's own state is untouched.
      expect(((base[r'$context'] as Map)['event'] as Map)['phase'], 'before');
      expect(base.containsKey(kRendererNowKey), isFalse);
    });

    // WALK-LOG journey 7: at 12:29 AM in Chicago the live panel said "31 days
    // until we start" beside the page's 30 – its six-hour blocks were counted
    // from UTC midnight, which is 7 PM the day before there. Fails on the old
    // rounding wherever the machine's clock is behind UTC (as this one is).
    test('the live panel never falls back into yesterday', () {
      for (final hour in [0, 1, 5, 6, 11, 12, 18, 23]) {
        final marker = DateTime(2026, 9, 24, hour, 29);
        final at = panelMoment(marker);
        expect(DateTime(at.year, at.month, at.day), DateTime(2026, 9, 24), reason: 'at $hour:29');
        expect(at.isAfter(marker), isFalse);
        expect(Formatters.daysUntil('2026-10-24', at), 30, reason: 'at $hour:29');
        // One redraw per block: the moment and the marker share a bucket.
        expect(panelBucket(at), panelBucket(marker));
      }
      expect(panelBucket(DateTime(2026, 9, 24, 5, 59)), isNot(panelBucket(DateTime(2026, 9, 24, 6))));
      expect(panelBucket(DateTime(2026, 9, 23, 23, 59)), isNot(panelBucket(DateTime(2026, 9, 24))));
    });

    test('\$now and the countdown read the panel\'s moment, the device clock otherwise', () {
      final at = DateTime(2026, 11, 14, 9);
      final state = {kRendererNowKey: at.millisecondsSinceEpoch};
      expect(StateResolver.resolve(r'$now.weekday', state), DateTime.saturday);
      expect(Formatters.daysUntil('2026-11-21', at), 7);
      // Without the moment, the device's own day.
      expect(StateResolver.resolve(r'$now.weekday', <String, dynamic>{}), DateTime.now().weekday);
    });

    testWidgets('a real page in a panel counts down from the panel\'s day, not today', (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ast = <String, dynamic>{
        'ui': {
          'type': 'Page',
          'children': [
            {'type': 'Countdown', 'to': '2026-11-21', 'label': 'until dinner'},
          ],
        },
      };
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 390,
            height: 600,
            child: PhasePanel(
              event: const {},
              ast: ast,
              tokens: DesignTokens.fallback(Brightness.light),
              state: const <String, dynamic>{},
              phase: 'before',
              at: DateTime(2026, 11, 14, 12),
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      // Seven days from the panel's Saturday – not from the device's today.
      expect(find.text('7'), findsOneWidget);
    });

    // WALK-LOG journey 7: the Afterwards panel said "Thanks for coming" over
    // a card still asking "Can you make it?" – the payload is today's.
    testWidgets('the Afterwards panel stops asking who is coming; Beforehand still asks', (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ast = <String, dynamic>{
        'ui': {
          'type': 'Page',
          'children': [
            {'type': 'Rsvp', 'title': 'Can you make it?'},
          ],
        },
      };
      final state = <String, dynamic>{
        r'$rsvp': {'open': true, 'closed_by_host': false, 'counts': {'going': 0, 'maybe': 0, 'no': 0}},
        r'$context': {'is_owner': true, 'event': {'phase': 'before'}},
      };
      Future<void> panel(String phase, DateTime at) => tester.pumpWidget(MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 390,
                height: 600,
                child: PhasePanel(
                  event: const {},
                  ast: ast,
                  tokens: DesignTokens.fallback(Brightness.light),
                  state: state,
                  phase: phase,
                  at: at,
                ),
              ),
            ),
          ));

      await panel('before', DateTime(2026, 11, 14, 12));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Maybe'), findsOneWidget);

      await panel('after', DateTime(2026, 11, 23, 12));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Maybe'), findsNothing);
      expect(find.text('Can you make it?'), findsNothing);
    });

    testWidgets('a widget inside a RendererClock reads its moment', (tester) async {
      final at = DateTime(2030, 1, 1, 8);
      DateTime? seen;
      await tester.pumpWidget(RendererClock(
        at: at,
        child: Builder(builder: (c) {
          seen = rendererNow(c);
          return const SizedBox();
        }),
      ));
      expect(seen, at);
    });
  });

  group('the line', () {
    test('the last week gets most of the width, and the scale runs both ways', () {
      final from = DateTime(2026, 11, 2);
      final day = DateTime(2026, 11, 21);
      final s = RunScale.forRun(from, DateTime(2026, 11, 25), day, DateTime(2026, 11, 22));
      final weekOut = s.x(day.subtract(const Duration(days: 7)));
      expect(s.x(from), 0);
      expect(s.x(DateTime(2026, 11, 25)), 1);
      // Twelve of 23 days take 30%; the last week takes the next 50%.
      expect(weekOut, closeTo(0.30, 0.001));
      expect(s.x(day), greaterThan(0.54));
      final mid = DateTime(2026, 11, 17, 6);
      expect(s.t(s.x(mid)).difference(mid).inMinutes.abs(), lessThan(2));
    });

    test('an event made two days out loses its "week out" segment without breaking', () {
      final day = DateTime(2026, 11, 21);
      final s = RunScale.forRun(DateTime(2026, 11, 19), DateTime(2026, 11, 24), day, DateTime(2026, 11, 22));
      expect(s.x(DateTime(2026, 11, 19)), 0);
      expect(s.x(DateTime(2026, 11, 24)), 1);
      expect(s.x(day), inInclusiveRange(0.0, 1.0));
    });
  });

  group('a notification looks like one', () {
    for (final style in [NotificationStyle.ios, NotificationStyle.android]) {
      testWidgets('$style carries the server\'s words and survives 3.1x text at 320 wide', (tester) async {
        tester.view.physicalSize = const Size(320, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(320, 700), textScaler: TextScaler.linear(3.1)),
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(8),
                child: DeviceNotification(
                  title: 'Friendsgiving',
                  body: 'Friendsgiving is tomorrow! 4 PM at 12 Maple St. You\'re bringing: rolls.',
                  style: style,
                  forYou: style == NotificationStyle.android,
                ),
              ),
            ),
          ),
        ));
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Friendsgiving is tomorrow!'), findsOneWidget);
        expect(find.text('Friendsgiving'), findsOneWidget);
      });
    }
  });

  group('the surface', () {
    Future<_Svc> pump(WidgetTester tester, {bool calm = true, Size size = const Size(1280, 1400), Map<String, dynamic>? run, List<String> diffs = const []}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final svc = _Svc()..diffs = diffs;
      await tester.pumpWidget(MaterialApp(
        home: PlayItThroughView(
          svc: svc,
          tokens: DesignTokens.fallback(Brightness.light),
          state: const <String, dynamic>{},
          initialRun: run ?? _run(calm: calm),
        ),
      ));
      await tester.pump();
      FunnelClient.instance.detach();
      return svc;
    }

    testWidgets('at rest: the explainer, the totals, and the reassurance', (tester) async {
      await pump(tester);
      // COMPONENT-CONTRACT-PLAN §1: the event's two pages.
      expect(find.textContaining('Your event has two pages', findRichText: true), findsOneWidget);
      expect(find.text('Nothing is waiting on you now.'), findsOneWidget);
      // What MIGHT be asked is said apart, and quieter.
      expect(find.textContaining('Mimi might ask you about 1 thing'), findsOneWidget);
      expect(find.text('Example guests'), findsOneWidget);
      // Opens on what changed, with its notification on the page.
      expect(find.textContaining('New words'), findsWidgets);
      expect(find.text('Friendsgiving is tomorrow! 4 PM at 12 Maple St.'), findsOneWidget);
      // The if-only jobs with no date are a footnote of the line, folded
      // inside its card – not a titled section of their own (owner, Sep 22).
      expect(find.text('Only if it happens'), findsNothing);
      expect(find.textContaining('A seat opens', findRichText: true), findsNothing);
      await tester.ensureVisible(find.text('1 more with no date – only if something happens'));
      await tester.tap(find.text('1 more with no date – only if something happens'));
      await tester.pump();
      expect(find.textContaining('A seat opens', findRichText: true), findsOneWidget);
    });

    // Owner, Sep 25 2026: pausing an alert "doesn't seem to reflect that in
    // preview" – it only left a folded count. It stays listed, marked paused.
    testWidgets('a paused alert is named as paused, beside what can still happen', (tester) async {
      final run = _run();
      run['if_only'] = [
        ...(run['if_only'] as List),
        {'job': 'alert', 'when': 'When 10 are going', 'then': "Paused – it won't run until you turn it back on", 'position': 'you', 'paused': true},
      ];
      await pump(tester, run: run);
      final fold = find.text('1 more with no date – only if something happens · 1 paused');
      await tester.ensureVisible(fold);
      await tester.tap(fold);
      await tester.pump();
      expect(find.textContaining("When 10 are going – Paused – it won't run until you turn it back on", findRichText: true), findsOneWidget);
    });

    testWidgets('the reassurance is not said when Mimi will ask', (tester) async {
      await pump(tester, calm: false);
      expect(find.text('Nothing is waiting on you now.'), findsNothing);
      expect(find.text('2 things are waiting on you on the desk.'), findsOneWidget);
    });

    testWidgets('Turn it off goes through Coming up\'s own door, by the line\'s key', (tester) async {
      final svc = await pump(tester);
      await tester.ensureVisible(find.text('Turn it off this time'));
      await tester.pump();
      await tester.tap(find.text('Turn it off this time'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(svc.calls, contains('intent:stop:arc:d1:2026-11-21'));
      // …and says it came from the preview, not the desk (WALK-LOG journey 7).
      expect(svc.doors, ['preview']);
      expect(svc.calls, contains('read:refresh'));
      await tester.pump(const Duration(seconds: 5));
    });

    // WALK-LOG journey 7: after Turn it off, the card snapped back to rest and
    // showed another message, taking "Turn it back on" with it.
    testWidgets('after Turn it off the card stays on that message, with Turn it back on', (tester) async {
      Map<String, dynamic> withWeekOut({required bool stopped}) {
        final run = _run();
        final items = <Map<String, dynamic>>[for (final i in run['items'] as List) Map<String, dynamic>.from(i as Map)];
        items.insert(0, {
          'key': 'arc:d7:2026-11-21',
          'job': 'arc',
          'lane': 'guests',
          'state': 'planned',
          'title': 'Friendsgiving is a week away',
          'words': 'Friendsgiving is a week away',
          'audience': 'everyone coming',
          'by': 'countdown',
          'at': _iso(DateTime.utc(2026, 11, 14, 10)),
          'label': 'Sat Nov 14, 10 AM',
          'can': ['stop', 'edit'],
        });
        if (stopped) {
          final d1 = items.indexWhere((i) => i['key'] == 'arc:d1:2026-11-21');
          items[d1] = Map<String, dynamic>.from(items[d1])
            ..remove('changed')
            ..['state'] = 'stopped'
            ..['can'] = ['resume'];
        }
        run['items'] = items;
        return run;
      }

      final svc = await pump(tester, run: withWeekOut(stopped: false));
      svc.next = () => withWeekOut(stopped: true);
      await tester.ensureVisible(find.text('Turn it off this time'));
      await tester.pump();
      await tester.tap(find.text('Turn it off this time'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(svc.calls, contains('intent:stop:arc:d1:2026-11-21'));
      expect(find.text('Turn it back on'), findsOneWidget);
      expect(find.text('Turn it off this time'), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('the email twin opens from the detail card', (tester) async {
      await pump(tester);
      await tester.ensureVisible(find.text('Guests without the app get this by email'));
      await tester.pump();
      await tester.tap(find.text('Guests without the app get this by email'));
      await tester.pump();
      expect(find.text('Friendsgiving: Friendsgiving is tomorrow!'), findsOneWidget);
    });

    testWidgets('on a device the phases swipe, and nothing overflows', (tester) async {
      await pump(tester, size: const Size(375, 1600));
      expect(tester.takeException(), isNull);
      expect(find.byType(PageView), findsOneWidget);
    });

    // The window-size checks live in play_it_through_fit_test.dart, which
    // loads REAL fonts: a square test font wraps every line more than any
    // real one, and "fits the owner's screen" is a claim about real text.

    testWidgets('on a device there is ONE Play – the player bar – and the card is titled', (tester) async {
      await pump(tester, size: const Size(375, 1600));
      expect(find.widgetWithText(FilledButton, 'Play'), findsOneWidget);
      expect(find.text('Everything that goes out'), findsOneWidget);
    });

    testWidgets('the header is "Preview" – short enough for a device, whatever the event is called', (tester) async {
      // Owner, Sep 24 2026: "How Harry Potter Mar…" was cut off at device
      // width; the fix is shorter words, not a second line.
      await pump(tester, size: const Size(320, 1600));
      expect(find.text('Preview'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // ONE-PANEL-PLAN §3 (owner, Sep 26 2026): "As a guest" moved out of the
    // page tabs into Preview, renamed Guest view – offered only where a
    // guest's copy differs, and the header stays one line on a device.
    testWidgets('Guest view is in Preview, only where a guest\'s copy differs', (tester) async {
      await pump(tester, diffs: const ['The address waits until guests answer']);
      expect(find.widgetWithText(FilledButton, 'Guest view'), findsOneWidget);

      await pump(tester, size: const Size(320, 1600), diffs: const ['The address waits until guests answer']);
      expect(find.byTooltip('Guest view'), findsOneWidget, reason: 'the eye alone at device width');
      expect(find.text('Preview'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pump(tester);
      expect(find.text('Guest view'), findsNothing);
      expect(find.byTooltip('Guest view'), findsNothing);
    });

    testWidgets('"only if it happens" is a dashed ring, and dots that would overlap share one', (tester) async {
      await pump(tester, run: _busyRun());
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel(RegExp(r'^A seat opens, .*only if it happens')), findsOneWidget);
      // The heads-up and the host's own note five minutes later: one dot, "2".
      expect(find.bySemanticsLabel(RegExp(r'^2 messages around')), findsOneWidget);
    });

    testWidgets('play runs to the end and lands each message', (tester) async {
      await pump(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Play'));
      await tester.pump();
      for (var i = 0; i < 22; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text('Play again'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });
  });
}
