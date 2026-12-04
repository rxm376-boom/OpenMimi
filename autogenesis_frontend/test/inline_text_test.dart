// Values set into a page's sentences (walk, Oct 1 2026): the potluck's menu
// read "Jordan Lee · serves  · [vegetarian]" – an empty value left its words
// and separator behind, and a list printed Dart's brackets.
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/state_resolver.dart';

void main() {
  final row = {
    r'$d': {'name': 'Jordan Lee', 'serves': null, 'dietary': ['vegetarian', 'vegan']},
  };

  test('a list in a sentence reads as its items', () {
    expect(StateResolver.resolveString(r'Suits $d.dietary', row), 'Suits vegetarian, vegan');
    expect(StateResolver.resolveString(r'$d.dietary', row), 'vegetarian, vegan');
  });

  test('a dotted line drops a piece whose values are empty, words and all', () {
    expect(
      StateResolver.resolveString(r'$d.name · serves $d.serves · $d.dietary', row),
      'Jordan Lee · vegetarian, vegan',
    );
  });

  test('a piece with no values, or a zero, stays', () {
    final r = {
      r'$d': {'name': 'Ana', 'serves': 0},
    };
    expect(StateResolver.resolveString(r'$d.name · serves $d.serves · Mains', r), 'Ana · serves 0 · Mains');
  });

  test('a line without separators is untouched', () {
    expect(StateResolver.resolveString(r'Serves $d.serves', row), 'Serves ');
  });
}
