// WALK-LOG journey 6, note 13 — Settings on a finished event.
//
// The RSVPs row read "RSVPs and spots · Open" the day after, because it read
// only the host's hand switch while the server had already stopped taking
// answers. The row now leads with why answers are closed, and the RSVPs page
// says so instead of offering a switch that would do nothing.
//
// Run: `flutter test test/rsvps_over_settings_test.dart`

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

/// A host's event, as far as Settings reads it (time_shape_settings_test's
/// stand-in, cut to what these pages touch).
class _Svc extends BuildChannelService {
  _Svc(String? closedReason) : super(socketClient: SocketClient.guest('rsvps-over'), buildId: 1) {
    isOwner = true;
    rsvp = {'open': closedReason == null, 'closed_by_host': false, 'closed_reason': closedReason};
  }

  @override
  Map<String, dynamic>? get build => const {
        'id': 1,
        'lifecycle': 'dated',
        'lifecycle_param': '2026-09-01',
        'lifecycle_next': '2026-09-01',
      };

  @override
  Map<String, dynamic>? get ast => const <String, dynamic>{};

  @override
  Map<String, dynamic> get eventDetails => const {'start_time': '19:00', 'rsvp_closed': false};

  @override
  bool get isCancelled => false;

  @override
  String? get cancelledReason => null;

  @override
  String? get icsUrl => null;

  @override
  Future<Map<String, dynamic>?> shapeOptions() async => null;
}

Future<void> _open(WidgetTester tester, void Function(BuildContext ctx) open) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 2400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => Center(child: TextButton(onPressed: () => open(ctx), child: const Text('open'))),
      ),
    ),
  ));
  await tester.pump();
  await tester.tap(find.text('open'));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets("the Settings row says a finished event's answers are closed", (tester) async {
    await _open(tester, (ctx) => showEventDetailsSheet(ctx, _Svc('over')));

    expect(find.text('Who'), findsOneWidget);
    expect(find.textContaining("Closed – it's over"), findsOneWidget);
  });

  testWidgets('the RSVPs page says why, instead of a switch that does nothing', (tester) async {
    await _open(tester, (ctx) => showEventSettingsSection(ctx, _Svc('over'), EventSettingsSection.who));

    expect(find.text("Closed – it's over"), findsOneWidget);
    expect(find.text('RSVPs closed'), findsNothing);
    // Plus-ones are still there: proof the page drew the rest of itself.
    // (A value row since Sep 27 2026: "Plus-ones · <the answer>".)
    expect(find.byKey(const ValueKey('who-plus-ones')), findsOneWidget);
  });

  testWidgets('before the event the row reads as it did', (tester) async {
    await _open(tester, (ctx) => showEventDetailsSheet(ctx, _Svc(null)));
    expect(find.text('Who'), findsOneWidget);
    expect(find.textContaining("it's over"), findsNothing);
  });

  testWidgets('before the event the switch is still there', (tester) async {
    await _open(tester, (ctx) => showEventSettingsSection(ctx, _Svc(null), EventSettingsSection.who));
    expect(find.text('RSVPs closed'), findsOneWidget);
    expect(find.textContaining("it's over"), findsNothing);
  });
}
