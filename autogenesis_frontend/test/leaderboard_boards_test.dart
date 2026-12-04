// THE BOARDS ON A MEMORIES PAGE (walk, Journey 35). The trail race's finish
// board showed each runner's name and no time, and would have ranked the
// slowest first: it reads `time` ("58:41") and declares `sort: "asc"`. The
// Meal Train's "Who cooked" grouped its meals by cook – through `source`,
// which is the only spelling that groups.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

Future<void> _board(WidgetTester tester, Map<String, dynamic> node, Map<String, dynamic> state) async {
  final ast = {
    'initial_screen': 'home',
    'state': state,
    'screens': {
      'home': {
        'type': 'Page',
        'children': [node],
      },
    },
  };
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: ast,
          state: {...state, r'$state': {...state}, r'$local': <String, dynamic>{}, r'$context': <String, dynamic>{}},
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          onAction: (_, __) {},
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

double _top(WidgetTester tester, String text) => tester.getTopLeft(find.text(text)).dy;

void main() {
  testWidgets('a finish board shows each time and puts the fastest first', (tester) async {
    await _board(tester, {
      'type': 'Leaderboard',
      'data_source': r'$state.finishes',
      'sort': 'asc',
    }, {
      'finishes': [
        {'name': 'Theo', 'time': '58:41'},
        {'name': 'Sofia', 'time': '1:02:10'},
        {'name': 'Riley', 'time': '47:05'},
      ],
    });

    expect(find.text('58:41'), findsOneWidget, reason: 'the time is the board');
    expect(_top(tester, 'Riley'), lessThan(_top(tester, 'Theo')));
    expect(_top(tester, 'Theo'), lessThan(_top(tester, 'Sofia')));
  });

  // The review: the doctrine's label sorts were undone by the score sort.
  testWidgets('label_asc is a roll call by name, whatever the scores', (tester) async {
    await _board(tester, {
      'type': 'Leaderboard',
      'data_source': r'$state.crew',
      'sort': 'label_asc',
    }, {
      'crew': [
        {'name': 'Theo', 'score': 9},
        {'name': 'Ana', 'score': 1},
        {'name': 'Mia', 'score': 5},
      ],
    });

    expect(_top(tester, 'Ana'), lessThan(_top(tester, 'Mia')));
    expect(_top(tester, 'Mia'), lessThan(_top(tester, 'Theo')));
  });

  testWidgets('a board without a sort still ranks the highest first', (tester) async {
    await _board(tester, {
      'type': 'Leaderboard',
      'source': r'$state.meals',
      'group_by': 'cook_name',
    }, {
      'meals': [
        {'cook_name': 'Rosa', 'dish': 'Curry'},
        {'cook_name': 'Ben', 'dish': 'Lasagne'},
        {'cook_name': 'Ben', 'dish': 'Soup'},
      ],
    });

    expect(find.text('Ben'), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    expect(_top(tester, 'Ben'), lessThan(_top(tester, 'Rosa')));
  });
}
