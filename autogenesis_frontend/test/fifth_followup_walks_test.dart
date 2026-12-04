// The fourth and fifth follow-up walks (Oct 10–11 2026, Journeys 48–51 –
// Morrow Archive, Harbour Studio, Cedar & Ink, Stillwater;
// MANUAL-LIFECYCLE-AUDIT-2026-10-09's last two sections): the app's half.
//
//   F37 – an inserted slot board hid Edit list outside Make it yours: its
//         host "Free up" was read as the page managing the list itself.
//   F38 – a slot saved with only its time showed a bare "Open".
//   F39 – the book review's stars were five unnamed tap targets.
//   F40 – a guest's Back on the auction lot was sent to the server as an
//         undefined action, and the sheet never closed.
//   F42 – Date & place is offered on a page that has none, even when
//         another page (the auction's Manage) has one.
//   And the auction's icon-only Close / Reopen / Mark paid say what they do.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/renderer/state_resolver.dart';
import 'package:autogenesis_frontend/ui/guest_event_screen.dart';
import 'package:autogenesis_frontend/widgets/run_it_again_sheet.dart';

Widget _page(List<Map<String, dynamic>> children, Map<String, dynamic> state,
        {void Function(String, dynamic)? onAction, Map<String, dynamic>? actions}) =>
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {'type': 'Page', 'children': children},
              if (actions != null) 'actions': actions,
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: onAction ?? (_, _) {},
          ),
        ),
      ),
    );

const _host = {'caller_id': 1, 'is_owner': true, 'is_host': true};
const _guest = {'caller_id': 'guest:ada', 'is_owner': false, 'is_host': false};

/// A guest page with two screens: the board, and the lot the guest opened
/// from it (the screen trail holds the board).
class _LotSvc extends BuildChannelService {
  _LotSvc() : super(socketClient: SocketClient.guest('f40'), buildId: 1) {
    isOwner = false;
    role = 'guest';
  }

  int popped = 0;
  final dispatched = <String>[];
  final Map<String, dynamic> _local = {
    '__screen__': 'lot',
    '__screen_stack__': ['board'],
  };

  @override
  Map<String, dynamic>? get ast => const {
        'initial_screen': 'board',
        'screens': {
          'board': {
            'type': 'Page',
            'children': [
              {'type': 'Heading', 'nid': 'h0', 'content': 'The lots'},
            ],
          },
          'lot': {
            'type': 'Page',
            'children': [
              {'type': 'PageHeader', 'nid': 'ph', 'title': 'Salt-glaze vessel'},
            ],
          },
        },
      };

  @override
  Map<String, dynamic>? get build => const {'id': 1, 'title': 'Makers Benefit'};

  @override
  Map<String, dynamic> get state => const {};

  @override
  Map<String, dynamic> get localState => _local;

  @override
  String? get appTitle => 'Makers Benefit';

  @override
  bool get identityMatters => false;

  @override
  bool popScreen() {
    popped++;
    return true;
  }

  @override
  Future<bool> dispatchAction(String actionId, {dynamic payload, String? dispatchId, String? audience}) async {
    dispatched.add(actionId);
    return true;
  }
}

/// A tree to ask the palette about, on the page named by `__screen__`.
class _TreeSvc extends BuildChannelService {
  _TreeSvc(this._tree, this._screen) : super(socketClient: SocketClient.guest('f42'), buildId: 2);
  final Map<String, dynamic> _tree;
  final String _screen;

  @override
  Map<String, dynamic>? get ast => _tree;

  @override
  Map<String, dynamic> get localState => {'__screen__': _screen};
}

/// An unnamed guest on a page where names matter, with one server-bound
/// button (F46, Journey 53).
class _NameSvc extends BuildChannelService {
  _NameSvc() : super(socketClient: SocketClient.guest('f46'), buildId: 4) {
    isOwner = false;
    role = 'guest';
  }

  final dispatched = <String>[];

