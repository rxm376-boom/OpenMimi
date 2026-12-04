// WALK-LOG journey 7: "add reactions" rewrote the bring list's rows as
// Flex(Match(ListRow) + ReactionBar). The list's compact-tile check walked only
// `children`, so it never saw the ListRow inside the Match's cases, called the
// row a small cell, packed it three-across on a device, and every row lost its
// name. Rows stay rows – one column – with the name on screen.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

void main() {
  testWidgets('a row template that is a Match of ListRows stays one row per item', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Map<String, dynamic> row(String tone) => {
          'type': 'ListRow',
          'title': r'$it.label',
          'subtitle': r'$it.filled of $it.needed claimed',
          'tone': tone,
        };

    final ast = {
      'ui': {
        'type': 'Page',
        'children': [
          {
            'type': 'List',
            'data_source': r'$state.items',
            'iterator': 'it',
            'variant': 'grouped',
            'template': {
              'type': 'Flex',
              'direction': 'column',
              'children': [
                {
                  'type': 'Match',
                  'value': r'$it.is_covered',
                  'cases': {'true': row('success')},
                  'default': row('warning'),
                },
                {
                  'type': 'ReactionBar',
                  'data_source': r'$state.reactions',
                  'post_id': r'$it.id',
                  'set': ['👍', '🔥'],
                },
              ],
            },
          },
        ],
      },
    };

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: ast,
            state: {
              r'$state': {
                'items': [
                  {'id': 'a', 'label': 'Snacks', 'filled': 0, 'needed': 2, 'is_covered': false},
                  {'id': 'b', 'label': 'Butterbeer', 'filled': 0, 'needed': 2, 'is_covered': false},
                  {'id': 'c', 'label': 'A hand setting up', 'filled': 1, 'needed': 1, 'is_covered': true},
                ],
                'reactions': <dynamic>[],
              },
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final a = find.text('Snacks');
    final b = find.text('Butterbeer');
    final c = find.text('A hand setting up');
    expect(a, findsOneWidget);
    expect(b, findsOneWidget);
    expect(c, findsOneWidget);

    // One column: every name starts at the same x, each below the last.
    final pa = tester.getTopLeft(a), pb = tester.getTopLeft(b), pc = tester.getTopLeft(c);
    expect(pb.dx, pa.dx);
    expect(pc.dx, pa.dx);
    expect(pb.dy, greaterThan(pa.dy));
    expect(pc.dy, greaterThan(pb.dy));
  });
}
