// The create walk (Sep 23 2026): every shell's hero centred its label and date
// while its title and pitch – EditInlines, with no `align` – read left. They
// take `align` now, for a guest reading them and for the host who can tap to
// edit them.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _page(String? align) => {
      'initial_screen': 'home',
      'screens': {
        'home': {
          'type': 'Page',
          'children': [
            {
              'type': 'Flex',
              'nid': 'f1',
              'direction': 'column',
              'align': 'center',
              'children': [
                {
                  'type': 'EditInline',
                  'nid': 'e1',
                  'value': r'$state.name',
                  'action_id': 'edit_name',
                  'align': ?align,
                },
              ],
            },
          ],
        },
      },
      'state': {'name': 'Friendsgiving'},
      'actions': {
        'edit_name': {'type': 'update_state', 'target': 'name', 'value_source': r'$action_payload.value'},
      },
    };

Future<void> _pump(WidgetTester tester, String? align, {required bool host}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: _page(align),
          state: {
            'name': 'Friendsgiving',
            r'$state': {'name': 'Friendsgiving'},
            r'$context': {'is_owner': host, 'is_host': host},
          },
          tokens: DesignTokens.fromThemeBlock(const {'mode': 'light'}, Brightness.light),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a centred countdown sits in the middle too', (tester) async {
    final day = DateTime.now().add(const Duration(days: 10));
    final iso = '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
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
                      'type': 'Flex',
                      'nid': 'f1',
                      'direction': 'column',
                      'align': 'center',
                      'children': [
                        {'type': 'Countdown', 'nid': 'c1', 'to': iso, 'label': 'until we start', 'align': 'center'},
                      ],
                    },
                  ],
                },
              },
              'state': <String, dynamic>{},
            },
            state: const {},
            tokens: DesignTokens.fromThemeBlock(const {'mode': 'light'}, Brightness.light),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final box = tester.getRect(find.textContaining('until we start'));
    final screen = tester.getSize(find.byType(Scaffold));
    expect((box.center.dx - screen.width / 2).abs(), lessThan(24));
  });

  for (final host in [false, true]) {
    final who = host ? 'the host' : 'a guest';

    testWidgets('centred, for $who', (tester) async {
      await _pump(tester, 'center', host: host);
      final text = tester.widget<Text>(find.text('Friendsgiving'));
      expect(text.textAlign, TextAlign.center);
      // And it SITS in the middle, not just aligned inside a narrow box.
      final box = tester.getRect(find.text('Friendsgiving'));
      final screen = tester.getSize(find.byType(Scaffold));
      expect((box.center.dx - screen.width / 2).abs(), lessThan(24));
    });

    testWidgets('unaligned stays where it always was, for $who', (tester) async {
      await _pump(tester, null, host: host);
      final text = tester.widget<Text>(find.text('Friendsgiving'));
      expect(text.textAlign, TextAlign.left);
    });
  }
}
