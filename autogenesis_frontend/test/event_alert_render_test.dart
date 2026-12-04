// RENDER-AND-LOOK harness for EVENT-ALERTS-PLAN §3.4: the desk's watch row in
// its four states — reading, previewed, refused, and not an event pattern —
// plus the row after "Watch it". The drawings are skipped in an ordinary run
// (the three WALK-LOG journey 4 assertions always run) — draw with:
//   RENDER=1 flutter test test/event_alert_render_test.dart --update-goldens
// Same fonts and fake service shape as run_it_render_test.dart.

import 'dart:async';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:autogenesis_frontend/ui/event_alert_form.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

class _FakeSvc extends BuildChannelService {
  _FakeSvc(this.watchReply) : super(socketClient: SocketClient.guest('render'), buildId: 1);

  /// What the preview does: a reply, a refusal (throws), or never answers.
  final Future<Map<String, dynamic>> Function() watchReply;

  /// Extra fields on the one card the assistant returns ("said"), and the
  /// host's words the preview was handed (WALK-LOG journey 4).
  Map<String, dynamic> card = const {};
  String? lastSaid;

  @override
  Future<Map<String, dynamic>?> hostDesk() async => desk;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => desk;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];

  @override
  Future<({String answer, List<Map<String, dynamic>> actions, bool plan})> askAssistant(
    String question, {
    List<Map<String, String>> history = const [],
    void Function(String text)? onDelta,
    String? picture,
  }) async =>
      (
        plan: false,
        answer: "I'd watch the bring list for turkey and tell you Friday morning if it's still open.",
        actions: <Map<String, dynamic>>[
          {'kind': 'remind', 'prompt': question, ...card},
        ],
      );

  @override
  Future<Map<String, dynamic>> previewWatch(String sentence, {int? ruleId, String? said, String? replaces}) {
    lastSaid = said;
    return watchReply();
  }

  @override
  Future<Map<String, dynamic>> commitWatch(String token, {List<String>? channels}) async =>
      {'rule_id': 9, 'sentence': 'If Turkey is still unclaimed on Fri 18 Sep', 'status': 'created'};
}

Map<String, dynamic> _desk() => {
      'phase': 'closing_in',
      'subtitle': 'Sat 19 Sep · 18 going',
      'rows': [],
      'concerns': [],
      'hints': [],
      'manager': {'act': {'on': false}, 'shape': {'on': false}, 'log': []},
      'running': [],
      'areas': [],
      'watched': [],
      'ran': [],
    };

