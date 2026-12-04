// The RSVP card's answer crosses two hops before it reaches the server: the
// platform intent (`_rsvpSet` in platform_intents.dart) and the service's
// `rsvpSet`. Transport, guests and days were each dropped at one of those hops
// for weeks. Lift-sharing consent (P2P-PLAN §2) and a hybrid event's in person
// / online choice (VIRTUAL-PLAN §M4) were dropped at the first one until Sep
// 19 2026 – the card sent them and the server read them, and nothing between
// passed them on. This pins every answer the card sends through that hop.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/platform_intents.dart';

class _CapturingSvc extends BuildChannelService {
  _CapturingSvc() : super(socketClient: SocketClient.guest('rsvp'), buildId: 7);

  Map<String, dynamic>? got;

  @override
  Future<String?> rsvpSet(
    String status, {
    int? plusOnes,
    String? note,
    Map<String, dynamic>? needs,
    bool remember = false,
    String? item,
    String? transport,
    int spareSeats = 0,
    Map<String, dynamic>? answers,
    List<String>? guests,
    bool? every,
    List<int>? days,
    bool? shareTransport,
    String? mode,
    List<Map<String, String>>? companions,
    String? team,
  }) async {
    got = {
      'status': status,
      'plus_ones': plusOnes,
      'transport': transport,
      'spare_seats': spareSeats,
      'guests': guests,
      'days': days,
      'share_transport': shareTransport,
      'mode': mode,
      'team': team,
    };
    return null;
  }
}

Future<Map<String, dynamic>?> _answer(WidgetTester tester, Map<String, dynamic> payload) async {
  final svc = _CapturingSvc();
  late BuildContext ctx;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })),
  ));
  await handlePlatformIntent(ctx, svc, '__rsvp_set__', payload);
  // The confirmation toast starts a timer; let it run out.
  await tester.pump(const Duration(seconds: 10));
  await tester.pumpAndSettle();
  return svc.got;
}

void main() {
  testWidgets('every answer the Going step sends reaches the service', (tester) async {
    final got = await _answer(tester, {
      'status': 'going',
      'plus_ones': 1,
      'transport': 'driving',
      'spare_seats': 3,
      'share_transport': true,
      'guests': ['Ana'],
      'mode': 'in_person',
      'days': [1, 3],
    });
    expect(got, isNotNull);
    expect(got!['plus_ones'], 1);
    expect(got['transport'], 'driving');
    expect(got['spare_seats'], 3);
    expect(got['share_transport'], true, reason: 'lift-sharing consent was dropped at this hop');
    expect(got['mode'], 'in_person', reason: 'the hybrid choice was dropped at this hop');
    expect(got['guests'], ['Ana']);
    expect(got['days'], [1, 3]);
  });

  // TEAMS (TOURNAMENT-AND-MONEY-RULINGS §1): the team's name, threaded like
  // guests and transport – and absent when the step sent none.
  testWidgets("a team's name reaches the service, and stays absent otherwise", (tester) async {
    final got = await _answer(tester, {'status': 'going', 'guests': ['Kit'], 'team': 'Cup Runneth Over'});
    expect(got!['team'], 'Cup Runneth Over');
    final none = await _answer(tester, {'status': 'maybe'});
    expect(none!['team'], isNull);
  });

  testWidgets('an answer the step did not send stays absent, so nothing stored is wiped', (tester) async {
    final got = await _answer(tester, {'status': 'maybe'});
    // UX-AUDIT-5 H2: no party size chosen = none sent, so the stored +2
    // stands (it used to arrive as 0 and reset it).
    expect(got!['plus_ones'], isNull);
    expect(got['share_transport'], isNull);
    expect(got['mode'], isNull);
    expect(got['days'], isNull);
  });

  testWidgets('consent said no is sent as no, not dropped', (tester) async {
    final got = await _answer(tester, {'status': 'going', 'transport': 'need_ride', 'share_transport': false});
    expect(got!['share_transport'], false);
  });
}
