// THE HOME'S ONE ORDER (owner, Sep 24 2026 – draft A): what needs you lives
// in Waiting on you, what happened lives behind the bell, and the event cards
// say only what the event is. These pin the rules that made that true:
//
//   * no "Hosting" pill on your own events – it was true of every card;
//   * one spine format (month over day), the weekday said on the card;
//   * one quiet "…" on hover, delete inside it – never a red circle;
//   * the full Alerts screen is history only; Waiting on you is the home's;
//   * THE RUNDOWN (owner, Sep 28 2026): the wide home's column is the event
//     desk's shape across every event – Needs you, Coming up and Alerts, one
//     at a time, the whole list each, Open in the corner for all three side
//     by side; Needs you is one row per thing, soonest event first; an
//     event's gap rides its card at every width, and a device card wears a
//     red dot instead of a line on top of the rail.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/event_rail.dart';
import 'package:autogenesis_frontend/ui/home_needs.dart';
import 'package:autogenesis_frontend/ui/timeline_screen.dart';
import 'package:autogenesis_frontend/widgets/mimi_ui.dart' show MimiColumnTitle, MimiSwitch, withoutLeadingEmoji;
import 'package:autogenesis_frontend/widgets/mimi_decision.dart' show listClock;

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Build _dated(int id, String title, DateTime day, {String role = 'owner', bool cancelled = false}) => Build.fromJson({
      'id': id,
      'title': title,
      'role': role,
      'cancelled': cancelled,
      'status': 'ready',
      'lifecycle': 'dated',
      'lifecycle_param': _iso(day),
      'lifecycle_next': _iso(day),
      'start_time': '19:00',
      'place': 'my place',
    });

const _months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
const _dows = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];

String _at(Duration d) => DateTime.now().add(d).toUtc().toIso8601String();

Map<String, dynamic> _item(String id, String title, {String? family}) =>
    {'id': id, 'title': title, 'family': family, 'severity': 'attention'};

// Harry Potter is further off than Pickup Basketball but listed first, the
// way the server orders by count: the home orders by the event's day.
final _open = <Map<String, dynamic>>[
  {
    'build_id': 2,
    'title': 'Harry Potter Marathon',
    'needs': 4,
    'items': [
      _item('maybes:2', '3 maybes – ask them to decide?', family: 'maybes'),
      _item('unpublished', "Your edits aren't live yet"),
      _item('coverage:x', 'Nobody is bringing snacks', family: 'coverage'),
      _item('questions:1', 'Sam asked about parking', family: 'questions'),
    ],
    'gaps': [
      {'id': 'details', 'title': 'No time yet'},
    ],
    'coming': [
      {'key': 'arc:d7:2026-12-20', 'title': 'Shop for your match', 'at': _at(const Duration(days: 9))},
    ],
  },
  {
    'build_id': 1,
    'title': 'Pickup Basketball',
    'needs': 2,
    'items': [
      _item('chase', "4 haven't answered"),
      _item('weather:rain', 'Rain on the day', family: 'weather'),
    ],
    'gaps': [],
    'coming': [
      {'key': 'soon:2026-12-05T09:00:00', 'title': 'Your shift starts soon', 'at': _at(const Duration(days: 2))},
      {'key': 'gone', 'title': 'Already went', 'at': _at(const Duration(minutes: -5))},
      {'key': 'send:74', 'title': 'Bring the equipment', 'at': _at(const Duration(days: 1))},
      {'key': 'x:1', 'title': 'Fourth send', 'at': _at(const Duration(days: 3))},
    ],
  },
];

List<Build> _openBuilds() => [
      _dated(1, 'Pickup Basketball', DateTime.now().add(const Duration(days: 2))),
      _dated(2, 'Harry Potter Marathon', DateTime.now().add(const Duration(days: 20))),
    ];

