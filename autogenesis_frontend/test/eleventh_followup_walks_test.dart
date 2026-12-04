// The eleventh follow-up walks (Oct 20 2026, Journeys 62–63): the app's half.
//
// F75 – a double-click on a run club's "Save run" logged the same miles
// twice: both clicks ran the form's submit.
// F76 – two run cards, each Card(Text, Rsvp), counted as small tiles and
// packed side by side at 150px, so neither answer form had room – at 390
// and at 1280 alike.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<List<String>> _pump(WidgetTester tester, Map<String, dynamic> node, {Map<String, dynamic> state = const {}, double width = 390}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 1600);
  addTearDown(tester.view.reset);
  final sent = <String>[];

  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {'type': 'Page', 'children': [node]},
            },
          },
          state: {
            r'$state': state,
            r'$local': {'__screen__': 'home'},
            r'$context': {
              'caller_id': 'g:south',
              'event': {'phase': 'before', 'lifecycle': 'recurring'},
            },
          },
          tokens: _tok,
          onAction: (id, _) => sent.add(id),
        ),
      ),
    ),
  ));
  await tester.pump();
  return sent;
}

void main() {
  testWidgets('F75 – a double tap on Save run sends one run', (tester) async {
    final sent = await _pump(tester, {
      'type': 'CollectionForm',
      'nid': 'f1',
      'submit_action': 'log_run',
      'submit_label': 'Save run',
      'fields': [
        {'key': 'notes', 'label': 'Notes', 'type': 'text'},
      ],
    });
    expect(find.text('Save run'), findsOneWidget, reason: 'reached the form');

    await tester.tap(find.text('Save run'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text('Save run'));
    await tester.pump();

    expect(sent.where((id) => id == 'log_run'), hasLength(1));
    await tester.pump(const Duration(seconds: 2));
  });

  for (final width in [390.0, 1280.0]) {
    testWidgets('F76 – at $width two run cards with an answer get room for it, never tiles', (tester) async {
      await _pump(
        tester,
        {
          'type': 'List',
          'nid': 'l1',
          'data_source': r'$state.runs',
          'iterator': 'r',
          'template': {
            'type': 'Card',
            'children': [
              {'type': 'Text', 'content': r'$r.title'},
              {'type': 'Rsvp', 'for': r'$r.id', 'title': 'Running this one?', 'options': ['going', 'no']},
            ],
          },
        },
        state: {
          'runs': [
            {'id': 'r1', 'title': 'Easy three'},
            {'id': 'r2', 'title': 'Steady five'},
          ],
        },
        width: width,
      );
      final a = tester.getRect(find.text('Easy three'));
      final b = tester.getRect(find.text('Steady five'));
      if (width < 600) {
        expect(b.left, a.left, reason: 'one column on a device, not tiles side by side');
        expect(b.top, greaterThan(a.bottom));
      } else {
        // Wide, cards may share a row – as cards, each with the room a form
        // needs, never the 150px tile.
        expect(b.left == a.left || b.left - a.left >= 300, isTrue, reason: 'columns at least 300 wide');
      }
      await tester.pump(const Duration(seconds: 2));
    });
  }
}
