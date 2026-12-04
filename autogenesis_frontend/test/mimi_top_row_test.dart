// WALK-LOG journey 6: the top row gave Memories' two pills the row at 375
// wide and left "Memories" 35px, which WordFit shrank to an unreadable 8px.
// It is a toolbar, so it stays one line: when the pills would crowd the title
// they drop their words and keep their icons (owner). Both sets are built;
// the one not shown is offstage, so a plain finder sees only what is on
// screen – which is also what every other screen's tests tap.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/widgets/mimi_ui.dart';

import 'support/real_fonts.dart';

var _added = 0;

List<Widget> get _pills => [
      MimiPill(label: 'Add past event', icon: Icons.history_rounded, onPressed: () => _added++),
      MimiPill(label: 'Photos & files', icon: Icons.photo_library_outlined, onPressed: () {}),
    ];

Future<void> _pump(WidgetTester tester, {required double width, double scale = 1.0, List<Widget>? actions}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery.withClampedTextScaling(
        minScaleFactor: scale,
        maxScaleFactor: scale,
        child: MimiScreen(title: 'Memories', actions: actions ?? _pills, body: const SizedBox.shrink()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

// The scale the title is actually drawn at, over the scale the device asks for.
double _titleShrink(WidgetTester tester, double scale) {
  final p = tester.renderObject<RenderParagraph>(find.text('Memories'));
  return p.textScaler.scale(1) / scale;
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('at device width the pills are icons on the title line, and the title keeps its size', (tester) async {
    await _pump(tester, width: 375);
    expect(_titleShrink(tester, 1), 1.0);
    expect(find.text('Add past event'), findsNothing);
    expect(find.text('Photos & files'), findsNothing);
    final title = tester.getRect(find.text('Memories'));
    final icon = tester.getRect(find.byIcon(Icons.photo_library_outlined));
    expect(icon.center.dy, closeTo(title.center.dy, 2));
    expect(icon.right, lessThanOrEqualTo(375));
    // The words are still the button's name.
    expect(find.byTooltip('Add past event'), findsOneWidget);
    _added = 0;
    await tester.tap(find.byIcon(Icons.history_rounded));
    expect(_added, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with room, the pills keep their words on the same line', (tester) async {
    await _pump(tester, width: 900);
    expect(_titleShrink(tester, 1), 1.0);
    final title = tester.getRect(find.text('Memories'));
    final pill = tester.getRect(find.text('Photos & files'));
    expect(pill.center.dy, closeTo(title.center.dy, 2));
    expect(pill.left, greaterThan(title.right));
  });

  testWidgets('a pill with no icon keeps its words', (tester) async {
    await _pump(tester, width: 375, actions: [
      MimiPill(label: 'Add past event', icon: Icons.history_rounded, onPressed: () {}),
      MimiPill(label: 'Done', onPressed: () {}),
    ]);
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('Add past event'), findsNothing);
  });

  testWidgets('at the largest text it is still one line, inside the screen, and tappable', (tester) async {
    await _pump(tester, width: 375, scale: 3.1);
    expect(tester.takeException(), isNull);
    final back = tester.getRect(find.byTooltip('Back'));
    final icon = tester.getRect(find.byIcon(Icons.photo_library_outlined));
    expect(icon.center.dy, closeTo(back.center.dy, 2));
    expect(icon.right, lessThanOrEqualTo(375));
    _added = 0;
    await tester.tap(find.byIcon(Icons.history_rounded));
    expect(_added, 1);
  });
}
