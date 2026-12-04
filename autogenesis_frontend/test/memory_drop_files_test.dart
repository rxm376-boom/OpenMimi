// AFTER-PLAN §4 — A DROP THAT TAKES FILES SAYS SO, AND A FILE SAYS WHAT IT IS.
//
// A series, a drive and a decision leave notes, receipts and write-ups more
// often than pictures, so the server marks their drop `files: true` and takes
// a PDF at both doors. Pinned here: the drop's own words follow the server's
// answer, and a document in the contact sheet is named rather than being one
// more identical icon. (That tapping it opens it goes through the product's
// hardened link opener, which a widget test cannot launch; the device walk
// covers it.)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/memory_drop.dart';

Future<void> _pump(WidgetTester tester, Map<String, dynamic> data) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(500, 900);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MemoryDrop(
          data: data,
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          onAdd: () {},
          onRemove: (_) {},
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('a photos drop is still called Photos', (tester) async {
    await _pump(tester, {'on': true, 'can_add': true, 'items': const []});

    expect(find.text('Photos'), findsOneWidget);
    expect(find.text('Add photos or videos'), findsOneWidget);
    expect(find.textContaining('files'), findsNothing);
  });

  testWidgets('a drop that takes files says so, on the heading and the button',
      (tester) async {
    await _pump(tester, {'on': true, 'can_add': true, 'files': true, 'items': const []});

    expect(find.text('Photos and files'), findsOneWidget);
    expect(find.text('Add photos, videos or files'), findsOneWidget);
  });

  testWidgets('a document in the sheet is named, not just an icon', (tester) async {
    await _pump(tester, {
      'on': true,
      'files': true,
      'items': const [
        {
          'id': 'f1',
          'url': 'https://x/files/prompt-uploads/1/receipts.pdf',
          'kind': 'file',
          'caption': 'Receipts – March.pdf',
        },
      ],
    });

    expect(find.byIcon(Icons.description_outlined), findsOneWidget);
    expect(find.text('Receipts – March.pdf'), findsOneWidget);
  });
}
