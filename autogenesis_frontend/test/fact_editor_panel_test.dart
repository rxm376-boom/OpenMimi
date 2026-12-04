// UX-AUDIT-13 X1 (Sep 27 2026): inside an event every second layer is the
// event panel. The name and the co-hosts are the two facts with no Settings
// page, so they still open their own editor – and it was a hand-rolled bottom
// sheet in the house colours. With the event's tokens it is a panel page; with
// none (the wait screen, before there is an event) it stays the sheet.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/setup_facts_block.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens [fact]'s editor from a plain screen; the answer lands in [got].
Future<void> _open(
  WidgetTester tester,
  Map<String, dynamic> fact, {
  DesignTokens? tokens,
  void Function(FactEdit?)? got,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            // Awaited first: `got?.call(await …)` skips the whole call,
            // opening included, when there is no `got`.
            final edit = await openFactEditor(context, fact, tokens: tokens);
            got?.call(edit);
          },
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  final tokens = DesignTokens.fallback(Brightness.light);

  testWidgets('inside an event the name opens as a panel page and saves the new name', (tester) async {
    FactEdit? got;
    await _open(
      tester,
      {'key': 'name', 'kind': 'text', 'name': 'Name', 'value': 'Game night'},
      tokens: tokens,
      got: (e) => got = e,
    );

    expect(find.byType(EventPanelPage), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Board game night');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.byType(EventPanelPage), findsNothing, reason: 'Save closes the panel');
    expect(got?.name, 'Board game night');
  });

  testWidgets('inside an event co-hosts open as a panel page and invite the addresses typed', (tester) async {
    FactEdit? got;
    await _open(
      tester,
      {'key': 'cohosts', 'kind': 'people', 'name': 'Co-hosts'},
      tokens: tokens,
      got: (e) => got = e,
    );

    expect(find.byType(EventPanelPage), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'sam@example.com, ana@example.com');
    await tester.pump();
    await tester.tap(find.text('Invite 2 co-hosts'));
    await tester.pumpAndSettle();

    expect(got?.cohostEmails, ['sam@example.com', 'ana@example.com']);
  });

  testWidgets('with no event (the wait screen) the name keeps its sheet', (tester) async {
    await _open(tester, {'key': 'name', 'kind': 'text', 'name': 'Name', 'value': 'Game night'});
    expect(find.byType(EventPanelPage), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    // Close it so the opener's future finishes.
    Navigator.of(tester.element(find.byType(TextField))).pop();
    await tester.pumpAndSettle();
  });
}
