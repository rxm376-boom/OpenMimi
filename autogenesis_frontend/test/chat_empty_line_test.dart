// AN EMPTY CHAT SAYS WHAT IT IS FOR, TO WHOEVER IS READING.
//
// The walk of Sep 22 opened a taco night's chat as a guest and read "Say
// hello to others at this event, or use it for personal notes if the event
// is private" – about an event that is plainly not theirs. A guest is invited
// to ask or say hi; notes are the owner's, and only on an event nobody else
// can open.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/community_chat_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _EmptySvc extends BuildChannelService {
  _EmptySvc({required bool host, this.visibility = 'link'})
      : super(socketClient: SocketClient.guest('chat-empty'), buildId: 1) {
    isOwner = host;
  }

  final String visibility;

  @override
  Map<String, dynamic>? get build => {'id': 1, 'title': 'Taco Night', 'visibility': visibility};

  @override
  List<Map<String, dynamic>> get chatMessages => const [];

  @override
  Future<Map<String, dynamic>> loadMessages({int? beforeId, int limit = 30}) async =>
      {'messages': const <Map<String, dynamic>>[], 'hasMore': false};
}

Future<void> _pump(WidgetTester tester, BuildChannelService svc) async {
  tester.view.physicalSize = const Size(375, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: CommunityChatPanel(
        channel: svc,
        tokens: DesignTokens.fallback(Brightness.light),
        currentUserId: 0,
        onClose: () {},
        chromeless: true,
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a guest is invited to ask or say hi – never told to take notes', (tester) async {
    await _pump(tester, _EmptySvc(host: false));
    expect(find.text('Ask the host a question, or say hi to everyone coming.'), findsOneWidget);
    expect(find.textContaining('notes'), findsNothing);
  });

  testWidgets('the host of a shared event posts for everyone coming', (tester) async {
    await _pump(tester, _EmptySvc(host: true));
    expect(find.text('Say hi, or post an update for everyone coming.'), findsOneWidget);
  });

  testWidgets('only an event nobody else can open is a place for notes', (tester) async {
    await _pump(tester, _EmptySvc(host: true, visibility: 'hidden'));
    expect(find.text('Only you can open this event, so this is a place for notes.'), findsOneWidget);
  });
}
