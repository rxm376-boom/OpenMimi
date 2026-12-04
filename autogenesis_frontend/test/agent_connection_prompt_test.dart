import 'package:autogenesis_frontend/ui/agent_connection_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final connect in [true, false]) {
    testWidgets(
      connect ? 'opens the existing Personal Agents screen' : 'can be skipped',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showAgentConnectionPrompt(context),
                  child: const Text('Home'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Home'));
        await tester.pumpAndSettle();
        expect(find.text('Connect your agent?'), findsOneWidget);

        await tester.tap(find.text(connect ? 'Connect Your Agent' : 'Not now'));
        await tester.pumpAndSettle();
        expect(find.text('Connect your agent?'), findsNothing);
        expect(
          find.byType(AgentConnectionScreen),
          connect ? findsOneWidget : findsNothing,
        );
        if (!connect) expect(find.text('Home'), findsOneWidget);
      },
    );
  }
}
