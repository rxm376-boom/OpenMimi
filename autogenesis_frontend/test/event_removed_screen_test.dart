// WHAT SOMEBODY TAKEN OFF AN EVENT SEES (Sep 16 2026).
//
// The server sends one calm line for a plain removal and a ban alike, and the
// screen must show exactly that line – never a lock, an error, or an
// ask-to-join door – and fit a device-width screen.

import 'package:autogenesis_frontend/widgets/event_removed_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/real_fonts.dart';

void main() {
  setUpAll(() async => loadRealFonts());

  Future<void> pumpAt(WidgetTester tester, Widget home, {double width = 360}) async {
    tester.view.physicalSize = Size(width, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: home));
    await tester.pumpAndSettle();
  }

  testWidgets('shows the server line and nothing about asking to join', (tester) async {
    await pumpAt(tester, const EventRemovedScreen(message: "You're no longer on this event."));

    expect(find.text("You're no longer on this event."), findsOneWidget);
    expect(find.textContaining('Ask'), findsNothing);
    expect(find.textContaining('banned'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty message falls back to the same words', (tester) async {
    await pumpAt(tester, const EventRemovedScreen(message: ''));
    expect(find.text(EventRemovedScreen.fallback), findsOneWidget);
  });

  testWidgets('Back leaves the screen', (tester) async {
    await pumpAt(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const EventRemovedScreen(message: null)),
          ),
          child: const Text('open'),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text(EventRemovedScreen.fallback), findsOneWidget);

    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text(EventRemovedScreen.fallback), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });
}
