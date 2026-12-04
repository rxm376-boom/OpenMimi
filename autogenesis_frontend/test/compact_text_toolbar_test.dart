import 'dart:ui' show PointerDeviceKind;

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _toolbar = find.byKey(const ValueKey('block-toolbar'));
final _title = find.text('Bowling night');

Future<void> showEditor(
  WidgetTester tester,
  Size size, {
  Alignment placement = Alignment.topLeft,
  double keyboard = 0,
  double scale = 1,
  required List<Map<String, dynamic>> writes,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  tester.view.padding = const FakeViewPadding(left: 8, right: 8, top: 24, bottom: 10);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Align(
          alignment: placement,
          child: SizedBox(
            width: size.shortestSide < 600 ? size.width : 190,
            height: 370,
            child: AstRenderer(
              ast: const {
                'initial_screen': 'home',
                'screens': {
                  'home': {
                    'type': 'Page',
                    'children': [
                      {
                        'type': 'Card',
                        'nid': 'card',
                        'children': [
                          {'type': 'Heading', 'nid': 'heading', 'content': 'Bowling night', 'align': 'center'},
                        ],
                      },
                    ],
                  },
                },
              },
              state: const {
                r'$state': {},
                r'$local': {'__screen__': 'home'},
                r'$context': {'is_owner': true, 'is_host': true, 'caller_id': 'test'},
              },
              tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
              editChromeInset: 54,
              editing: true,
              onAction: (_, _) {},
              onNodeOp: (op, path, type, [props]) {
                writes.add({'op': op, 'type': type, ...?props});
              },
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull, reason: 'fixture fits before selecting a block');
}

void main() {
  for (final (size, keyboard, scale) in [
    (const Size(320, 568), 0.0, 1.0),
    (const Size(390, 844), 310.0, 1.0),
    (const Size(667, 375), 0.0, 1.6),
    (const Size(844, 390), 0.0, 1.0),
  ]) {
    testWidgets('one touch row stays within the visible area at ${size.width}', (tester) async {
      final writes = <Map<String, dynamic>>[];
      await showEditor(tester, size, keyboard: keyboard, scale: scale, writes: writes);
      await tester.tapAt(tester.getCenter(_title));
      await tester.pumpAndSettle();
      expect(_toolbar, findsOneWidget);
      final rect = tester.getRect(_toolbar);
      expect(rect.left, greaterThanOrEqualTo(16));
      expect(rect.right, lessThanOrEqualTo(size.width - 16));
      expect(rect.height, lessThanOrEqualTo(48));
      expect(rect.width, lessThanOrEqualTo(372));
      expect(rect.bottom, lessThanOrEqualTo(size.height - keyboard - 54));
      for (final value in ['left', 'center', 'right']) {
        final button = find.byTooltip('Align $value');
        expect(rect.contains(tester.getCenter(button)), isTrue);
        await tester.tap(button);
        await tester.pump();
        expect(writes.last, {'op': 'set_style', 'type': 'Heading', 'nid': 'heading', 'align': value});
      }

      await tester.tap(find.byTooltip('More actions'));
      await tester.pumpAndSettle();
      final menu = find.ancestor(of: find.text('Select card'), matching: find.byType(Scrollable)).first;
      final menuRect = tester.getRect(menu);
      expect(menuRect.height, lessThanOrEqualTo(size.height * 0.45));
      expect(menuRect.left, greaterThanOrEqualTo(0));
      expect(menuRect.right, lessThanOrEqualTo(size.width));
      await tester.tap(find.text('Select card'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Align center'), findsNothing);
      expect(find.byTooltip('Style card'), findsOneWidget);
      await tester.tap(find.byTooltip('Done'));
      await tester.pumpAndSettle();
      expect(_toolbar, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final placement in [Alignment.topLeft, Alignment.bottomRight]) {
    testWidgets('hover row and its menu work at $placement', (tester) async {
      final writes = <Map<String, dynamic>>[];
      const size = Size(1000, 700);
      await showEditor(tester, size, placement: placement, writes: writes);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(500, 350));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(_title));
      await tester.pumpAndSettle();
      final rect = tester.getRect(_toolbar);
      expect(rect.left, greaterThanOrEqualTo(16));
      expect(rect.right, lessThanOrEqualTo(size.width - 16));
      expect(rect.top, greaterThanOrEqualTo(24));
      expect(rect.bottom, lessThanOrEqualTo(size.height - 54));
      expect(rect.height, lessThanOrEqualTo(44));
      await mouse.moveTo(tester.getCenter(find.byTooltip('More actions')));
      await tester.tap(find.byTooltip('More actions'));
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(find.text('Select card')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Select card'));
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('Style card'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
