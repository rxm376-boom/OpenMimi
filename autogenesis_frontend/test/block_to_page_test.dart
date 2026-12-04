// A BLOCK TO THE OTHER PAGE (owner, Sep 30 2026). A page's own blocks carry
// one "Send to …" button: Move or Copy to the other page, as the server's
// `to_page` op. Never on what only works before the event (the RSVP, the
// votes, the countdown) while it is on Plans; always back from Memories.

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

Future<void> _pump(
  WidgetTester tester, {
  required String tab,
  required List<(String, List<Object>, String, Map<String, dynamic>?)> ops,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 1600);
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
                    'type': 'Section',
                    'nid': 'snaps',
                    'title': 'Movie Snaps',
                    'children': [
                      {'type': 'Image', 'nid': 'i1', 'src': 'https://x.test/a.png', 'aspect': 'wide'},
                    ],
                  },
                  {
                    'type': 'Section',
                    'nid': 'soon',
                    'title': 'Almost time',
                    'children': [
                      {'type': 'Image', 'nid': 'i2', 'src': 'https://x.test/b.png', 'aspect': 'wide'},
                      {'type': 'Countdown', 'nid': 'c1'},
                    ],
                  },
                ],
              },
              'after': {
                'type': 'Page',
                'children': [
                  {
                    'type': 'Section',
                    'nid': 'thanks',
                    'title': 'Thanks',
                    'children': [
                      {'type': 'Image', 'nid': 'i3', 'src': 'https://x.test/c.png', 'aspect': 'wide'},
                    ],
                  },
                ],
              },
            },
          },
          state: {
            r'$state': <String, dynamic>{},
            r'$local': {'__screen__': 'home'},
            r'$context': {
              'caller_id': 'tester',
              'is_owner': true,
              'is_host': true,
              // The page on show: `page` (the server's answer, or the tab).
              'event': {'phase': 'before', 'page': tab == 'after' ? 'after' : 'before', 'lifecycle': 'dated'},
            },
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          editing: true,
          phaseTab: tab,
          onAction: (_, _) {},
          onNodeOp: (op, path, type, [props]) => ops.add((op, path, type, props)),
        ),
      ),
    ),
  ));
  await tester.pump();
}

// Select the section holding picture [n] through its picture, as a host's
// taps do on a device.
Future<void> _selectSection(WidgetTester tester, int n) async {
  await tester.tap(find.byType(CachedNetworkImage).at(n), warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.text('Section').first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(find.byTooltip('Style section'), findsWidgets, reason: 'the section is selected');
}

void main() {
  testWidgets('a Plans section is copied to Memories through the server op', (tester) async {
    final ops = <(String, List<Object>, String, Map<String, dynamic>?)>[];
    await _pump(tester, tab: '', ops: ops);
    await _selectSection(tester, 0);

    await tester.tap(find.byTooltip('More actions').first);
    await tester.pumpAndSettle();
    expect(find.text('Move to Memories'), findsOneWidget);
    await tester.ensureVisible(find.text('Copy to Memories'));
    await tester.tap(find.text('Copy to Memories'));
    await tester.pumpAndSettle();

    final (op, path, type, props) = ops.last;
    expect(op, 'to_page');
    expect(path, ['screens', 'home', 'children', 0]);
    expect(type, 'Section');
    expect(props, {'nid': 'snaps', 'page': 'after', 'copy': true});
    expect(tester.takeException(), isNull);
  });

  testWidgets('mirror: a section holding the countdown stays on Plans – no button', (tester) async {
    await _pump(tester, tab: '', ops: []);
    await _selectSection(tester, 1);
    await tester.tap(find.byTooltip('More actions').first);
    await tester.pumpAndSettle();
    expect(find.text('Move to Memories'), findsNothing);
    expect(find.text('Copy to Memories'), findsNothing);
  });

  testWidgets('from Memories, anything goes back to Plans', (tester) async {
    final ops = <(String, List<Object>, String, Map<String, dynamic>?)>[];
    await _pump(tester, tab: 'after', ops: ops);
    await _selectSection(tester, 0);

    await tester.tap(find.byTooltip('More actions').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Move to Plans'));
    await tester.tap(find.text('Move to Plans'));
    await tester.pumpAndSettle();
    expect(ops.last.$4, {'nid': 'thanks', 'page': 'before', 'copy': false});
  });

  test('what stays on Plans is read through the block', () {
    expect(blockStaysOnPlans({'type': 'Rsvp'}), isTrue);
    expect(blockStaysOnPlans({'type': 'Section', 'children': [{'type': 'DatePoll'}]}), isTrue);
    expect(blockStaysOnPlans({'type': 'Section', 'children': [{'type': 'PhotoDrop'}]}), isFalse);
  });
}
