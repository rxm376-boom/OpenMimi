// SCHEDULE IT IN THE CHAT (owner, Sep 25 2026). The desk's one-way "Message
// people" went; a host picks when a message goes from inside the chat, and
// what they scheduled sits at the foot of THEIR chat until it goes. What these
// pin: only a host gets the clock and sees the scheduled ones; each opens
// Coming up's own controls on its key (the one door, `mimi_intent`); Delete
// asks first; and a Coming-up line offers "Change the time" exactly when the
// server says it can move – the countdown never does. Real fonts, at 320
// wide and at iOS's largest text.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/community_chat_panel.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:autogenesis_frontend/widgets/send_time_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

String _in(Duration d) => DateTime.now().add(d).toUtc().toIso8601String();

class _Svc extends BuildChannelService {
  _Svc({required bool host}) : super(socketClient: SocketClient.guest('chat-schedule'), buildId: 1) {
    isOwner = host;
  }

  final calls = <String>[];
  List<Map<String, dynamic>> scheduled = const [];

  @override
  List<Map<String, dynamic>> get scheduledChat => scheduled;

  @override
  Future<void> loadScheduledChat() async => calls.add('load');

  @override
  List<Map<String, dynamic>> get chatMessages => const [
        {
          'id': 11,
          'body': 'See you at seven',
          'user_id': 2,
          'sender_key': '2',
          'inserted_at': '2026-09-16T18:00:00Z',
          'sender': {'id': 2, 'username': 'priya', 'signature_name': 'Priya'},
        },
      ];

  @override
  Future<Map<String, dynamic>> loadMessages({int? beforeId, int limit = 30}) async => {'messages': chatMessages, 'hasMore': false};

  @override
  Future<String?> mimiIntent(String op, String key, {String? words, bool always = false, String? door, DateTime? at}) async {
    calls.add('intent:$op:$key${words == null ? '' : ':$words'}${at == null ? '' : ':at'}:${door ?? ''}');
    return null;
  }

  @override
  Future<Map<String, dynamic>?> hostDesk() async => desk;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => desk;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];
}

Map<String, dynamic> _scheduled({String state = 'planned', int senderId = 1, String? name}) => {
      'id': 5,
      'key': 'send:5',
      'body': 'Parking is on Oak St – come in the side gate',
      'at': _in(const Duration(days: 2)),
      'state': state,
      'sender_id': senderId,
      'sender_name': name,
    };

