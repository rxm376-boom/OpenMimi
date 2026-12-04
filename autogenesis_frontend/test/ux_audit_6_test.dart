// UX-AUDIT-6, the app's half: what a guest and a host actually see.
//
//   * H1: "Hear about <host>'s next events" – the two moments it appears, the
//     wait for a confirmation, and the moments it must NOT appear.
//   * M5: "As a guest" sits beside the phase tabs only when a guest's copy
//     really differs, and the tabs stop claiming to BE a guest's copy.
//
// Real fonts and a device's width, so a card that cannot hold its words fails
// here rather than on somebody's device.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_follow_card.dart';
import 'package:autogenesis_frontend/widgets/phase_tabs.dart';

import 'support/real_fonts.dart';

class _FakeFollowSvc extends BuildChannelService {
  _FakeFollowSvc({
    Map<String, dynamic>? rsvp,
    this.state = const {'available': true, 'following': false, 'host': 'Bar Luna'},
    bool host = false,
  }) : super(socketClient: SocketClient.guest('ux6'), buildId: 9) {
    isOwner = host;
    this.rsvp = rsvp;
  }

  Map<String, dynamic> state;
  final sent = <String>[];

  @override
  Future<Map<String, dynamic>?> hostFollowState() async => state;

  @override
  Future<Map<String, dynamic>> setHostFollow(bool on, {String door = 'event'}) async {
    sent.add('$on:$door');
    state = {...state, 'following': on};
    return state;
  }
}

Future<void> _pump(WidgetTester tester, Widget child, {double scale = 1.0}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery.withClampedTextScaling(
        minScaleFactor: scale,
        maxScaleFactor: scale,
        child: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

DesignTokens get _tokens => DesignTokens.fromThemeBlock(const {}, Brightness.light);

// An RSVP payload for an event that has happened, and one where this viewer
// is waiting for a spot.
Map<String, dynamic> get _over => {'closed_reason': 'over'};
Map<String, dynamic> get _waiting => {
      'closed_reason': '',
      'waitlist': {
        'collection': 'waitlist',
        'mine': {'position': 3},
      },
    };

void main() {
  setUpAll(loadRealFonts);

  group('H1 – hear about the next one', () {
    test('offered when the event is over, or while waiting for a spot', () {
      expect(hostFollowMoment(_FakeFollowSvc(rsvp: _over)), isTrue);
      expect(hostFollowMoment(_FakeFollowSvc(rsvp: _waiting)), isTrue);
      expect(hostFollowDoor(_FakeFollowSvc(rsvp: _waiting)), 'waitlist');
      expect(hostFollowDoor(_FakeFollowSvc(rsvp: _over)), 'event');
    });

    test('never on an event still ahead, and never to a host', () {
      expect(hostFollowMoment(_FakeFollowSvc(rsvp: {'closed_reason': ''})), isFalse);
      expect(hostFollowMoment(_FakeFollowSvc(rsvp: _over, host: true)), isFalse);
      expect(hostFollowMoment(_FakeFollowSvc()), isFalse);
    });

    testWidgets('one tap follows, and the card then says so with a way to stop', (tester) async {
      final svc = _FakeFollowSvc(rsvp: _over);
      await _pump(tester, HostFollowCard(svc: svc, tokens: _tokens));

      expect(find.text("Hear about Bar Luna's next events"), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Tell me'));
      await tester.pumpAndSettle();

      expect(svc.sent, ['true:event']);
      expect(find.text("You'll hear about Bar Luna's next events."), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Stop'), findsOneWidget);
    });

    testWidgets('an address the guest typed themselves waits for the email', (tester) async {
      final svc = _FakeFollowSvc(
        rsvp: _over,
        state: const {'available': true, 'following': false, 'pending': true, 'host': 'Bar Luna'},
      );
      await _pump(tester, HostFollowCard(svc: svc, tokens: _tokens));

      expect(find.textContaining('Check your email'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Tell me'), findsNothing);
    });

    testWidgets('nothing at all when the event holds no address for this viewer', (tester) async {
      final svc = _FakeFollowSvc(
        rsvp: _over,
        state: const {'available': false, 'following': false, 'host': 'Bar Luna'},
      );
      await _pump(tester, HostFollowCard(svc: svc, tokens: _tokens));

      expect(find.byKey(const ValueKey('host-follow-card')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('holds its words at 3.1x text', (tester) async {
      await _pump(tester, HostFollowCard(svc: _FakeFollowSvc(rsvp: _over), tokens: _tokens), scale: 3.1);
      expect(tester.takeException(), isNull);
    });
  });

  group('M5 – as a guest', () {
    testWidgets('the door shows only when a guest\'s copy differs', (tester) async {
      var opened = 0;
      await _pump(
        tester,
        PhaseTabs(
          tokens: _tokens,
          tabs: const ['before', 'after'],
          selected: kDeclaredTab,
          onSelect: (_) {},
          onAsGuest: () => opened++,
        ),
      );

      expect(find.text('As a guest'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('phase-as-guest')));
      await tester.pumpAndSettle();
      expect(opened, 1);

      await _pump(
        tester,
        PhaseTabs(tokens: _tokens, tabs: const ['before', 'after'], selected: kDeclaredTab, onSelect: (_) {}),
      );
      expect(find.text('As a guest'), findsNothing);
    });

    test('a phase tab no longer claims to be what a guest sees', () {
      for (final phase in ['before', 'during', 'after', kDeclaredTab]) {
        expect(phaseTabHint(phase).contains('a guest sees'), isFalse, reason: phase);
      }
    });
  });
}
