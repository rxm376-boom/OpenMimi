// TEAMS IN PROFILE SETTINGS (TEAMS-PLAN §2–§3, Sep 29 2026).
//
// Pinned: the Teams section's rows (a team, an invitation, "Make a team"); a
// team's page opening from its row with its card and its rows; one of its
// pages opening, and the one back button stepping back ONE level at a time
// (page → team → summary); an invitation answered from the team's page;
// naming a new team; the team's cards speaking with the team's id – at a
// device width and at the largest text size.

import 'package:autogenesis_frontend/models/user_profile.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/ui/profile_screen.dart';
import 'package:autogenesis_frontend/ui/timeline_screen.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/mimi_panel_theme.dart';
import 'package:autogenesis_frontend/widgets/domain_door.dart' show breakableAddress;
import 'package:autogenesis_frontend/widgets/team_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

class _TeamFake extends FakeUserChannel {
  final calls = <(String, Map<String, dynamic>)>[];
  Map<String, dynamic> detail = {
    'id': 77,
    'name': 'Lincoln Robotics',
    'handle': 'lincoln_robotics',
    'url': 'https://mimi.example/lincoln_robotics',
    'role': 'owner',
    'state': 'active',
    'brand': <String, dynamic>{},
    'people': [
      {'member_id': 1, 'user_id': 1, 'name': 'Priya', 'role': 'owner', 'state': 'active', 'you': true},
      {'member_id': 2, 'user_id': 2, 'name': 'Sam', 'role': 'organizer', 'state': 'active', 'you': false},
      {'member_id': 3, 'user_id': null, 'name': 'jo@lincoln.edu', 'email': 'jo@lincoln.edu', 'role': 'organizer', 'state': 'invited', 'you': false},
    ],
    'events': 3,
    'public_page': false,
  };

  @override
  Future<Map<String, dynamic>> hostPush(String event, Map<String, dynamic> payload) async {
    calls.add((event, payload));
    return switch (event) {
      'team' => {'team': detail},
      'list_looks' => {'looks': <dynamic>[]},
      'list_places' => {'places': <dynamic>[], 'recent': <dynamic>[]},
      _ => <String, dynamic>{},
    };
  }

  @override
  Future<Map<String, dynamic>> teamCall(String event, Map<String, dynamic> payload) async {
    calls.add((event, payload));
    if (event == 'create_team') return {'team': {...detail, 'id': 88, 'name': payload['name']}};
    return {'team': detail};
  }
}

_TeamFake _fake({String state = 'active', String role = 'owner'}) {
  final f = _TeamFake()
    ..profile = UserProfile(
      id: 1,
      email: 'priya@example.com',
      username: 'priya',
      signatureName: 'Priya',
      teams: [
        TeamSummary(id: 77, name: 'Lincoln Robotics', role: role, state: state, organizers: 2),
      ],
    );
  f.detail = {...f.detail, 'state': state, 'role': role};
  return f;
}

