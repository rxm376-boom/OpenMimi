// DAYS-AND-SLOTS-PLAN (Sep 29 2026), on the device.
//
// §A – a several-day event's per-day choices in Settings (a day's own limit,
// a day's own door), off until the host sets them and absent on one day; and
// a memory that reads as its days.
//
// Each test holds one input still and flips another, so a page that always
// (or never) drew the rows fails.
//
// Run: `flutter test test/days_and_slots_app_test.dart`
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/memory_screen.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';

import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

class _Svc extends BuildChannelService {
  _Svc(this.details) : super(socketClient: SocketClient.guest('days-slots'), buildId: 1) {
    isOwner = true;
    ownerSignatureName = 'Sam';
  }

  final Map<String, dynamic> details;

  @override
  Map<String, dynamic>? get build =>
      const {'id': 1, 'lifecycle': 'dated', 'lifecycle_param': '2031-10-03', 'lifecycle_next': '2031-10-03', 'last_day': '2031-10-05'};

  @override
  Map<String, dynamic>? get ast => const <String, dynamic>{};

  @override
  Map<String, dynamic> get eventDetails => details;

  @override
  bool get isCancelled => false;

  @override
  String? get cancelledReason => null;

  @override
  String? get icsUrl => null;

  @override
  Future<Map<String, dynamic>?> shapeOptions() async => null;
}

const _days = [
  {'n': 1, 'date': '2031-10-03', 'label': 'Fri 3', 'door': false, 'capacity': null},
  {'n': 2, 'date': '2031-10-04', 'label': 'Sat 4', 'door': true, 'capacity': 40},
  {'n': 3, 'date': '2031-10-05', 'label': 'Sun 5', 'door': false, 'capacity': null},
];

Future<void> _openWho(WidgetTester tester, _Svc svc) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 3600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => Center(
          child: TextButton(onPressed: () => showEventSettingsSection(ctx, svc, EventSettingsSection.who), child: const Text('open')),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });

  group("Settings – each day's own limit and door", () {
    testWidgets('a several-day event lists each day, with what the host set', (tester) async {
      await _openWho(tester, _Svc(const {'per_day': _days, 'check_in': true}));
      expect(tester.takeException(), isNull);

      expect(find.text("Each day's limit"), findsOneWidget);
      expect(find.text('Fri 3 · No limit of its own'), findsOneWidget);
      expect(find.text('Sat 4 · Up to 40'), findsOneWidget);

      expect(find.text("Each day's door"), findsOneWidget);
      bool door(int n) =>
          tester.widget<Switch>(find.descendant(of: find.byKey(ValueKey('who-day-door-$n')), matching: find.byType(Switch))).value;
      expect([door(1), door(2), door(3)], [false, true, false]);
    });

    testWidgets("the door's days only while check-in is on", (tester) async {
      await _openWho(tester, _Svc(const {'per_day': _days, 'check_in': false}));
      expect(find.text("Each day's limit"), findsOneWidget, reason: 'the page drew');
      expect(find.text("Each day's door"), findsNothing);
    });

    testWidgets('a one-day event has neither', (tester) async {
      await _openWho(tester, _Svc(const {'per_day': [], 'check_in': true}));
      expect(find.text('Check people in at the door'), findsOneWidget, reason: 'the page drew');
      expect(find.text("Each day's limit"), findsNothing);
      expect(find.text("Each day's door"), findsNothing);
    });

    testWidgets("a day's limit is set from its own page and shows on its row", (tester) async {
      await _openWho(tester, _Svc(const {'per_day': _days, 'check_in': false}));
      await tester.ensureVisible(find.byKey(const ValueKey('who-day-limit-3')));
      await tester.tap(find.byKey(const ValueKey('who-day-limit-3')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      await tester.enterText(find.byKey(const ValueKey('who-day-limit-field')), '25');
      await tester.tap(find.text('Done'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(find.text('Sun 5 · Up to 25'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('a memory, by day', () {
    Map<String, dynamic> memory({bool days = true}) => {
          'id': 1,
          'title': 'Lake Weekend',
          'when': '2031-10-03',
          'media': [
            {'url': 'https://example.com/a.jpg', 'kind': 'image', 'id': 'a', if (days) 'day': 2},
          ],
          if (days)
            'days': [
              {'day': 1, 'label': 'Day 1 · Fri 3'},
              {'day': 2, 'label': 'Day 2 · Sat 4'},
              {'day': 'after', 'label': 'Afterwards'},
            ],
          'came': {'count': 4},
        };

    testWidgets('a picture says which day it was added on', (tester) async {
      FunnelClient.instance.detach();
      await tester.pumpWidget(MaterialApp(home: MemoryScreen(memory: memory(), onOpenEvent: () {})));
      await tester.pump();
      expect(find.textContaining('Day 2 · Sat 4'), findsOneWidget);
    });

    testWidgets('a one-day memory is exactly as it was', (tester) async {
      FunnelClient.instance.detach();
      await tester.pumpWidget(MaterialApp(home: MemoryScreen(memory: memory(days: false), onOpenEvent: () {})));
      await tester.pump();
      expect(find.textContaining('Day 2'), findsNothing);
      expect(find.textContaining('4 people'), findsOneWidget, reason: 'the line drew');
    });
  });
}
