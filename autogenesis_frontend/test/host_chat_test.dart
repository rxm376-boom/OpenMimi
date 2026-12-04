// THE CO-HOSTS CHAT (owner, Sep 25 2026): the hosting team's room, a tab
// beside Everyone in Messages, there once the team is at least two people.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_messages.dart';
import 'package:autogenesis_frontend/widgets/host_chat_panel.dart';

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('hostchat'), buildId: 1);

  List<Map<String, dynamic>> seed = [];
  final sent = <String>[];
  int reads = 0;

  @override
  String? get memberKey => '7';

  @override
  Future<String?> loadHostChat() async {
    hostChatMessages = [...seed];
    notifyListeners();
    return null;
  }

  @override
  Future<String?> sendHostChat(String body) async {
    sent.add(body);
    hostChatMessages = [
      ...?hostChatMessages,
      {'id': 99, 'body': body, 'user_id': 7, 'name': 'Me', 'at': '2026-09-25T18:00:00Z'},
    ];
    notifyListeners();
    return null;
  }

  @override
  Future<void> markHostChatRead() async => reads++;
}

DesignTokens get _t => DesignTokens.fromThemeBlock(null, Brightness.light);

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(700, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
  await tester.pumpAndSettle();
}

void main() {
  // (MESSAGES-PLAN: Messages asks for the tab for every host now – a host
  // with no co-host finds the way to add one there; the switch still draws
  // it only when asked.)
  testWidgets('the Co-hosts tab shows when asked for, beside Everyone', (tester) async {
    var picked = -1;
    Widget tabs(bool cohosts, {int badge = 0}) => MessagesTabs(
          index: 0,
          onSelect: (i) => picked = i,
          tokens: _t,
          showCohosts: cohosts,
          cohostsBadge: badge,
        );

    await _pump(tester, tabs(false));
    expect(find.text('Co-hosts'), findsNothing);

    await _pump(tester, tabs(true, badge: 3));
    expect(find.text('Co-hosts'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    // Conversations only: Everyone, then Co-hosts – no Just you, no Sent.
    expect(tester.getCenter(find.text('Everyone')).dx < tester.getCenter(find.text('Co-hosts')).dx, isTrue);
    expect(find.text('Just you'), findsNothing);
    expect(find.text('Sent'), findsNothing);

    await tester.tap(find.text('Co-hosts'));
    expect(picked, kCohostsTab);
  });

  testWidgets('the room: the team talking, names on the others, and a send', (tester) async {
    final semantics = tester.ensureSemantics();
    final svc = _Svc()
      ..seed = [
        {'id': 1, 'body': 'Who has the keys?', 'user_id': 8, 'name': 'Ana', 'at': '2026-09-25T17:00:00Z'},
        {'id': 2, 'body': 'Me – see you at 6', 'user_id': 7, 'name': 'Me', 'at': '2026-09-25T17:05:00Z'},
      ];

    await _pump(tester, HostChatPanel(channel: svc, tokens: _t));
    expect(find.text('Who has the keys?'), findsOneWidget);
    expect(find.text('Me – see you at 6'), findsOneWidget);
    // The other host is named; my own message is not, and only mine has options.
    expect(find.textContaining('Ana'), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Message options')), findsOneWidget);
    // Looking at the room read it.
    expect(svc.reads, 1);

    await tester.enterText(find.byKey(const ValueKey('host-chat-input')), 'Bringing the ice');
    await tester.tap(find.byKey(const ValueKey('host-chat-send')));
    await tester.pumpAndSettle();
    expect(svc.sent, ['Bringing the ice']);
    expect(find.text('Bringing the ice'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('an empty room says who it is for', (tester) async {
    await _pump(tester, HostChatPanel(channel: _Svc(), tokens: _t));
    expect(find.textContaining('Guests never see this'), findsOneWidget);
  });

  // THE TEAM HEADS THE ROOM (owner, Sep 27 2026): who hosts, and adding a
  // co-host, where the history starts – above the oldest message, with or
  // without messages.
  testWidgets('the team sits where the history starts, above the oldest message', (tester) async {
    final svc = _Svc()
      ..seed = [
        {'id': 1, 'body': 'Who has the keys?', 'user_id': 8, 'name': 'Ana', 'at': '2026-09-25T17:00:00Z'},
        {'id': 2, 'body': 'Me – see you at 6', 'user_id': 7, 'name': 'Me', 'at': '2026-09-25T17:05:00Z'},
      ];
    await _pump(tester, HostChatPanel(channel: svc, tokens: _t, header: const Text('THE TEAM')));
    expect(find.text('THE TEAM'), findsOneWidget);
    expect(tester.getTopLeft(find.text('THE TEAM')).dy < tester.getTopLeft(find.text('Who has the keys?')).dy, isTrue);

    // A fresh room (its own key: the same widget in the same place would keep
    // the first room's state).
    await _pump(tester, HostChatPanel(key: UniqueKey(), channel: _Svc(), tokens: _t, header: const Text('THE TEAM')));
    expect(find.text('THE TEAM'), findsOneWidget, reason: 'an empty room still shows who is in it');
    expect(find.textContaining('Guests never see this'), findsOneWidget);
  });

  testWidgets('a room behind another tab reads nothing until it is shown', (tester) async {
    final svc = _Svc();
    await _pump(tester, HostChatPanel(channel: svc, tokens: _t, active: false));
    expect(svc.reads, 0);
    expect(svc.hostChatViewing, isFalse);

    await _pump(tester, HostChatPanel(channel: svc, tokens: _t, active: true));
    expect(svc.reads, 1);
    expect(svc.hostChatViewing, isTrue);
  });
}
