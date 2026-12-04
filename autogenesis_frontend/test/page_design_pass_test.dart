// JOURNEYS 17–22 – THE MOST BEAUTIFUL PAGE, BY HAND (Oct 2 2026): the app's
// half of the pass that is not the editor panel (make_it_yours_test.dart) or
// the cover (cover_layout_test.dart).
//
//   * "From your photo": the cover's two colours, read off its pixels.
//   * Who has taken what: a claim list's rows know their sign-ups, and a
//     sign-up knows its job.
//   * A list grouped under headings (a menu's courses).
//   * One centred column for an event on a wide window.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/picture_tone.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Color _hex(String h) => Color(int.parse('FF${h.substring(1)}', radix: 16));

Future<void> _page(WidgetTester tester, Size size, List<Map<String, dynamic>> children, Map<String, dynamic> state,
    {Map<String, dynamic>? claims}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'claims': ?claims,
            'screens': {
              'home': {'type': 'Page', 'children': children},
            },
            'state': state,
          },
          state: {r'$state': state},
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
        ),
      ),
    ),
  ));
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  group('From your photo', () {
    test('the strongest colour leads, a colour of another hue follows, both wearable', () {
      final pixels = [
        for (var i = 0; i < 90; i++) const Color(0xFFE8590C), // embers
        for (var i = 0; i < 30; i++) const Color(0xFF1C7ED6), // a blue sky
        for (var i = 0; i < 24; i++) const Color(0xFF222222), // the grill
      ];
      final a = accentsOf(pixels)!;
      final lead = HSVColor.fromColor(_hex(a.accent));
      final second = HSVColor.fromColor(_hex(a.accent2));
      expect(lead.hue, inInclusiveRange(15, 35), reason: 'orange leads');
      expect(second.hue, inInclusiveRange(195, 225), reason: 'the sky follows');
      for (final c in [lead, second]) {
        // (one step of rounding to a hex either side)
        expect(c.saturation, inInclusiveRange(0.54, 0.91));
        expect(c.value, inInclusiveRange(0.54, 0.86));
      }
    });

    test('a picture with no colour to speak of gives none', () {
      expect(accentsOf([for (var i = 0; i < 144; i++) const Color(0xFF777777)]), isNull);
    });

    test('reds either side of the wheel stay red', () {
      final a = accentsOf([
        for (var i = 0; i < 50; i++) HSVColor.fromAHSV(1, 357, 0.8, 0.8).toColor(),
        for (var i = 0; i < 50; i++) HSVColor.fromAHSV(1, 3, 0.8, 0.8).toColor(),
      ])!;
      final h = HSVColor.fromColor(_hex(a.accent)).hue;
      expect(h < 15 || h > 345, isTrue, reason: 'not cyan: $h');
    });
  });

  group('who has taken what', () {
    final specs = QuotaSpec.fromAst({
      'claims': {
        'source': 'shifts',
        'item': 'title',
        'needed': 'needed',
        'via': {'source': 'signed_up', 'key': 'shift_id', 'who': 'name', 'who_key': 'user_id'},
      },
    });
    final state = <String, dynamic>{
      'shifts': [
        {'id': 's1', 'title': 'Set up the station', 'needed': 2},
        {'id': 's2', 'title': 'Tideline sweep', 'needed': 10},
      ],
      'signed_up': [
        {'id': 'a', 'shift_id': 's1', 'name': 'Kwame'},
        {'id': 'b', 'shift_id': 's1', 'name': 'Priya'},
        {'id': 'c', 'shift_id': 's2', 'name': 'Sam'},
      ],
    };

    test('a job knows who is on it and how many more it needs', () {
      final rows = withClaimFields(state['shifts'] as List, 'shifts', specs, state);
      expect(rows[0], containsPair('_names', 'Kwame, Priya'));
      expect(rows[0], containsPair('_full', true));
      expect(rows[0], containsPair('_left', 0));
      expect(rows[1], containsPair('_have', 1));
      expect(rows[1], containsPair('_left', 9));
      expect(rows[1]['_fill'], closeTo(0.1, 0.001));
      expect((state['shifts'] as List)[0].containsKey('_have'), isFalse, reason: 'the stored row is never touched');
    });

    test('a sign-up knows its job', () {
      final rows = withClaimFields(state['signed_up'] as List, 'signed_up', specs, state);
      expect([for (final r in rows) r['_item']], ['Set up the station', 'Set up the station', 'Tideline sweep']);
    });

    test('any other list is drawn as it is', () {
      expect(withClaimFields(const ['a'], 'menu', specs, state), ['a']);
    });

    testWidgets('on the page: "Kwame Mensah · Tideline sweep", and the job counts its people', (tester) async {
      await _page(
        tester,
        const Size(400, 1600),
        [
          {
            'type': 'List',
            'data_source': r'$state.shifts',
            'iterator': 'i',
            'template': {'type': 'ListRow', 'title': r'$i.title', 'trailing': r'$i._have of $i.needed'},
          },
          {
            'type': 'List',
            'data_source': r'$state.signed_up',
            'iterator': 'b',
            'template': {'type': 'ListRow', 'title': r'$b.name', 'subtitle': r'$b._item'},
          },
        ],
        state,
        claims: {
          'source': 'shifts',
          'item': 'title',
          'needed': 'needed',
          'via': {'source': 'signed_up', 'key': 'shift_id', 'who': 'name'},
        },
      );
      expect(find.text('2 of 2'), findsOneWidget);
      expect(find.text('1 of 10'), findsOneWidget);
      expect(find.text('Tideline sweep'), findsNWidgets(2), reason: 'the job, and Sam\'s line under his name');
    });
  });

  group('grouped rows', () {
    testWidgets('each course under its heading, a dish added last still under its own', (tester) async {
      await _page(tester, const Size(400, 1600), [
        {
          'type': 'List',
          'data_source': r'$state.menu',
          'iterator': 'dish',
          'group_by': 'course',
          'template': {'type': 'Text', 'content': r'$dish.name'},
        },
      ], {
        'menu': [
          {'id': 'd1', 'course': 'To start', 'name': 'Oysters'},
          {'id': 'd2', 'course': 'Mains', 'name': 'Ribeye'},
          {'id': 'd3', 'course': 'To finish', 'name': 'Flan'},
          {'id': 'd4', 'course': 'To start', 'name': 'Flatbread'},
        ],
      });
      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      final order = ['TO START', 'Oysters', 'Flatbread', 'MAINS', 'Ribeye', 'TO FINISH', 'Flan'];
      for (var i = 1; i < order.length; i++) {
        expect(y(order[i - 1]) < y(order[i]), isTrue, reason: '${order[i - 1]} above ${order[i]}');
      }
    });
  });

  group('one column for an event', () {
    testWidgets('on a laptop a section keeps to the centred column, never the 1,202 platform width', (tester) async {
      await _page(tester, const Size(1280, 900), [
        {'type': 'Text', 'content': 'Where it is'},
        {'type': 'Rsvp', 'title': 'Coming?'},
      ], {});
      final words = tester.getRect(find.text('Where it is'));
      expect(words.left, greaterThan((1280 - kEventColumnWidth) / 2 - 1), reason: 'not at the window edge');
      expect(kEventColumnWidth, lessThan(kChromeInnerWidthForTest));
    });
  });
}

// The platform's own column, for the comparison above.
const double kChromeInnerWidthForTest = 1202;
