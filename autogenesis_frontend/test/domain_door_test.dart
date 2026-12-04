// "ANYONE AT LINCOLN.EDU" – THE DOOR (TEAMS-PLAN §1, Sep 29 2026).
//
// Somebody holding the address of an event open to everyone at a school sees
// the door: their address (and a name, with no account), then the code that
// went to it, then the event. Pinned: the address must be at the domain
// before anything is sent, a subdomain counts, the code step follows the
// send, a wrong code says so and stays, a right one hands back to the
// screen's owner, and the other way in is always there – at a device width
// and at the largest text size.

import 'package:autogenesis_frontend/models/user_profile.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/widgets/domain_door.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';

void main() {
  setUpAll(() async => loadRealFonts());
  setUp(() => FunnelClient.instance.detach());

  Future<void> pumpAt(WidgetTester tester, Widget home, {double width = 360, double scale = 1}) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: home,
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('a guest gives a name and a school address, then the code opens it', (tester) async {
    final sent = <String>[];
    var verified = '';
    await pumpAt(
      tester,
      DomainDoorScreen(
        domain: 'lincoln.edu',
        askName: true,
        eventTitle: 'Spring fair',
        sendCode: (name, email) async {
          sent.add('$name|$email');
          return 'k•••@students.lincoln.edu';
        },
        verify: (email, code) async {
          if (code != '123456') throw Exception("That code isn't right – check the latest email.");
          verified = '$email|$code';
        },
        otherWayLabel: 'Sign in instead',
        onOtherWay: () async {},
      ),
    );

    expect(find.text('“Spring fair” is for people at ${breakableAddress('lincoln.edu')}'), findsOneWidget);
    expect(find.text('Sign in instead'), findsOneWidget);

    // Not at the domain: nothing is sent.
    await tester.enterText(find.byKey(const ValueKey('door-name')), 'Jo');
    await tester.enterText(find.byKey(const ValueKey('door-email')), 'jo@gmail.com');
    await tester.tap(find.byKey(const ValueKey('door-send')));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(find.text('Use your lincoln.edu address.'), findsOneWidget);

    // A subdomain counts.
    await tester.enterText(find.byKey(const ValueKey('door-email')), 'kid@students.lincoln.edu');
    await tester.tap(find.byKey(const ValueKey('door-send')));
    await tester.pumpAndSettle();
    expect(sent, ['Jo|kid@students.lincoln.edu']);
    expect(find.textContaining('We sent a code to ${breakableAddress('k•••@students.lincoln.edu')}'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('door-code')), '000000');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('door-problem')), findsOneWidget);
    expect(verified, isEmpty);

    await tester.enterText(find.byKey(const ValueKey('door-code')), '123456');
    await tester.pumpAndSettle();
    expect(verified, 'kid@students.lincoln.edu|123456');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a signed-in person is asked only for the address, with Ask to join under it', (tester) async {
    await pumpAt(
      tester,
      DomainDoorScreen(
        domain: 'acme.com',
        askName: false,
        initialEmail: 'sam@acme.com',
        sendCode: (_, email) async => email,
        verify: (_, __) async {},
        otherWayLabel: 'Ask to join',
        otherWayDone: 'Request sent',
        onOtherWay: () async {},
      ),
    );

    expect(find.byKey(const ValueKey('door-name')), findsNothing);
    expect(find.text('sam@acme.com'), findsOneWidget);
    await tester.tap(find.text('Ask to join'));
    await tester.pumpAndSettle();
    expect(find.text('Request sent'), findsOneWidget);
  });

  testWidgets('holds at a device width and the largest text size', (tester) async {
    await pumpAt(
      tester,
      DomainDoorScreen(
        domain: 'students.lincolnhighschool.edu',
        askName: true,
        eventTitle: 'The spring fair and the art show after it',
        sendCode: (_, e) async => e,
        verify: (_, __) async {},
        otherWayLabel: 'Sign in instead',
        onOtherWay: () async {},
      ),
      width: 320,
      scale: 3.1,
    );
    expect(tester.takeException(), isNull);
  });

  test('the profile carries the domains a host may open an event to', () {
    final p = UserProfile.fromJson({
      'id': 1,
      'email': 't@lincoln.edu',
      'door_domains': ['lincoln.edu', '', 3],
    });
    expect(p.doorDomains, ['lincoln.edu']);
    expect(UserProfile.fromJson({'id': 2, 'email': 'x@gmail.com'}).doorDomains, isEmpty);
    expect(p.copyWith(email: 'y@lincoln.edu').doorDomains, ['lincoln.edu']);
  });
}
