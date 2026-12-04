// THE CHAT'S DELETE + REPORT, on the client.
//
// What each viewer is OFFERED (the server holds the same rules and is the
// gate): your own message you may delete, a host may delete anyone's, and
// anybody else's you may report. Both doors are covered — the long-press and
// the visible "…" — and the report's reason reaches the service. Real fonts,
// at a narrow device width, so the name line with its new button is measured
// the way a device measures it.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/community_chat_panel.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

class _FakeSvc extends BuildChannelService {
  _FakeSvc({required bool host})
    : super(socketClient: SocketClient.guest('chat-actions'), buildId: 1) {
    isOwner = host;
  }

  final List<Map<String, dynamic>> messages = [
    {
      'id': 11,
      'body': 'See you at seven',
      'user_id': 1,
      'sender_key': '1',
      'inserted_at': '2026-09-16T18:00:00Z',
      'sender': {'id': 1, 'username': 'me', 'signature_name': 'Me'},
    },
    {
      'id': 12,
      'body': 'Buy my stuff at this link',
      'user_id': 2,
      'sender_key': '2',
      'inserted_at': '2026-09-16T18:10:00Z',
      'sender': {
        'id': 2,
        'username': 'priya',
        'signature_name': 'Priya Raghunathan-Whitfield',
      },
    },
    {
      'id': 13,
      'body': '10 people are coming.',
      'user_id': null,
      'sender_key': 'mimi',
      'kind': 'room:rsvp',
      'inserted_at': '2026-09-16T18:20:00Z',
      'sender': {'id': null, 'mimi': true, 'username': 'Mimi'},
    },
  ];

  final List<int> deleted = [];
  final List<(int, String?)> reported = [];
  final List<(int, String)> resolved = [];

  @override
  Future<Map<String, dynamic>?> hostDesk() async => desk;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => desk;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];

  @override
  Future<String?> resolveReport(int messageId, String decision) async {
    resolved.add((messageId, decision));
    return null;
  }

  @override
  List<Map<String, dynamic>> get chatMessages => List.unmodifiable(messages);

  @override
  Future<Map<String, dynamic>> loadMessages({
    int? beforeId,
    int limit = 30,
  }) async => {'messages': messages, 'hasMore': false};

  @override
  Future<String?> deleteMessage(int id) async {
    deleted.add(id);
    return null;
  }

  @override
  Future<String?> reportMessage(int id, {String? reason}) async {
    reported.add((id, reason));
    return null;
  }
}

Widget _frame(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
  home: Scaffold(body: SafeArea(child: child)),
);

