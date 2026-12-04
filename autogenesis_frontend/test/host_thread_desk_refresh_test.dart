// A GUEST'S PRIVATE LINE REACHES AN OPEN EVENT.
//
// The walk of Sep 23 (journey 3): a guest answered Maybe and then asked the
// host "Is there parking near your place?" from the RSVP card, and the host's
// open desk never showed it until it was closed and opened again. The line's
// own push re-read the desk then, because the question was a desk row.
//
// MESSAGES-PLAN (owner, Sep 25 2026): a private line is not a desk row any
// more – it lives in Messages → Guests – so the push re-reads THAT list (and
// with it the Guests badge), and leaves the desk alone.

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingSvc extends BuildChannelService {
  _CountingSvc({bool host = false}) : super(socketClient: SocketClient.guest('thread'), buildId: 1) {
    isOwner = host;
  }

  int deskReads = 0;
  int lineReads = 0;

  @override
  Future<Map<String, dynamic>?> hostDesk() {
    deskReads++;
    return Future.value(desk);
  }

  @override
  Future<List<Map<String, dynamic>>?> hostThreads() {
    lineReads++;
    return Future.value(const []);
  }
}

void main() {
  test('a host re-reads Guests when a guest writes privately – not the desk', () {
    final svc = _CountingSvc(host: true)..desk = {'rows': const []};
    svc.onHostThreadChangedForTest({'member_key': 'guest:cal'});
    expect(svc.lineReads, 1);
    expect(svc.deskReads, 0);
    expect(svc.hostThreadChanged.value, 'guest:cal');
  });

  test('a guest, who has no Guests list, reads nothing (the pair)', () {
    final svc = _CountingSvc();
    svc.onHostThreadChangedForTest({'member_key': 'guest:cal'});
    expect(svc.lineReads, 0);
    expect(svc.deskReads, 0);
    expect(svc.hostThreadChanged.value, 'guest:cal');
  });
}
