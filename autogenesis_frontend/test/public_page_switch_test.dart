// THE PUBLIC PAGE IS SWITCHED ON (owner, Sep 27 2026), in the event's
// settings: "Everyone – on my public page" is offered only while the event
// owner's page is on. An event already on it keeps the choice while the page
// is off, and says where it reaches until the page is back.
//
// Real fonts, at the smallest device width. One input flips per test (the
// page's switch, then the event's own value), so a sheet that always – or
// never – offered the option fails.
//
// Run: `flutter test test/public_page_switch_test.dart`
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';

import 'support/real_fonts.dart';

class _Svc extends BuildChannelService {
  _Svc({required this.pageOn, this.shareWith = 'none'})
      : super(socketClient: SocketClient.guest('public-page-switch'), buildId: 1) {
    isOwner = true;
  }

  /// What `public_page_on` answers – the event owner's switch.
  final bool pageOn;
  final String shareWith;
  int asked = 0;

  @override
  Map<String, dynamic>? get build => const {
        'id': 1,
        'visibility': 'link',
        'lifecycle': 'dated',
        'lifecycle_param': '2026-11-01',
        'lifecycle_next': '2026-11-01',
      };

  @override
  Map<String, dynamic>? get ast => const <String, dynamic>{};

  @override
  Map<String, dynamic> get eventDetails => {'share_with': shareWith};

  @override
  bool get isCancelled => false;

  @override
  String? get cancelledReason => null;

  @override
  String? get icsUrl => null;

  @override
  Future<Map<String, dynamic>?> shapeOptions() async => null;

  @override
  Future<Map<String, dynamic>?> publicPageOn() async {
    asked++;
    return {'on': pageOn, 'owner': true};
  }

  /// Every save the sheet sent. Opening it must send none: "Where it's shown"
  /// saves on a tap, and a load used to count as one.
  final saves = <Map<String, dynamic>>[];

  @override
  Future<String?> setEventDetails(Map<String, dynamic> details, {String? door, bool stage = false}) async {
    saves.add(details);
    return null;
  }
}

/// Opens "Where it's shown" and then its list of answers.
Future<void> _openReach(WidgetTester tester, _Svc svc) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(320, 2400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => Center(
          child: TextButton(
            onPressed: () => showEventSettingsSection(ctx, svc, EventSettingsSection.reach),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
  // The section drew: its own choice row is there.
  expect(find.byKey(const ValueKey('reach-choice')), findsOneWidget);
  await tester.tap(find.byKey(const ValueKey('reach-choice')));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
  // The list opened: an answer that is always offered is in it.
  expect(find.byKey(const ValueKey('reach-mutuals')), findsOneWidget);
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets('page on: "Everyone – on my public page" is offered', (tester) async {
    final svc = _Svc(pageOn: true);
    await _openReach(tester, svc);
    expect(tester.takeException(), isNull);
    expect(svc.asked, 1);
    expect(svc.saves, isEmpty, reason: 'asking about the page is not the host choosing anything');
    expect(find.byKey(const ValueKey('reach-everyone')), findsOneWidget);
    expect(find.textContaining('Anyone can find it on your public page'), findsOneWidget);
  });

  testWidgets('page off: it is not offered', (tester) async {
    final svc = _Svc(pageOn: false);
    await _openReach(tester, svc);
    expect(tester.takeException(), isNull);
    expect(svc.asked, 1);
    expect(find.byKey(const ValueKey('reach-everyone')), findsNothing);
    expect(find.text('Everyone – on my public page'), findsNothing);
  });

  testWidgets('page off, event already on it: kept, and it says where it reaches for now', (tester) async {
    final svc = _Svc(pageOn: false, shareWith: 'everyone');
    await _openReach(tester, svc);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('reach-everyone')), findsWidgets);
    expect(find.textContaining('Your public page is off, so for now friends and their friends see it'), findsWidgets);
    expect(find.textContaining('Anyone can find it on your public page'), findsNothing);
  });
}
