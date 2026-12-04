// PHOTO APPROVAL, THE MISSING HALF (Sep 16 2026): a host can keep a waiting
// photograph hidden, and take an approval back. These pin what each person is
// shown and which act each control sends, on both host surfaces — the page's
// own gallery (`_pendingWrap`, driven by `$media`) and the platform drop
// (`MemoryDrop`'s long-press). Real fonts, so a pill pair that overflows a
// three-across tile fails here the way it would on a device.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/memory_drop.dart';

import 'support/real_fonts.dart';

Future<List<(String, Map)>> _pumpGallery(
  WidgetTester tester, {
  required Map<String, dynamic> media,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 1200);
  addTearDown(tester.view.reset);

  final sent = <(String, Map)>[];
  final state = <String, dynamic>{
    r'$state': {
      'photos': [
        {'id': 'w1', 'url': 'https://x/w1.jpg'},
        {'id': 'a1', 'url': 'https://x/a1.jpg'},
        {'id': 'h1', 'url': 'https://x/h1.jpg'},
      ],
    },
    r'$media': media,
  };

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  {'type': 'PhotoGallery', 'data_source': r'$state.photos', 'columns': 3},
                ],
              },
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (id, payload) => sent.add((id, payload as Map)),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return sent;
}

Future<List<(String, String)>> _pumpDrop(
  WidgetTester tester,
  Map<String, dynamic> data,
) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 900);
  addTearDown(tester.view.reset);

  final sent = <(String, String)>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: MemoryDrop(
            data: data,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAdd: () {},
            onRemove: (id) => sent.add(('remove', id)),
            onApprove: (id) => sent.add(('approve', id)),
            onHide: (id) => sent.add(('hide', id)),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return sent;
}

Map<String, dynamic> _item(String id, {bool pending = false, bool hidden = false, bool mine = false}) => {
      'id': id,
      'url': 'https://x/$id.jpg',
      'kind': 'image',
      'pending': pending,
      'hidden': hidden,
      'mine': mine,
    };

void main() {
  setUpAll(loadRealFonts);

  group('the page gallery (host markers)', () {
    testWidgets('waiting offers both acts; hidden offers Show everyone; approved is a quiet corner', (tester) async {
      final sent = await _pumpGallery(tester, media: {
        'pending': ['w1'],
        'hidden': ['h1'],
        'approved': ['a1'],
      });

      expect(find.text('Only you'), findsOneWidget, reason: 'the waiting photo');
      expect(find.text('Hidden'), findsOneWidget, reason: 'the kept-back photo — never "declined"');
      expect(find.text('Show everyone'), findsNWidgets(2));
      expect(find.text('Keep hidden'), findsOneWidget);
      expect(find.byTooltip('Hide from everyone'), findsOneWidget);

      await tester.tap(find.text('Keep hidden'));
      await tester.tap(find.byTooltip('Hide from everyone'));
      await tester.pump();

      expect(sent.map((s) => '${s.$1}:${s.$2['media_ref']}'), [
        '__hide_memory__:w1',
        '__hide_memory__:a1',
      ]);
    });

    testWidgets('a guest (empty \$media) sees no controls at all', (tester) async {
      await _pumpGallery(tester, media: {'pending': [], 'hidden': [], 'approved': []});

      expect(find.text('Show everyone'), findsNothing);
      expect(find.byTooltip('Hide from everyone'), findsNothing);
    });
  });

  group('the platform drop', () {
    final hostData = {
      'on': true,
      'can_add': true,
      'can_moderate': true,
      'gated': true,
      'items': [
        _item('w1', pending: true),
        _item('a1'),
        _item('h1', pending: true, hidden: true),
      ],
    };

    testWidgets('a host sees the state they can act on', (tester) async {
      await _pumpDrop(tester, hostData);
      expect(find.text('Waiting for you'), findsOneWidget);
      expect(find.text('Hidden'), findsOneWidget);
    });

    testWidgets('waiting: Show everyone or Keep it hidden, and take-down still asks', (tester) async {
      final sent = await _pumpDrop(tester, hostData);

      await tester.longPress(find.byType(Image).at(0));
      await tester.pumpAndSettle();
      expect(find.text('Show everyone'), findsOneWidget);
      expect(find.text('Keep it hidden'), findsOneWidget);
      expect(find.text('Hide from everyone'), findsNothing);
      expect(find.text('Take this photo down'), findsOneWidget);

      await tester.tap(find.text('Keep it hidden'));
      await tester.pumpAndSettle();
      expect(sent, [('hide', 'w1')]);
    });

    testWidgets('approved: Hide from everyone', (tester) async {
      final sent = await _pumpDrop(tester, hostData);

      await tester.longPress(find.byType(Image).at(1));
      await tester.pumpAndSettle();
      expect(find.text('Hide from everyone'), findsOneWidget);
      expect(find.text('Show everyone'), findsNothing);

      await tester.tap(find.text('Hide from everyone'));
      await tester.pumpAndSettle();
      expect(sent, [('hide', 'a1')]);
    });

    testWidgets('hidden: Show everyone brings it back', (tester) async {
      final sent = await _pumpDrop(tester, hostData);

      await tester.longPress(find.byType(Image).at(2));
      await tester.pumpAndSettle();
      expect(find.text('Show everyone'), findsOneWidget);
      expect(find.text('Keep it hidden'), findsNothing);

      await tester.tap(find.text('Show everyone'));
      await tester.pumpAndSettle();
      expect(sent, [('approve', 'h1')]);
    });

    testWidgets('take-down from the sheet still confirms before deleting', (tester) async {
      final sent = await _pumpDrop(tester, hostData);

      await tester.longPress(find.byType(Image).at(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Take this photo down'));
      await tester.pumpAndSettle();
      expect(find.text('Take this photo down?'), findsOneWidget);
      expect(sent, isEmpty);

      await tester.tap(find.text('Take it down'));
      await tester.pumpAndSettle();
      expect(sent, [('remove', 'a1')]);
    });

    testWidgets('whoever added a hidden photo is told "Only you", and gets no gate choices', (tester) async {
      await _pumpDrop(tester, {
        'on': true,
        'can_add': true,
        'can_moderate': false,
        'gated': true,
        'items': [
          _item('h1', pending: true, hidden: true, mine: true),
          _item('w1', pending: true, mine: true),
        ],
      });

      expect(find.text('Only you'), findsOneWidget);
      expect(find.text('Waiting for the host'), findsOneWidget);
      expect(find.text('Hidden'), findsNothing);

      await tester.longPress(find.byType(Image).at(0));
      await tester.pumpAndSettle();
      expect(find.text('Keep it hidden'), findsNothing);
      expect(find.text('Take this photo down?'), findsOneWidget);
    });
  });
}