Future<_Svc> _pumpChat(WidgetTester tester, {required bool host, List<Map<String, dynamic>> scheduled = const [], double scale = 1}) async {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final svc = _Svc(host: host)..scheduled = scheduled;
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    builder: (ctx, nav) => MediaQuery(data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)), child: nav!),
    home: Scaffold(
      body: SafeArea(
        child: CommunityChatPanel(
          channel: svc,
          tokens: DesignTokens.fallback(Brightness.light),
          currentUserId: 1,
          currentMemberKey: '1',
          onClose: () {},
          chromeless: true,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  FunnelClient.instance.detach();
  return svc;
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  group('the chat', () {
    testWidgets("a host's box has the clock; a guest's does not", (tester) async {
      await _pumpChat(tester, host: true);
      expect(find.byKey(const ValueKey('chat-schedule')), findsOneWidget);
      expect(find.byTooltip('Schedule it – pick when it goes'), findsOneWidget);

      await _pumpChat(tester, host: false);
      expect(find.byKey(const ValueKey('chat-schedule')), findsNothing);
    });

    testWidgets('the clock with nothing written asks for the words first, and opens no picker', (tester) async {
      await _pumpChat(tester, host: true);
      await tester.tap(find.byKey(const ValueKey('chat-schedule')));
      await tester.pump();
      expect(find.text('Write the message first, then pick when it goes.'), findsOneWidget);
      expect(find.byType(DatePickerDialog), findsNothing);
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('with words, the clock asks for a day', (tester) async {
      await _pumpChat(tester, host: true);
      await tester.enterText(find.byType(TextField), 'Doors open at 7');
      await tester.tap(find.byKey(const ValueKey('chat-schedule')));
      await tester.pumpAndSettle();
      expect(find.text('When should it go?'), findsOneWidget);
    });

    testWidgets('a host sees what is scheduled at the foot, said to be theirs alone', (tester) async {
      await _pumpChat(tester, host: true, scheduled: [_scheduled()]);
      expect(tester.takeException(), isNull);
      expect(find.text('Scheduled – only hosts can see these'), findsOneWidget);
      expect(find.text('Parking is on Oak St – come in the side gate'), findsOneWidget);
      final at = DateTime.parse(_scheduled()['at'] as String);
      expect(find.text(sendTimeLabel(at)), findsOneWidget);
      // Below what has been said.
      expect(
        tester.getTopLeft(find.text('Parking is on Oak St – come in the side gate')).dy,
        greaterThan(tester.getTopLeft(find.text('See you at seven')).dy),
      );
    });

    testWidgets("a co-host's scheduled message says whose it is", (tester) async {
      await _pumpChat(tester, host: true, scheduled: [_scheduled(senderId: 7, name: 'Sam')]);
      final at = DateTime.parse(_scheduled()['at'] as String);
      expect(find.text('Sam · ${sendTimeLabel(at)}'), findsOneWidget);
    });

    // Review, Sep 25 2026: a co-host's message goes out under their name, so
    // another host may only stop it – never reword, re-time, send or delete it.
    testWidgets("a co-host's scheduled message offers only Stop, and says who can change it", (tester) async {
      final svc = await _pumpChat(tester, host: true, scheduled: [_scheduled(senderId: 7, name: 'Sam')]);
      await tester.tap(find.text('Parking is on Oak St – come in the side gate'));
      await tester.pumpAndSettle();
      for (final t in ['Change the time', 'Edit', 'Send now', 'Delete']) {
        expect(find.text(t), findsNothing, reason: t);
      }
      expect(find.text('Stop it'), findsOneWidget);
      expect(find.textContaining('Only Sam can change'), findsOneWidget);
      await tester.tap(find.text('Stop it'));
      await tester.pumpAndSettle();
      expect(svc.calls, contains('intent:stop:send:5:chat'));
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets("a co-host's switched-off message can be turned back on, and nothing more", (tester) async {
      final svc = await _pumpChat(tester, host: true, scheduled: [_scheduled(senderId: 7, name: 'Sam', state: 'stopped')]);
      await tester.tap(find.text('Parking is on Oak St – come in the side gate'));
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsNothing);
      await tester.tap(find.text('Turn it back on'));
      await tester.pumpAndSettle();
      expect(svc.calls, contains('intent:resume:send:5:chat'));
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('a guest never sees a scheduled message, even if one reached the list', (tester) async {
      await _pumpChat(tester, host: false, scheduled: [_scheduled()]);
      expect(find.text('Scheduled – only hosts can see these'), findsNothing);
      expect(find.text('Parking is on Oak St – come in the side gate'), findsNothing);
    });

    testWidgets("its controls are Coming up's, on its key – Send now", (tester) async {
      final svc = await _pumpChat(tester, host: true, scheduled: [_scheduled()]);
      await tester.tap(find.text('Parking is on Oak St – come in the side gate'));
      await tester.pumpAndSettle();
      for (final t in ['Change the time', 'Edit', 'Send now', 'Delete']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      await tester.tap(find.text('Send now'));
      await tester.pumpAndSettle();
      expect(svc.calls, containsAllInOrder(['intent:send_now:send:5:chat', 'load']));
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('Delete asks first', (tester) async {
      final svc = await _pumpChat(tester, host: true, scheduled: [_scheduled()]);
      await tester.tap(find.text('Parking is on Oak St – come in the side gate'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Delete this scheduled message?'), findsOneWidget);
      expect(svc.calls.where((c) => c.startsWith('intent:')), isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(svc.calls, contains('intent:delete:send:5:chat'));
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('one switched off from Coming up says so, and offers Turn it back on', (tester) async {
      final svc = await _pumpChat(tester, host: true, scheduled: [_scheduled(state: 'stopped')]);
      expect(find.text("Switched off – it won't go"), findsOneWidget);
      await tester.tap(find.text('Parking is on Oak St – come in the side gate'));
      await tester.pumpAndSettle();
      expect(find.text('Send now'), findsNothing);
      await tester.tap(find.text('Turn it back on'));
      await tester.pumpAndSettle();
      expect(svc.calls, contains('intent:resume:send:5:chat'));
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets("at iOS's largest text on a 320 device nothing overflows", (tester) async {
      await _pumpChat(tester, host: true, scheduled: [_scheduled(senderId: 7, name: 'Priya Raghunathan-Whitfield')], scale: 3.1);
      expect(tester.takeException(), isNull);
    });
  });

  group('Coming up', () {
    Map<String, dynamic> desk() => {
          'needs': const <Map<String, dynamic>>[],
          'handling': {'handle': 0, 'ask': 1, 'off': 0, 'all': false},
          'coming': {
            'dated': [
              {'key': 'send:5', 'id': 5, 'job': 'yours', 'kind': 'yours', 'channel': 'chat', 'state': 'planned', 'title': 'Parking', 'words': 'Parking is on Oak St', 'audience': 'the group chat', 'at': _in(const Duration(hours: 30)), 'by': 'you', 'can': ['stop', 'edit', 'move', 'send_now']},
              // A co-host's (review, Sep 25 2026): the server offers only Stop.
              {'key': 'send:6', 'id': 6, 'job': 'yours', 'kind': 'yours', 'channel': 'alerts', 'state': 'planned', 'title': 'Bring', 'words': 'Bring a chair', 'audience': 'everyone', 'at': _in(const Duration(hours: 35)), 'by': 'host', 'by_name': 'Sam', 'can': ['stop']},
              {'key': 'arc:d1:x', 'job': 'arc', 'kind': 'scheduled', 'state': 'planned', 'title': 'Party is tomorrow', 'words': 'See you tomorrow.', 'audience': 'everyone coming', 'at': _in(const Duration(hours: 40)), 'by': 'countdown', 'can': ['stop', 'edit']},
            ],
            'if': const [],
          },
          'done': const [],
          'jobs': const [],
          'areas': const [],
          'running': const [],
          'manager': const {'act': {'on': false}, 'shape': {'on': false}},
          'hints': const [],
          'watched': const [],
          'ran': const [],
        };

    Future<_Svc> pumpDesk(WidgetTester tester, {bool writing = false}) async {
      tester.view.physicalSize = const Size(420, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final svc = _Svc(host: true)..desk = {...desk(), if (writing) 'writing_words': true};
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HostDeskPanel(svc: svc, tokens: DesignTokens.fallback(Brightness.light), onIntent: (_) async {}, onWatch: (p, c) async => null),
        ),
      ));
      await tester.pumpAndSettle();
      FunnelClient.instance.detach();
      return svc;
    }

    testWidgets('a message scheduled in the chat says so, and its time can be changed', (tester) async {
      await pumpDesk(tester);
      expect(find.text('Your message in the chat: “Parking is on Oak St”'), findsOneWidget);
      expect(find.textContaining('To the group chat'), findsOneWidget);
      await tester.tap(find.text('Your message in the chat: “Parking is on Oak St”'));
      await tester.pumpAndSettle();
      // A link beside Send now – the one main action (UX-AUDIT-13).
      expect(find.widgetWithText(TextButton, 'Change the time'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Change the time'));
      await tester.pumpAndSettle();
      expect(find.text('When should it go?'), findsOneWidget);
    });

    testWidgets("a co-host's scheduled message is marked theirs, and offers only Stop", (tester) async {
      await pumpDesk(tester);
      expect(find.text("Sam's message: “Bring a chair”"), findsOneWidget);
      expect(find.textContaining('Sam wrote it'), findsOneWidget);
      await tester.tap(find.text("Sam's message: “Bring a chair”"));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Stop this once'), findsOneWidget);
      for (final t in ['Edit', 'Change the time', 'Send now']) {
        expect(find.text(t), findsNothing, reason: t);
      }
    });

    // LLM-CALLS-PLAN D: while Mimi writes the event's messages, what goes out
    // waits under one line instead of showing words about to change.
    testWidgets("while Mimi writes the event's messages, Going out waits under one line", (tester) async {
      await pumpDesk(tester, writing: true);
      expect(find.text("Mimi is writing this event's messages"), findsOneWidget);
      expect(find.text('Party is tomorrow'), findsNothing);
    });

    testWidgets('the countdown keeps its own clock – no Change the time', (tester) async {
      await pumpDesk(tester);
      await tester.tap(find.text('Party is tomorrow'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Edit'), findsOneWidget, reason: 'the line page opened');
      expect(find.text('Change the time'), findsNothing);
    });
  });
}
