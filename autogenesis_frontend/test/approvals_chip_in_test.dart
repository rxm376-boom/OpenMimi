// THE LAST SEAT UNDER THE CHIP-IN GATE (walk, Journey 35). Two spots, one
// runner in, one waiting on her $35: her own held seat filled the room, so
// the approvals sheet offered the host "Raise spots" instead of "It arrived"
// – for the very person the seat was held for. The server lets her in (its
// check counts the seated heads only); the sheet now reads the room the same
// way.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';

class _FakeSvc extends BuildChannelService {
  _FakeSvc({required int seated, required int left, int capacity = 2, List<Map<String, dynamic>>? pending, String privacy = 'open'})
      : super(socketClient: SocketClient.guest('approvals'), buildId: 7) {
    isOwner = true;
    rsvp = {
      'capacity': capacity,
      'privacy': privacy,
      'counts': {'headcount': seated, 'spots_left': left},
      'pending': pending ??
          [
            {'key': '3', 'name': 'Sofia Reyes', 'status': 'going', 'chip_in': true, 'holds': true, 'plus_ones': 0},
          ],
    };
  }

  @override
  Map<String, dynamic> get eventDetails => const {'cost_per_person': '35'};
}

Future<void> _open(WidgetTester tester, BuildChannelService svc, {String first = 'Sofia Reyes · going'}) async {
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(onPressed: () => showApprovalsSheet(context, svc), child: const Text('open')),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  expect(find.text(first), findsOneWidget, reason: 'the sheet opened on the row');
}

void main() {
  testWidgets('her own held seat does not make the room full for her', (tester) async {
    // One seated, her hold the second: spots_left is 0, and it is hers.
    await _open(tester, _FakeSvc(seated: 1, left: 0));
    expect(find.text('It arrived'), findsOneWidget);
    expect(find.text('Raise spots'), findsNothing);
  });

  testWidgets('a room the seated runners already fill still asks for more spots', (tester) async {
    await _open(tester, _FakeSvc(seated: 2, left: 0));
    expect(find.text('Raise spots'), findsOneWidget);
    expect(find.text('It arrived'), findsNothing);
  });

  // F56 (Journey 58): chip-in AND approval, two spots, two unpaid Goings
  // holding both. Nobody is seated, so each is the host's to let in – the
  // rows said "Raise spots" because their own holds filled `spots_left`.
  group('chip-in and approval together', () {
    Map<String, dynamic> holder(String key, String name) =>
        {'key': key, 'name': name, 'status': 'going', 'chip_in': false, 'holds': true, 'plus_ones': 0};

    testWidgets('two holders filling two spots can each be approved', (tester) async {
      await _open(
        tester,
        _FakeSvc(seated: 0, left: 0, privacy: 'approval', pending: [holder('1', 'Ivy Lane'), holder('2', 'Noah Vale')]),
        first: 'Ivy Lane · going',
      );
      expect(find.text('Approve'), findsNWidgets(2));
      expect(find.text('Raise spots'), findsNothing);
      // The money is its own tick, offered on each held row.
      expect(find.text('Mark paid'), findsNWidgets(2));
      expect(find.textContaining('paid or not'), findsOneWidget);
    });

    testWidgets('one spot, one holder: Approve', (tester) async {
      await _open(tester, _FakeSvc(seated: 0, left: 0, capacity: 1, privacy: 'approval', pending: [holder('1', 'Ivy Lane')]), first: 'Ivy Lane · going');
      expect(find.text('Approve'), findsOneWidget);
      expect(find.text('Raise spots'), findsNothing);
    });

    testWidgets('a room the seated guests already fill still asks for more spots', (tester) async {
      await _open(tester, _FakeSvc(seated: 2, left: 0, privacy: 'approval', pending: [holder('1', 'Ivy Lane')]), first: 'Ivy Lane · going');
      expect(find.text('Raise spots'), findsOneWidget);
      expect(find.text('Approve'), findsNothing);
    });

    testWidgets('a paid row waiting on approval says Paid, not that the event filled', (tester) async {
      await _open(
        tester,
        _FakeSvc(seated: 1, left: 0, privacy: 'approval', pending: [
          {'key': '1', 'name': 'Ivy Lane', 'status': 'going', 'chip_in': false, 'holds': false, 'paid': true, 'plus_ones': 0},
          holder('2', 'Noah Vale'),
        ]),
        first: 'Ivy Lane · going',
      );
      expect(find.text('Paid'), findsOneWidget);
      expect(find.text('Paid – the event filled first'), findsNothing);
      expect(find.text('Approve'), findsNWidgets(2));
    });
  });

  // F65 (Journey 60): the price is per person and a row is a party – a pair
  // at $35 a head is a $70 chip-in, said with its unit.
  testWidgets("a pair's row quotes the pair's total, and the title drops the unit", (tester) async {
    await _open(
      tester,
      _FakeSvc(seated: 0, left: 2, capacity: 4, privacy: 'approval', pending: [
        {'key': '1', 'name': 'Lena Cole', 'status': 'going', 'chip_in': false, 'holds': true, 'plus_ones': 1},
        {'key': '2', 'name': 'Quinn Reed', 'status': 'going', 'chip_in': false, 'holds': true, 'plus_ones': 0},
      ]),
      first: 'Lena Cole +1 · going',
    );
    expect(find.text('\$70 chip-in for 2 (\$35 each) not in yet · '), findsOneWidget);
    expect(find.text('\$35 chip-in not in yet · '), findsOneWidget);
  });
}
