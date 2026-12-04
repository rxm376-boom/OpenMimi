// THE NAME ASK SAYS WHAT THE TAP WILL DO.
//
// A link guest's first answer asks for their name. The walk of Sep 22 tapped
// Can't and was asked to "Add your name so the host knows who's coming" and
// press "I'm in" – the words of a yes, on a no. Each answer now asks in its
// own words, and the skip is a plain Cancel.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/platform_intents.dart';
import 'package:autogenesis_frontend/widgets/onboarding_dialog.dart';

class _UnnamedSvc extends BuildChannelService {
  _UnnamedSvc() : super(socketClient: SocketClient.guest('name-ask'), buildId: 7);

  @override
  String? get appTitle => 'Taco Night';

  // A link guest who has not named themselves – and, cancelling, still has not.
  @override
  bool get needsOnboarding => true;

  @override
  Future<String?> rsvpSet(
    String status, {
    int? plusOnes,
    String? note,
    Map<String, dynamic>? needs,
    bool remember = false,
    String? item,
    String? transport,
    int spareSeats = 0,
    Map<String, dynamic>? answers,
    List<String>? guests,
    bool? every,
    List<int>? days,
    bool? shareTransport,
    String? mode,
    List<Map<String, String>>? companions,
    String? team,
  }) async {
    lastRsvpErrorCode = 'name_required';
    return 'Add your name first.';
  }
}

Future<void> _answer(WidgetTester tester, String status) async {
  late BuildContext ctx;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })),
  ));
  // Not awaited: it waits on the dialog this test reads.
  handlePlatformIntent(ctx, _UnnamedSvc(), '__rsvp_set__', {'status': status});
  await tester.pumpAndSettle();
  expect(find.byType(OnboardingDialog), findsOneWidget);
}

void main() {
  testWidgets("Can't asks as a no, never \"I'm in\"", (tester) async {
    await _answer(tester, 'no');
    expect(find.text("Can't make it to Taco Night?"), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text("I'm in"), findsNothing);
    expect(find.textContaining("who's coming"), findsNothing);
  });

  testWidgets("Maybe sends; it does not say \"I'm in\"", (tester) async {
    await _answer(tester, 'maybe');
    expect(find.text('RSVP to Taco Night'), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    expect(find.text("I'm in"), findsNothing);
  });

  // Walk, Sep 23: backing out showed the server's refusal in red – "Add your
  // name so the host knows who's coming" – on a Can't the guest had just
  // decided not to send.
  testWidgets('Cancel ends quietly – no refusal shown for an answer never sent', (tester) async {
    await _answer(tester, 'no');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingDialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.textContaining('Add your name'), findsNothing);
  });

  testWidgets("Going is still \"I'm in\"", (tester) async {
    await _answer(tester, 'going');
    expect(find.text('RSVP to Taco Night'), findsOneWidget);
    expect(find.text("I'm in"), findsOneWidget);
  });
}
