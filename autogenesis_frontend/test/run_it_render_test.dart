// RENDER-AND-LOOK harness for RUN-IT-PLAN: draws the redesigned desk, the
// conversation on it, the jobs list and a host's Messages composer at device
// width, with real fonts, into PNGs to look at. Not an assertion suite, so it
// is skipped in an ordinary run — draw with:
//   RENDER=1 flutter test test/run_it_render_test.dart --update-goldens
// Button labels draw as blocks here (a face the loader does not supply); the
// layout around them is what this is for.

import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

class _FakeSvc extends BuildChannelService {
  _FakeSvc() : super(socketClient: SocketClient.guest('render'), buildId: 1);

  @override
  Future<Map<String, dynamic>?> hostDesk() async => desk;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => desk;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];

  @override
  Future<Map<String, dynamic>> hostActivity() async {
    final now = DateTime.now().toUtc();
    String ago(int h) => now.subtract(Duration(hours: h)).toIso8601String();
    return {
      'coming': {
        'rows': [
          {'detail': 'The day-before message goes out Friday at 10 AM'},
          {'detail': 'RSVPs close Thursday night'},
        ],
      },
      'entries': [
        {'at': ago(1), 'who': 'guests', 'text': 'Priya and Sam are coming', 'row': 'news:rsvps', 'unread': true},
        {'at': ago(2), 'who': 'mimi', 'text': 'Let Sam off the waitlist', 'row': 'watch:waitlist', 'undo': {'version_index': 3}},
        {'at': ago(3), 'who': 'alert', 'text': 'When 20 people are going: 20 are going', 'row': 'alert:9'},
        {'at': ago(30), 'who': 'you', 'text': "Sent a message to who hasn't answered"},
        {'at': ago(31), 'who': 'mimi', 'text': "2 things to sort: drinks unclaimed · 6 haven't answered", 'unread': false},
      ],
    };
  }

  @override
  Future<({String answer, List<Map<String, dynamic>> actions, bool plan})> askAssistant(
    String question, {
    List<Map<String, String>> history = const [],
    void Function(String text)? onDelta,
    String? picture,
  }) async =>
      (
        plan: false,
        answer: "Six people haven't answered: **Ana, Ben, Cleo** and 3 more. RSVPs close Thursday, so a nudge today gives them two days.",
        actions: <Map<String, dynamic>>[
          {'kind': 'blast', 'audience': 'not_responded', 'message': "Quick one – are you in for Saturday? Tap to answer by Thursday."},
          {'kind': 'remind', 'prompt': 'Tell me when 20 people are going'},
        ],
      );
}

