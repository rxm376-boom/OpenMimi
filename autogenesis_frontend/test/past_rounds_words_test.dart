// WALK (Sep 23 2026): a Book Club's "Start next meeting" asked "Start the next
// round?", and its Past meetings sheet said "Each round is archived when the
// event resets". Every "round" surface speaks in the event's own word.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/past_rounds_sheet.dart';

class _Svc extends BuildChannelService {
  _Svc(this.label, {this.rounds = const []}) : super(socketClient: SocketClient.guest('rounds'), buildId: 1);

  final String label;
  final List<Map<String, dynamic>> rounds;

  @override
  Map<String, dynamic>? get build => {'id': 1, 'title': 'Book Club', 'round_label': label};

  @override
  Future<List<Map<String, dynamic>>> epochHistory() async => rounds;
}

Future<void> _open(WidgetTester tester, Future<void> Function(BuildContext) open) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(builder: (ctx) => TextButton(onPressed: () => open(ctx), child: const Text('open'))),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the confirm and its done line say "meeting"', (tester) async {
    final svc = _Svc('Meeting');
    await _open(tester, (ctx) => confirmNextRound(ctx, svc));
    expect(find.text('Start the next meeting?'), findsOneWidget);
    expect(find.text('Start next meeting'), findsOneWidget);
    expect(find.textContaining('round'), findsNothing);
    expect(nextRoundDoneLine(svc), 'A fresh meeting – the last one is in Past meetings.');
  });

  testWidgets('Past meetings says "meeting", never "round" or "archived"', (tester) async {
    final svc = _Svc('Meeting');
    await _open(tester, (ctx) => showPastRoundsSheet(ctx, svc));
    expect(find.text('Past meetings'), findsOneWidget);
    expect(find.textContaining("Each meeting's answers"), findsOneWidget);
    expect(find.text('Nothing here yet – the first meeting lands here once it ends.'), findsOneWidget);
    expect(find.textContaining('round'), findsNothing);
    expect(find.textContaining('archived'), findsNothing);
  });

  testWidgets('an event with no word of its own says "round"', (tester) async {
    final svc = _Svc('');
    await _open(tester, (ctx) => confirmNextRound(ctx, svc));
    expect(find.text('Start the next round?'), findsOneWidget);
  });

  // WALK, Journey 16: a past month read "signed up: 3 entries" – storage, not
  // who did what. Records are named by their words; ids stay out.
  testWidgets('a past round names who signed up, not how many entries', (tester) async {
    final svc = _Svc('Month', rounds: [
      {
        'round': 1,
        'date': '2026-10-01',
        'headcount': 3,
        'responded': 3,
        'state': {
          'signed_up': [
            {'shift_id': 's2', 'name': 'Kwame', 'user_id': '12'},
            {'shift_id': 's1', 'name': 'Priya', 'user_id': '14'},
          ],
        },
      },
    ]);
    await _open(tester, (ctx) => showPastRoundsSheet(ctx, svc));
    await tester.tap(find.textContaining('Month 1'));
    await tester.pumpAndSettle();
    expect(find.textContaining('signed up: Kwame, Priya'), findsOneWidget);
    expect(find.textContaining('2 entries'), findsNothing);
    expect(find.textContaining('s2'), findsNothing);
  });
}
