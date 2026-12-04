// THE SERVER'S OWN REPLIES, THROUGH THE APP'S OWN HANDLERS (Oct 1 2026).
//
// Every other test here builds what the server sends by hand, so a key the
// server renamed kept passing: the fake still sent the old name. The files in
// test/contract/ were written by the REAL server – a dated potluck, a weekly
// run club and a date poll, made through the gallery's "Use this template",
// opened over real channels by their host and by link guests
// (autogenesis/test/autogenesis_web/contract_fixtures_test.exs).
//
// Each file holds the reply as it crossed the wire and `expect`: what the
// server knows to be true, read from its own tables and never from the reply.
// Each reply goes through the handler the live app uses (`absorb…ForTest` is
// the same function the socket path calls), and what the app understood is
// held to `expect`. The pages are then drawn.
//
// When the server changes a reply on purpose, its test says so and rewrites
// these files (CONTRACT_WRITE=1); this test then says whether the app still
// reads them.

import 'dart:convert';
import 'dart:io';

import 'package:autogenesis_frontend/auth/auth_service.dart';
import 'package:autogenesis_frontend/auth/auth_state.dart';
import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/services/user_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/event_rail.dart';
import 'package:autogenesis_frontend/ui/guest_event_screen.dart';
import 'package:autogenesis_frontend/ui/miniapp_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

Map<String, dynamic> _fixture(String name) =>
    jsonDecode(File('test/contract/$name.json').readAsStringSync()) as Map<String, dynamic>;

Map<String, dynamic> _map(Object? v) => Map<String, dynamic>.from(v as Map);

/// A channel that has read [name]'s join reply exactly as a live join does.
BuildChannelService _joined(String name) {
  final reply = _map(_fixture(name)['reply']);
  final svc = BuildChannelService(
    socketClient: SocketClient.guest('contract'),
    buildId: _map(reply['build'])['id'] as int,
  );
  svc.absorbJoinReplyForTest(reply);
  return svc;
}

/// JSON gives 1 where Dart computed 1.0; a number is a number.
Object? _plain(Object? v) => v is num ? v.toDouble() : v;

class _SignedIn extends AuthState {
  @override
  AuthResult? get current => AuthResult(token: 't', userId: 7001, email: 'host@example.com');
}

