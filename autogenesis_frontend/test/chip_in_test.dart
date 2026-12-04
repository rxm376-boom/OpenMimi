// SETTINGS-PLAN §4/§5 (owner, Sep 27 2026), on the device.
//
// CHIP-IN ON THE RSVP: once a guest says Going, the card offers the host's
// own Venmo, Cash App or PayPal with the amount filled in – and under the gate
// it says their spot waits for it. Real fonts, at the smallest device width
// and at iOS's largest text (3.1x). Each test holds one input still and flips
// another, so a card that simply always (or never) drew the button fails.
//
// SETTINGS: the regrouped summary, and What it is with its Payment section –
// chip-in, the gate, and tickets and memberships named as coming later.
//
// Run: `flutter test test/chip_in_test.dart`
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';

import 'support/real_fonts.dart';

typedef _Sent = List<(String, Map<String, dynamic>)>;

Future<_Sent> _pumpRsvp(WidgetTester tester, Map<String, dynamic> state, {double scale = 3.1, Map<String, dynamic>? node}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(320, 2000);
  addTearDown(tester.view.reset);
  final sent = <(String, Map<String, dynamic>)>[];
  await tester.pumpWidget(
    MaterialApp(
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: nav!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: {
              'ui': {
                'type': 'Page',
                'children': [
                  node ?? {'type': 'Rsvp', 'title': 'Coming?'},
                ],
              },
            },
            state: state,
            tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
            onAction: (id, payload) => sent.add((id, payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{})),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return sent;
}

Map<String, dynamic> _state({
  String payment = 'chip_in',
  bool required = false,
  String cost = '10',
  Map<String, dynamic>? mine,
  Map<String, dynamic> handles = const {'venmo': 'sam-hosts'},
  bool host = false,
}) =>
    {
      r'$rsvp': {
        'open': true,
        'counts': {'going': 3, 'maybe': 0, 'no': 0, 'headcount': 3},
        'going': const [],
        'maybe': const [],
        'no': const [],
        'mine': mine,
      },
      r'$context': {
        'is_host': host,
        'is_owner': host,
        'owner_name': 'Sam',
        'event': {'payment': payment, 'payment_required': required, 'cost': cost, 'title': 'Dinner'},
      },
      r'$profile': {'owner': handles},
    };

const _going = {'status': 'going', 'plus_ones': 0, 'note': ''};

// ── a stand-in event for Settings ───────────────────────────────────────────

class _Svc extends BuildChannelService {
  _Svc(this.details, {bool owner = true}) : super(socketClient: SocketClient.guest('chip-in'), buildId: 1) {
    isOwner = owner;
    ownerSocials = {'venmo': 'sam-hosts'};
    ownerSignatureName = 'Sam';
  }

  final Map<String, dynamic> details;

  @override
  Map<String, dynamic>? get build => const {'id': 1, 'lifecycle': 'dated', 'lifecycle_param': '2026-11-01', 'lifecycle_next': '2026-11-01'};

  @override
  Map<String, dynamic>? get ast => const <String, dynamic>{};

  @override
  Map<String, dynamic> get eventDetails => details;

  @override
  bool get isCancelled => false;

  @override
  String? get cancelledReason => null;

  @override
  String? get icsUrl => null;

  @override
  Future<Map<String, dynamic>?> shapeOptions() async => null;
}

Future<void> _openSettings(WidgetTester tester, void Function(BuildContext ctx) open) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 2600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: Scaffold(
      body: Builder(builder: (ctx) => Center(child: TextButton(onPressed: () => open(ctx), child: const Text('open')))),
    ),
  ));
  await tester.tap(find.text('open'));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  group('Chip in on the RSVP card', () {
    testWidgets('a guest who said Going gets the button, and the tap says where it went', (tester) async {
      final sent = await _pumpRsvp(tester, _state(mine: _going));
      expect(tester.takeException(), isNull);

      expect(find.byKey(const ValueKey('rsvp-chip-in')), findsOneWidget);
      // The event's own money format ("$10" or "$10.00"), Formatters' business.
      expect(find.textContaining(RegExp(r'^Chip in \$10(\.00)? for this')), findsOneWidget);
      expect(sent.where((s) => s.$1 == '__chip_in__' && s.$2['event'] == 'shown'), hasLength(1));

      await tester.tap(find.byKey(const ValueKey('rsvp-chip-in-venmo')));
      await tester.pump();
      final tap = sent.lastWhere((s) => s.$1 == '__chip_in__');
      expect(tap.$2['event'], 'tapped');
      expect(tap.$2['provider'], 'venmo');
    });

    testWidgets('nothing before they answer, nothing once paid, nothing for the host, nothing when off', (tester) async {
      await _pumpRsvp(tester, _state(mine: null));
      expect(find.byKey(const ValueKey('rsvp-chip-in')), findsNothing, reason: 'not before they say yes');

      await _pumpRsvp(tester, _state(mine: {..._going, 'paid': true}));
      expect(find.byKey(const ValueKey('rsvp-chip-in')), findsNothing, reason: 'already arrived');
      expect(find.text('Your chip-in arrived – thanks!'), findsOneWidget);

      await _pumpRsvp(tester, _state(mine: _going, host: true));
      expect(find.byKey(const ValueKey('rsvp-chip-in')), findsNothing, reason: "the host doesn't pay themselves");

      await _pumpRsvp(tester, _state(mine: _going, payment: ''));
      expect(find.byKey(const ValueKey('rsvp-chip-in')), findsNothing, reason: 'chip-in is off');

      await _pumpRsvp(tester, _state(mine: _going, handles: const {}));
      expect(find.byKey(const ValueKey('rsvp-chip-in')), findsNothing, reason: 'nowhere to send it');
    });

    testWidgets('under the gate it says the spot waits – not "waiting for the host"', (tester) async {
      await _pumpRsvp(tester, _state(required: true, mine: {..._going, 'approval': 'pending', 'chip_in_wait': true}));
      expect(tester.takeException(), isNull);

      expect(find.textContaining('to hold your spot'), findsOneWidget);
      expect(find.textContaining('Waiting for the host to confirm you'), findsNothing);
    });

    // WALK-LOG Journey 32: nothing on the event said $65 until a guest tapped
    // Going – the price stands on the card for someone still deciding.
    testWidgets('the price is on the card before anyone answers', (tester) async {
      await _pumpRsvp(tester, _state(mine: null));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('rsvp-cost')), findsOneWidget);
      expect(find.textContaining(RegExp(r'\$10(\.00)? per person · chip in after you say yes')), findsOneWidget);

      // The control: no price, no line.
      await _pumpRsvp(tester, _state(mine: null, cost: ''));
      expect(find.byKey(const ValueKey('rsvp-cost')), findsNothing);
    });

    // Walk, Journey 35: a race entry held until paid said "chip in after you
    // say yes" – the words for a tip, not for the price of a spot.
    testWidgets('under the gate the price says it holds the spot', (tester) async {
      await _pumpRsvp(tester, _state(mine: null, required: true));
      expect(tester.takeException(), isNull);
      expect(find.textContaining('chip in to hold your spot'), findsOneWidget);
      expect(find.textContaining('after you say yes'), findsNothing);
    });

    // Walk, Journey 35: Going on a pay-to-hold race, and under her own answer
    // the card said "Nobody's answered yet – be the first."
    testWidgets('a Going held for its chip-in is an answer, not an empty card', (tester) async {
      Map<String, dynamic> held(Map<String, dynamic> s) {
        final rsvp = Map<String, dynamic>.from(s[r'$rsvp'] as Map);
        rsvp['counts'] = {'going': 0, 'maybe': 0, 'no': 0, 'headcount': 0, 'pending': 1};
        return {...s, r'$rsvp': rsvp};
      }

      const node = {'type': 'Rsvp', 'title': 'Coming?', 'empty': "Nobody's answered yet – be the first."};
      await _pumpRsvp(tester, held(_state(required: true, mine: {..._going, 'approval': 'pending', 'chip_in_wait': true})), node: node);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('be the first'), findsNothing);
      expect(find.textContaining('1 holding a spot'), findsOneWidget);

      // The control: a card nobody has touched keeps the page's own line.
      final untouched = held(_state(required: true, mine: null));
      (untouched[r'$rsvp'] as Map)['counts'] = {'going': 0, 'maybe': 0, 'no': 0, 'headcount': 0, 'pending': 0};
      await _pumpRsvp(tester, untouched, node: node);
      expect(find.textContaining('be the first'), findsOneWidget);
    });

    // WALK-LOG Journey 32: paid, still waiting, and the room filled first –
    // "waiting for the host" for ever was the only thing it said.
    testWidgets('paid with the room full says the event filled first', (tester) async {
      Map<String, dynamic> full(Map<String, dynamic> s) {
        final rsvp = Map<String, dynamic>.from(s[r'$rsvp'] as Map);
        rsvp['capacity'] = 3;
        rsvp['counts'] = {...(rsvp['counts'] as Map), 'spots_left': 0};
        return {...s, r'$rsvp': rsvp};
      }

      final waiting = {..._going, 'approval': 'pending', 'paid': true, 'chip_in_wait': false};
      await _pumpRsvp(tester, full(_state(required: true, mine: waiting)));
      expect(tester.takeException(), isNull);
      expect(find.textContaining('the event filled first'), findsOneWidget);
      expect(find.textContaining('Waiting for the host to confirm you'), findsNothing);

      // The control: room left, so the ordinary thanks.
      await _pumpRsvp(tester, _state(required: true, mine: waiting));
      expect(find.textContaining('the event filled first'), findsNothing);
      expect(find.text('Your chip-in arrived – thanks!'), findsOneWidget);
    });

    testWidgets('no amount: each guest chooses, and two handles are two buttons', (tester) async {
      await _pumpRsvp(tester, _state(cost: '', mine: _going, handles: const {'venmo': 'sam', 'paypal': 'samp'}));
      expect(tester.takeException(), isNull);

      expect(find.text('Chip in what you like for this.'), findsOneWidget);
      expect(find.byKey(const ValueKey('rsvp-chip-in-venmo')), findsOneWidget);
      expect(find.byKey(const ValueKey('rsvp-chip-in-paypal')), findsOneWidget);
    });
  });

  group('Settings', () {
    testWidgets('the summary groups the event, its guests and its memories; the bigger changes are a quiet line', (tester) async {
      await _openSettings(tester, (ctx) => showEventDetailsSheet(ctx, _Svc(const {'payment': 'chip_in', 'cost_per_person': '10'})));
      expect(tester.takeException(), isNull);

      expect(find.text('Event settings'), findsOneWidget);
      for (final row in ['When', 'Where', 'Who', 'Memories']) {
        expect(find.text(row), findsOneWidget, reason: row);
      }
      // Messages is at Who's foot (owner, Sep 29 2026).
      expect(find.text('Messages'), findsNothing);
      expect(find.byKey(const ValueKey('settings-bigger-changes')), findsOneWidget);
      expect(find.textContaining('chip-in \$10'), findsOneWidget);
      for (final gone in ['What it is', 'Guests', 'The event', 'Addressed to', 'Gathering']) {
        expect(find.text(gone), findsNothing, reason: gone);
      }
    });

    // Owner, Sep 27 2026: the custom address is "a place people would look" –
    // in Who, with who can get in, beside the link on Invite people.
    testWidgets("Who: the owner's custom address, under who can get in – not a co-host's", (tester) async {
      await _openSettings(tester, (ctx) => showEventSettingsSection(ctx, _Svc(const {}), EventSettingsSection.who));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('who-custom-address')), findsOneWidget);
      expect(find.text('Custom address'), findsOneWidget);
      expect(find.text('None yet – get a link that is easy to say and type'), findsOneWidget);
      // In the same card as "Guests can invite others", right under it.
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('who-custom-address'))).dy >
            tester.getTopLeft(find.byKey(const ValueKey('who-guests-invite'))).dy,
        isTrue,
      );
    });

    // Owner, Sep 27 2026: the guest list gets its own reveal, right under the
    // answer it holds back – and not under "Only me and my co-hosts", where
    // nobody else ever sees the names.
    testWidgets("Who: the guest list's own reveal sits under who sees who's coming", (tester) async {
      await _openSettings(tester, (ctx) => showEventSettingsSection(ctx, _Svc(const {'guest_list': 'open'}), EventSettingsSection.who));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('who-list-reveal')), findsOneWidget);
      expect(find.text('Keep the names back until · No reveal'), findsOneWidget);
      expect(find.textContaining('guests see how many are coming, not who'), findsOneWidget);
      // The address's own reveal is still its own row.
      expect(find.byKey(const ValueKey('who-reveal')), findsOneWidget);
    });

    testWidgets("Who: no list reveal under 'Only me and my co-hosts'", (tester) async {
      await _openSettings(tester, (ctx) => showEventSettingsSection(ctx, _Svc(const {'guest_list': 'hosts'}), EventSettingsSection.who));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('who-reveal')), findsOneWidget, reason: 'the page drew');
      expect(find.byKey(const ValueKey('who-list-reveal')), findsNothing);
    });

    testWidgets('Who: a co-host has no custom address row – the address is the owner’s', (tester) async {
      await _openSettings(tester, (ctx) => showEventSettingsSection(ctx, _Svc(const {}, owner: false), EventSettingsSection.who));
      expect(tester.takeException(), isNull);
      // The pair: the page drew – its neighbour is there.
      expect(find.byKey(const ValueKey('who-guests-invite')), findsOneWidget);
      expect(find.byKey(const ValueKey('who-custom-address')), findsNothing);
    });

    testWidgets('Who: payment starts at Free; opened, chip-in with its gate and where it goes', (tester) async {
      await _openSettings(tester, (ctx) => showEventSettingsSection(ctx, _Svc(const {'payment': ''}, owner: false), EventSettingsSection.who));
      expect(tester.takeException(), isNull);

      expect(find.text('Payment'), findsOneWidget);
      // An "Add …" row (pattern 4) that says what is there now.
      expect(find.text('Free now'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-chip-in')), findsNothing, reason: 'free until the host asks for money');
      expect(find.text('What kind of occasion'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('who-add-cost')));
      await tester.pump();
      expect(find.text('Tickets'), findsOneWidget);
      expect(find.text('Memberships'), findsOneWidget);
      expect(find.text('Coming later'), findsNWidgets(2));
      expect(find.byKey(const ValueKey('settings-chip-in-gate')), findsNothing, reason: 'no gate without chip-in');

      await tester.tap(find.byKey(const ValueKey('settings-chip-in')));
      await tester.pump();
      expect(find.byKey(const ValueKey('settings-chip-in-gate')), findsOneWidget);
      // A co-host sees where it goes and does not edit the owner's handles.
      expect(find.text("Goes to Sam's Venmo."), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-handle-venmo')), findsNothing);
    });
  });
}
