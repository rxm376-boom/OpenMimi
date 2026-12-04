// WHO IS MIMI, on the client.
//
// The server introduces Mimi once per guest (Autogenesis.MimiIntro); the chat
// draws that line under the first Mimi notice, and tapping "Mimi" opens the
// explainer – the one door since Sep 17 2026. Real fonts, 390 wide, at 1x and at 3.1x text,
// with the text size wrapping the NAVIGATOR so the sheet is measured at the
// same size as the page it opens from.

import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/community_chat_panel.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/mimi_explainer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

const _intro = "Hi, I'm Mimi 👋 I'm helping Sam with Taco night.";

class _FakeSvc extends BuildChannelService {
  _FakeSvc({required bool host}) : super(socketClient: SocketClient.guest('mimi-explainer'), buildId: 7) {
    isOwner = host;
    ownerSignatureName = 'Sam';
  }

  final List<Map<String, dynamic>> messages = [
    {
      'id': 21,
      'body': 'It might rain – bring a jacket.',
      'user_id': null,
      'sender_key': 'mimi',
      'meta': {'intro': _intro},
      'inserted_at': '2026-09-16T18:20:00Z',
      'sender': {'id': null, 'mimi': true, 'username': 'Mimi'},
    },
    {
      'id': 22,
      'body': 'Still on for 6.',
      'user_id': null,
      'sender_key': 'mimi',
      'meta': <String, dynamic>{},
      'inserted_at': '2026-09-16T18:30:00Z',
      'sender': {'id': null, 'mimi': true, 'username': 'Mimi'},
    },
  ];

  @override
  Future<Map<String, dynamic>?> hostDesk() async => null;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => null;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];

  @override
  List<Map<String, dynamic>> get chatMessages => List.unmodifiable(messages);

  @override
  Future<Map<String, dynamic>> loadMessages({int? beforeId, int limit = 30}) async =>
      {'messages': messages, 'hasMore': false};
}

Future<void> _frame(WidgetTester tester, Widget child, {double scale = 1.0}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: nav!,
      ),
      home: Scaffold(body: SafeArea(child: child)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<_FakeSvc> _chat(WidgetTester tester, {required bool host, double scale = 1.0}) async {
  final svc = _FakeSvc(host: host);
  await _frame(
    tester,
    CommunityChatPanel(
      channel: svc,
      tokens: DesignTokens.fallback(Brightness.light),
      currentUserId: 1,
      currentMemberKey: '1',
      onClose: () {},
      chromeless: true,
    ),
    scale: scale,
  );
  return svc;
}

// Inside an event the explainer is an event panel page; its rows are the proof it opened.
Finder get _sheetTitle => find.byType(MimiExplainerBody);

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets('a guest sees the introduction under the first Mimi notice only', (tester) async {
    await _chat(tester, host: false);
    expect(tester.takeException(), isNull);
    // Both notices drew – so one introduction is a real "only the first".
    expect(find.text('It might rain – bring a jacket.'), findsOneWidget);
    expect(find.text('Still on for 6.'), findsOneWidget);
    expect(find.textContaining(_intro), findsOneWidget);
  });

  testWidgets('a host is not introduced to Mimi', (tester) async {
    await _chat(tester, host: true);
    expect(find.text('It might rain – bring a jacket.'), findsOneWidget);
    expect(find.textContaining(_intro), findsNothing);
  });

  testWidgets('tapping "Mimi" on a notice opens the explainer, and it closes', (tester) async {
    await _chat(tester, host: false);
    expect(_sheetTitle, findsNothing);

    await tester.tap(find.text('Mimi').first);
    await tester.pumpAndSettle();
    expect(_sheetTitle, findsOneWidget);
    expect(find.text("Sam's helper for this event"), findsOneWidget);
    expect(find.textContaining("I can't chat back"), findsOneWidget);
    // Two rows, not four (Sep 17 2026): no disclaimer row, no mute advice.
    expect(find.textContaining('Mute this event'), findsNothing);
    expect(find.textContaining('okayed everything'), findsNothing);
    expect(tester.takeException(), isNull);

    // The house panel's own close, not a button of the explainer's.
    expect(find.byType(EventPanelPage), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(_sheetTitle, findsNothing);
    // Let the telemetry batch's flush timer run out.
    await tester.pump(const Duration(seconds: 11));
  });

  // ONE DOOR (owner, Sep 17 2026): the introduction is plain words now, with
  // no "Who's Mimi?" on the end – her name is the way to her card.
  testWidgets('the introduction is words, not a second door', (tester) async {
    await _chat(tester, host: false);
    expect(find.textContaining(kMimiExplainerTitle), findsNothing);
    await tester.tap(find.textContaining(_intro));
    await tester.pumpAndSettle();
    expect(_sheetTitle, findsNothing);
  });

  testWidgets('at 3.1x text the notice and the sheet still fit 390', (tester) async {
    await _chat(tester, host: false, scale: 3.1);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Mimi').first);
    await tester.pumpAndSettle();
    expect(_sheetTitle, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('the sheet on its own, in the house colours, at 3.1x', (tester) async {
    await _frame(
      tester,
      const MimiExplainerSheet(hostName: 'Priya Raghunathan-Whitfield', eventTitle: 'The Annual Neighbourhood Potluck'),
      scale: 3.1,
    );
    expect(tester.takeException(), isNull);
    expect(find.text(kMimiExplainerTitle), findsOneWidget);
  });

  testWidgets('it wears the house chrome: an event panel inside an event, the adaptive sheet on home', (tester) async {
    Future<void> open(Size size, String name, {DesignTokens? tokens}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: TextButton(
                onPressed: () => showMimiExplainer(ctx,
                    door: 'chat', hostName: 'Sam', eventTitle: 'Taco night', tokens: tokens),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(MimiExplainerBody), findsOneWidget);
      if (Platform.environment['RENDER'] == '1') {
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/mimi_explainer_$name.png'));
      }
    }

    Future<void> shut() async {
      await tester.tap(tester.any(find.byTooltip('Close')) ? find.byTooltip('Close') : find.text('Got it'));
      await tester.pumpAndSettle();
      expect(find.byType(MimiExplainerBody), findsNothing);
    }

    final event = DesignTokens.fallback(Brightness.light);

    await open(const Size(390, 844), 'event_device', tokens: event);
    expect(find.byType(EventPanelPage), findsOneWidget);
    await shut();

    await open(const Size(1440, 900), 'event_desktop', tokens: event);
    expect(find.byType(EventPanelPage), findsOneWidget);
    await shut();

    await open(const Size(390, 844), 'home_device');
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(MimiExplainerSheet), findsOneWidget);
    await shut();

    await open(const Size(1440, 900), 'home_desktop');
    expect(find.byType(Dialog), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
  });

  group('the copy', () {
    test('house rules: en dashes, device not phone, event not app or page', () {
      for (final hostName in [null, 'Sam']) {
        for (final l in mimiExplainerLines(hostName: hostName, eventTitle: 'Taco night')) {
          final words = '${l.title} ${l.body}';
          expect(words.contains('—'), isFalse, reason: words);
          expect(RegExp(r'\b(phone|app|page)\b', caseSensitive: false).hasMatch(words), isFalse, reason: words);
        }
      }
      expect(mimiExplainerLines().first.title, "The host's helper for this event");
      expect(mimiExplainerLines(hostName: 'Sam'), hasLength(2));
    });
  });
}
