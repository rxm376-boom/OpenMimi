// DECORATE-PLAN (owner, Sep 29 2026) – decorations pinned to the page's
// blocks.
//
// Pinned: a decoration sits at its share of ITS block's box on a device and
// on a wide window; a guest never taps one and a screen reader hears only the
// words; in edit mode a drag moves it within its block, and a drop on another
// block pins it there as one op; the toolbar writes through the style door;
// a GIF stops under Still; the old page-wide layer is gone; the app's words
// are the server's.

import 'support/backend_source.dart';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/decor.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/make_it_yours/panel_decorate.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _ast({List<Map<String, dynamic>> first = const [], Map<String, dynamic> firstExtra = const {}}) => {
      'initial_screen': 'home',
      'screens': {
        'home': {
          'type': 'Page',
          'nid': 'page',
          'children': [
            {
              'type': 'Band',
              'nid': 'b1',
              'background': 'accent',
              if (first.isNotEmpty) 'decor': first,
              ...firstExtra,
              'children': [
                {'type': 'Heading', 'nid': 'h1', 'content': 'Taco Night'},
                {'type': 'Text', 'nid': 't1', 'content': 'Tacos, toppings and good company.'},
              ],
            },
            {
              'type': 'Section',
              'nid': 's2',
              'children': [
                {'type': 'Heading', 'nid': 'h2', 'content': 'What to bring'},
                {'type': 'Text', 'nid': 't2', 'content': 'Salsa, chips, a smile.'},
                {'type': 'Text', 'nid': 't3', 'content': 'Anything else you like.'},
              ],
            },
          ],
        },
      },
      'state': <String, dynamic>{},
    };

Map<String, dynamic> _sticker({double x = 0.25, double y = 0.5}) =>
    {'id': 's1', 'kind': 'sticker', 'value': '🎉', 'x': x, 'y': y, 'size': 0.12, 'rot': 0};

final _tokens = DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light);

Future<void> _pump(
  WidgetTester tester,
  Size screen,
  Map<String, dynamic> ast, {
  bool editing = false,
  List<List<Object?>>? ops,
  DesignTokens? tokens,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = screen;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: ast,
          state: const {r'$context': {'is_owner': true}},
          tokens: tokens ?? _tokens,
          editing: editing,
          onNodeOp: ops == null ? null : (op, path, type, [props]) => ops.add([op, path, type, props]),
        ),
      ),
    ),
  ));
  await tester.pump(const Duration(seconds: 2));
}

// The block's box: the decorations' layer is laid over exactly it.
Rect _bandRect(WidgetTester tester) => tester.getRect(find.ancestor(of: find.text('🎉'), matching: find.byType(LayoutBuilder)).first);

class _Svc extends BuildChannelService {
  _Svc(this.page) : super(socketClient: SocketClient.guest('decorate'), buildId: 12) {
    isOwner = true;
  }

  Map<String, dynamic> page;
  final ops = <List<Object?>>[];

  @override
  Map<String, dynamic>? get ast => page;

  @override
  Map<String, dynamic> get state => const {};

  @override
  Map<String, dynamic>? get motif => {
        'figures': [
          {'svg': '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4" fill="accent"/></svg>', 'aspect': 1.0},
        ],
      };

  @override
  Future<bool> draftNodeOp(String op, List<Object> path, String type, [Map<String, dynamic>? props]) async {
    ops.add([op, path, type, props]);
    return true;
  }
}

Future<_Svc> _panel(WidgetTester tester, Map<String, dynamic> ast) async {
  FunnelClient.instance.detach();
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1600);
  addTearDown(tester.view.reset);
  final svc = _Svc(ast);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: PanelDecorate(svc: svc, tokens: _tokens))),
  ));
  await tester.pump();
  return svc;
}

