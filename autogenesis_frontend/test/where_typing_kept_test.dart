// THE ADDRESS THAT EMPTIED ITSELF (walk, Journey 13): typed into Where →
// Address, the street stayed for about a second and the field went blank –
// the host could never give guests the address. Anything the event's channel
// says while the host is typing must leave the field alone.
//
// Run: `flutter test test/where_typing_kept_test.dart`

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('where-typing'), buildId: 1) {
    isOwner = true;
    rsvp = {'open': true, 'closed_by_host': false};
  }

  Map<String, dynamic> details = {
    'start_time': '16:00',
    'location': {'name': "Jess & Theo's place"},
  };

  @override
  bool get editSession => true;

  @override
  Map<String, dynamic>? get build => const {
        'id': 1,
        'lifecycle': 'dated',
        'lifecycle_param': '2026-11-21',
        'lifecycle_next': '2026-11-21',
      };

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

  @override
  Future<List<Map<String, dynamic>>?> searchPlaces(String query) async {
    // The search answering is a channel event like any other.
    notifyListeners();
    return const [];
  }

  @override
  Future<String?> setEventDetails(Map<String, dynamic> d, {String? door, bool stage = false}) async {
    lastSaveStaged = true;
    return null;
  }

  void poke() => notifyListeners();
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets('a street typed into Where stays while the channel talks', (tester) async {
    final svc = _Svc();
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: Scaffold(
        body: EventPanelEmbed(
          tokens: DesignTokens.fallback(Brightness.light),
          close: ([_]) {},
          root: (_) => EventPanelPage(title: 'Make it yours', child: eventSettingsSummary(svc)),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.text('Where'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    await tester.tap(find.byKey(const ValueKey('where-add-address')));
    await tester.pump();
    final address = find.widgetWithText(TextField, 'Address');
    expect(address, findsOneWidget);
    await tester.enterText(address, '12 Keap St, Brooklyn');
    await tester.pump(const Duration(milliseconds: 500)); // the search's debounce, and its answer
    svc.poke();
    await tester.pump(const Duration(milliseconds: 200));

    expect(tester.widget<TextField>(address).controller!.text, '12 Keap St, Brooklyn');
    expect(tester.takeException(), isNull);
  });
}
