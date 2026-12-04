// The manual-lifecycle walk (Oct 9 2026, MANUAL-LIFECYCLE-AUDIT-2026-10-09):
// the app's half of what it found.
//
//   F02 – "Starts 12 AM" beside a 4 PM workshop: a date formatted as a time.
//   F01 – guestbook words written before signing in were gone after it.
//   F13 – an online class had no clock: the browser's zone was dropped and
//         nothing let the host pick one.
//   F14 – an RSVP note sent with no connection closed the step and was lost.
//   F06 – a called-off event still counted down to its doors.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/state_resolver.dart';
import 'package:autogenesis_frontend/services/return_to.dart';
import 'package:autogenesis_frontend/services/time_zones.dart';

typedef _Sent = List<(String, Map<String, dynamic>)>;

Widget _page(List<Map<String, dynamic>> children, Map<String, dynamic> state, _Sent sent) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {'type': 'Page', 'children': children},
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (id, payload) =>
                sent.add((id, payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{})),
          ),
        ),
      ),
    );

Map<String, dynamic> _rsvp(Map<String, dynamic>? mine) => {
      r'$rsvp': {
        'open': true,
        'counts': {'going': 1, 'maybe': 0, 'no': 0, 'headcount': 1},
        'going': const [],
        'maybe': const [],
        'no': const [],
        'mine': mine,
      },
      r'$context': {'owner_name': 'Elena'},
    };

void main() {
  group('F02 – date:time reads a clock or nothing', () {
    test('a bare date has no time, so it draws nothing', () {
      expect(Formatters.apply('2026-10-24', 'date:time'), '');
    });

    test("the event's own start, 16:00, reads as a time", () {
      final out = Formatters.apply('16:00', 'date:time');
      expect(out, contains('4'));
      expect(out, isNot('16:00'));
    });

    test('an instant still formats as before', () {
      expect(Formatters.apply('2026-10-24T16:30:00', 'date:time'), contains('30'));
    });
  });

  group('F01 – the guestbook words carried through a sign-in', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('kept for their event, taken once', () async {
      await GuestbookDraft.save(buildId: 7, collection: 'thanks', text: '  Lovely class!  ');
      expect(await GuestbookDraft.take(8), isNull, reason: 'another event leaves it where it is');
      final d = await GuestbookDraft.take(7);
      expect(d?.text, 'Lovely class!');
      expect(d?.collection, 'thanks');
      expect(await GuestbookDraft.take(7), isNull);
    });

    test('backing out of the sign-in forgets them, and old words are not signed', () async {
      await GuestbookDraft.save(buildId: 7, collection: 'thanks', text: 'Hi');
      await GuestbookDraft.clear();
      expect(await GuestbookDraft.take(7), isNull);

      await GuestbookDraft.save(buildId: 7, collection: 'thanks', text: 'Hi');
      expect(await GuestbookDraft.take(7, now: DateTime.now().add(const Duration(hours: 2))), isNull);
    });
  });

  group('F13 – the zones a host can pick', () {
    test('a city reads as a city', () {
      expect(zoneCity('America/Los_Angeles'), 'Los Angeles');
      expect(zoneCity('America/Argentina/Buenos_Aires'), 'Buenos Aires');
      expect(zoneRegion('Europe/London'), 'Europe');
      expect(zoneRegion('UTC'), '');
    });

    test('the list holds the walk\'s three cities and takes a whole name typed', () {
      for (final z in ['America/Chicago', 'Europe/London', 'America/Los_Angeles', 'America/New_York']) {
        expect(kCommonTimeZones, contains(z));
      }
      expect(looksLikeZone('Pacific/Fiji'), isTrue);
      expect(looksLikeZone('America/Argentina/Buenos_Aires'), isTrue);
      expect(looksLikeZone('Chicago'), isFalse);
      expect(looksLikeZone('Central Daylight Time'), isFalse);
    });
  });

  group('F14 – a note stays until it has landed', () {
    Future<_Sent> openStep(WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 1600);
      addTearDown(tester.view.reset);
      final sent = <(String, Map<String, dynamic>)>[];
      await tester.pumpWidget(_page([{'type': 'Rsvp', 'title': 'Coming?'}], _rsvp(null), sent));
      await tester.tap(find.text('Going'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Anything else the host should know? (optional)'), "I'm new to flowers");
      await tester.tap(find.text("I'm in"));
      await tester.pump();
      return sent;
    }

    testWidgets('an answer that never comes back keeps the step and its words', (tester) async {
      final sent = await openStep(tester);
      expect(sent.where((s) => s.$1 == '__rsvp_set__'), hasLength(1));
      expect(find.text('Sending…'), findsOneWidget);

      await tester.pump(const Duration(seconds: 13));
      expect(find.byKey(const ValueKey('rsvp-unsent')), findsOneWidget);
      expect(find.text("I'm new to flowers"), findsOneWidget);
      expect(find.text("I'm in"), findsOneWidget, reason: 'ready to send again');
    });

    testWidgets('the answer landing with the note closes it', (tester) async {
      final sent = await openStep(tester);
      await tester.pumpWidget(_page(
        [{'type': 'Rsvp', 'title': 'Coming?'}],
        _rsvp({'status': 'going', 'plus_ones': 0, 'note': "I'm new to flowers", 'approval': 'approved'}),
        sent,
      ));
      await tester.pumpAndSettle();
      expect(find.text('Sending…'), findsNothing);
      expect(find.byKey(const ValueKey('rsvp-unsent')), findsNothing);
      await tester.pump(const Duration(seconds: 13));
      expect(find.byKey(const ValueKey('rsvp-unsent')), findsNothing);
    });
  });

  group('F06 – a called-off event counts down to nothing', () {
    final soon = DateTime.now().add(const Duration(days: 15)).toIso8601String().substring(0, 10);
    Map<String, dynamic> state({required bool off}) => {
          r'$state': {'day': soon},
          r'$context': {'called_off': off},
        };
    final countdown = {'type': 'Countdown', 'to': r'$state.day', 'label': 'until doors open'};

    testWidgets('on', (tester) async {
      await tester.pumpWidget(_page([countdown], state(off: false), []));
      expect(find.textContaining('until doors open'), findsOneWidget);
    });

    testWidgets('off', (tester) async {
      await tester.pumpWidget(_page([countdown], state(off: true), []));
      expect(find.textContaining('until doors open'), findsNothing);
    });
  });
}
