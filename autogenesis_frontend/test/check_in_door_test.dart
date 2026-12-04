// CHECK-IN (Sep 17 2026): the host's door and the guest's code. These pin what
// each person sees and what each control sends, against a fake service that
// answers the way the server does (the whole door back on every act). Real
// fonts, at a device's width and at 3.1x text, so a row that cannot hold its
// name and its button fails here.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/check_in_door.dart';

import 'support/real_fonts.dart';

Map<String, dynamic> _person(String key, String name, String status, {int plus = 0, String? at, int? party, int? id}) => {
      'key': key,
      'name': name,
      'status': status,
      'plus_ones': plus,
      'checked_in_at': at,
      'party': party,
      'check_in_id': id,
    };

class _FakeDoorSvc extends BuildChannelService {
  _FakeDoorSvc() : super(socketClient: SocketClient.guest('checkin'), buildId: 7) {
    isOwner = true;
  }

  final sent = <String>[];
  String? refuse;

  final guests = <Map<String, dynamic>>[
    _person('1', 'Maya Lin', 'going', plus: 2),
    _person('2', 'Theo Okafor-Whitfield the Third of Brooklyn', 'maybe'),
    _person('3', 'Sam', 'going', at: '2026-09-17T19:42:00Z', party: 1, id: 11),
  ];
  final walkIns = <Map<String, dynamic>>[];
  int capacity = 30;

  // DAYS-AND-SLOTS-PLAN §A1: the days the host counts on their own ([] = the
  // event's one door), the day the door last read, and the day each act sent.
  List<Map<String, dynamic>> days = <Map<String, dynamic>>[];
  int? listedDay;
  final actDays = <int?>[];

  Map<String, dynamic> get door => {
        if (days.isNotEmpty) 'day': listedDay ?? days.first['n'],
        if (days.isNotEmpty) 'days': days,
        'on': true,
        'summary': {
          'here': guests.where((g) => g['checked_in_at'] != null).fold<int>(0, (a, g) => a + (g['party'] as int)) +
              walkIns.fold<int>(0, (a, w) => a + (w['party'] as int)),
          'going': 4,
          'capacity': capacity,
        },
        'guests': guests,
        'walk_ins': walkIns,
      };

  @override
  Future<Map<String, dynamic>?> checkInList({int? day}) async {
    listedDay = day;
    return door;
  }

  @override
  Future<Map<String, dynamic>?> checkInScan(String code, {bool typed = false, int? day}) async {
    sent.add('scan:$code:$typed');
    actDays.add(day);
    if (refuse != null) {
      lastCheckInError = refuse;
      return null;
    }
    final maya = guests.first;
    final already = maya['checked_in_at'] != null;
    maya
      ..['checked_in_at'] = '2026-09-17T20:00:00Z'
      ..['party'] = 3
      ..['check_in_id'] = 12;
    return {'result': already ? 'already' : 'new', 'person': Map<String, dynamic>.from(maya), 'check_in': door};
  }

  @override
  Future<Map<String, dynamic>?> checkInMember(String memberKey, {int? party, int? day}) async {
    sent.add('member:$memberKey');
    actDays.add(day);
    final p = guests.firstWhere((g) => g['key'] == memberKey);
    p
      ..['checked_in_at'] = '2026-09-17T20:05:00Z'
      ..['party'] = 1 + (p['plus_ones'] as int)
      ..['check_in_id'] = 13;
    return {'result': 'new', 'person': p, 'check_in': door};
  }

  @override
  Future<Map<String, dynamic>?> checkInWalkIn(String name, int party, {String? email, int? day}) async {
    actDays.add(day);
    sent.add('walk_in:$name:$party${email != null && email.isNotEmpty ? ':$email' : ''}');
    walkIns.add({'key': null, 'name': name, 'party': party, 'checked_in_at': '2026-09-17T20:10:00Z', 'check_in_id': 14});
    return {'result': 'new', 'check_in': door};
  }

  @override
  Future<Map<String, dynamic>?> checkInUndo(int id, {int? day}) async {
    sent.add('undo:$id');
    for (final g in guests) {
      if (g['check_in_id'] == id) {
        g
          ..['checked_in_at'] = null
          ..['party'] = null
          ..['check_in_id'] = null;
      }
    }
    return {'check_in': door};
  }
}

