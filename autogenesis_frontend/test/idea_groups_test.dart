// Owner, Sep 25 2026: ideas come in TWO groups, named for the event's two
// pages – "Add to Plans" and "Add to Memories" – not four named for the old
// phases. The theme's own ideas (the walk, Sep 23 2026) still lead Plans.

import 'package:autogenesis_frontend/widgets/idea_groups.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final ideas = <Map<String, dynamic>>[
    {'card': 'photo_wall', 'phase': 'after'},
    {'card': 'must_watch', 'phase': 'theme', 'theme': 'Harry Potter'},
    {'card': 'day_of', 'phase': 'during'},
    {'card': 'song_of_the_moment', 'phase': 'theme', 'theme': 'Harry Potter'},
    {'card': 'reactions', 'phase': null},
    {'card': 'bring_list', 'phase': 'before'},
  ];

  test('two groups: Plans first, then Memories', () {
    final groups = groupIdeas(ideas);
    expect(groups.map((g) => g.key).toList(), ['plans', 'memories']);
    expect(groups.map((g) => ideaGroupTitle(g.key)).toList(), ['Add to Plans', 'Add to Memories']);
  });

  test('afterwards is Memories; beforehand, the day, the theme and any time are Plans', () {
    final groups = Map.fromEntries(groupIdeas(ideas));
    expect(groups['memories']!.map((i) => i['card']).toList(), ['photo_wall']);
    expect(groups['plans']!.map((i) => i['card']).toSet(), {'must_watch', 'day_of', 'song_of_the_moment', 'reactions', 'bring_list'});
  });

  test("the theme's ideas lead Plans; the rest keep the server's order", () {
    final plans = groupIdeas(ideas).first.value.map((i) => i['card']).toList();
    expect(plans, ['must_watch', 'song_of_the_moment', 'day_of', 'reactions', 'bring_list']);
  });

  test('a group with nothing in it is left out', () {
    expect(groupIdeas([ideas[2]]).map((g) => g.key).toList(), ['plans']);
    expect(groupIdeas([ideas[0]]).map((g) => g.key).toList(), ['memories']);
    expect(groupIdeas(const []), isEmpty);
  });
}
