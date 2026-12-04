// The pane's header (pane_section.dart) – the desk's column beside a wide
// event. Its last button ends where the rows under it do, 20 in, whatever the
// title's length (owner, Sep 28 2026: the desk's stopped short of the switch
// while Make it yours's met it – a Flexible title and a Spacer split the
// spare width in half).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:autogenesis_frontend/widgets/pane_section.dart';

void main() {
  // A SHORT title is the case that broke: the test font draws each letter as
  // a wide block, so "Mimi's Desk" filled its half and hid the gap.
  for (final title in ['Desk', 'A much longer pane title than the desk has, for the ellipsis']) {
    testWidgets('the last button ends 20 in from the pane edge · ${title.length} letters', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              key: const ValueKey('pane'),
              width: 460,
              height: 300,
              child: Builder(
                builder: (context) => paneSection(
                  context,
                  title: title,
                  fill: true,
                  actions: [
                    for (final k in ['a', 'b', 'c'])
                      SizedBox(key: ValueKey('action-$k'), width: 38, height: 38),
                  ],
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      ));

      final pane = tester.getRect(find.byKey(const ValueKey('pane')));
      final last = tester.getRect(find.byKey(const ValueKey('action-c')));
      expect(pane.right - last.right, moreOrLessEquals(20 + 1, epsilon: 1.01),
          reason: 'the pane hairline is 1, then the 20 the rows below stand in');
      expect(tester.takeException(), isNull);
    });
  }
}