/// Draws [svc] the way the app opens it – the guest page for a link guest,
/// the event screen for a host – and returns every error the framework
/// reported while it did.
Future<List<String>> _draw(WidgetTester tester, BuildChannelService svc, {required bool host}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);

  final problems = <String>[];
  final original = FlutterError.onError;
  FlutterError.onError = (d) => problems.add('${d.exception}'.split('\n').first);

  await tester.pumpWidget(host
      ? ChangeNotifierProvider<AuthState>.value(
          value: _SignedIn(),
          child: MaterialApp(
            home: MiniappScreen(
              socketClient: SocketClient.guest('contract'),
              userChannelSvc: FakeUserChannel(userId: 7001),
              buildId: svc.buildId,
              isOwner: true,
              channelForTest: svc,
            ),
          ),
        )
      : MaterialApp(home: GuestEventScreen(buildId: svc.buildId, channelForTest: svc)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  // Handed back INSIDE the test: the binding asserts on any later error
  // while the handler is still ours.
  FlutterError.onError = original;
  // The funnel's flush timer is armed by mounting a screen, and the pending
  // timer check runs before any tearDown.
  FunnelClient.instance.detach();
  return problems;
}

/// Every line of text on screen, for a failure to say where it landed.
String _texts(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
    .where((s) => s.trim().isNotEmpty)
    .take(40)
    .join(' | ');

void main() {
  setUpAll(() async {
    // Real events name their own faces, and a test cannot fetch them.
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    standInGoogleFonts();
    SharedPreferences.setMockInitialValues({});
    await loadRealFonts();
  });

  const joins = {
    'join_host_dated': true,
    'join_guest_dated': false,
    'join_host_series': true,
    'join_guest_undecided': false,
  };

  for (final entry in joins.entries) {
    group(entry.key, () {
      final expected = _map(_fixture(entry.key)['expect']);

      test('the app reads who this viewer is and what the event is', () {
        final svc = _joined(entry.key);
        expect(svc.appTitle, expected['title']);
        expect(svc.isOwner, expected['is_owner']);
        expect(svc.viewerTier, expected['viewer_tier']);
        // The page and the RSVP arrive with the join, or nothing draws.
        expect(svc.ast?['screens'], isA<Map>());
        expect(svc.rsvp, isA<Map>());
      });

      test(r'$context.event agrees with the server, key for key', () {
        final svc = _joined(entry.key);
        final server = _map(expected['event']);
        // The server test refuses an empty map; this guards the file.
        expect(server, isNotEmpty);
        final app = svc.eventContext;
        final disagree = <String>[
          for (final k in server.keys)
            if (_plain(app[k]) != _plain(server[k])) '$k: app ${jsonEncode(app[k])}, server ${jsonEncode(server[k])}',
        ];
        expect(disagree, isEmpty, reason: disagree.join('\n'));
      });

      testWidgets('the page draws without an error', (tester) async {
        final svc = _joined(entry.key);
        final problems = await _draw(tester, svc, host: entry.value);
        expect(problems, isEmpty, reason: problems.join('\n'));
        // Reached the event's page, not a loading or sorry screen. (Not its
        // name: a page's words are its own, and the date poll's never says it.)
        expect(find.byType(AstRenderer), findsWidgets, reason: 'On screen: ${_texts(tester)}');
        expect(_texts(tester), isNotEmpty);
      });
    });
  }

  test('rsvp_guest_going: the answer and the count reach the app', () {
    final f = _fixture('rsvp_guest_going');
    final expected = _map(f['expect']);
    final svc = _joined('join_guest_dated');
    // Before: the guest has not answered.
    expect(_map(svc.rsvp!)['mine'], anyOf(isNull, predicate((m) => (m as Map)['status'] != 'going')));

    svc.absorbRsvpReplyForTest(_map(f['reply']));

    final rsvp = _map(svc.rsvp!);
    expect(_map(rsvp['mine'])['status'], expected['status']);
    expect(_map(rsvp['counts'])['going'], expected['going']);
  });

  test("dispatch_host_add_course: the state, the host's cleared field and the toast", () {
    final f = _fixture('dispatch_host_add_course');
    final expected = _map(f['expect']);
    final svc = _joined('join_host_dated');
    final before = (svc.state['courses'] as List).length;

    svc.absorbDispatchReplyForTest(_map(f['reply']));

    final courses = svc.state['courses'] as List;
    expect(courses.length, expected['courses']);
    expect(courses.length, before + 1);
    expect(courses.map((c) => (c as Map)['label']), contains(expected['course']));
    expect(svc.localState[expected['cleared']], anyOf(isNull, ''));
    expect(
      svc.pendingEffects.where((e) => e['type'] == 'toast').map((e) => e['message']),
      contains(expected['toast']),
    );
  });

  group('home_list_builds', () {
    final f = _fixture('home_list_builds');
    final events = (_map(f['expect'])['events'] as List).map(_map).toList();

    List<Build> parsed() {
      final svc = UserChannelService(socketClient: SocketClient.guest('contract'), userId: 7001);
      svc.absorbBuildListForTest(_map(f['reply']));
      return svc.builds;
    }

    test('every row reads as the server knows the event', () {
      final builds = parsed();
      expect(builds.length, events.length);
      for (final e in events) {
        final b = builds.firstWhere((b) => b.id == e['id']);
        expect(b.title, e['title']);
        expect(b.lifecycle, e['lifecycle']);
        expect(b.lifecycleParam, e['lifecycle_param']);
        expect(b.lifecycleNext, e['lifecycle_next']);
        expect(b.lifecycleLabel, e['lifecycle_label']);
        // A row with no `status` reads as still being made, and never
        // reaches the date rules at all.
        expect(b.isGenerating, isFalse, reason: '${b.title} reads as still being made');
      }
    });

    test('only the unopened event offers its first invite', () {
      expect(parsed().where((b) => b.offerFirstInvite).map((b) => b.id), [9002]);
    });

    testWidgets('the rail draws the dated event, and the undecided one after it', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: EventRail(builds: parsed(), onOpen: (_) {}, onCreate: () {}, showCreate: false),
        ),
      ));
      await tester.pump();

      final dated = events.firstWhere((e) => e['lifecycle'] == 'dated')['title'] as String;
      final undecided = events.firstWhere((e) => e['lifecycle'] == 'tbd')['title'] as String;
      expect(find.text(dated), findsOneWidget);
      expect(find.text(undecided), findsOneWidget);
      // Undated events sit at the end of the river.
      expect(tester.getTopLeft(find.text(undecided)).dy, greaterThan(tester.getTopLeft(find.text(dated)).dy));
    });
  });
}
