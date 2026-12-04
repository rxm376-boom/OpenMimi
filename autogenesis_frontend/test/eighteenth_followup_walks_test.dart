// The eighteenth follow-up walks (Oct 23 2026, Journeys 77–79): the app's half.
//
// F103 – a baker corrected a price, and a bag already holding the treat said
// one total while the order charged another: the bag reads the table.
// And the banner that painted "1 item": the sentence after `pluralize`'s
// word belongs to both forms.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/state_resolver.dart';

import 'support/real_fonts.dart';

void main() {
  setUpAll(loadRealFonts);

  test('pluralize keeps the sentence in the singular', () {
    final state = <String, dynamic>{
      r'$state': {'one': 1, 'two': 2},
    };
    expect(StateResolver.resolveString(r'$state.one | pluralize:item:items nobody has claimed yet', state),
        '1 item nobody has claimed yet');
    expect(StateResolver.resolveString(r'$state.two | pluralize:item:items nobody has claimed yet', state),
        '2 items nobody has claimed yet');
    expect(StateResolver.resolveString(r'$state.two | pluralize:dish:dishes', state), '2 dishes');
  });

  testWidgets('F103 – the bag shows the treat as it is on the table now', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1200);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'initial_screen': 'home',
              'screens': {
                'home': {
                  'type': 'Page',
                  'children': [
                    {
                      'type': 'Cart',
                      'data_source': r'$local.cart',
                      'prices_from': r'$state.items',
                      'item_field': 'item_id',
                      'name_field': 'name',
                      'price_field': 'price_num',
                      'qty_field': 'qty',
                      'action_id': 'place_order',
                      'total_label': 'Bag total',
                    },
                  ],
                },
              },
            },
            state: {
              r'$state': {
                'items': [
                  {'id': 'cookie', 'name': 'Brown butter cookie box', 'price_num': 9},
                ],
              },
              r'$local': {
                '__screen__': 'home',
                // Put in the bag at $8, before the baker's correction.
                'cart': [
                  {'id': 'l1', 'item_id': 'cookie', 'name': 'Cookie box', 'price_num': 8, 'qty': 2},
                ],
              },
              r'$context': {'caller_id': 'g:ari', 'event': {'phase': 'before'}},
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, _) {},
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.textContaining('Bag total'), findsOneWidget, reason: 'reached the bag');
    expect(find.textContaining('Brown butter cookie box'), findsOneWidget);
    expect(find.textContaining('Cookie box'), findsNothing);
    expect(find.textContaining('18'), findsWidgets, reason: r'2 × $9');
    expect(find.textContaining('16'), findsNothing);
  });
}