void main() {
  tearDown(() => DecorBlocks.selected.value = null);

  group('Make it yours → Decorate', () {
    testWidgets('a sticker lands on a block, selected; words the same way', (tester) async {
      final svc = await _panel(tester, _ast());
      await tester.tap(find.byKey(const ValueKey('decorate-sticker-🎉')));
      await tester.pump();
      final op = svc.ops.single;
      expect(op[0], 'set_style');
      expect(op[1], ['screens', 'home', 'children', 0]);
      final item = ((op[3] as Map)['decor'] as List).single as Map;
      expect(item['kind'], 'sticker');
      expect(item['value'], '🎉');
      expect(DecorBlocks.selected.value, item['id']);

      await tester.enterText(find.byKey(const ValueKey('decorate-words-field')), 'BYOB!');
      await tester.tap(find.byKey(const ValueKey('decorate-words-add')));
      await tester.pump();
      final words = ((svc.ops.last[3] as Map)['decor'] as List).last as Map;
      expect(words['kind'], 'words');
      expect(words['value'], 'BYOB!');
    });

    testWidgets("the event's drawing is offered, and what is placed is listed with its remove", (tester) async {
      final svc = await _panel(tester, _ast(first: [_sticker()]));
      expect(find.byKey(const ValueKey('decorate-drawing-0')), findsOneWidget);
      expect(find.text('On the page (1)'), findsOneWidget);
      expect(find.text('On the banner'), findsOneWidget);
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('decorate-placed-s1')), matching: find.byIcon(Icons.close)));
      await tester.pump();
      expect((svc.ops.last[3] as Map)['decor'], isEmpty);
    });

    testWidgets('a full block says so instead of adding', (tester) async {
      final full = [for (var i = 0; i < 12; i++) {..._sticker(), 'id': 'f$i'}];
      final svc = await _panel(tester, _ast(first: full));
      await tester.tap(find.byKey(const ValueKey('decorate-sticker-⭐')));
      await tester.pump();
      expect(svc.ops, isEmpty);
      expect(find.textContaining('has 12 already'), findsOneWidget);
    });
  });

  group('pinned to its block', () {
    for (final (label, screen) in [('a device', const Size(390, 900)), ('a wide window', const Size(1300, 900))]) {
      testWidgets('on $label it sits at its share of the block', (tester) async {
        await _pump(tester, screen, _ast(first: [_sticker(x: 0.25, y: 0.5)]));
        final sticker = tester.getRect(find.text('🎉'));
        final band = _bandRect(tester);
        expect(sticker.center.dx, closeTo(band.left + band.width * 0.25, 2));
        expect(sticker.center.dy, closeTo(band.top + band.height * 0.5, 2));
      });
    }

    testWidgets('a size is a share of the column, never past its cap', (tester) async {
      await _pump(tester, const Size(1300, 900), _ast(first: [_sticker()]));
      final box = tester.getSize(find.ancestor(of: find.text('🎉'), matching: find.byType(SizedBox)).first);
      expect(box.width, closeTo(0.12 * kDecorUnitMax, 0.5));
    });
  });

  group('for guests', () {
    testWidgets('no tap reaches a decoration, and only words are read', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, const Size(390, 900), _ast(first: [
        _sticker(),
        {'id': 'w1', 'kind': 'words', 'value': 'BYOB!', 'x': 0.5, 'y': 0.9, 'size': 0.06, 'rot': 0},
      ]));
      expect(find.ancestor(of: find.text('🎉'), matching: find.byWidgetPredicate((w) => w is IgnorePointer && w.ignoring)), findsWidgets);
      expect(find.bySemanticsLabel('BYOB!'), findsOneWidget);
      expect(find.bySemanticsLabel('🎉'), findsNothing);
      handle.dispose();
    });
  });

  group('in edit mode', () {
    testWidgets('a drag inside its block moves it there', (tester) async {
      final ops = <List<Object?>>[];
      await _pump(tester, const Size(390, 900), _ast(first: [_sticker(x: 0.25, y: 0.5)]), editing: true, ops: ops);
      final band = _bandRect(tester);
      await tester.drag(find.text('🎉'), Offset(band.width * 0.25, 0));
      await tester.pump();
      final op = ops.lastWhere((o) => o[0] == 'set_style');
      expect(op[1], ['screens', 'home', 'children', 0]);
      final decor = (op[3] as Map)['decor'] as List;
      expect((decor.single as Map)['x'], closeTo(0.5, 0.03));
      expect((op[3] as Map)['nid'], 'b1');
    });

    testWidgets('a drop on another block pins it there, in one op', (tester) async {
      final ops = <List<Object?>>[];
      await _pump(tester, const Size(390, 900), _ast(first: [_sticker(x: 0.5, y: 0.5)]), editing: true, ops: ops);
      final from = tester.getCenter(find.text('🎉'));
      final to = tester.getCenter(find.text('What to bring'));
      await tester.dragFrom(from, to - from);
      await tester.pump();
      final op = ops.lastWhere((o) => o[0] == 'move_decor');
      final props = op[3] as Map;
      expect(op[1], ['screens', 'home', 'children', 0]);
      expect(props['to'], ['screens', 'home', 'children', 1]);
      expect(props['to_nid'], 's2');
      expect(props['id'], 's1');
      expect((props['y'] as num).toDouble(), inInclusiveRange(0.0, 1.0));
    });

    testWidgets('tapped, it gets its toolbar; Bigger writes a bigger size', (tester) async {
      final ops = <List<Object?>>[];
      await _pump(tester, const Size(390, 900), _ast(first: [_sticker()]), editing: true, ops: ops);
      await tester.tap(find.text('🎉'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('decor-bigger')));
      await tester.pump();
      final decor = ((ops.last[3] as Map)['decor'] as List).single as Map;
      expect((decor['size'] as num).toDouble(), greaterThan(0.12));
      await tester.tap(find.byKey(const ValueKey('decor-remove')));
      await tester.pump();
      expect((ops.last[3] as Map)['decor'], isEmpty);
    });
  });

  test('a GIF stops under Still: GIPHY\'s still frame', () {
    expect(decorStillGif('https://media2.giphy.com/media/abc/giphy.gif'), 'https://media2.giphy.com/media/abc/giphy_s.gif');
    expect(decorStillGif('https://media2.giphy.com/media/abc/giphy_s.gif'), 'https://media2.giphy.com/media/abc/giphy_s.gif');
    expect(decorStillGif('https://x.example/a.webp'), 'https://x.example/a.webp');
  });

  test("the event's drawings: each figure once, then the effect's", () {
    final motif = {
      'figures': [
        {'svg': '<svg a/>', 'aspect': 3.0},
        {'svg': '<svg b/>', 'aspect': 1.0},
        {'svg': '<svg a/>', 'aspect': 2.0},
      ],
      'effect': '<svg e/>',
    };
    expect(decorDrawings(motif), ['<svg a/>', '<svg b/>', '<svg e/>']);
    expect(decorDrawings(null), isEmpty);
  });

  test('the row counts every decoration on the event', () {
    final ast = _ast(first: [_sticker(), {..._sticker(), 'id': 's2'}]);
    expect(PanelDecorate.countOn(ast), 2);
    expect(PanelDecorate.countOn(_ast()), 0);
  });

  testWidgets('the old page-wide layer is gone', (tester) async {
    final ast = _ast()..['state'] = {
      '_deco': [
        {'id': 'x', 'kind': 'emoji', 'value': '🦄', 'x': 0.5, 'y': 10, 'size': 0.1, 'rot': 0},
      ],
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: ast,
            state: {
              r'$state': ast['state'],
              r'$context': {'is_owner': true},
            },
            tokens: _tokens,
            onAction: (_, __) {},
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('🦄'), findsNothing);
    expect(find.text('Decorate your page'), findsNothing);
  });

  test("the app's words are the server's values, name for name", () {
    final src = File('$backendSourceRoot/lib/autogenesis/decor.ex').readAsStringSync();
    List<String> values(String attr) {
      final m = RegExp('@$attr ~w\\(([^)]*)\\)').firstMatch(src);
      expect(m, isNotNull, reason: 'the server declares @$attr');
      return m!.group(1)!.trim().split(RegExp(r'\s+'));
    }

    expect(kDecorDefaultSize.keys.toList(), values('kinds'));
    expect({for (final (v, _) in kDecorFonts) v}, values('fonts').toSet());
    expect([for (final (v, _) in kDecorTones) v], values('tones'));
    expect([for (final (v, _) in kDecorFrames) v], values('frames'));
  });
}
