// WALK-LOG Journeys 29–32 (Oct 2 2026), on the renderer. Each test holds one
// input still and flips another, so a fix that simply drew something always
// (or never) fails.
//
//   * 31 – the cabin's kitty: whoever paid is in the split, and "All settled
//     up" only when every balance is zero.
//   * 30 – a date poll on an event that has its day shows the day that won,
//     and nothing to tap.
//   * 29 – the event's name (an EditInline) and a section's title take the
//     style sheet's colour.
//
// Run: `flutter test test/walk_29_32_test.dart`
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<void> _pump(WidgetTester tester, List<Map<String, dynamic>> children, Map<String, dynamic> state) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 2000);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'ui': {'type': 'Page', 'children': children},
          },
          state: state,
          tokens: _tok,
          onAction: (_, __) {},
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump();
}

Color? _colorOf(WidgetTester tester, String text) {
  final rich = tester.widgetList<RichText>(find.byType(RichText)).firstWhere((r) => r.text.toPlainText() == text);
  return rich.text.style?.color;
}

void main() {
  group('Journey 31 – the kitty', () {
    const split = {
      'type': 'Settlement',
      'expenses_source': r'$state.costs',
      'members_source': r'$rsvp.going',
      'amount_field': 'amount',
      'payer_field': 'paid_by',
      'member_name_field': 'name',
      'member_id_field': 'key',
    };

    Map<String, dynamic> state(List<Map<String, dynamic>> costs) => {
          r'$state': {'costs': costs},
          r'$rsvp': {
            'going': [
              {'key': '21', 'name': 'Omar'},
              {'key': '22', 'name': 'Bea'},
            ],
          },
          r'$context': {'caller_id': '21'},
        };

    testWidgets('the host who paid is in the split, and two debts are never "settled"', (tester) async {
      // Nia (10) hosts and never said Going; she paid the cabin.
      await _pump(tester, [split], state([
        {'amount': 840, 'paid_by': '10', 'paid_by_name': 'Nia'},
        {'amount': 60, 'paid_by': '21', 'paid_by_name': 'Omar'},
      ]));
      expect(tester.takeException(), isNull);

      expect(find.text('Nia'), findsOneWidget);
      expect(find.text('Settle up'), findsOneWidget);
      expect(find.textContaining('Nia'), findsWidgets);
      expect(find.text('All settled up 🎉'), findsNothing);
    });

    testWidgets('settled when every balance is zero', (tester) async {
      await _pump(tester, [split], state([
        {'amount': 50, 'paid_by': '21', 'paid_by_name': 'Omar'},
        {'amount': 50, 'paid_by': '22', 'paid_by_name': 'Bea'},
      ]));
      expect(find.text('All settled up 🎉'), findsOneWidget);
    });
  });

  group('Journey 30 – the date poll after lock-in', () {
    const poll = {
      'type': 'DatePoll',
      'collection': 'date_votes',
      'title': 'Which weekend works?',
      'options': ['2031-11-13/2031-11-15', '2031-11-20/2031-11-22'],
    };
    final votes = [
      {'date': '2031-11-20/2031-11-22', 'name': 'Kofi'},
      {'date': '2031-11-20/2031-11-22', 'name': 'Lena'},
      {'date': '2031-11-13/2031-11-15', 'name': 'Kofi'},
    ];

    testWidgets('a dated event shows the day that won and nothing to vote on', (tester) async {
      await _pump(tester, [poll], {
        r'$state': {'date_votes': votes},
        r'$context': {
          'is_host': true,
          'event': {'lifecycle': 'dated', 'date': '2031-11-20'},
        },
      });
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('date-poll-settled')), findsOneWidget);
      expect(find.text('Settled – 2 votes'), findsOneWidget);
      expect(find.text('Lock in'), findsNothing);
    });

    testWidgets('while the date is open it is still a vote', (tester) async {
      await _pump(tester, [poll], {
        r'$state': {'date_votes': votes},
        r'$context': {
          'is_host': true,
          'event': {'lifecycle': 'tbd', 'date': ''},
        },
      });
      expect(find.byKey(const ValueKey('date-poll-settled')), findsNothing);
    });
  });

  group("Journey 29 – the style sheet's colour", () {
    testWidgets("the event's name takes its tone", (tester) async {
      await _pump(tester, [
        {'type': 'EditInline', 'variant': 'display', 'value': r'$state.event_name', 'tone': 'danger'},
      ], {r'$state': {'event_name': 'Brasa'}});
      final toned = _colorOf(tester, 'Brasa');

      await _pump(tester, [
        {'type': 'EditInline', 'variant': 'display', 'value': r'$state.event_name'},
      ], {r'$state': {'event_name': 'Brasa'}});
      final plain = _colorOf(tester, 'Brasa');

      expect(toned, _tok.toneText('danger'));
      expect(plain, isNot(toned));
    });

    testWidgets("a section's tone colours its title", (tester) async {
      await _pump(tester, [
        {'type': 'Section', 'title': 'Where it is', 'tone': 'danger', 'children': const []},
      ], const {});
      final toned = _colorOf(tester, 'Where it is');

      await _pump(tester, [
        {'type': 'Section', 'title': 'Where it is', 'children': const []},
      ], const {});
      final plain = _colorOf(tester, 'Where it is');

      expect(toned, _tok.toneText('danger'));
      expect(plain, isNot(toned));
    });
  });
}