void main() {
  group('the rail', () {
    Future<void> pump(WidgetTester tester, List<Build> builds, {void Function(Build)? onDelete}) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: EventRail(
            builds: builds,
            onOpen: (_) {},
            onCreate: () {},
            showCreate: false,
            onDelete: onDelete,
            onEdit: (_) {},
          ),
        ),
      ));
      await tester.pump();
    }

    testWidgets('your own event wears no "Hosting" pill', (tester) async {
      final day = DateTime.now().add(const Duration(days: 3));
      await pump(tester, [_dated(1, 'Taco Night', day)]);
      expect(find.text('Taco Night'), findsOneWidget, reason: 'the row drew');
      expect(find.text('Hosting'), findsNothing);
    });

    testWidgets('a Later row says month over day, and the weekday on its line', (tester) async {
      // Tomorrow, behind a lead event today – so it is a row of the Later
      // card with a date block. The old label was the weekday only WITHIN
      // the current month, so that check can only fail when tomorrow is in it.
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final day = DateTime(now.year, now.month, now.day + 1);
      await pump(tester, [_dated(2, 'Lead', today), _dated(1, 'Taco Night', day)]);
      expect(find.text('Today'), findsOneWidget, reason: 'the lead says its day');
      expect(find.text(_months[day.month - 1]), findsOneWidget);
      if (day.month == now.month) {
        expect(find.text(_dows[day.weekday - 1]), findsNothing, reason: 'the old in-month weekday label');
      }
      final dow = _dows[day.weekday - 1];
      final word = '${dow[0]}${dow.substring(1).toLowerCase()}';
      expect(find.textContaining('$word · '), findsWidgets, reason: 'the card says the weekday');
    });

    Future<TestGesture> hover(WidgetTester tester, String title) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text(title)));
      await tester.pumpAndSettle();
      return mouse;
    }

    // THE OWNER'S TRASH, ONLY ONCE IT IS CALLED OFF (owner, Sep 29 2026). The
    // hover's "…" held "Edit name & icon" beside Delete; the name is changed
    // on the event itself, the emoji stands for nothing, and deleting waits
    // for calling it off.
    testWidgets('a live event of yours has nothing on hover – no rename, no delete', (tester) async {
      Build? deleted;
      final day = DateTime.now().add(const Duration(days: 3));
      await pump(tester, [_dated(1, 'Taco Night', day)], onDelete: (b) => deleted = b);
      await hover(tester, 'Taco Night');
      expect(find.byTooltip('More'), findsNothing);
      expect(find.byTooltip('Delete'), findsNothing);
      expect(find.text('Edit name & icon'), findsNothing);

      // Nor on a long press.
      await tester.longPress(find.text('Taco Night'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsNothing);
      expect(deleted, isNull);
    });

    testWidgets('called off: a trash on hover, and it deletes (after the home confirms)', (tester) async {
      Build? deleted;
      final day = DateTime.now().add(const Duration(days: 3));
      await pump(tester, [_dated(1, 'Taco Night', day, cancelled: true)], onDelete: (b) => deleted = b);
      expect(find.byTooltip('Delete'), findsNothing, reason: 'nothing until hovered');
      await hover(tester, 'Taco Night');
      expect(find.byTooltip('Delete'), findsOneWidget);
      expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      expect(deleted?.id, 1);
    });

    testWidgets("someone else's event: leave, whether or not it is called off", (tester) async {
      Build? left;
      final day = DateTime.now().add(const Duration(days: 3));
      await pump(tester, [_dated(1, 'Taco Night', day, role: 'member')], onDelete: (b) => left = b);
      await hover(tester, 'Taco Night');
      expect(find.byTooltip('Delete'), findsNothing);
      await tester.tap(find.byTooltip('Leave this event'));
      await tester.pumpAndSettle();
      expect(left?.id, 1);
    });
  });

  group('waiting on you', () {
    test('one row per thing, the soonest event first, the desk order within it', () {
      final rows = homeNeeds(_open, _openBuilds());
      expect(rows.map((r) => r.id), [
        'chase',
        'weather:rain',
        'maybes:2',
        'unpublished',
        'coverage:x',
        'questions:1',
      ]);
      // Only a watcher's row can be put down, as on the desk.
      expect(rows.first.canPutDown, isFalse);
      expect(rows[1].canPutDown, isTrue);
    });

    test('an undated event goes last', () {
      final rows = homeNeeds(_open, [_dated(2, 'Harry Potter Marathon', DateTime.now().add(const Duration(days: 20)))]);
      expect(rows.last.buildId, 1);
    });

    test('Coming up: soonest first, and nothing whose time has passed', () {
      final lines = homeComing(_open);
      expect(lines.map((l) => l.line['title']), [
        'Bring the equipment',
        'Your shift starts soon',
        'Fourth send',
        'Shop for your match',
      ]);
      expect(lines.first.eventTitle, 'Pickup Basketball');
    });

    test('a message title keeps its words, not the emoji in front', () {
      expect(withoutLeadingEmoji('🎉 Pickup Basketball is today'), 'Pickup Basketball is today');
      expect(withoutLeadingEmoji('⏰ Pickup Basketball is tomorrow'), 'Pickup Basketball is tomorrow');
      expect(withoutLeadingEmoji('What changed'), 'What changed');
    });

    test('the day and time, said plainly', () {
      final now = DateTime(2026, 9, 27, 12);
      expect(homeDayLabel(DateTime(2026, 9, 27), now: now), 'Today');
      expect(homeDayLabel(DateTime(2026, 9, 28), now: now), 'Tomorrow');
      expect(homeDayLabel(DateTime(2026, 9, 29), now: now), 'Tue 29 Sep');
      expect(homeDayLabel(DateTime(2026, 9, 26), now: now), 'Yesterday');
      expect(homeDayLabel(DateTime(2027, 1, 1), now: now), 'Fri 1 Jan 2027');
      // The time first on a row's muted line, as the desk writes it.
      expect(listClock(DateTime(2026, 9, 27, 18)), '6 PM');
      expect(listClock(DateTime(2026, 10, 1, 18, 30)), '6:30 PM');
    });

    Future<FakeUserChannel> pumpColumn(WidgetTester tester, {bool open = true}) async {
      tester.view.physicalSize = const Size(460, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final user = FakeUserChannel();
      if (open) {
        user
          ..openDecisions = _open
          ..buildList = _openBuilds();
      }
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: HomeRundownColumn(userChannelSvc: user, socketClient: SocketClient.guest('t'))),
      ));
      await tester.pump();
      return user;
    }

    testWidgets("the wide home's column is the Rundown: Needs you first, the whole list, Open in the corner", (tester) async {
      await pumpColumn(tester);
      expect(find.text('Rundown'), findsOneWidget);
      expect(find.byType(MimiColumnTitle), findsOneWidget, reason: 'one title; the lists are the switch');
      expect(find.byType(MimiSwitch<RundownTab>), findsOneWidget);
      expect(find.byKey(const ValueKey('rundown-open')), findsOneWidget, reason: 'Open in the corner, as the desk');
      expect(find.byTooltip('Put away'), findsNothing, reason: 'the home column never folds');
      // Needs you, every row – the soonest event's first thing leads.
      expect(find.text("4 haven't answered"), findsOneWidget);
      expect(find.text('Sam asked about parking'), findsOneWidget, reason: 'no top five: the list has the column');
      expect(find.textContaining('Show all'), findsNothing);
      expect(find.textContaining('Pickup Basketball · '), findsNWidgets(2));
      expect(find.byTooltip('Put down'), findsNWidgets(4), reason: "✕ only on the watchers' rows");
      expect(find.text('Your shift starts soon'), findsNothing, reason: 'Coming up waits behind its tab');
    });

    testWidgets('the switch turns the column to Coming up, and to Alerts with its own buttons', (tester) async {
      await pumpColumn(tester);
      await tester.tap(find.byKey(const ValueKey('rundown-tab-coming')));
      await tester.pump();
      expect(find.text('Your shift starts soon'), findsOneWidget);
      expect(find.text('Fourth send'), findsOneWidget);
      expect(find.text("4 haven't answered"), findsNothing);
      expect(find.byTooltip('Mark all read'), findsNothing, reason: "Alerts' buttons only while Alerts shows");
      await tester.tap(find.byKey(const ValueKey('rundown-tab-alerts')));
      await tester.pump();
      expect(find.byType(TimelineScreen), findsOneWidget, reason: 'the feed that was behind the bell');
      // On the title row, left of Open – not a row of their own over the feed.
      final title = tester.getCenter(find.text('Rundown'));
      final open = tester.getRect(find.byKey(const ValueKey('rundown-open')));
      for (final tip in ['Mark all read', 'Notification settings']) {
        final r = tester.getRect(find.byTooltip(tip));
        expect((r.center.dy - title.dy).abs(), lessThanOrEqualTo(4), reason: '$tip on the title row');
        expect(r.right, lessThanOrEqualTo(open.left), reason: '$tip left of Open');
      }
      expect(find.byTooltip('Back'), findsNothing, reason: 'the feed alone – no top row of its own');
    });

    testWidgets('nothing waiting: the column opens on Coming up (the pair)', (tester) async {
      await pumpColumn(tester, open: false);
      expect(find.text('Nothing going out yet'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('rundown-tab-needs')));
      await tester.pump();
      expect(find.text('Nothing needs you right now'), findsOneWidget);
    });

    testWidgets('Open shows the whole Rundown: the three lists side by side on a wide window', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final user = FakeUserChannel()
        ..openDecisions = _open
        ..buildList = _openBuilds();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Row(children: [
            const Spacer(),
            SizedBox(width: 460, child: HomeRundownColumn(userChannelSvc: user, socketClient: SocketClient.guest('t'))),
          ]),
        ),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('rundown-open')));
      await tester.pumpAndSettle();
      expect(find.text('Needs you · 6'), findsOneWidget);
      expect(find.text('Coming up · 4'), findsOneWidget);
      expect(find.text('Alerts'), findsOneWidget);
      expect(find.text('Sam asked about parking'), findsOneWidget);
      expect(find.text('Fourth send'), findsOneWidget);
      final needs = tester.getTopLeft(find.text('Needs you · 6'));
      final coming = tester.getTopLeft(find.text('Coming up · 4'));
      expect(needs.dy, coming.dy, reason: 'side by side');
      expect(needs.dx, lessThan(coming.dx));
      expect(find.byType(MimiSwitch<RundownTab>), findsNothing, reason: 'room for all three: no switch');
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Rundown'), findsOneWidget, reason: 'back to the home column');
    });
  });

  group('the card', () {
    testWidgets("the gap is on the event's card and taps to where it is filled; the device dot is on its picture", (tester) async {
      Build? gapped;
      final builds = _openBuilds();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: EventRail(
            builds: builds,
            onOpen: (_) {},
            onCreate: () {},
            showCreate: false,
            gapFor: (b) => b.id == 2 ? 'No time yet' : null,
            onGap: (b) => gapped = b,
            needsYouFor: (b) => b.id == 1,
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('No time yet'), findsOneWidget);
      await tester.tap(find.text('No time yet'));
      expect(gapped?.id, 2);
      expect(find.byWidgetPredicate((w) => w.runtimeType.toString() == '_NeedsYouDot'), findsOneWidget);
    });

    testWidgets("the lead card's title wraps rather than cutting off", (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: EventRail(
            builds: [_dated(1, 'Pickup Basketball at the rec center', DateTime.now().add(const Duration(days: 2)))],
            onOpen: (_) {},
            onCreate: () {},
            showCreate: false,
          ),
        ),
      ));
      await tester.pump();
      final title = tester.widget<Text>(find.text('Pickup Basketball at the rec center'));
      expect(title.maxLines, 2);
    });

    // The owner's own screen, Sep 27 2026: at a ~570 card the title wrapped
    // and the gap line took the lead card 3pt past its fixed 240. With real
    // fonts, a wrapped title, the gap and every fact, nothing overflows and
    // the card grows only as far as its facts need.
    testWidgets('the wide lead card grows for a wrapped title and its gap instead of overflowing', (tester) async {
      await loadRealFonts();
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: EventRail(
            builds: [_dated(1, 'Pickup Basketball', DateTime.now().add(const Duration(days: 1)))],
            onOpen: (_) {},
            onCreate: () {},
            showCreate: false,
            wide: true,
            gapFor: (_) => 'Still no place or time',
            onGap: (_) {},
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'no RenderFlex overflow');
      // The case itself: the title really did take two lines.
      expect(tester.getSize(find.text('Pickup Basketball')).height, greaterThan(50));
      expect(find.text('Still no place or time'), findsOneWidget);
    });
  });

  group('alerts', () {
    testWidgets('the Alerts screen is what happened – Needs you stays on the home', (tester) async {
      final user = FakeUserChannel()..openDecisions = _open;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: TimelineScreen(userChannelSvc: user, socketClient: SocketClient.guest('t'))),
      ));
      await tester.pump();
      expect(find.text('Alerts'), findsOneWidget, reason: 'the screen drew');
      expect(find.text('Needs you'), findsNothing);
      expect(find.text('Pickup Basketball'), findsNothing);
    });

  });
}