  @override
  Map<String, dynamic>? get ast => const {
        'ui': {
          'type': 'Page',
          'children': [
            {'type': 'Button', 'nid': 'b', 'label': 'Book 10:30', 'action_id': 'take'},
          ],
        },
        'actions': {
          'take': {'type': 'array_update', 'target': 'slots', 'open_to': 'everyone'},
        },
      };

  @override
  Map<String, dynamic>? get build => const {'id': 4, 'title': 'Autumn Open Day'};

  @override
  Map<String, dynamic> get state => const {};

  @override
  String? get appTitle => 'Autumn Open Day';

  @override
  bool get needsOnboarding => true;

  @override
  bool get identityMatters => true;

  @override
  Future<bool> dispatchAction(String actionId, {dynamic payload, String? dispatchId, String? audience}) async {
    dispatched.add(actionId);
    return true;
  }
}

/// An auction with two lots still unsold.
class _AuctionSvc extends BuildChannelService {
  _AuctionSvc() : super(socketClient: SocketClient.guest('lots'), buildId: 3);

  @override
  Future<Map<String, dynamic>?> forkPeople() async => {
        'came': {'count': 0, 'unreachable': 0, 'available': false, 'rule': ''},
        'yes': {'count': 0, 'unreachable': 0, 'available': true, 'rule': ''},
        'none': {'count': 0, 'unreachable': 0, 'available': true, 'rule': ''},
        'waitlist': {'count': 0, 'unreachable': 0, 'available': false, 'rule': ''},
        'lots': {'available': true, 'count': 2},
      };
}

