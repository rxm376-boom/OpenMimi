// Photos show who added them (owner, Sep 19 2026): "a little avatar of the
// person (what can tap into their profile)". Pinned on the drop: the face is
// drawn when the row carries `by`, it opens that person's card, a link guest
// (no account) is a face without a tap, and no `by` draws nothing.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/memory_drop.dart';

Widget _drop(List<Map<String, dynamic>> items, void Function(String) onPerson) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          child: MemoryDrop(
            data: {'on': true, 'can_add': false, 'items': items},
            tokens: DesignTokens.fallback(Brightness.light),
            onAdd: () {},
            onRemove: (_) {},
            onPerson: onPerson,
          ),
        ),
      ),
    );

Map<String, dynamic> _photo(String id, {Map<String, dynamic>? by}) => {
      'id': id,
      'url': 'https://example.com/files/$id.jpg',
      'kind': 'image',
      'mine': false,
      if (by != null) 'by': by,
    };

void main() {
  testWidgets("an account's face opens their card", (tester) async {
    String? opened;
    await tester.pumpWidget(_drop([
      _photo('p1', by: {'key': '42', 'name': 'Ana Lima', 'avatar': null}),
    ], (k) => opened = k));

    expect(find.text('AL'), findsOneWidget, reason: 'initials when there is no avatar');
    expect(find.bySemanticsLabel("Ana Lima's profile"), findsOneWidget);
    await tester.tap(find.text('AL'));
    expect(opened, '42');
  });

  testWidgets('a link guest is a face, not a door', (tester) async {
    String? opened;
    await tester.pumpWidget(_drop([
      _photo('p2', by: {'key': 'tok-abc', 'name': 'Sam', 'avatar': null}),
    ], (k) => opened = k));

    expect(find.bySemanticsLabel('Added by Sam'), findsOneWidget);
    await tester.tap(find.text('S'));
    expect(opened, isNull);
  });

  testWidgets('no adder on the row draws no face', (tester) async {
    await tester.pumpWidget(_drop([_photo('p3')], (_) {}));
    expect(find.textContaining("'s profile"), findsNothing);
    expect(find.bySemanticsLabel(RegExp('profile|Added by')), findsNothing);
  });
}
