// A RECONNECT MID-EDIT ASKS FOR THE EDIT SESSION AGAIN.
//
// The server's edit-session flag lives on the socket and is off at every
// join – including the phoenix library's automatic rejoin after a blip. The
// first join asked for the session back; the reconnect path only pulled the
// state again. Walk, Journey 33 (Oct 3 2026): the host had renamed the event
// and set its monthly date in Make it yours, the socket reconnected while
// they typed the address, and the page and the panel went back to the live
// event ("Table Tournament", "add a time") – and the place they set next went
// straight to guests instead of waiting for Save.

import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('rejoin'), buildId: 1);
  int draftStarts = 0;

  @override
  Future<void> draftStart() async => draftStarts++;
}

void main() {
  test('a screen in Make it yours asks for the edit session after a reconnect', () async {
    final svc = _Svc()..editSessionForTest = true;
    await svc.afterRejoinRefreshForTest();
    expect(svc.draftStarts, 1);
  });

  test('a screen outside the editor stays on the live event', () async {
    final svc = _Svc()..editSessionForTest = false;
    await svc.afterRejoinRefreshForTest();
    expect(svc.draftStarts, 0);
  });
}
