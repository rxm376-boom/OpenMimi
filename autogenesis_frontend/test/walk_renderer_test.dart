// Three renderer fixes from the walk of Oct 1 2026 (WALK-LOG journey 9, I):
//   * a MultiSelect's options drew as full-width bars, one per line;
//   * an RSVP card inside a section titled "Are you coming?" said it again;
//   * a field the page's own button emptied flagged "Required".
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

Map<String, dynamic> _rsvpState() => {
      r'$rsvp': {
        'open': true,
        'counts': {'going': 0, 'maybe': 0, 'no': 0, 'headcount': 0},
        'going': const [],
        'maybe': const [],
        'no': const [],
        'mine': null,
      },
      r'$context': {
        'is_host': false,
        'event': {'title': 'Dinner'},
      },
    };

Future<void> _pump(
  WidgetTester tester,
  List<Map<String, dynamic>> children,
  Map<String, dynamic> state, {
  EphemeralStore? ephemeral,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'ui': {'type': 'Page', 'children': children},
          },
          state: state,
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          onAction: (_, _) {},
          ephemeral: ephemeral,
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  testWidgets('a MultiSelect option is as wide as its words', (tester) async {
    await _pump(tester, [
      {
        'type': 'MultiSelect',
        'bind': r'$local.diet',
        'options': [
          {'label': 'Vegan', 'value': 'vegan'},
          {'label': 'Nut-free', 'value': 'nut_free'},
        ],
      },
    ], {
      r'$local': {'diet': <dynamic>[]},
    });
    final vegan = tester.getRect(find.ancestor(of: find.text('Vegan'), matching: find.byType(AnimatedContainer)).first);
    final nut = tester.getRect(find.ancestor(of: find.text('Nut-free'), matching: find.byType(AnimatedContainer)).first);
    expect(vegan.width, lessThan(200));
    // Side by side, not one per line.
    expect(nut.top, vegan.top);
  });

  testWidgets('an RSVP in a titled section does not title itself again', (tester) async {
    await _pump(tester, [
      {
        'type': 'Section',
        'title': 'Are you coming?',
        'children': [
          {'type': 'Rsvp', 'title': 'Are you coming?'},
        ],
      },
    ], _rsvpState());
    expect(find.text('Are you coming?'), findsOneWidget);
  });

  testWidgets('an RSVP on its own keeps its title', (tester) async {
    await _pump(tester, [
      {'type': 'Rsvp', 'title': 'Are you coming?'},
    ], _rsvpState());
    expect(find.text('Are you coming?'), findsOneWidget);
  });

  testWidgets('a required field the page emptied does not say Required', (tester) async {
    final ephemeral = EphemeralStore();
    final field = {'type': 'TextInput', 'bind': r'$local.dish', 'required': true, 'placeholder': 'The dish'};

    await _pump(tester, [field], {r'$local': {'dish': ''}}, ephemeral: ephemeral);
    await tester.enterText(find.byType(TextField), 'Mac and cheese');
    await _pump(tester, [field], {r'$local': {'dish': 'Mac and cheese'}}, ephemeral: ephemeral);
    // The claim button's clear_bind empties it.
    await _pump(tester, [field], {r'$local': {'dish': ''}}, ephemeral: ephemeral);
    expect(find.text('Required'), findsNothing);
  });

  testWidgets('a required field the person emptied still says Required', (tester) async {
    final ephemeral = EphemeralStore();
    final field = {'type': 'TextInput', 'bind': r'$local.dish', 'required': true, 'placeholder': 'The dish'};

    await _pump(tester, [field], {r'$local': {'dish': ''}}, ephemeral: ephemeral);
    await tester.enterText(find.byType(TextField), 'Mac');
    await tester.enterText(find.byType(TextField), '');
    await _pump(tester, [field], {r'$local': {'dish': ''}}, ephemeral: ephemeral);
    expect(find.text('Required'), findsOneWidget);
  });
}
