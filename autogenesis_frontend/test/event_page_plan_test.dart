// EVENT-PAGE-PLAN (Sep 21 2026): the compact RSVP in the opening banner, the
// photo's colour, the loading screen's hand-over signal and the screens whose
// code arrives on first use.

import 'dart:async';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/cant_connect.dart';
import 'package:autogenesis_frontend/widgets/deferred_screen.dart';
import 'package:autogenesis_frontend/widgets/mimi_loading.dart';
import 'package:autogenesis_frontend/widgets/photo_colour.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _page(Map<String, dynamic> rsvpNode) => {
      'initial_screen': 'home',
      'state': <String, dynamic>{},
      'screens': {
        'home': {
          'type': 'Page',
          'children': [
            {
              'type': 'Band',
              'background': 'accent',
              'children': [rsvpNode],
            },
          ],
        },
      },
    };

const _rsvp = {
  'open': true,
  'counts': {'going': 2, 'headcount': 3, 'maybe': 1, 'no': 0, 'not_responded': 0},
  'going': [
    {'key': 'a', 'name': 'Ana', 'plus_ones': 1},
    {'key': 'b', 'name': 'Sam', 'plus_ones': 0},
  ],
  'maybe': [
    {'key': 'c', 'name': 'Jo', 'plus_ones': 0},
  ],
};