Map<String, dynamic> _desk() => {
      'phase': 'closing_in',
      'subtitle': 'Sat 20 Sep · 18 going',
      'note': "18 are going and 6 haven't answered with RSVPs closing Thursday. Nobody has claimed drinks yet.",
      'headline': '2 things to sort',
      'section': 'Still needs doing',
      'rows': [
        {'id': 'chase', 'icon': 'clock', 'title': "6 haven't answered", 'detail': 'RSVPs close Thursday', 'label': 'Nudge', 'primary': true, 'urgent': true, 'action': {'kind': 'nudge', 'audience': 'not_responded'}},
        {'id': 'unclaimed:drinks', 'icon': 'hand', 'title': 'Drinks are unclaimed', 'detail': 'On the bring list', 'label': 'Ask', 'urgent': true, 'action': {'kind': 'nudge'}},
        {'id': 'weather', 'family': 'weather', 'icon': 'cloud-rain', 'title': 'Rain likely Saturday', 'detail': '70% after 4pm', 'label': 'Tell them', 'action': {'kind': 'blast'}},
        {'id': 'photos', 'icon': 'camera', 'title': 'Add a cover photo', 'detail': 'Pages with one get more answers', 'label': 'Add', 'action': {'kind': 'details'}},
        {'id': 'share', 'icon': 'link', 'title': 'Share the link again', 'detail': '', 'label': 'Share', 'action': {'kind': 'share'}},
      ],
      'concerns': [],
      'hints': ['Tell me if nobody claims turkey by Friday', "Who hasn't answered yet?", 'Tell me when 20 people RSVP'],
      'manager': {
        'act': {'on': true, 'waitlist': true},
        'shape': {'on': false},
        'log': [
          {'auto': true, 'summary': 'Let Sam off the waitlist', 'at': DateTime.now().toIso8601String()},
          {'auto': false, 'summary': 'Posted the parking note in the chat'},
          {'auto': true, 'summary': 'Answered "is there parking?"'},
        ],
      },
      'running': [
        for (final (id, title, kind) in [
          ('watch:shape', 'The page itself', 'watch'),
          ('watch:chase', "People who haven't answered", 'watch'),
          ('watch:waitlist', 'The waitlist', 'watch'),
          ('watch:weather', 'The weather', 'watch'),
          ('watch:roundup', 'The day-before roundup', 'watch'),
          ('watch:photos', 'Photos after', 'watch'),
          ('news:answers', 'Answers coming in', 'news'),
          ('news:guestbook', 'Guestbook signatures', 'news'),
          ('watch:transport', 'Rides', 'watch'),
          ('arc', 'The countdown', 'arc'),
          ('sched:1', 'Weekly digest', 'scheduled'),
          ('alert:9', 'When 20 people are going', 'alert'),
        ])
          {'id': id, 'title': title, 'detail': 'What it does, in one line.', 'kind': kind, 'enabled': true, 'pausable': true, 'cadence': 'daily', 'audience': id == 'arc' ? 'guests' : 'you', 'author': kind == 'alert' ? 'you' : 'platform', 'area': _areaOf(id)},
        // UX-AUDIT-10 H1 — the two kinds the list never had: a trigger the
        // model baked in (pausable, and it speaks to guests), and a reminder
        // the page queued for one moment (called off, never paused).
        {
          'id': 'auto:condition:0',
          'title': 'Your order is up – come to the window!',
          'detail': 'Built into your event when you described it.',
          'kind': 'automation',
          'enabled': true,
          'pausable': true,
          'cancellable': false,
          'words': true,
          'audience': 'guests',
          'cadence': 'when orders status becomes ready',
          'author': 'mimi',
          'area': 'built',
        },
        {
          'id': 'auto:once:d1',
          'title': 'Close the poll',
          'detail': "Queued by something on your event. It happens once, then it's gone.",
          'kind': 'automation',
          'enabled': true,
          'pausable': false,
          'cancellable': true,
          'words': false,
          'audience': 'you',
          'cadence': 'in 2 hours',
          'author': 'mimi',
          'area': 'built',
        },
      ],
      // UX-AUDIT-10 M1 — the sentences the page sends when somebody taps.
      'page_words': [
        {
          'id': 'auto:action:decline_offer',
          'title': 'Turn it down',
          'detail': 'One message, when somebody taps “Turn it down”.',
        },
        {
          'id': 'auto:action:assign_slot',
          'title': 'Give them a slot',
          'detail': 'One message, when somebody taps “Give them a slot” – including one by email.',
        },
      ],
      'areas': [
        {'id': 'people', 'title': "Who's coming", 'detail': "Answers, the waitlist, questions and anyone who hasn't replied"},
        {'id': 'bring', 'title': 'What people bring', 'detail': 'The bring list, rides and what people need'},
        {'id': 'day', 'title': 'The day', 'detail': 'The countdown, the forecast, changes and the plan for tomorrow'},
        {'id': 'page', 'title': 'The page', 'detail': "Photos, the guestbook and what's on the page"},
        {'id': 'built', 'title': 'Built into your event', 'detail': 'Schedules, reminders and the things that happen when your page changes'},
        {'id': 'yours', 'title': 'Watching for you', 'detail': ''},
      ],
      'watched': [
        {'family': 'weather', 'title': 'Rain on the day'},
        {'family': 'chase', 'title': "People who haven't answered"},
      ],
      'ran': [],
      'chaseable': true,
    };

String _areaOf(String id) => const {
      'watch:shape': 'page', 'watch:chase': 'people', 'watch:waitlist': 'people', 'watch:weather': 'day',
      'watch:roundup': 'day', 'watch:photos': 'page', 'news:answers': 'people', 'news:guestbook': 'page',
      'watch:transport': 'bring', 'arc': 'day', 'alert:9': 'yours',
    }[id] ?? 'built';

