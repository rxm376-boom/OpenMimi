// The second follow-up walks (Oct 10 2026, Journeys 44–45 – Honey & Hearth
// and Wild Fern; MANUAL-LIFECYCLE-AUDIT-2026-10-09's second updated-code
// section): the app's half of what they found.
//
//   F30 – a booked slot vanished from the booker's own board ("No open times
//         right now"), with no way to give back that one slot.
//   F28 – a buyer whose paid order was cancelled read "All squared up".
//   F31 – the host's per-person slot limit: at it, Book goes and the board
//         says why.
// The third follow-up walks (Journeys 46–47):
//   F32 – See orders opened Manage on Listings, the ledger behind a tab.
//   F33 – rows added in Make it yours on a clean page left Save grey.
//   F34 – Cancel booking broke as "Cancel / bookin / g" on a device.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';

import 'support/real_fonts.dart';

Widget _page(List<Map<String, dynamic>> children, Map<String, dynamic> state,
        {void Function(String, dynamic)? onAction, AnchorRegistry? anchors}) =>
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {'type': 'Page', 'children': children},
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: onAction ?? (_, _) {},
            anchors: anchors,
          ),
        ),
      ),
    );

void main() {
  group('F30 – a booker keeps their own slot', () {
    final board = {
      'type': 'SlotBoard',
      'data_source': r'$state.slots',
      'book_action': 'take_slots',
      'free_action': 'free_slots',
      'release_action': 'release_slots',
      'booked_fields': ['name'],
      'who_key': 'who',
      'at_key': 'at',
    };
    final slots = [
      {'id': 's1', 'label': '6:00 PM · Bouquet consultation', 'available': false, 'name': 'Leah', 'who': 'guest:leah'},
      {'id': 's2', 'label': '6:30 PM · Bouquet consultation', 'available': false, 'name': 'Sam', 'who': 'guest:sam'},
      {'id': 's3', 'label': '7:00 PM · Bouquet consultation', 'available': true, 'name': '', 'who': ''},
    ];
    Map<String, dynamic> as(String caller) => {
          r'$state': {'slots': slots},
          r'$context': {'caller_id': caller, 'is_owner': false, 'is_host': false},
        };

    testWidgets("the booker sees their own slot as theirs, and nobody else's booking", (tester) async {
      await tester.pumpWidget(_page([board], as('guest:leah')));
      await tester.pumpAndSettle();

      expect(find.text('6:00 PM · Bouquet consultation'), findsOneWidget);
      expect(find.text('Booked for you'), findsOneWidget);
      expect(find.text('7:00 PM · Bouquet consultation'), findsOneWidget);
      expect(find.text('6:30 PM · Bouquet consultation'), findsNothing, reason: "Sam's booking is Sam's");
      expect(find.text('Sam'), findsNothing);
      expect(find.text('No open times right now'), findsNothing);
    });

    testWidgets('Cancel booking fires the release with that slot', (tester) async {
      String? fired;
      dynamic payload;
      await tester.pumpWidget(_page([board], as('guest:leah'), onAction: (id, p) {
        fired = id;
        payload = p;
      }));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel booking'));
      await tester.pumpAndSettle();
      // The confirm, then the act.
      expect(find.text('Cancel this booking? The time opens up for someone else.'), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await tester.pumpAndSettle();

      expect(fired, 'release_slots');
      expect((payload as Map)['id'], 's1');
    });

    testWidgets('F34 – on a device, Cancel booking stays one line', (tester) async {
      await loadRealFonts();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_page([board], as('guest:leah')));
      await tester.pumpAndSettle();

      final action = tester.getSize(find.text('Cancel booking'));
      final oneLine = tester.getSize(find.text('Booked for you'));
      expect(action.height, lessThan(oneLine.height * 1.5), reason: 'the label wrapped');
    });

    testWidgets('a guest holding nothing sees only the open times', (tester) async {
      await tester.pumpWidget(_page([board], as('guest:morgan')));
      await tester.pumpAndSettle();

      expect(find.text('Booked for you'), findsNothing);
      expect(find.text('7:00 PM · Bouquet consultation'), findsOneWidget);
      expect(find.text('6:00 PM · Bouquet consultation'), findsNothing);
    });

    testWidgets('at the per-person limit the open times lose Book and say why', (tester) async {
      final limited = Map<String, dynamic>.from(board)..['per_person'] = 1;
      await tester.pumpWidget(_page([limited], as('guest:leah')));
      await tester.pumpAndSettle();

      expect(find.text('One each – cancel yours to pick another.'), findsOneWidget);
      expect(find.text('7:00 PM · Bouquet consultation'), findsOneWidget);
      expect(find.text('Book'), findsNothing);
      expect(find.text('Cancel booking'), findsOneWidget);

      // Someone holding nothing still books.
      await tester.pumpWidget(_page([limited], as('guest:morgan')));
      await tester.pumpAndSettle();
      expect(find.text('Book'), findsOneWidget);
      expect(find.text('One each – cancel yours to pick another.'), findsNothing);
    });

    testWidgets('a board without who_key is the old board', (tester) async {
      final plain = Map<String, dynamic>.from(board)..remove('who_key');
      await tester.pumpWidget(_page([plain], as('guest:leah')));
      await tester.pumpAndSettle();

      expect(find.text('6:00 PM · Bouquet consultation'), findsNothing);
      expect(find.text('Cancel booking'), findsNothing);
    });
  });

  group('F28 – the money as it stands', () {
    final squared = {
      'type': 'Text',
      'content': 'All squared up – thank you!',
      'hidden_when': r'$state.my_unpaid_total',
      'visible_when': r'$state.my_paid_total && !$state.my_refund_owed',
    };
    Map<String, dynamic> st(num unpaid, num paid, num owed) => {
          r'$state': {'my_unpaid_total': unpaid, 'my_paid_total': paid, 'my_refund_owed': owed},
        };

    testWidgets('settled only with something paid and nothing owed back', (tester) async {
      await tester.pumpWidget(_page([squared], st(0, 12, 0)));
      expect(find.text('All squared up – thank you!'), findsOneWidget);

      await tester.pumpWidget(_page([squared], st(0, 0, 20)));
      expect(find.text('All squared up – thank you!'), findsNothing, reason: 'a refund is owed');

      await tester.pumpWidget(_page([squared], st(0, 12, 20)));
      expect(find.text('All squared up – thank you!'), findsNothing, reason: 'a refund is owed');

      await tester.pumpWidget(_page([squared], st(0, 0, 0)));
      expect(find.text('All squared up – thank you!'), findsNothing, reason: 'nothing was charged');

      await tester.pumpWidget(_page([squared], st(8, 12, 0)));
      expect(find.text('All squared up – thank you!'), findsNothing);
    });
  });

  group('F32 – See orders opens the tab the ledger is in', () {
    final manage = {
      'type': 'TabView',
      'tabs': [
        {
          'label': 'Listings',
          'children': [
            {'type': 'Text', 'content': 'Add a listing'},
          ],
        },
        {
          'label': 'Reservations',
          'children': [
            {'type': 'Text', 'content': 'Riley · vase · not paid', 'nid': 'n_ledger'},
          ],
        },
      ],
    };

    testWidgets('a reveal request opens Reservations, once', (tester) async {
      final anchors = AnchorRegistry()..reveal('n_ledger');
      await tester.pumpWidget(_page([manage], {r'$state': {}}, anchors: anchors));
      await tester.pumpAndSettle();
      expect(find.text('Riley · vase · not paid'), findsOneWidget);
      expect(find.text('Add a listing'), findsNothing);

      // The host can still go back to Listings afterwards.
      await tester.tap(find.text('Listings'));
      await tester.pumpAndSettle();
      expect(find.text('Add a listing'), findsOneWidget);
    });

    testWidgets('without one it opens on the first tab, as before', (tester) async {
      await tester.pumpWidget(_page([manage], {r'$state': {}}, anchors: AnchorRegistry()));
      await tester.pumpAndSettle();
      expect(find.text('Add a listing'), findsOneWidget);
    });
  });

  group('F33 – staged rows arm Save', () {
    test('a staged list edit is a change waiting for Save', () {
      final svc = BuildChannelService(socketClient: SocketClient.guest('f33'), buildId: 1);
      expect(svc.draftHasChanges, isFalse);
      svc.absorbHostListReplyForTest({'state': <String, dynamic>{}, 'staged': true});
      expect(svc.draftHasChanges, isTrue);
      expect(svc.draftCanUndo, isTrue);
    });

    test('a live list edit outside Make it yours is not', () {
      final svc = BuildChannelService(socketClient: SocketClient.guest('f33'), buildId: 1);
      svc.absorbHostListReplyForTest({'state': <String, dynamic>{}});
      expect(svc.draftHasChanges, isFalse);
    });
  });
}
