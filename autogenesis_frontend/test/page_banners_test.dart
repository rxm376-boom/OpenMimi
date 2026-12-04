// "A BANNER ABOVE THE PAGE FOR HOST AND GUEST ALIKE" (ANNOUNCE-PLAN section 3).
//
// It was built for the host only. `_CalledOffBanner` lived inside the
// miniapp_screen library, so GuestEventScreen could not have drawn it and did
// not - and a link guest is exactly the person who cannot find out any other
// way, because most of them have no account for a push or an email to reach.
// Someone opening a called-off event's link read the page as if it were still
// happening.
//
// These hold both screens to the one decision, and hold the reason to the
// host's own words: Mimi does not write a reason, soften one, or supply
// "something came up" in a host's name.

import 'package:autogenesis_frontend/auth/auth_service.dart';
import 'package:autogenesis_frontend/auth/auth_state.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/guest_event_screen.dart';
import 'package:autogenesis_frontend/ui/miniapp_screen.dart';
import 'package:autogenesis_frontend/widgets/page_banners.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

const _reason = 'The venue flooded. We will pick a new date together.';

class _Svc extends BuildChannelService {
  _Svc({this.cancelled = false, this.reason, this.reconnecting = false})
      : super(socketClient: SocketClient.guest('banners'), buildId: 1) {
    isOwner = false;
    role = 'guest';
  }

  final bool cancelled;
  final String? reason;
  final bool reconnecting;

  @override
  Map<String, dynamic>? get ast => {
        'theme': {'accent': '#E11D74', 'surface': 'warm', 'mode': 'light'},
        'ui': {
          'type': 'Page',
          'children': [
            {'type': 'Heading', 'nid': 'h1', 'content': 'Sunday potluck'},
          ],
        },
      };

  @override
  Map<String, dynamic>? get build => {
        'id': 1,
        'title': 'Sunday potluck',
        'cancelled': cancelled,
        if (reason != null) 'cancelled_reason': reason,
        'ground': null,
      };

  // The real getters read the PRIVATE build row, which a subclass cannot seed,
  // so they are overridden the way `_EventSvc` overrides them in
  // platform_surfaces_render_test. What that leaves untested is whether the
  // guest's PAYLOAD carries the fact; it does, and server-side - "cancelled"
  // and "cancelled_reason" are plain keys on `build_detail` and the
  // guest-privacy gate touches only `details` and `ics_url`.
  @override
  bool get isCancelled => cancelled;

  @override
  String? get cancelledReason => reason;

  @override
  Map<String, dynamic> get state => const {};

  @override
  String? get appTitle => 'Sunday potluck';

  @override
  bool get isReconnecting => reconnecting;

  @override
  bool get identityMatters => false;
}

class _SignedIn extends AuthState {
  @override
  AuthResult? get current =>
      AuthResult(token: 't', userId: 7, email: 'sam@example.com');
}

Widget _guest(BuildChannelService svc) =>
    MaterialApp(home: GuestEventScreen(buildId: 1, channelForTest: svc));

Widget _authed(BuildChannelService svc) =>
    ChangeNotifierProvider<AuthState>.value(
      value: _SignedIn(),
      child: MaterialApp(
        home: MiniappScreen(
          socketClient: SocketClient.guest('banners'),
          userChannelSvc: FakeUserChannel(),
          buildId: 1,
          isOwner: false,
          channelForTest: svc,
        ),
      ),
    );

Future<void> _pump(WidgetTester tester, Widget app) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  // Mounting a screen drops a screen-view event, which arms a 10s flush timer
  // the framework reports as pending. Cancelled HERE rather than in a tearDown:
  // the pending-timer check runs first. Same call
  // platform_surfaces_render_test makes inside its test bodies.
  FunnelClient.instance.detach();
}

// WALK (Sep 23 2026): the rail re-reads when an event closes.
class _CountingUserChannel extends FakeUserChannel {
  int listed = 0;

  @override
  Future<void> listBuilds() async => listed++;
}

void main() {
  setUpAll(() async => loadRealFonts());

  // WALK (Sep 23 2026): a host moved the event to today from inside it and came
  // home to the rail still showing the old date.
  testWidgets('closing the event re-reads the home rail', (tester) async {
    final user = _CountingUserChannel();
    await _pump(
      tester,
      ChangeNotifierProvider<AuthState>.value(
        value: _SignedIn(),
        child: MaterialApp(
          home: MiniappScreen(
            socketClient: SocketClient.guest('banners'),
            userChannelSvc: user,
            buildId: 1,
            isOwner: false,
            channelForTest: _Svc(),
          ),
        ),
      ),
    );
    expect(user.listed, 0);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(user.listed, 1);
  });

  group('called off', () {
    testWidgets('a link guest is told by the page', (tester) async {
      await _pump(tester, _guest(_Svc(cancelled: true, reason: _reason)));

      expect(find.byType(CalledOffBanner), findsOneWidget);
      expect(find.text('This event is called off'), findsOneWidget);
      expect(find.text(_reason), findsOneWidget,
          reason: "the host's own words, verbatim");
    });

    testWidgets('and so is the host', (tester) async {
      await _pump(tester, _authed(_Svc(cancelled: true, reason: _reason)));

      expect(find.byType(CalledOffBanner), findsOneWidget);
      expect(find.text(_reason), findsOneWidget);
    });

    testWidgets('no reason given means no reason invented', (tester) async {
      await _pump(tester, _guest(_Svc(cancelled: true)));

      expect(find.byType(CalledOffBanner), findsOneWidget);
      expect(find.text('This event is called off'), findsOneWidget);
      // Nothing but the headline: Mimi never supplies "something came up".
      final banner = tester.widget<CalledOffBanner>(
        find.byType(CalledOffBanner),
      );
      expect(banner.reason, isNull);
    });

    testWidgets('an event that is still on carries no banner', (tester) async {
      await _pump(tester, _guest(_Svc()));

      expect(find.byType(CalledOffBanner), findsNothing);
      expect(find.text('Sunday potluck'), findsWidgets,
          reason: 'the page itself still drew');
    });
  });

  group('reconnecting', () {
    testWidgets('a guest sees it too - theirs is the flakier connection',
        (tester) async {
      await _pump(tester, _guest(_Svc(reconnecting: true)));

      expect(find.byType(ReconnectingBanner), findsOneWidget);
    });

    testWidgets('and it is absent while the socket is up', (tester) async {
      await _pump(tester, _guest(_Svc()));

      expect(find.byType(ReconnectingBanner), findsNothing);
    });
  });

  testWidgets('both banners stack above the page, called off nearest it',
      (tester) async {
    await _pump(
      tester,
      _guest(_Svc(cancelled: true, reason: _reason, reconnecting: true)),
    );

    final reconnecting =
        tester.getTopLeft(find.byType(ReconnectingBanner)).dy;
    final calledOff = tester.getTopLeft(find.byType(CalledOffBanner)).dy;
    final page = tester.getTopLeft(find.text('Sunday potluck')).dy;

    expect(reconnecting, lessThan(calledOff));
    expect(calledOff, lessThan(page),
        reason: 'the banners stand ABOVE the page, not over it');
  });
}
