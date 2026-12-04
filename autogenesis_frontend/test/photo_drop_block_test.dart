// COMPONENT-CONTRACT-PLAN §5 (Sep 25 2026) — THE PHOTO DROP AS A BLOCK.
//
// The platform's drop used to be appended by the renderer, with no node in
// the tree, so it had nowhere to keep a look. Now a page can PLACE it (a
// `PhotoDrop` block) and pick its look. Pinned here:
//
//   * a page that places the drop gets exactly one – the renderer does not
//     add its own beside it;
//   * a page that does not still gets the renderer's, as before;
//   * the "strip" look is one sideways row, the default a grid;
//   * off (before the day), a guest sees nothing and the host in edit mode
//     sees where it will be.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

final _tokens = DesignTokens.fromThemeBlock(null, Brightness.light);

Map<String, dynamic> _page(List<Map<String, dynamic>> memoriesSection) => {
      'initial_screen': 'home',
      'screens': {
        'home': {
          'type': 'Page',
          'children': [
            {
              'type': 'Section',
              'nid': 'm',
              'title': 'The night',
              'role': 'memories',
              'children': memoriesSection,
            },
          ],
        },
      },
    };

Map<String, dynamic> _state({bool on = true}) => {
      r'$context': {
        'event': {'page': 'before', 'lifecycle': 'dated'},
      },
      r'$memories': {
        'on': on,
        'can_add': true,
        'items': [
          for (var i = 0; i < 4; i++) {'id': 'f$i', 'kind': 'file', 'caption': 'Setlist $i', 'url': 'https://x/$i.pdf'},
        ],
      },
    };

Future<void> _pump(
  WidgetTester tester,
  Map<String, dynamic> ast,
  Map<String, dynamic> state, {
  bool editing = false,
  List<String>? actions,
  List<List<Object>>? additions,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 3000);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: ast,
          state: state,
          tokens: _tokens,
          editing: editing,
          onAction: (id, _) => actions?.add(id),
          onNodeOp: editing ? (op, path, _, [_]) { if (op == 'add_into') additions?.add(path); } : null,
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  const intro = {'type': 'Text', 'content': 'Whatever anybody caught.'};

  testWidgets('a page that places the drop gets exactly one', (tester) async {
    await _pump(tester, _page([intro, {'type': 'PhotoDrop'}]), _state());
    expect(find.text('Photos and files').evaluate().length + find.text('Photos').evaluate().length, 1);
  });

  testWidgets('a page that does not still gets the platform\'s own', (tester) async {
    await _pump(tester, _page([intro]), _state());
    expect(find.text('Photos and files').evaluate().length + find.text('Photos').evaluate().length, 1);
  });

  testWidgets('the strip look is one row that scrolls sideways; the default a grid', (tester) async {
    await _pump(tester, _page([intro, {'type': 'PhotoDrop', 'preset': 'strip'}]), _state());
    expect(find.byWidgetPredicate((w) => w is ListView && w.scrollDirection == Axis.horizontal), findsOneWidget);
    expect(find.byType(GridView), findsNothing);

    await _pump(tester, _page([intro, {'type': 'PhotoDrop'}]), _state());
    expect(find.byType(GridView), findsOneWidget);
  });

  for (final look in ['sheet', 'wall', 'strip']) {
    testWidgets('$look displays the host’s decorations around the live upload and save controls', (tester) async {
      final ast = _page([{
        'type': 'PhotoDrop',
        'preset': look,
        'slots': {
          'header': [{'type': 'Heading', 'content': 'From the lanes'}],
          'footer': [{'type': 'Text', 'content': 'Thanks for sharing.'}],
        },
      }]);
      final actions = <String>[];
      await _pump(tester, ast, _state(), actions: actions);
      final upload = find.text('Add');
      expect(tester.getCenter(find.text('From the lanes')).dy, lessThan(tester.getCenter(upload).dy));
      expect(tester.getCenter(find.text('Thanks for sharing.')).dy, greaterThan(tester.getCenter(upload).dy));
      await tester.tap(upload);
      await tester.tap(find.byTooltip('Save all'));
      expect(actions, ['__memory_add__', '__memory_save_all__']);

      await _pump(tester, ast, _state(on: false));
      expect(find.text('From the lanes'), findsNothing);
      expect(find.text('Thanks for sharing.'), findsNothing);
    });
  }

  testWidgets('the host can fill either slot before the drop opens', (tester) async {
    final additions = <List<Object>>[];
    await _pump(tester, _page([{'type': 'PhotoDrop', 'nid': 'drop'}]), _state(on: false), editing: true, additions: additions);
    for (final label in ['Add above the photos', 'Add under the photos']) {
      await tester.tap(find.text(label));
    }
    expect(additions, [
      for (final slot in ['header', 'footer']) ['screens', 'home', 'children', 0, 'children', 0, 'slots', slot, 0],
    ]);
  });

  testWidgets('off: a guest sees nothing, the host sees where it will be', (tester) async {
    await _pump(tester, _page([intro, {'type': 'PhotoDrop'}]), _state(on: false));
    expect(find.textContaining('Photo drop'), findsNothing);

    await _pump(tester, _page([intro, {'type': 'PhotoDrop'}]), _state(on: false), editing: true);
    expect(find.textContaining('Photo drop'), findsOneWidget);
  });
}