void main() {
  group('the defaults the walk left open', () {
    testWidgets("a leaderboard set to money reads in the event's money", (tester) async {
      final before = Formatters.eventCurrencyProvider;
      Formatters.eventCurrencyProvider = () => 'USD';
      addTearDown(() => Formatters.eventCurrencyProvider = before);

      final lots = [
        {'high_bidder_name': 'Alex', 'high_bid': 150, 'status': 'sold'},
        {'high_bidder_name': 'Bea', 'high_bid': 60, 'status': 'open'},
      ];
      Map<String, dynamic> board(String? format) => {
            'type': 'Leaderboard',
            'nid': 'lb',
            'source': r'$state.lots',
            'where': [
              {'field': 'status', 'op': 'eq', 'value': 'sold'},
            ],
            'group_by': 'high_bidder_name',
            'sum': 'high_bid',
            if (format != null) 'value_format': format,
          };

      await tester.pumpWidget(_page([board('currency')], {
        r'$state': {'lots': lots},
      }));
      await tester.pumpAndSettle();
      // The page's own `| currency` look.
      expect(find.text(r'$150.00'), findsOneWidget);
      expect(find.textContaining('Bea'), findsNothing, reason: 'an open lot is not a patron total');

      await tester.pumpWidget(_page([board(null)], {
        r'$state': {'lots': lots},
      }));
      await tester.pumpAndSettle();
      expect(find.text('150'), findsOneWidget, reason: 'plain is the default');
    });

    testWidgets('a long slot label wraps to a second line rather than losing its time', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const long = 'Reset consultation with the studio team · 6:30 PM';
      await tester.pumpWidget(_page(
        [
          {'type': 'SlotBoard', 'nid': 'sb', 'data_source': r'$state.slots', 'book_action': 'take'},
        ],
        {
          r'$state': {
            'slots': [
              {'id': 's1', 'label': long, 'available': true},
            ],
          },
          r'$context': _guest,
        },
      ));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.text(long)).maxLines, 2);
    });

    testWidgets('Run it again on an auction brings the unsold lots unless the host says not', (tester) async {
      RunItAgainPick? pick;
      // Tall enough that the whole sheet is built, not scrolled.
      tester.view.physicalSize = const Size(900, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => pick = await showRunItAgainSheet(context, _AuctionSvc()),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Bring the unsold'), findsOneWidget);
      expect(find.text('The 2 lots nobody won, open again with no bids. Sold lots stay behind.'), findsOneWidget);
      await tester.tap(find.text('Nobody'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Make a copy'));
      await tester.pumpAndSettle();
      expect(pick?.lots, 'unsold', reason: 'bringing them is the default');

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start with none'));
      await tester.tap(find.text('Nobody'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Make a copy'));
      await tester.pumpAndSettle();
      expect(pick?.lots, 'none');
    });
  });

  group('F39 – a rating says what it is', () {
    testWidgets('each star is a named button, the group says the value, and a tap writes it', (tester) async {
      final handle = tester.ensureSemantics();
      dynamic wrote;
      await tester.pumpWidget(_page(
        [
          {'type': 'Rating', 'nid': 'r', 'bind': r'$local.rating_draft', 'max': 5},
        ],
        {
          r'$local': {'rating_draft': 3},
        },
        onAction: (id, p) {
          if (id == '__input_update__') wrote = p;
        },
      ));
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('1 star'), findsOneWidget);
      expect(find.bySemanticsLabel('4 stars'), findsOneWidget);
      final group = tester.getSemantics(find.bySemanticsLabel('Rating'));
      expect(group.value, '3 of 5 stars');
      expect(tester.getSemantics(find.bySemanticsLabel('3 stars')), containsSemantics(isButton: true, isSelected: true, hasTapAction: true));
      expect(tester.getSemantics(find.bySemanticsLabel('4 stars')), containsSemantics(isButton: true, isSelected: false));

      await tester.tap(find.bySemanticsLabel('5 stars'));
      expect((wrote as Map)['value'], 5);
      handle.dispose();
    });

    testWidgets('a read-only rating is one line, with no buttons', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_page(
        [
          {'type': 'Rating', 'nid': 'r', 'readonly': true, 'value': 4},
        ],
        const {},
      ));
      await tester.pumpAndSettle();

      expect(tester.getSemantics(find.bySemanticsLabel('Rating')).value, '4 of 5 stars');
      expect(find.bySemanticsLabel('1 star'), findsNothing);
      handle.dispose();
    });
  });

  group('F38 – a slot with only a time shows the time', () {
    testWidgets('a blank label reads as its day and time', (tester) async {
      await tester.pumpWidget(_page(
        [
          {
            'type': 'SlotBoard',
            'nid': 'sb',
            'data_source': r'$state.slots',
            'book_action': 'take',
            'at_key': 'at',
          },
        ],
        {
          r'$state': {
            'slots': [
              {'id': 's1', 'label': '', 'at': '2026-10-24T17:30:00', 'available': true},
              {'id': 's2', 'label': '6 PM · Reset', 'at': '2026-10-24T18:00:00', 'available': true},
            ],
          },
          r'$context': _guest,
        },
      ));
      await tester.pumpAndSettle();

      // intl puts a narrow no-break space before PM.
      expect(find.textContaining(RegExp(r'^Sat, Oct 24 · 5:30\sPM$')), findsOneWidget);
      expect(find.text('6 PM · Reset'), findsOneWidget, reason: 'a written label still wins');
    });
  });

  group('F37 – Edit list on an inserted slot board', () {
    Widget board(Map<String, dynamic> actions) => _page(
          [
            {
              'type': 'SlotBoard',
              'nid': 'sb',
              'data_source': r'$state.slots',
              'book_action': 'take_slots',
              'free_action': 'free_slots',
              'at_key': 'at',
            },
          ],
          {
            r'$state': {
              'slots': [
                {'id': 's1', 'label': '5:30 PM · Reset', 'available': true},
              ],
            },
            r'$context': _host,
          },
          actions: actions,
        );

    testWidgets('a host Free up is not list management: Edit list shows', (tester) async {
      await tester.pumpWidget(board({
        'take_slots': {'type': 'array_update', 'target': 'slots', 'open_to': 'everyone'},
        'free_slots': {'type': 'array_update', 'target': 'slots', 'host_only': true},
      }));
      await tester.pumpAndSettle();
      expect(find.text('Edit list'), findsOneWidget);
    });

    testWidgets("a page whose host form adds slots keeps its own controls", (tester) async {
      await tester.pumpWidget(board({
        'free_slots': {'type': 'array_update', 'target': 'slots', 'host_only': true},
        'add_slot': {'type': 'array_push', 'target': 'slots', 'host_only': true},
      }));
      await tester.pumpAndSettle();
      expect(find.text('Edit list'), findsNothing);
    });
  });

  group('icon-only row actions say what they do', () {
    testWidgets("the lot's Close is named and has a tooltip", (tester) async {
      final handle = tester.ensureSemantics();
      String? fired;
      await tester.pumpWidget(_page(
        [
          {
            'type': 'ListRow',
            'nid': 'lr',
            'title': 'Salt-glaze vessel',
            'actions': [
              {'label': 'Close', 'icon': 'check', 'action_id': 'close_lot'},
            ],
          },
        ],
        const {
          r'$context': _host,
        },
        onAction: (id, _) => fired = id,
      ));
      await tester.pumpAndSettle();

      expect(find.byTooltip('Close'), findsOneWidget);
      // Named once, not "Close Close".
      final named = tester.getSemantics(find.bySemanticsLabel('Close'));
      expect(named.label, 'Close');
      expect(named.tooltip, isEmpty, reason: 'the tooltip would be read as a second name');
      await tester.tap(find.bySemanticsLabel('Close'));
      expect(fired, 'close_lot');
      handle.dispose();
    });
  });

  group('F42 – Date & place, one per page', () {
    final tiles = [
      {'id': 'next_up', 'label': 'Date & place', 'one_per_page': 'NextUp'},
      {'id': 'rsvp', 'label': 'RSVP'},
    ];
    final tree = {
      'initial_screen': 'board',
      'screens': {
        'board': {'type': 'Page', 'children': <Map<String, dynamic>>[]},
        'manage': {
          'type': 'Page',
          'children': [
            {'type': 'NextUp'},
          ],
        },
      },
    };

    test('offered on the public page that has none', () {
      final ids = _TreeSvc(tree, 'board').placeableHere(tiles).map((t) => t['id']);
      expect(ids, containsAll(['next_up', 'rsvp']));
    });

    test('left out on the page that already has one', () {
      final ids = _TreeSvc(tree, 'manage').placeableHere(tiles).map((t) => t['id']);
      expect(ids, isNot(contains('next_up')));
      expect(ids, contains('rsvp'));
    });
  });

  group('F46 – Just looking is only looking', () {
    setUpAll(() => SharedPreferences.setMockInitialValues({}));

    testWidgets('the tap that opened the name sheet does not happen; a second tap acts, having been asked', (tester) async {
      final svc = _NameSvc();
      await tester.pumpWidget(MaterialApp(home: GuestEventScreen(buildId: 4, channelForTest: svc)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      FunnelClient.instance.detach();

      await tester.tap(find.text('Book 10:30'));
      await tester.pumpAndSettle();
      expect(find.text('Just looking'), findsOneWidget, reason: 'the name sheet opened');
      await tester.tap(find.text('Just looking'));
      await tester.pumpAndSettle();
      expect(svc.dispatched, isEmpty);

      await tester.tap(find.text('Book 10:30'));
      await tester.pumpAndSettle();
      expect(find.text('Just looking'), findsNothing, reason: 'asked once');
      expect(svc.dispatched, ['take']);
    });
  });

  group('F40 – a guest goes Back', () {
    setUpAll(() => SharedPreferences.setMockInitialValues({}));

    testWidgets("Back unwinds the screen trail and nothing reaches the server", (tester) async {
      final svc = _LotSvc();
      await tester.pumpWidget(MaterialApp(home: GuestEventScreen(buildId: 1, channelForTest: svc)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      FunnelClient.instance.detach();

      expect(find.text('Salt-glaze vessel'), findsOneWidget, reason: 'the lot is the screen showing');
      await tester.tap(find.text('Back'));
      await tester.pump();

      expect(svc.popped, 1);
      expect(svc.dispatched, isNot(contains('__back__')));
    });
  });
}
