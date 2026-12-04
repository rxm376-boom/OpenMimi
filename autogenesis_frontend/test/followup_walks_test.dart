// The follow-up walks (Oct 10 2026, Journeys 42–43 – Ember Kitchen and Clay
// House; MANUAL-LIFECYCLE-AUDIT-2026-10-09's updated-code section): the
// app's half of what they found.
//
//   F24 – a host's words typed in Make it yours went back to the template's:
//         the save behind the inline editor was held as a guest's write.
//   F20 – a review written before signing up was gone after it.
//   F21 – a called-off kitchen still said Taking orders.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/return_to.dart';
import 'package:autogenesis_frontend/ui/miniapp_screen.dart' show editingRefuses;

Widget _page(List<Map<String, dynamic>> children, Map<String, dynamic> state) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {'type': 'Page', 'children': children},
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (_, _) {},
          ),
        ),
      ),
    );

void main() {
  group('F24 – the host editing is not a guest taking part', () {
    final actions = {
      'edit_pitch': {'type': 'update_state', 'target': r'$state.pitch', 'host_only': true},
      'old_edit': {'type': 'update_state', 'target': r'$state.pitch', 'owner_only': true},
      'claim_post': {'type': 'array_update', 'target': 'posts', 'open_to': 'everyone'},
      'pick': {'type': 'update_state', 'target': r'$local.pick'},
      'go': {'type': 'navigate', 'screen': 'more'},
    };

    test("the inline editor's save is the host's and goes through", () {
      expect(editingRefuses(actions, 'edit_pitch'), isFalse);
      expect(editingRefuses(actions, 'old_edit'), isFalse, reason: 'a page made before host_only');
    });

    test("a guest's write still waits for Preview, and moving around never does", () {
      expect(editingRefuses(actions, 'claim_post'), isTrue);
      expect(editingRefuses(actions, '__rsvp_set__'), isTrue);
      expect(editingRefuses(actions, 'pick'), isFalse);
      expect(editingRefuses(actions, 'go'), isFalse);
    });
  });

  group('F20 – a review carried through a sign-in', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('the stars come back with the words, as a review', () async {
      await GuestbookDraft.save(buildId: 9, collection: 'reviews', text: ' Best fritters in town ', stars: 5);
      final d = await GuestbookDraft.take(9);
      expect(d?.isReview, isTrue);
      expect(d?.stars, 5);
      expect(d?.text, 'Best fritters in town');
      expect(d?.collection, 'reviews');
    });

    test('guestbook words stay guestbook words', () async {
      await GuestbookDraft.save(buildId: 9, collection: 'thanks', text: 'Lovely class');
      final d = await GuestbookDraft.take(9);
      expect(d?.isReview, isFalse);
      expect(d?.stars, 0);
    });
  });

  group('F21 – a called-off event is closed', () {
    final sign = {
      'type': 'OpenSign',
      'bind': 'taking_orders',
      'open_label': 'Taking orders',
      'closed_label': 'Orders closed',
      'closed_message': "We've stopped taking orders for now.",
    };
    Map<String, dynamic> state({required bool off, bool host = false}) => {
          r'$state': {'taking_orders': true},
          r'$context': {'called_off': off, 'is_host': host},
        };

    testWidgets('open while it is on', (tester) async {
      await tester.pumpWidget(_page([sign], state(off: false)));
      expect(find.text('Taking orders'), findsOneWidget);
    });

    testWidgets('closed once it is called off, without the pause note', (tester) async {
      await tester.pumpWidget(_page([sign], state(off: true)));
      expect(find.text('Orders closed'), findsOneWidget);
      expect(find.text('Taking orders'), findsNothing);
      expect(find.textContaining('stopped taking orders'), findsNothing);
    });

    testWidgets('the host still sees their own switch as they left it', (tester) async {
      await tester.pumpWidget(_page([sign], state(off: true, host: true)));
      expect(find.text('Taking orders'), findsOneWidget);
    });
  });
}