Future<void> _fonts() async {
  final cache = '${Platform.environment['FLUTTER_ROOT'] ?? ''}/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final f in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf', 'roboto-black.ttf']) {
    roboto.addFont(Future.value(ByteData.sublistView(File('$cache/$f').readAsBytesSync())));
  }
  await roboto.load();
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

  testWidgets('the event picker opens free-form alert review and the email switch', (tester) async {
    final svc = _FakeSvc(() async => {'kind': 'event', 'sentence': 'Notify at seven guests.', 'token': 'preview'});
    await tester.pumpWidget(_frame(EventAlertForm(svc: svc)));
    await tester.tap(find.text('People going'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Describe another condition or action'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Notify me at seven guests.');
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Notify at seven guests.'), findsOneWidget);
    expect(tester.widget<EventPanelSwitchRow>(find.byType(EventPanelSwitchRow)).value, false);
    await tester.tap(find.text('Also notify me by email'));
    await tester.pumpAndSettle();
    expect(tester.widget<EventPanelSwitchRow>(find.byType(EventPanelSwitchRow)).value, true);
  });

  Future<_FakeSvc> ask(WidgetTester tester, Future<Map<String, dynamic>> Function() preview, String sentence,
      {bool settle = true, Map<String, dynamic> card = const {}}) async {
    tester.view.physicalSize = const Size(420, 760);
    tester.view.devicePixelRatio = 1;
    final svc = _FakeSvc(preview)
      ..isOwner = true
      ..card = card
      ..desk = _desk();
    await tester.pumpWidget(_frame(HostDeskPanel(
      svc: svc,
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
      onWatch: (p, c) async => 'set up through the general route',
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), sentence);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    return svc;
  }

  // ── WALK-LOG journey 4: assertions, run in every suite ──────────────────

  testWidgets('a send to guests says who gets it and sets up, it does not watch', (tester) async {
    await ask(
      tester,
      () async => {
        'token': 't',
        'kind': 'none',
        'sentence': 'Message everyone "Buy your gift" – Mondays at 9:00 AM',
        'detail': 'Everyone on the event gets these exact words, signed Mimi',
        'words': 'Buy your gift',
        'can_act': false,
        'already': false,
      },
      'every Monday, remind everyone to buy their gift',
    );
    expect(find.text('Set it up'), findsOneWidget);
    expect(find.text('Watch it'), findsNothing);
    expect(find.text('Guests get it in the event and on their device'), findsOneWidget);
    expect(find.text('Email them too'), findsOneWidget);
    expect(find.text('In-app and on your device'), findsNothing);
  });

  Future<Map<String, dynamic>> countReply() async => {
        'token': 't',
        'kind': 'count',
        'sentence': 'When 20 people are going',
        'detail': null,
        'can_act': false,
        'already': false,
      };

  testWidgets('the card quotes what the host typed, and hands it to the preview', (tester) async {
    final svc = await ask(tester, countReply, 'tell me when 20 people RSVP',
        card: {'said': 'when 20 say yes let me know'});
    expect(find.textContaining('You said: "when 20 say yes let me know"'), findsOneWidget);
    expect(svc.lastSaid, 'when 20 say yes let me know');
    // The host's own alert keeps its own wording.
    expect(find.text('Watch it'), findsOneWidget);
    expect(find.text('In-app and on your device'), findsOneWidget);
  });

  testWidgets("without the host's words, the card says it is Mimi's reading", (tester) async {
    final svc = await ask(tester, countReply, 'tell me when 20 people RSVP');
    expect(find.textContaining('Mimi read this as: "tell me when 20 people RSVP"'), findsOneWidget);
    expect(find.textContaining('You said'), findsNothing);
    expect(svc.lastSaid, isNull);
  });

  testWidgets('reading', skip: _skip, (tester) async {
    final never = Completer<Map<String, dynamic>>();
    await ask(tester, () => never.future, 'tell me if nobody claims turkey by friday', settle: false);
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/event_alert_1_reading.png'));
  });

  testWidgets('previewed, then watching', skip: _skip, (tester) async {
    await ask(
      tester,
      () async => {
        'token': 't',
        'kind': 'still',
        'sentence': 'If Turkey is still unclaimed on Fri 18 Sep',
        'detail': null,
        'can_act': false,
        'already': false,
      },
      'tell me if nobody claims turkey by friday',
    );
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/event_alert_2_preview.png'));
    await tester.tap(find.text('Watch it'));
    await tester.pumpAndSettle();
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/event_alert_3_watching.png'));
  });

  testWidgets('already true', skip: _skip, (tester) async {
    await ask(
      tester,
      () async => {
        'token': 't',
        'kind': 'count',
        'sentence': 'When 20 people are going',
        'detail': '23 people are going now – Mimi tells you the next time it happens.',
        'can_act': false,
        'already': true,
      },
      'tell me when 20 people RSVP',
    );
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/event_alert_4_already.png'));
  });

  testWidgets('refused', skip: _skip, (tester) async {
    await ask(
      tester,
      () async => throw Exception('I don\'t see "Zed" on this event. People here: Sam, Priya, Jo.'),
      'when Zed answers let me know',
    );
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/event_alert_5_refused.png'));
  });

  testWidgets('not an event pattern', skip: _skip, (tester) async {
    await ask(
      tester,
      () async => {'token': 't', 'kind': 'none', 'sentence': null, 'detail': null, 'can_act': false, 'already': false},
      'tell me when the Lakers win',
    );
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/event_alert_6_none.png'));
  });
}
