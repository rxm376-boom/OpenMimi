// RENDER TELEMETRY (Sep 18 2026): a section that crashes, or a component the
// renderer has no drawing for, reaches the host screen's onRenderProblem –
// once per problem, however often the page rebuilds – and never carries the
// page's own words.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _secret = 'Private note: door code 4417';

Map<String, dynamic> _ast(List<Map<String, dynamic>> children) => {
      'ui': {'type': 'Page', 'children': children},
    };

Future<List<RenderProblem>> _render(WidgetTester tester, Map<String, dynamic> ast, {int rebuilds = 3}) async {
  final problems = <RenderProblem>[];
  final tokens = DesignTokens.fromThemeBlock(null, Brightness.light);
  Widget app(int n) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AstRenderer(
              ast: ast,
              // A new state map each time forces the page to rebuild.
              state: {'tick': n},
              tokens: tokens,
              onAction: (_, __) {},
              onRenderProblem: problems.add,
            ),
          ),
        ),
      );
  for (var i = 0; i < rebuilds; i++) {
    await tester.pumpWidget(app(i));
    await tester.pump();
  }
  return problems;
}

void main() {
  testWidgets('a component nothing draws is reported once, as unknown_type', (tester) async {
    final problems = await _render(tester, _ast([
      {'type': 'Heading', 'content': 'Friendsgiving'},
      {'type': 'NoSuchComponent', 'content': _secret},
    ]));
    expect(problems, hasLength(1));
    expect(problems.single.kind, 'unknown_type');
    expect(problems.single.component, 'NoSuchComponent');
    expect(problems.single.error, '');
    expect(problems.single.path, startsWith('ui'));
  });

  testWidgets('a section that crashes is reported once, as a crash, without its words', (tester) async {
    // A builder that is handed the wrong shape throws; the boundary catches
    // it. Every candidate here is data a model could plausibly emit.
    final problems = await _render(tester, _ast([
      {'type': 'Heading', 'content': 'Friendsgiving'},
      {'type': 'Stat', 'label': _secret, 'value': {'nested': _secret}},
      {'type': 'Grid', 'columns': _secret, 'children': _secret},
      {'type': 'Row', 'children': _secret},
      {'type': 'Column', 'children': {'a': _secret}},
    ]));
    final crashes = problems.where((p) => p.kind == 'crash').toList();
    expect(crashes, isNotEmpty, reason: 'at least one of the malformed sections should hit the boundary');
    // Once each, not once per rebuild.
    final keys = crashes.map((p) => '${p.component}|${p.path}').toList();
    expect(keys.toSet().length, keys.length);
    for (final p in problems) {
      expect(p.error.contains(_secret), isFalse);
      expect(p.path.contains(_secret), isFalse);
      expect(p.component.contains(_secret), isFalse);
    }
    // The rest of the page still drew.
    expect(find.text('Friendsgiving'), findsOneWidget);
  });

  testWidgets('the pinned bar reports through its own layer', (tester) async {
    final problems = <RenderProblem>[];
    final ast = _ast([
      {'type': 'Heading', 'content': 'Friendsgiving'},
      {
        'type': 'StickyBar',
        'children': [
          {'type': 'NoSuchComponent', 'content': _secret},
        ],
      },
    ]);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AstChrome(
          ast: ast,
          state: const {},
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          onRenderProblem: problems.add,
        ),
      ),
    ));
    await tester.pump();
    expect(problems.map((p) => p.component), contains('NoSuchComponent'));
    expect(problems.every((p) => p.path.startsWith('chrome/')), isTrue);
  });

  testWidgets('a clean page reports nothing', (tester) async {
    final problems = await _render(tester, _ast([
      {'type': 'Heading', 'content': 'Friendsgiving'},
      {'type': 'Text', 'content': 'Thursday at six'},
    ]));
    expect(problems, isEmpty);
  });
}