Future<void> _pump(WidgetTester tester, Map<String, dynamic> node, {bool host = false, Map rsvp = _rsvp}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 1400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: _page(node),
          state: {
            r'$state': <String, dynamic>{},
            r'$local': {'__screen__': 'home'},
            r'$context': {'caller_id': 'tester', 'is_owner': host, 'is_host': host},
            r'$rsvp': rsvp,
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          editing: false,
          onAction: (_, __) {},
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  group('the compact Rsvp', () {
    testWidgets('a guest gets the buttons and one line – the list is a tap away', (tester) async {
      await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'layout': 'compact'});

      expect(find.text('Going'), findsOneWidget);
      // The banner is the title; the card does not repeat one to a guest.
      expect(find.text('Can you make it?'), findsNothing);
      expect(find.text('3 going · 1 maybe'), findsOneWidget);
      expect(find.text("See who's coming"), findsOneWidget);
      // The names are NOT on the page itself…
      expect(find.textContaining('Ana'), findsNothing);

      await tester.tap(find.text("See who's coming"));
      await tester.pumpAndSettle();
      // …they are in the sheet.
      expect(find.textContaining('Ana'), findsOneWidget);
      expect(find.textContaining('Jo'), findsOneWidget);
    });

    // Mirrored: the same node without the layout is the full card.
    testWidgets('the full card is untouched', (tester) async {
      await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?'});
      expect(find.text('Can you make it?'), findsOneWidget);
      expect(find.text("See who's coming"), findsNothing);
      expect(find.textContaining('Ana'), findsOneWidget);
    });

    testWidgets('a host keeps the title with Close RSVPs, and opens the answers', (tester) async {
      await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?', 'layout': 'compact'}, host: true);
      expect(find.text('Can you make it?'), findsOneWidget);
      expect(find.text('Close RSVPs'), findsOneWidget);
      expect(find.text('See answers'), findsOneWidget);
    });

    // WALK-LOG journey 6: the day after, the host's card still offered
    // "Reopen" (which could not reopen anything), the answer buttons and,
    // above them, a "you said yes to … that day" note.
    for (final reason in ['over', 'ended', 'cancelled']) {
      testWidgets('a host on an event that is $reason gets the done line, not answers', (tester) async {
        await _pump(
          tester,
          {'type': 'Rsvp', 'title': 'Can you make it?'},
          host: true,
          rsvp: {..._rsvp, 'open': false, 'closed_reason': reason},
        );
        expect(find.text('Reopen'), findsNothing);
        expect(find.text('Going'), findsNothing);
        // Nobody is asked whether they can make it any more.
        expect(find.text('Can you make it?'), findsNothing);
        expect(find.text('Who came'), reason == 'cancelled' ? findsNothing : findsOneWidget);
        expect(find.textContaining(const {'over': 'done', 'ended': 'last one', 'cancelled': 'called off'}[reason]!), findsOneWidget);
      });
    }

    // WALK-LOG journey 6: "6 going · 1 maybe" under "here's who came", beside
    // a memory that said 9. After the event the line is who came.
    testWidgets('after the event the card counts who came, as the memory does', (tester) async {
      await _pump(
        tester,
        {'type': 'Rsvp', 'title': 'Can you make it?'},
        host: true,
        rsvp: {
          ..._rsvp,
          'open': false,
          'closed_reason': 'over',
          'counts': {'going': 2, 'headcount': 3, 'maybe': 1, 'no': 0, 'not_responded': 0, 'came_total': 9},
        },
      );
      expect(find.text('9 came'), findsOneWidget);
      expect(find.textContaining('going'), findsNothing);
    });

    // The same for a guest, the day after.
    testWidgets('a guest on a finished event is not asked either', (tester) async {
      await _pump(tester, {'type': 'Rsvp', 'title': 'Can you make it?'}, rsvp: {..._rsvp, 'open': false, 'closed_reason': 'over'});
      expect(find.text('Can you make it?'), findsNothing);
      expect(find.text('Who came'), findsOneWidget);
    });

    // Mirrored: a host who closed answers by hand can still reopen them.
    testWidgets('a host who closed answers keeps Reopen and the answer row', (tester) async {
      await _pump(
        tester,
        {'type': 'Rsvp', 'title': 'Can you make it?'},
        host: true,
        rsvp: {..._rsvp, 'open': false, 'closed_reason': 'host'},
      );
      expect(find.text('Reopen'), findsOneWidget);
      expect(find.text('Going'), findsOneWidget);
    });

    testWidgets("before anyone answers it says the page's own empty line", (tester) async {
      await _pump(
        tester,
        {'type': 'Rsvp', 'layout': 'compact', 'empty': 'Be the first to say yes.'},
        rsvp: const {'open': true, 'counts': {'going': 0, 'maybe': 0}},
      );
      expect(find.text('Be the first to say yes.'), findsOneWidget);
      expect(find.text("See who's coming"), findsNothing);
    });

    // Walk, Sep 22: with "After they RSVP" a new guest's "See who's coming"
    // opened a panel the height of the screen holding one lock line.
    testWidgets('a locked list is said on the card, not opened into a sheet', (tester) async {
      await _pump(
        tester,
        {'type': 'Rsvp', 'layout': 'compact'},
        rsvp: const {
          'open': true,
          'lists_locked': true,
          'counts': {'going': 1, 'headcount': 1, 'maybe': 0, 'no': 0, 'not_responded': 0},
        },
      );
      expect(find.text('1 going'), findsOneWidget);
      expect(find.text("Who's going shows once you RSVP."), findsOneWidget);
      expect(find.text("See who's coming"), findsNothing);
    });

    // THE GUEST LIST'S OWN REVEAL (owner, Sep 27 2026): the server reads the
    // level as `hosts` until it passes, and the card says WHEN – "only the
    // hosts" would read as for ever.
    testWidgets('a list held back until a moment says when the names show', (tester) async {
      final at = DateTime.now().add(const Duration(days: 2)).toUtc().toIso8601String();
      await _pump(
        tester,
        {'type': 'Rsvp', 'layout': 'compact'},
        rsvp: {
          'open': true,
          'lists_locked': true,
          'list_level': 'hosts',
          'list_reveal_at': at,
          'counts': const {'going': 3, 'headcount': 3, 'maybe': 0, 'no': 0, 'not_responded': 0},
        },
      );
      expect(find.textContaining("Who's coming shows "), findsOneWidget);
      expect(find.text("Only the hosts see who's coming."), findsNothing);

      // The pair: a reveal that has passed (the server clears it) is the
      // host's own rung again.
      await _pump(
        tester,
        {'type': 'Rsvp', 'layout': 'compact'},
        rsvp: const {
          'open': true,
          'lists_locked': true,
          'list_level': 'hosts',
          'counts': {'going': 3, 'headcount': 3, 'maybe': 0, 'no': 0, 'not_responded': 0},
        },
      );
      expect(find.text("Only the hosts see who's coming."), findsOneWidget);
    });
  });

  // (The opening banner's own group went with the platform's phase sort it
  // guarded against – COMPONENT-CONTRACT-PLAN §2: the tree's order stands.)

  group("the picture's colour", () {
    List<int> image(int r, int g, int b, {int n = 400}) => [for (var i = 0; i < n; i++) ...[r, g, b, 255]];

    test('a colourful picture offers its colour', () {
      final c = accentFromPixels(image(220, 40, 40))!;
      final hsl = HSLColor.fromColor(c);
      expect(hsl.hue < 15 || hsl.hue > 345, isTrue, reason: 'red stays red');
      // Always a colour that can carry a button: never near-white or near-black.
      expect(hsl.lightness, inInclusiveRange(0.32, 0.62));
    });

    test('a grey picture has no colour to offer', () {
      expect(accentFromPixels(image(128, 128, 128)), isNull);
      expect(accentFromPixels(image(250, 250, 250)), isNull);
    });

    test('the biggest vivid area wins, not a few bright pixels', () {
      final mostlyBlue = [...image(30, 80, 200, n: 300), ...image(230, 30, 30, n: 40)];
      final hue = HSLColor.fromColor(accentFromPixels(mostlyBlue)!).hue;
      expect(hue, inInclusiveRange(200, 240));
    });

    test('hex is what the theme path takes', () {
      expect(hexOf(const Color(0xFF1A2B3C)), '#1A2B3C');
    });
  });

  group('the loading screen count', () {
    testWidgets('counts every MimiLoading on screen, and forgets it when it goes', (tester) async {
      final before = MimiLoading.showing.value;
      await tester.pumpWidget(const MaterialApp(home: MimiLoading()));
      expect(MimiLoading.showing.value, before + 1);
      await tester.pumpWidget(const MaterialApp(home: Text('the event')));
      expect(MimiLoading.showing.value, before);
    });
  });

  group('a screen whose code arrives on first use', () {
    testWidgets('waits on the loading screen, then shows the screen', (tester) async {
      final gate = Completer<void>();
      await tester.pumpWidget(MaterialApp(
        home: DeferredScreen(name: 'test-${DateTime.now().microsecondsSinceEpoch}', load: () => gate.future, builder: (_) => const Text('loaded')),
      ));
      expect(find.byType(MimiLoading), findsOneWidget);
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('loaded'), findsOneWidget);
    });

    testWidgets("a fetch that fails is \"can't connect\", with a way to try again", (tester) async {
      var calls = 0;
      await tester.pumpWidget(MaterialApp(
        home: DeferredScreen(
          name: 'fail-${DateTime.now().microsecondsSinceEpoch}',
          load: () async {
            calls++;
            if (calls == 1) throw Exception('offline');
          },
          builder: (_) => const Text('loaded'),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.byType(CantConnectScreen), findsOneWidget);
    });
  });
}
