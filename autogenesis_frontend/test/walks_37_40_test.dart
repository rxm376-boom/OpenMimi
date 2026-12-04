// WALK-LOG Journeys 37–40 (Oct 6 2026): a surprise 60th, a PTA 5K, a
// send-off and a bake sale, walked by hand. The app's halves of what the
// review fixed; each fails on the code the walks ran.

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/wheel_color_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _jobs = [
  {'id': 'j1', 'claimed_by': '', 'done': false},
  {'id': 'j2', 'claimed_by': '7', 'done': false},
  {'id': 'j3', 'claimed_by': '', 'done': true},
];

void main() {
  final svc = BuildChannelService(socketClient: SocketClient.guest('walks'), buildId: 1);

  group('array_filter, as the server reads it (Journey 39)', () {
    test('a literal "" is the rows where the field is blank', () {
      final rows = svc.computeDerivationForTest(
        {'from': 'array_filter', 'source': 'jobs', 'match_key': 'claimed_by', 'match_value': ''},
        {'jobs': _jobs},
      ) as List;
      expect(rows.map((r) => r['id']), ['j1', 'j3']);
    });

    test('a binding that resolves to "" still shows everything', () {
      final rows = svc.computeDerivationForTest(
        {'from': 'array_filter', 'source': 'jobs', 'match_key': 'claimed_by', 'match_value': r'$state.pick'},
        {'jobs': _jobs, 'pick': ''},
      ) as List;
      expect(rows.length, 3);
    });

    test('where narrows it', () {
      final rows = svc.computeDerivationForTest(
        {
          'from': 'array_filter',
          'source': 'jobs',
          'op': 'eq',
          'match_key': 'done',
          'match_value': false,
          'where': [
            {'field': 'claimed_by', 'op': 'neq', 'value': ''},
          ],
        },
        {'jobs': _jobs},
      ) as List;
      expect(rows.map((r) => r['id']), ['j2']);
    });
  });

  test('home counts heads, as the RSVP card does (Journey 37)', () {
    final b = Build.fromJson({
      'id': 1,
      'title': 'Elena at Sixty',
      'rsvp_counts': {'going': 3, 'headcount': 4, 'maybe': 0},
    });
    expect(b.going, 4);
  });

  test("the event's name has a step bigger than Huge (Journey 37)", () {
    expect(kTitleSteps.last, ('display1', 'Biggest'));
  });

  testWidgets('a colour can be typed by its code (Journey 37)', (tester) async {
    Color? picked;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: WheelColorPicker(initial: Colors.blue, onChanged: (c) => picked = c),
      ),
    ));
    await tester.enterText(find.byKey(const ValueKey('wheel-hex')), '#B8860B');
    await tester.pump();
    expect(picked, const Color(0xFFB8860B));
  });
}