Future<void> _pump(WidgetTester tester, Widget child, {double scale = 1.0, Size size = const Size(390, 844)}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery.withClampedTextScaling(
        minScaleFactor: scale,
        maxScaleFactor: scale,
        child: Scaffold(body: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadRealFonts);

  // THE DOOR READS THE DEVICE'S COPY BEFORE IT ASKS THE SERVER — `_restore()`
  // awaits `SharedPreferences.getInstance()` in initState, and only once that
  // returns does `_reload()` run and `_loading` clear.
  //
  // With no mock, that platform channel never answers: the future does not
  // complete, the widget stays on its CircularProgressIndicator, and an
  // infinite animation means `pumpAndSettle` can never settle. Every test that
  // renders CheckInDoor then dies on its FIRST pump, before a single
  // expectation runs — which reads as six unrelated failures rather than one
  // missing line. The `try/catch` inside `_restore` does not help: a future
  // that hangs never throws.
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the door', () {
    testWidgets('shows here, to come and spots side by side, and a typed code checks in', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));

      expect(find.text('here'), findsOneWidget);
      expect(find.text('to come'), findsOneWidget);
      expect(find.text('spots'), findsOneWidget);
      expect(find.text('30'), findsOneWidget);
      // No walk-ins yet, so no walk-in number.
      expect(find.text('walk-ins'), findsNothing);

      await tester.enterText(find.byType(TextField), 'abcd-efgh');
      await tester.tap(find.widgetWithText(FilledButton, 'Check in'));
      await tester.pumpAndSettle();

      expect(svc.sent, ['scan:abcd-efgh:true']);
      expect(find.text('Maya Lin'), findsOneWidget);
      expect(find.textContaining('party of 3'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // The same code again says they are already here – never a second arrival.
      await tester.enterText(find.byType(TextField), 'abcd-efgh');
      await tester.tap(find.widgetWithText(FilledButton, 'Check in'));
      await tester.pumpAndSettle();
      expect(find.text('Maya Lin is already here'), findsOneWidget);
    });

    // DAYS-AND-SLOTS-PLAN §A1: a several-day event whose host counts days on
    // their own shows which day's door this is, and every act records there.
    testWidgets("a day's own door: pick the day, and the check-in lands on it", (tester) async {
      final svc = _FakeDoorSvc()
        ..days = [
          {'n': 1, 'label': 'Fri 3', 'here': 4},
          {'n': 3, 'label': 'Sun 5', 'here': 0},
        ];
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));

      expect(find.byKey(const ValueKey('door-days')), findsOneWidget);
      expect(find.text('Fri 3 · 4'), findsOneWidget);
      expect(find.text('Sun 5'), findsOneWidget);

      await tester.tap(find.text('Sun 5'));
      await tester.pumpAndSettle();
      expect(svc.listedDay, 3);

      await tester.enterText(find.byType(TextField), 'abcd-efgh');
      await tester.tap(find.widgetWithText(FilledButton, 'Check in'));
      await tester.pumpAndSettle();
      expect(svc.actDays, [3]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('one door: no day picker, and acts name no day', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));
      expect(find.byKey(const ValueKey('door-days')), findsNothing);

      await tester.enterText(find.byType(TextField), 'abcd-efgh');
      await tester.tap(find.widgetWithText(FilledButton, 'Check in'));
      await tester.pumpAndSettle();
      expect(svc.actDays, [null]);
    });

    testWidgets('a refused code says why', (tester) async {
      final svc = _FakeDoorSvc()..refuse = 'That code is for a different event.';
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));

      await tester.enterText(find.byType(TextField), 'zzzz');
      await tester.tap(find.widgetWithText(FilledButton, 'Check in'));
      await tester.pumpAndSettle();
      expect(find.text('That code is for a different event.'), findsOneWidget);
    });

    testWidgets('the list checks a guest in, filters, and takes a walk-in', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));

      await tester.tap(find.text('Guest list'));
      await tester.pumpAndSettle();

      expect(find.text('Going +2'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Check in').first);
      await tester.pumpAndSettle();
      expect(svc.sent, ['member:1']);

      await tester.tap(find.text('Not yet'));
      await tester.pumpAndSettle();
      expect(find.text('Maya Lin'), findsNothing);
      expect(find.textContaining('Theo'), findsOneWidget);

      await tester.tap(find.text('Everyone'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add a walk-in'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Priya');
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Check in').last);
      await tester.pumpAndSettle();

      expect(svc.sent.last, 'walk_in:Priya:2');
      expect(find.text('Walk-ins'), findsOneWidget);
      expect(find.text('Priya'), findsOneWidget);
    });

    // WALK 2026-10-09 F09: four here on a three-spot workshop, and nothing
    // said. The host can still let them in; the dialog says it first.
    testWidgets('a walk-in past the spots is told before it is checked in', (tester) async {
      // Six spots: Sam is here, Maya is coming with two – two are free.
      final svc = _FakeDoorSvc()..capacity = 6;
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));

      await tester.tap(find.text('Guest list'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add a walk-in'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Priya');
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('walk-in-over')), findsNothing);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      expect(find.text('Only 2 spots are left – this takes it 1 over.'), findsOneWidget);

      // Said, never a wall.
      await tester.tap(find.widgetWithText(FilledButton, 'Check in').last);
      await tester.pumpAndSettle();
      expect(svc.sent.last, 'walk_in:Priya:3');
    });

    // UX-AUDIT-6 M1: an email at the door makes the walk-in a guest of their
    // own; left blank, nothing but the name and party is sent.
    testWidgets('a walk-in can leave an email for the photos', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));
      await tester.tap(find.text('Guest list'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add a walk-in'));
      await tester.pumpAndSettle();

      expect(find.text('So they get the photos and the memory'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Sam');
      await tester.enterText(find.byKey(const ValueKey('walk-in-email')), ' sam@example.com ');
      await tester.tap(find.widgetWithText(FilledButton, 'Check in').last);
      await tester.pumpAndSettle();

      expect(svc.sent.last, 'walk_in:Sam:1:sam@example.com');
    });

    testWidgets('a wrong tick is undone from the row', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));
      await tester.tap(find.text('Guest list'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(TextButton, 'Edit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Undo check-in'));
      await tester.pumpAndSettle();
      expect(svc.sent, ['undo:11']);
    });

    // WALK (Sep 23 2026): the door ran edge to edge – `scroll: false` skips
    // the panel page's own padding.
    testWidgets('keeps a margin from the sides of the screen', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));
      final field = find.byType(TextField).first;
      expect(tester.getTopLeft(field).dx, greaterThanOrEqualTo(16));
      final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
      expect(tester.getTopRight(find.widgetWithText(FilledButton, 'Check in').first).dx, lessThanOrEqualTo(width - 16));
    });

    // WALK (Sep 23 2026): "So they get the photos and the m…" on a phone.
    testWidgets("the walk-in's email line is never cut off", (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false), size: const Size(360, 800));
      await tester.tap(find.text('Guest list'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add a walk-in'));
      await tester.pumpAndSettle();
      final line = tester.renderObject<RenderParagraph>(find.text('So they get the photos and the memory'));
      expect(line.didExceedMaxLines, isFalse);
    });

    // WALK (Sep 23 2026): "4 here · 5 going" – walk-ins counted as here and
    // never as going, and nothing said who was still out.
    testWidgets('the numbers add up: here, still to come, walk-ins', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));
      // Sam is here (1); Maya is going with two more (3 to come); Theo is a maybe.
      Finder stat(String n, String label) =>
          find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is Column && w.children.length == 2)).first;
      expect(find.descendant(of: stat('1', 'here'), matching: find.text('1')), findsOneWidget);
      expect(find.descendant(of: stat('3', 'to come'), matching: find.text('3')), findsOneWidget);

      svc.walkIns.add({'key': null, 'name': 'Priya', 'party': 2, 'checked_in_at': '2026-09-17T20:10:00Z', 'check_in_id': 14});
      svc.rsvpChanged.value++;
      await tester.pumpAndSettle();
      expect(find.descendant(of: stat('3', 'here'), matching: find.text('3')), findsOneWidget, reason: 'walk-ins are in the room');
      expect(find.descendant(of: stat('2', 'walk-ins'), matching: find.text('2')), findsOneWidget);
      expect(find.descendant(of: stat('3', 'to come'), matching: find.text('3')), findsOneWidget, reason: 'a walk-in is nobody we were waiting for');
    });

    testWidgets('an answer given while the door is open reaches it', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));
      await tester.tap(find.text('Guest list'));
      await tester.pumpAndSettle();
      expect(find.text('Hal'), findsNothing);

      svc.guests.add(_person('9', 'Hal', 'going'));
      svc.rsvpChanged.value++;
      await tester.pumpAndSettle();
      expect(find.text('Hal'), findsOneWidget);
    });

    testWidgets("each list button says whose it is to a screen reader", (tester) async {
      final handle = tester.ensureSemantics();
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false));
      await tester.tap(find.text('Guest list'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Check in Maya Lin'), findsOneWidget);
      expect(find.bySemanticsLabel('Edit Sam'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('holds at 320 wide and at the largest text size', (tester) async {
      final svc = _FakeDoorSvc();
      await _pump(tester, CheckInDoor(svc: svc, cameraEnabled: false), scale: 3.1, size: const Size(320, 700));
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(Icons.list_alt));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group("the guest's code", () {
    testWidgets('shows the QR and the code, and turns into "checked in"', (tester) async {
      final svc = _FakeDoorSvc()
        ..rsvp = {
          'check_in': {'on': true, 'qr': 'mimi-checkin:7:ABCDEFGH', 'code': 'ABCD-EFGH', 'checked_in_at': null},
        };

      await _pump(
        tester,
        Builder(builder: (ctx) => TextButton(onPressed: () => showCheckInCode(ctx, svc), child: const Text('open'))),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('ABCD-EFGH'), findsOneWidget);
      expect(find.text('Show this at the door.'), findsOneWidget);

      svc.rsvp = {
        'check_in': {'on': true, 'qr': 'mimi-checkin:7:ABCDEFGH', 'code': 'ABCD-EFGH', 'checked_in_at': '2026-09-17T19:42:00Z'},
      };
      svc.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.textContaining("You're checked in"), findsOneWidget);
      // Let the telemetry batch's flush timer run out.
      await tester.pump(const Duration(seconds: 11));
    });
  });

  group('the RSVP block', () {
    Future<List<String>> pumpRsvp(WidgetTester tester, Map<String, dynamic> rsvp) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 1200);
      addTearDown(tester.view.reset);
      final sent = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AstRenderer(
                ast: {
                  'ui': {
                    'type': 'Page',
                    'children': [
                      {'type': 'Rsvp', 'title': 'Coming?'},
                    ],
                  },
                },
                state: {r'$rsvp': rsvp},
                tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
                onAction: (id, payload) => sent.add(id),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return sent;
    }

    Map<String, dynamic> rsvp(String status, {bool on = true, String? at}) => {
          'open': true,
          'counts': {'going': 1, 'maybe': 0, 'no': 0, 'headcount': 1},
          'going': const [],
          'maybe': const [],
          'no': const [],
          'mine': {'status': status, 'plus_ones': 0},
          if (on) 'check_in': {'on': true, 'qr': 'mimi-checkin:7:ABCDEFGH', 'code': 'ABCD-EFGH', 'checked_in_at': at},
        };

    testWidgets('a guest who is going gets their code one tap away', (tester) async {
      final sent = await pumpRsvp(tester, rsvp('going'));
      expect(find.text('Your check-in code for the door'), findsOneWidget);
      await tester.tap(find.text('Show code'));
      await tester.pump();
      expect(sent, contains('__check_in_code__'));
    });

    testWidgets('an arrived guest wears a here mark in the list; nobody else does', (tester) async {
      await pumpRsvp(tester, {
        ...rsvp('going', on: false),
        'going': [
          {'key': '1', 'name': 'Maya Lin', 'plus_ones': 0, 'here': true},
          {'key': '2', 'name': 'Theo', 'plus_ones': 0, 'here': false},
        ],
      });
      expect(find.text('here'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('checked in reads as done; no code when off or when they cannot come', (tester) async {
      await pumpRsvp(tester, rsvp('going', at: '2026-09-17T19:42:00Z'));
      expect(find.text("You're checked in"), findsOneWidget);

      await pumpRsvp(tester, rsvp('going', on: false));
      expect(find.text('Show code'), findsNothing);

      await pumpRsvp(tester, rsvp('no'));
      expect(find.text('Show code'), findsNothing);
    });
  });
}