void main() {
  setUpAll(() async => loadRealFonts());
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FunnelClient.instance.detach();
  });

  Future<void> pump(WidgetTester tester, Widget child, {double width = 390, double scale = 1}) async {
    tester.view.physicalSize = Size(width, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, c) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: c!,
      ),
      home: Scaffold(body: MimiPanelTheme(child: child)),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final f = find.byKey(ValueKey(key));
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('the Teams rows: a team, an invitation, and Make a team', (tester) async {
    await pump(
      tester,
      Builder(
        builder: (context) => teamRowsCard(
          context,
          teams: const [
            TeamSummary(id: 1, name: 'Lincoln Robotics', role: 'owner', organizers: 3),
            TeamSummary(id: 2, name: 'Book club', role: 'organizer', state: 'invited'),
          ],
          onOpen: (_) {},
          onNew: () {},
        ),
      ),
    );
    expect(find.text('Owner · 3 organizers'), findsOneWidget);
    expect(find.text('Invited – tap to answer'), findsOneWidget);
    expect(find.text('Make a team'), findsOneWidget);
  });

  testWidgets('a team opens from Profile settings, and back steps out one level at a time', (tester) async {
    final f = _fake();
    await pump(tester, ProfileScreen(userChannelSvc: f, embedded: true));

    await tapKey(tester, 'profile-team-77');
    expect(find.text('Lincoln Robotics'), findsWidgets);
    expect(find.byKey(const ValueKey('team-row-people')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-row-handle')), findsOneWidget, reason: 'the owner changes the address');
    expect(find.byKey(const ValueKey('team-delete')), findsOneWidget);
    expect(f.calls.map((c) => c.$1), contains('team'));

    await tapKey(tester, 'team-row-people');
    expect(find.text(breakableAddress('jo@lincoln.edu')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-invite-email')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('team-invite-email')), 'ana@lincoln.edu');
    await tapKey(tester, 'team-invite-send');
    final invite = f.calls.where((c) => c.$1 == 'invite_organizer').single;
    expect(invite.$2, {'team_id': 77, 'email': 'ana@lincoln.edu'});
    // The team is read again after it, so the list shows the invitation.
    expect(f.calls.last.$1, 'team');

    // Back: the team, then the summary.
    await tapKey(tester, 'profile-page-back');
    expect(find.byKey(const ValueKey('team-row-people')), findsOneWidget);
    await tapKey(tester, 'profile-page-back');
    expect(find.byKey(const ValueKey('profile-team-77')), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("an organizer's team: no address to change, and Leave rather than Delete", (tester) async {
    final f = _fake(role: 'organizer');
    await pump(tester, ProfileScreen(userChannelSvc: f, embedded: true));
    await tapKey(tester, 'profile-team-77');
    expect(find.byKey(const ValueKey('team-row-handle')), findsNothing);
    expect(find.byKey(const ValueKey('team-leave')), findsOneWidget);
    expect(find.byKey(const ValueKey('team-delete')), findsNothing);
  });

  testWidgets('an invitation is answered on the team page', (tester) async {
    final f = _fake(state: 'invited', role: 'organizer');
    await pump(tester, ProfileScreen(userChannelSvc: f, embedded: true));
    await tapKey(tester, 'profile-team-77');
    await tapKey(tester, 'team-accept');
    expect(f.calls.any((c) => c.$1 == 'respond_team_invite' && c.$2['accept'] == true), isTrue);
    // Let the "You're on the team." line run out.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("the team's places speak with the team's id", (tester) async {
    final f = _fake();
    await pump(tester, ProfileScreen(userChannelSvc: f, embedded: true));
    await tapKey(tester, 'profile-team-77');
    await tapKey(tester, 'team-row-places');
    expect(f.calls.any((c) => c.$1 == 'list_places' && c.$2['team_id'] == 77), isTrue);
  });

  testWidgets('naming a new team', (tester) async {
    final f = _fake();
    await pump(tester, ProfileScreen(userChannelSvc: f, embedded: true));
    await tapKey(tester, 'profile-team-new');
    await tester.enterText(find.byKey(const ValueKey('team-new-name')), 'Cafe Nights');
    await tapKey(tester, 'team-new-make');
    expect(f.calls.any((c) => c.$1 == 'create_team' && c.$2['name'] == 'Cafe Nights'), isTrue);
  });

  testWidgets('an invitation waits in Alerts and is answered on its row', (tester) async {
    final f = _fake(state: 'invited', role: 'organizer');
    f.profile = f.profile!.copyWith(teams: [
      TeamSummary(id: 77, name: 'Lincoln Robotics', state: 'invited', invitedBy: 'Sam', invitedAt: DateTime.now()),
    ]);
    expect(f.bellCount, greaterThanOrEqualTo(1), reason: 'it counts in the badge');
    await pump(tester, TimelineScreen(userChannelSvc: f, socketClient: SocketClient.guest('t')));
    expect(find.text('Sam asked you to organize events for Lincoln Robotics'), findsOneWidget);
    await tapKey(tester, 'alerts-team-join-77');
    expect(f.calls.any((c) => c.$1 == 'respond_team_invite' && c.$2['team_id'] == 77 && c.$2['accept'] == true), isTrue);
    await tester.pump(const Duration(seconds: 5));
  });

  for (final (w, s) in const [(320.0, 1.0), (390.0, 3.1)]) {
    testWidgets('a team page holds at $w wide, text ×$s', (tester) async {
      final f = _fake();
      await pump(tester, ProfileScreen(userChannelSvc: f, embedded: true), width: w, scale: s);
      await tapKey(tester, 'profile-team-77');
      expect(tester.takeException(), isNull);
      await tapKey(tester, 'team-row-people');
      expect(tester.takeException(), isNull);
    });
  }
}