Future<void> _fonts() async {
  final cache = '${Platform.environment['FLUTTER_ROOT'] ?? ''}/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final f in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf', 'roboto-black.ttf']) {
    roboto.addFont(Future.value(ByteData.sublistView(File('$cache/$f').readAsBytesSync())));
  }
  await roboto.load();
  final montserrat = FontLoader('Montserrat');
  for (final f in ['Montserrat-Bold.ttf', 'Montserrat-Black.ttf']) {
    montserrat.addFont(Future.value(ByteData.sublistView(File('assets/fonts/$f').readAsBytesSync())));
  }
  await montserrat.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.sublistView(File('$cache/materialicons-regular.otf').readAsBytesSync())));
  await icons.load();
}

Widget _frame(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: Scaffold(body: SafeArea(child: child)),
    );

final _skip = Platform.environment['RENDER'] != '1';

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    if (!_skip) await _fonts();
  });

  Future<_FakeSvc> pumpDesk(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    final svc = _FakeSvc()
      ..isOwner = true
      ..desk = _desk();
    await tester.pumpWidget(_frame(HostDeskPanel(
      svc: svc,
      // An event's palette, in a face google_fonts cannot fetch (it throws,
      // and the tokens fall back to the platform font) — a test has no network.
      tokens: const DesignTokens(
        accent: Color(0xFF2E7EA8),
        mode: ThemeModeChoice.auto,
        font: FontPairing.geometric,
        density: Density.comfortable,
        radius: RadiusScale.soft,
        surfaceFamily: SurfaceFamily.slate,
        brightness: Brightness.light,
        customFont: 'HarnessFace',
      ),
      onIntent: (_) async {},
      onWatch: (p, c) async => 'When going reaches 20: notify you',
    )));
    await tester.pumpAndSettle();
    return svc;
  }

  testWidgets('desk home', skip: _skip, (tester) async {
    await pumpDesk(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/run_it_1_desk.png'));
  });

  testWidgets('desk conversation', skip: _skip, (tester) async {
    await pumpDesk(tester);
    await tester.enterText(find.byType(TextField), "Who hasn't answered?");
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/run_it_2_ask.png'));
    await tester.tap(find.text('Watch it'));
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/run_it_3_watched.png'));
  });

  testWidgets('activity', skip: _skip, (tester) async {
    await pumpDesk(tester);
    await tester.tap(find.text('See all'));
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/run_it_8_activity.png'));
  });

  // The desk's own door sits below the fold at 420x900, so every one of these
  // scrolls to it first. It used to be tapped directly, which is why this
  // harness stopped drawing at some point without anybody noticing – nothing
  // in an ordinary run enters here.
  Future<void> openJobs(WidgetTester tester) async {
    await tester.dragUntilVisible(
      find.byTooltip('Autopilot'),
      find.byType(ListView).first,
      const Offset(0, -140),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Autopilot'));
    await tester.pumpAndSettle();
  }

  testWidgets('jobs list', skip: _skip, (tester) async {
    await pumpDesk(tester);
    await openJobs(tester);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/run_it_4_jobs.png'));
    await tester.tap(find.text("Who's coming"));
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/run_it_4b_area.png'));
  });

  // UX-AUDIT-10 H1 / M1 / L1 — the area that holds what the model baked in
  // (now including a trigger and a queued one-off), and the words the page
  // sends. Drawn at a large font too, because the new meta line is a fourth
  // clause on a row that already wrapped.
  testWidgets('what the model built, and the words the page sends', skip: _skip, (tester) async {
    await pumpDesk(tester);
    await openJobs(tester);
    await tester.tap(find.text('Built into your event').first);
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/run_it_10_built.png'));

    await tester.tap(find.byIcon(Icons.arrow_back).first);
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.text('Words your page sends'),
      find.byType(ListView).first,
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/run_it_11_page_words.png'));
  });

  // (The host's "To" picker renders that stood here went with the picker –
  // MESSAGES-PLAN, Sep 25 2026. messages_plan_test.dart pins that the chat's
  // box is the same for a host as for a guest.)
}
