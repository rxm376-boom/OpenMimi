// AN UNNAMED GUEST CAN MESSAGE THE HOST.
//
// The walk of Sep 23 (journey 3): a fresh link guest opened "Message the
// host", wrote "Is parking easy near you?" and tapped Send. The server refuses
// a guest with no name ("Add your name first…"), the refusal flashed under the
// panel, and the panel had no way to add a name – the door was offered and
// could not be used. It now asks the name when the server refuses for want
// of one (its code, `name_required`), then sends again – as the chat does.

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_thread_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Stands in for the server: an unnamed guest is refused with its code, as
// `host_ask` does; a named one is sent.
class _GuestSvc extends BuildChannelService {
  _GuestSvc({required this.named}) : super(socketClient: SocketClient.guest('thread-name'), buildId: 1);

  final bool named;
  final asked = <String>[];

  @override
  Future<List<Map<String, dynamic>>?> hostThread({String? memberKey}) async => const [];

  @override
  Future<String?> hostAsk(String text, {String? about}) async {
    if (!named) {
      lastHostSendCode = 'name_required';
      return "Add your name first, so the host knows who's asking.";
    }
    lastHostSendCode = null;
    asked.add(text);
    return null;
  }
}

Future<void> _write(WidgetTester tester, _GuestSvc svc) async {
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: HostThreadPanel(svc: svc))));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).last, 'Is parking easy near you?');
  await tester.tap(find.text('Send'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('an unnamed guest is asked their name, and nothing is sent yet', (tester) async {
    final svc = _GuestSvc(named: false);
    await _write(tester, svc);
    expect(find.text("What's your name?"), findsOneWidget);
    expect(svc.asked, isEmpty);
  });

  testWidgets('a named guest sends straight away', (tester) async {
    final svc = _GuestSvc(named: true);
    await _write(tester, svc);
    expect(find.text("What's your name?"), findsNothing);
    expect(svc.asked, ['Is parking easy near you?']);
  });
}
