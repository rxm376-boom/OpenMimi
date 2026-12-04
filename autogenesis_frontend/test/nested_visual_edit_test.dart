import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/drag_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const line = {'type': 'Heading', 'nid': 'goal', 'content': 'Lanes booked'};
const waiting = {'type': 'Heading', 'nid': 'pending', 'content': 'Waiting for guests'};
const cond = {
  'type': 'Match',
  'nid': 'choice',
  'value': r'$state.ready',
  'cases': {'true': line, 'false': waiting},
};
typedef Write = (String, List<Object>, Map<String, dynamic>?);

Future<void> show(
  WidgetTester tester,
  Map<String, dynamic> block,
  List<Write> writes, {
  bool editing = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'initial_screen': 'home',
              'screens': {
                'home': {
                  'type': 'Page',
                  'children': [block],
                },
              },
            },
            state: const {
              r'$state': {
                'ready': 'false',
                'lanes': ['Lane one', 'Lane two'],
              },
              r'$local': {'__screen__': 'home'},
              r'$context': {'is_owner': true, 'is_host': true},
            },
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            editing: editing,
            onAction: (_, _) => fail('Inspecting a displayed condition must never dispatch an event action.'),
            onNodeOp: (op, path, _, [props]) => writes.add((op, path, props)),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> pick(WidgetTester tester, String text) async {
  await tester.tapAt(tester.getCenter(find.text(text).first));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('inspect a Bowling Night outcome without changing attendance, then edit that exact heading', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final writes = <Write>[];
    await show(tester, cond, writes);
    expect(find.text('Waiting for guests'), findsOneWidget);
    await pick(tester, 'Waiting for guests');
    await tester.tap(find.byTooltip('More actions').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('View Condition met'));
    await tester.tap(find.text('View Condition met'));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.text('Lanes booked'), findsOneWidget);
    expect(find.text('Waiting for guests'), findsNothing);
    await pick(tester, 'Lanes booked');
    await tester.tap(find.byTooltip('Align center').first);
    await tester.pumpAndSettle();
    expect(writes.single.$1, 'set_style');
    expect(writes.single.$2, ['screens', 'home', 'children', 0, 'cases', 'true']);
    expect(writes.single.$3, {'align': 'center', 'nid': 'goal'});
    await show(tester, cond, writes, editing: false);
    expect(find.text('Waiting for guests'), findsOneWidget);
    await show(tester, cond, writes);
    expect(find.text('Waiting for guests'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final source in ['children', 'content']) {
    testWidgets('tab headings preserve their actual $source path on phones', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final writes = <Write>[];
      await show(tester, {
        'type': 'TabView',
        'nid': 'tabs',
        'tabs': [
          null,
          {
            'label': 'Overview',
            'children': [waiting],
          },
          {
            'label': 'Scores',
            source: [line],
          },
        ],
      }, writes);
      await pick(tester, 'Scores');
      await pick(tester, 'Lanes booked');
      await tester.tap(find.byTooltip('Align right').first);
      await tester.pumpAndSettle();
      expect(writes.single.$1, 'set_style');
      expect(writes.single.$2, ['screens', 'home', 'children', 0, 'tabs', 2, source, 0]);
      expect(writes.single.$3, {'align': 'right', 'nid': 'goal'});
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('edit a repeating list row once using a real example, then return to both unchanged rows', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final writes = <Write>[];
    await show(tester, {
      'type': 'List',
      'nid': 'lanes',
      'data_source': r'$state.lanes',
      'iterator': 'lane',
      'template': {'type': 'Heading', 'nid': 'rowHeading', 'content': r'$lane'},
    }, writes);
    expect(find.text('Lane two'), findsOneWidget);
    await pick(tester, 'Lane one');
    await tester.tap(find.byTooltip('More actions').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit row layout'));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.text('Lane two'), findsNothing);
    await pick(tester, 'Lane one');
    await tester.tap(find.byTooltip('Align right').first);
    expect(writes.single.$2, ['screens', 'home', 'children', 0, 'template']);
    expect(writes.single.$3, {'align': 'right', 'nid': 'rowHeading'});
    await tester.tap(find.text('Done editing row'));
    await tester.pumpAndSettle();
    expect(find.text('Lane one'), findsOneWidget);
    expect(find.text('Lane two'), findsOneWidget);
  });

  testWidgets('design an empty list without creating an event record', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final writes = <Write>[];
    await show(tester, {
      'type': 'List',
      'nid': 'emptyList',
      'data_source': r'$state.future',
      'template': {'type': 'Heading', 'nid': 'sampleHeading', 'content': r'$item'},
    }, writes);
    await tester.tap(find.text('Edit row layout'));
    await tester.pumpAndSettle();
    if (find.text('Done editing row').evaluate().isEmpty) {
      await tester.tap(find.byTooltip('More actions').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit row layout').last);
      await tester.pumpAndSettle();
    }
    expect(find.text('Example row'), findsOneWidget);
    expect(writes, isEmpty);
  });

  testWidgets('dropping beside an outcome stays inside its condition', (tester) async {
    final container = GlobalKey();
    final child = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            key: container,
            width: 200,
            height: 200,
            child: Center(child: SizedBox(key: child, width: 100, height: 50)),
          ),
        ),
      ),
    );
    final registry = BlockSlotRegistry();
    const section = ['screens', 'home', 'children', 0];
    const branch = [...section, 'children', 0, 'cases', 'false'];
    registry.register(
      BlockSlot(
        jsonPath: section,
        nid: 'section',
        index: 0,
        horizontal: false,
        hosts: true,
        context: () => container.currentContext!,
      ),
    );
    registry.register(
      BlockSlot(
        jsonPath: branch,
        nid: 'pending',
        index: 0,
        horizontal: false,
        hosts: false,
        context: () => child.currentContext!,
      ),
    );
    final target = registry.resolve(tester.getCenter(find.byKey(child)) + const Offset(0, 10))!;
    expect(target.parentPath, branch);
    expect(target.index, 1);
    expect(target.afterNid, 'pending');
  });

  testWidgets('inspect a phone detail pane without writing a selection to event state', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final writes = <Write>[];
    await show(tester, {'type': 'SplitView', 'nid': 'panes', 'master': waiting, 'detail': line}, writes);
    await pick(tester, 'Waiting for guests');
    await tester.tap(find.byTooltip('More actions').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('View Details'));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    await pick(tester, 'Lanes booked');
    await tester.tap(find.byTooltip('Align left').first);
    expect(writes.single.$1, 'set_style');
    expect(writes.single.$2, ['screens', 'home', 'children', 0, 'detail']);
    expect(writes.single.$3, {'align': 'left', 'nid': 'goal'});
    expect(tester.takeException(), isNull);
  });
}
