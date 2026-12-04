// WALK-LOG journey 7: the Afterwards (now Memories) tab opened on "30 days
// until we start" and the RSVP buttons – a tab is now drawn at its page's
// moment. Where an add from a tab lands is phase_tabs_test.dart's: each page
// is its own screen (COMPONENT-CONTRACT-PLAN §1).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/renderer_clock.dart';

void main() {
  group('a tab is drawn at its phase\'s moment', () {
    final now = DateTime(2026, 9, 24, 10);
    final event = {'phase': 'before', 'date': '2026-10-24', 'start_time': '18:00'};

    test('Memories is the day after; the day itself is half an hour in', () {
      expect(phaseTabMoment(event, 'after', now), DateTime(2026, 10, 25, 12));
      expect(phaseTabMoment(event, 'during', now), DateTime(2026, 10, 24, 18, 30));
    });

    test('the phase the event is in, and an undecided day, keep the real clock', () {
      expect(phaseTabMoment(event, 'before', now), isNull);
      expect(phaseTabMoment({'phase': 'before', 'date': ''}, 'after', now), isNull);
    });

    // WALK-LOG journey 15: on the day, the editor's Plans page said "1 day
    // until doors" 25 minutes before doors. The day is Plans' own.
    test('on the day Plans keeps the real clock; once it is over, the day before', () {
      final onTheDay = {'phase': 'during', 'date': '2026-10-24', 'start_time': '18:00'};
      expect(phaseTabMoment(onTheDay, 'before', DateTime(2026, 10, 24, 17, 35)), isNull);
      final over = {'phase': 'after', 'date': '2026-10-24'};
      expect(phaseTabMoment(over, 'before', DateTime(2026, 10, 26, 9)), DateTime(2026, 10, 23, 12));
    });

    testWidgets('the Memories tab has no countdown', (tester) async {
      final at = phaseTabMoment(event, 'after', now)!;
      final state = stateAtPhaseMoment({
        r'$state': <String, dynamic>{},
        r'$local': {'__screen__': 'home'},
        r'$context': {'event': event},
      }, 'after', at);
      Widget page(Map<String, dynamic> s) => MaterialApp(
            home: Scaffold(
              body: AstRenderer(
                ast: const {
                  'initial_screen': 'home',
                  'screens': {
                    'home': {
                      'type': 'Page',
                      'children': [
                        {'type': 'Countdown', 'to': '2026-10-24', 'label': 'until we start'},
                      ],
                    },
                  },
                },
                state: s,
                tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
                onAction: (_, _) {},
              ),
            ),
          );

      await tester.pumpWidget(RendererClock(at: at, child: page(state)));
      expect(find.textContaining('until we start'), findsNothing);
      expect(state[r'$context']['event']['phase'], 'after');
    });
  });
}
