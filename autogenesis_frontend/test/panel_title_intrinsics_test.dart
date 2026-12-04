// THE HOUSE TITLE MUST SURVIVE AN INTRINSIC-WIDTH QUERY.
//
// `AlertDialog` measures its title, content and actions through an
// IntrinsicWidth. `WordFit` — which keeps a word whole at a large text size —
// used a LayoutBuilder, and a LayoutBuilder cannot answer an intrinsic query:
// it throws during performLayout, the dialog never lays out, and what is left
// behind is a render box that cannot be hit-tested. Every dialog wearing the
// house title was dead on open (Find people, and the two inside an event).
//
// These pump the shapes rather than the three call sites, because the contract
// belongs to the title: wherever it is used, it must not demand a layout pass
// of its own.

import 'package:autogenesis_frontend/widgets/mimi_panel_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child, {double textScale = 1.0}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(body: Center(child: child)),
      ),
    );

void main() {
  // iOS's largest is 3.1x, which is where WordFit does its work — and so the
  // size at which a title is most likely to want the layout pass it must not
  // ask for.
  for (final scale in [1.0, 3.1]) {
    testWidgets('the house title lays out inside an AlertDialog at ${scale}x', (tester) async {
      await tester.pumpWidget(_app(
        const AlertDialog(
          title: MimiPanelTitle(title: 'Find people', icon: Icons.person_add_alt_1),
          content: SizedBox(width: 400, height: 120),
        ),
        textScale: scale,
      ));
      await tester.pump();

      expect(tester.takeException(), isNull, reason: 'the dialog threw while laying out its title');
      expect(find.text('Find people'), findsOneWidget);
    });

    testWidgets('and directly under an intrinsic query at ${scale}x', (tester) async {
      await tester.pumpWidget(_app(
        const IntrinsicWidth(
          child: IntrinsicHeight(
            child: MimiPanelTitle(title: 'Start it over', icon: Icons.refresh),
          ),
        ),
        textScale: scale,
      ));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Start it over'), findsOneWidget);
    });
  }

  // The case WordFit exists for, in the place that used to crash: one word too
  // wide for the line it sits on. It must still draw, and still not measure.
  testWidgets('a single long word in a dialog title neither breaks nor throws', (tester) async {
    await tester.pumpWidget(_app(
      const AlertDialog(
        title: MimiPanelTitle(title: 'Friendsgiving', icon: Icons.celebration),
        content: SizedBox(width: 400, height: 120),
      ),
      textScale: 3.1,
    ));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Friendsgiving'), findsOneWidget);
  });
}