Future<_FakeSvc> _pump(WidgetTester tester, {required bool host}) async {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final svc = _FakeSvc(host: host);
  await tester.pumpWidget(
    _frame(
      CommunityChatPanel(
        channel: svc,
        tokens: DesignTokens.fallback(Brightness.light),
        currentUserId: 1,
        currentMemberKey: '1',
        onClose: () {},
        chromeless: true,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return svc;
}

// The "…" buttons in list order: my message, theirs, Mimi's notice.
Finder _more(int i) => find.byTooltip('Message options').at(i);

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets(
    'every message offers its actions, and nothing overflows at 320',
    (tester) async {
      await _pump(tester, host: false);
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Message options'), findsNWidgets(3));
    },
  );

  testWidgets("a guest reports somebody else's message, with a reason", (
    tester,
  ) async {
    final svc = await _pump(tester, host: false);

    await tester.tap(_more(1));
    await tester.pumpAndSettle();
    expect(find.text('Report'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);

    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    expect(find.text("What's wrong with it?"), findsOneWidget);

    await tester.tap(find.text('Spam'));
    await tester.pumpAndSettle();
    expect(svc.reported, [(12, 'spam')]);
    expect(
      find.text("Thanks – the hosts and Mimi's team will take a look."),
      findsOneWidget,
    );
    // The capped snackbar holds a timer; let it run out.
    await tester.pump(const Duration(seconds: 30));
  });

  testWidgets('a report can go without a reason', (tester) async {
    final svc = await _pump(tester, host: false);
    await tester.tap(_more(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report without a reason'));
    await tester.pumpAndSettle();
    expect(svc.reported, [(12, null)]);
    await tester.pump(const Duration(seconds: 30));
  });

  testWidgets('your own message: Delete only, and only after the confirm', (
    tester,
  ) async {
    final svc = await _pump(tester, host: false);

    await tester.tap(_more(0));
    await tester.pumpAndSettle();
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Report'), findsNothing);

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this message?'), findsOneWidget);
    expect(svc.deleted, isEmpty);

    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(svc.deleted, [11]);
  });

  testWidgets("a guest cannot delete somebody else's words, or Mimi's", (
    tester,
  ) async {
    await _pump(tester, host: false);
    for (final i in [1, 2]) {
      await tester.tap(_more(i));
      await tester.pumpAndSettle();
      // The sheet DID open — otherwise "no Delete" proves nothing.
      expect(find.text('Report'), findsOneWidget);
      expect(find.text('Delete'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    "a host long-presses a guest's message and may delete or report it",
    (tester) async {
      final svc = await _pump(tester, host: true);

      await tester.longPress(find.text('Buy my stuff at this link'));
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsOneWidget);
      expect(find.text('Report'), findsOneWidget);

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(svc.deleted, [12]);
    },
  );

  // BLAST THIS (owner, Sep 29 2026): the chat never leaves the app, so a
  // host's own message goes further as a blast – the composer, with its words.
  testWidgets("a host's own message offers Blast this, which opens the composer with its words", (tester) async {
    await _pump(tester, host: true);

    await tester.longPress(find.text('See you at seven'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-blast-this')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-blast-this')));
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'See you at seven'), findsOneWidget);
    expect(find.text('How it reaches them', skipOffstage: false), findsOneWidget);
  });

  testWidgets("a guest's own message and a host's view of a guest's never offer Blast this", (tester) async {
    await _pump(tester, host: false);
    await tester.longPress(find.text('See you at seven'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-blast-this')), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    await _pump(tester, host: true);
    await tester.longPress(find.text('Buy my stuff at this link'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-blast-this')), findsNothing);
  });

  // The desk row the server builds for a reported message (EventBrief's
  // `proposal_action` for `kind: :report`), in the shape it arrives.
  Map<String, dynamic> reportDesk() => {
    'phase': 'closing_in',
    'subtitle': 'Sat 20 Sep',
    'headline': '1 thing to sort',
    'section': 'Still needs doing',
    'rows': [
      {
        'id': 'reports:12',
        'family': 'reports',
        'severity': 'attention',
        'icon': 'flag',
        'title': 'Someone reported a message from Priya',
        'detail': '“Buy my stuff at this link” – spam',
        'label': 'Decide',
        'urgent': true,
        'primary': true,
        'action': {
          'kind': 'report',
          'message_id': 12,
          'member_key': '2',
          'options': [
            {'value': 'remove', 'label': 'Remove message'},
            {'value': 'keep', 'label': 'Keep it'},
          ],
        },
      },
    ],
    'concerns': [],
    'manager': {
      'act': {'on': false},
      'shape': {'on': false},
      'log': [],
    },
    'running': [],
    'areas': [],
    'watched': [],
    'ran': [],
  };

  testWidgets(
    "the hosts' desk row offers Remove / Keep and sends the decision",
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final intents = <String>[];
      final svc = _FakeSvc(host: true)..desk = reportDesk();
      await tester.pumpWidget(
        _frame(
          HostDeskPanel(
            svc: svc,
            tokens: DesignTokens.fallback(Brightness.light),
            onIntent: (i) async => intents.add(i.kind),
            onWatch: (p, c) async => null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(
        find.text('Someone reported a message from Priya'),
        findsOneWidget,
      );
      // The row's answers, and no generic button beside them.
      expect(find.text('Remove message'), findsOneWidget);
      expect(find.text('Keep it'), findsOneWidget);
      expect(find.text('Decide'), findsNothing);

      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(svc.resolved, [(12, 'keep')]);
      await tester.pump(const Duration(seconds: 30));

      await tester.tap(find.text('Remove message'));
      await tester.pumpAndSettle();
      expect(find.text('Remove this message?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(svc.resolved, [(12, 'keep'), (12, 'remove')]);
      await tester.pump(const Duration(seconds: 30));

      await tester.tap(find.text('See who sent it'));
      await tester.pumpAndSettle();
      expect(intents, ['people']);
    },
  );

  testWidgets("a host may remove Mimi's own post too", (tester) async {
    final svc = await _pump(tester, host: true);
    await tester.longPress(find.text('10 people are coming.'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(svc.deleted, [13]);
  });
}
