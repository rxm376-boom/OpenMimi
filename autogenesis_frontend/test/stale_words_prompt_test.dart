// WALK (Sep 23 2026): Taco Night's words still said "Saturday October 10"
// after it moved. The host sees each line before and after, and only their
// tap changes anything.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/stale_words_prompt.dart';

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('words'), buildId: 1);

  final sent = <String>[];

  @override
  Future<String?> updateWords(List<String> keys) async {
    sent.add('update:${(keys.toList()..sort()).join(',')}');
    return null;
  }

  @override
  Future<String?> keepWords() async {
    sent.add('keep');
    return null;
  }
}

const _one = [
  {'key': 'pitch', 'was': 'Taco night, Saturday October 10 at 7pm.', 'now': 'Taco night, Wednesday September 23 at 7pm.'},
];
const _two = [
  ..._one,
  {'key': '_c4', 'was': 'See you October 10!', 'now': 'See you September 23!'},
];

Future<void> _open(WidgetTester tester, _Svc svc, List<Map<String, dynamic>> lines) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (ctx) => TextButton(onPressed: () => askToUpdateWords(ctx, svc, lines: lines), child: const Text('open')),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the line before and after, and Update writes it', (tester) async {
    final svc = _Svc();
    await _open(tester, svc, _one);
    expect(find.text("Update your event's words?"), findsOneWidget);
    expect(find.text('Taco night, Saturday October 10 at 7pm.'), findsOneWidget);
    expect(find.text('Taco night, Wednesday September 23 at 7pm.'), findsOneWidget);

    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(svc.sent, ['update:pitch']);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('several lines can be kept one by one', (tester) async {
    final svc = _Svc();
    await _open(tester, svc, _two);
    await tester.tap(find.byType(Checkbox).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(svc.sent, ['update:pitch']);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('Leave them is a decision; closing is not', (tester) async {
    final svc = _Svc();
    await _open(tester, svc, _one);
    await tester.tap(find.text('Leave them'));
    await tester.pumpAndSettle();
    expect(svc.sent, ['keep']);

    final closer = _Svc();
    await _open(tester, closer, _one);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(closer.sent, isEmpty, reason: 'closing leaves the question on the desk');
    await tester.pump(const Duration(seconds: 10));
  });
}
