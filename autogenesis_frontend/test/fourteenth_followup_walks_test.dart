// The fourteenth follow-up walks (Oct 21 2026, Journeys 68–69): the app's half.
//
// F91 – a role on a called-off Sunday still offered "Sign me up"; a claim
// list that says when its items happen (`at`) marks those rows `_off`.
// F60 – a volunteer club that ended lost its way to Past weeks: a series'
// Memories page always has the door.
// F93 – a section's chosen background was saved and never painted.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

final _kitchen = QuotaSpec.fromAst({
  'claims': {
    'source': 'shifts',
    'item': 'station',
    'needed': 'needed',
    'at': 'date',
    'via': {'source': 'signups', 'key': 'shift_id', 'who': 'name', 'who_key': 'user_id'},
  },
});

final _state = <String, dynamic>{
  'shifts': [
    {'id': 'oct25', 'station': 'Allergen lead', 'date': '2026-10-25', 'needed': 1},
    {'id': 'nov1', 'station': 'Allergen lead', 'date': '2026-11-01', 'needed': 1},
  ],
  'signups': [
    {'id': 's1', 'shift_id': 'oct25', 'name': 'Ellis Chen'},
  ],
};

void main() {
  group('F91 – a called-off day reads as off', () {
    test('the item, and anything pointing at it, through any list', () {
      final event = {'skipped_dates': ['2026-10-25'], 'cancelled': false};

      final shifts = withClaimFields(_state['shifts'] as List, 'shifts', _kitchen, _state, event: event);
      expect([for (final r in shifts) (r as Map)['_off'] == true], [true, false]);

      // A derived list of the same rows (the shift board's own) is marked too.
      final derived = withClaimFields(_state['shifts'] as List, 'shifts_mine', _kitchen, _state, event: event);
      expect((derived.first as Map)['_off'], isTrue);

      // Somebody's own sign-up for that Sunday.
      final mine = withClaimFields(_state['signups'] as List, 'my_signups', _kitchen, _state, event: event);
      expect((mine.single as Map)['_off'], isTrue);
    });

    test('a called-off event is off throughout; nothing off, nothing marked', () {
      final all = withClaimFields(_state['shifts'] as List, 'shifts', _kitchen, _state, event: {'cancelled': true});
      expect(all.every((r) => (r as Map)['_off'] == true), isTrue);

      final none = withClaimFields(_state['shifts'] as List, 'shifts', _kitchen, _state, event: {'skipped_dates': []});
      expect(none.any((r) => (r as Map).containsKey('_off')), isFalse);
    });

    test('a list that does not say when its items happen is never marked', () {
      final noAt = QuotaSpec.fromAst({
        'claims': {
          'source': 'shifts',
          'item': 'station',
          'via': {'source': 'signups', 'key': 'shift_id', 'who': 'name'},
        },
      });
      final rows = withClaimFields(_state['shifts'] as List, 'shifts', noAt, _state, event: {'skipped_dates': ['2026-10-25']});
      expect(rows.any((r) => (r as Map).containsKey('_off')), isFalse);
    });
  });

  group('F60 – a series\' Memories page keeps its way to past rounds', () {
    final page = {
      'type': 'Page',
      'children': [
        {'type': 'Text', 'content': 'Thanks for pitching in'},
      ],
    };
    Map<String, dynamic> st(bool past) => {
          r'$context': {
            'event': {'has_past_rounds': past, 'round_label': 'Week'},
          },
        };

    test('with a past, the door is at the foot', () {
      final out = withPastRoundsDoor(page, kMemoriesScreen, st(true));
      final door = (out['children'] as List).last as Map;
      expect(door['action_id'], '__epoch_history__');
      expect(door['label'], 'Past weeks');
    });

    test('not on Plans, not without a past, not while editing, never twice', () {
      expect(withPastRoundsDoor(page, 'home', st(true)), same(page));
      expect(withPastRoundsDoor(page, kMemoriesScreen, st(false)), same(page));
      expect(withPastRoundsDoor(page, kMemoriesScreen, st(true), editing: true), same(page));
      final own = {
        'type': 'Page',
        'children': [
          {
            'type': 'Flex',
            'children': [
              {'type': 'Button', 'label': 'Past weeks', 'action_id': '__epoch_history__'},
            ],
          },
        ],
      };
      expect(withPastRoundsDoor(own, kMemoriesScreen, st(true)), same(own));
    });
  });

  testWidgets('F93 – a section paints the background its style sheet chose', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(tester.view.reset);
    Future<void> pump(String? bg) => tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: AstRenderer(
              ast: {
                'initial_screen': 'home',
                'screens': {
                  'home': {
                    'type': 'Page',
                    'children': [
                      {
                        'type': 'Section',
                        'nid': 's1',
                        'title': 'Pack light',
                        if (bg != null) 'background': bg,
                        'children': [
                          {'type': 'Text', 'content': 'A sleeping bag and a mug.'},
                        ],
                      },
                    ],
                  },
                },
              },
              state: {
                r'$state': const <String, dynamic>{},
                r'$local': {'__screen__': 'home'},
                r'$context': const {'event': {'phase': 'before'}},
              },
              tokens: _tok,
              onAction: (_, __) {},
            ),
          ),
        ));

    bool painted(Color c) => tester
        .widgetList<Container>(find.ancestor(of: find.text('Pack light'), matching: find.byType(Container)))
        .any((w) => w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color == c);

    await pump('accent-soft');
    await tester.pump();
    expect(find.text('Pack light'), findsOneWidget, reason: 'reached the section');
    expect(painted(_tok.accentBand), isTrue, reason: 'Soft event colour paints');

    await pump('none');
    await tester.pump();
    expect(painted(_tok.accentBand), isFalse, reason: 'none paints nothing');
    expect(tester.takeException(), isNull);
  });
}
