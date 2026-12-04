// THE PERSON CARD ON EVERY DEVICE (CARD 2, Sep 17 2026).
//
// The card is drawn through the real `showPersonSheet` (bottom sheet on a
// device, dialog on a desktop) in each relationship state the server sends,
// in real fonts, at 390 wide at 1x and at iOS's 3.1x, and at a desktop width.
// Each test fails on any exception or overflow AND proves it reached its state
// by finding that state's own words — a test that renders a spinner passes the
// overflow check for the wrong reason.
//
// It also pins the rules the device must not bend: Message exists only where
// the server said `can_message`, a link guest gets no actions, and a tap on
// Add to community reads the card again and draws what the server now says.
//
// RENDER-AND-LOOK: `RENDER=1 flutter test test/person_sheet_render_test.dart
// --update-goldens` draws each state to test/goldens/person_card_*.png.

import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/person_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

class _Device {
  const _Device(this.name, this.size, this.textScale);
  final String name;
  final Size size;
  final double textScale;
}

const _devices = [
  _Device('device', Size(390, 844), 1.0),
  _Device('device-a11y-largest', Size(390, 844), 3.1),
  _Device('desktop', Size(1280, 900), 1.0),
];

Map<String, dynamic> _event(
  int id,
  String title,
  String date, {
  String icon = '',
  String cover = '',
}) => {'id': id, 'title': title, 'icon': icon, 'date': date, 'cover': cover};

/// A full card: the shape `Autogenesis.PersonCard.compose/2` answers with.
Map<String, dynamic> _card(
  String relationship, {
  bool canMessage = false,
  int? requestId,
  bool sparse = false,
  bool muted = false,
}) => {
  'member_key': '42',
  'name': 'Ana Beatriz Montgomery-Castellanos',
  'avatar': '',
  'pronouns': 'she/her',
  'handle': 'anabeatriz',
  'socials': sparse
      ? <String, dynamic>{}
      : {'instagram': 'ana.b', 'linkedin': 'anabeatriz', 'tiktok': '@anab'},
  'events': sparse
      ? <Map<String, dynamic>>[]
      : [
          {
            'id': '7',
            'title': 'Thursday supper club at the long table',
            'icon': '🍝',
            'url': 'https://mimi.example/e/7',
            'date': '2026-10-01',
            'label': null,
          },
          {
            'id': '8',
            'title': 'Run club',
            'icon': 'hero-cube',
            'url': 'https://mimi.example/e/8',
            'date': '2026-09-24',
            'label': 'Weekly - Thu',
          },
        ],
  'relationship': relationship,
  'muted': muted,
  'request_id': requestId,
  'can_message': canMessage,
  'mutual_count': sparse ? 0 : 5,
  'mutual_events': sparse
      ? <Map<String, dynamic>>[]
      : [
          _event(
            11,
            "Ana's 30th on the rooftop",
            '2026-08-30',
            icon: '🎂',
            cover: 'https://img.example/rooftop.jpg',
          ),
          _event(12, 'Camping weekend', '2026-07-12', icon: '⛺'),
          _event(13, 'Game night', '2026-05-02'),
          _event(
            14,
            'Extraordinarily long housewarming celebration title',
            '2026-02-14',
            icon: '🏠',
          ),
          _event(15, 'Brunch', '2025-12-07', icon: '🥞'),
        ],
  // PUBLIC-MEMORIES-PLAN: the past events they keep on their profile.
  // `mine` is the viewer's own (only ever on their own card).
  'memories': sparse
      ? <Map<String, dynamic>>[]
      : [
          {
            ..._event(21, 'Lake weekend with the whole extended crew', '2026-08-02', icon: '🛶'),
            'mine': false,
          },
          {
            ..._event(22, 'Pottery afternoon', '2026-06-20', cover: 'https://img.example/pots.jpg'),
            'mine': true,
          },
        ],
};

class _Doors {
  final calls = <String>[];

  PersonSheetDoors build() => PersonSheetDoors(
    add: (_, id) async {
      calls.add('add:$id');
      return null;
    },
    accept: (_, id) async {
      calls.add('accept:$id');
      return null;
    },
    decline: (_, id) async {
      calls.add('decline:$id');
      return null;
    },
    cancel: (_, id) async {
      calls.add('cancel:$id');
      return null;
    },
    message: (_, id, _) => calls.add('message:$id'),
    openEvent: (_, id, _, _) => calls.add('open:$id'),
    openMemory: (_, id) => calls.add('memory:$id'),
    mute: (_, id, muted) async {
      calls.add('mute:$id:$muted');
      return null;
    },
    setOnProfile: (_, id, shown) async {
      calls.add('profile:$id:$shown');
      return null;
    },
  );
}

/// Open the card on [d] and return every exception, with the source line.
Future<List<String>> _open(
  WidgetTester tester,
  _Device d, {
  required PersonCardRead read,
  String memberKey = '42',
  PersonSheetDoors? doors,
  String door = 'event',
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = d.size;
  addTearDown(tester.view.reset);

  final sources = <String>[];
  final orig = FlutterError.onError;
  FlutterError.onError = (details) {
    final m = RegExp(r'lib/[\w/]+\.dart:\d+').firstMatch(details.toString());
    sources.add(m?.group(0) ?? '');
    orig?.call(details);
  };

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      // The text size wraps the NAVIGATOR, so the sheet route gets it too.
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(
          ctx,
        ).copyWith(textScaler: TextScaler.linear(d.textScale)),
        child: nav!,
      ),
      home: const Scaffold(body: SizedBox.expand()),
    ),
  );

  final context = tester.element(find.byType(Scaffold));
  showPersonSheet(context, read, memberKey, doors: doors, door: door);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));

  FlutterError.onError = orig;
  final out = <String>[];
  Object? ex;
  var n = 0;
  while ((ex = tester.takeException()) != null) {
    final at = n < sources.length && sources[n].isNotEmpty
        ? ' (at ${sources[n]})'
        : '';
    out.add('${'$ex'.split('\n').first}$at');
    n++;
  }
  return out;
}

Future<void> _look(WidgetTester tester, String name, _Device d) async {
  if (Platform.environment['RENDER'] != '1') return;
  await expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/person_card_${name}_${d.name}.png'),
  );
}

/// The card scrolled to its end, for looking at what is below the fold.
Future<void> _lookBelow(WidgetTester tester, String name, _Device d) async {
  if (Platform.environment['RENDER'] != '1') return;
  final scroll = find
      .descendant(
        of: find.byType(PersonSheetBody),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.drag(scroll, const Offset(0, -2400));
  await tester.pump(const Duration(milliseconds: 400));
  await expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/person_card_${name}_${d.name}_below.png'),
  );
}

Finder _text(String s) => find.text(s, findRichText: true);

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });

  final states =
      <String, ({Map<String, dynamic> card, String reached, bool message})>{
        'stranger': (
          card: _card('none'),
          reached: 'Add to community',
          message: false,
        ),
        'requested': (
          card: _card('requested', requestId: 9),
          reached: 'Requested',
          message: false,
        ),
        'awaiting': (
          card: _card('awaiting_you', requestId: 9),
          reached: 'Accept request',
          message: false,
        ),
        'community': (
          card: _card('community', canMessage: true),
          reached: 'In your community',
          message: true,
        ),
        'self': (card: _card('self'), reached: 'This is you', message: false),
        'sparse': (
          card: _card('none', sparse: true),
          reached: 'Add to community',
          message: false,
        ),
      };

  for (final d in _devices) {
    for (final entry in states.entries) {
      testWidgets('${entry.key} · ${d.name}', (tester) async {
        final doors = _Doors();
        final p = await _open(
          tester,
          d,
          read: (_) async => entry.value.card,
          doors: doors.build(),
        );
        expect(p, isEmpty, reason: '\n${p.join('\n')}');

        expect(
          _text(entry.value.reached),
          findsWidgets,
          reason: 'the card never reached "${entry.value.reached}"',
        );
        expect(
          _text('Message'),
          entry.value.message ? findsOneWidget : findsNothing,
          reason:
              'Message must exist exactly where the server said can_message',
        );

        if (entry.key != 'sparse') {
          expect(_text("You've been to 5 events together"), findsOneWidget);
          expect(_text('Memories'), findsOneWidget);
          // THE ORDER (owner, Sep 18 2026): coming up, kept, together.
          final hosting = tester.getTopLeft(_text("What they're hosting")).dy;
          final kept = tester.getTopLeft(_text('Memories')).dy;
          final together = tester.getTopLeft(_text("You've been to 5 events together")).dy;
          expect(hosting < kept && kept < together, isTrue,
              reason: 'hosting $hosting, memories $kept, together $together');
        }

        await _look(tester, entry.key, d);
        if (entry.key == 'stranger' || entry.key == 'community') {
          await _lookBelow(tester, entry.key, d);
        }
      });
    }

    // THE HOUSE CHROME: inside an event the card is an event panel page (its
    // close is the panel's); from People on home it is the adaptive sheet.
    testWidgets('the chrome follows the door · ${d.name}', (tester) async {
      final card = states['community']!.card;
      var p = await _open(tester, d, read: (_) async => card, doors: _Doors().build());
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.byType(EventPanelPage), findsOneWidget);
      expect(find.byTooltip('Close'), findsOneWidget, reason: "one close, the panel's");
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(EventPanelPage), findsNothing);

      p = await _open(tester, d, read: (_) async => card, doors: _Doors().build(), door: 'account');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.byType(EventPanelPage), findsNothing);
      expect(_text('In your community'), findsWidgets);
    });

    // PUBLIC-PAGE-PLAN part 2: off an event, a host's card wears the look they
    // gave their public page – here a dark one – and draws cleanly in it. On
    // an event it keeps the event's colours.
    testWidgets("a host's card wears their page look · ${d.name}", (tester) async {
      final card = {
        ...states['community']!.card,
        'look': {'accent': '#E11D48', 'mode': 'dark', 'surface': 'ink', 'font': 'editorial'},
      };
      var p = await _open(tester, d, read: (_) async => card, doors: _Doors().build(), door: 'account');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(_text('In your community'), findsWidgets);
      final sheet = DesignTokens.fromThemeBlock(Map<String, dynamic>.from(card['look'] as Map), Brightness.dark).surface;
      final grounds = tester.widgetList<ColoredBox>(find.byType(ColoredBox)).map((b) => b.color).toList();
      expect(grounds.contains(sheet), isTrue, reason: 'the dark look paints the sheet');

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      p = await _open(tester, d, read: (_) async => card, doors: _Doors().build());
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.byType(EventPanelPage), findsOneWidget);
    });

    // PUBLIC-MEMORIES-PLAN: somebody else's memory opens the PUBLIC memory;
    // one the viewer was at opens the event itself.
    testWidgets('a memory tile opens the right door · ${d.name}', (tester) async {
      final doors = _Doors();
      final p = await _open(tester, d, read: (_) async => _card('none'), doors: doors.build());
      expect(p, isEmpty, reason: '\n${p.join('\n')}');

      // The tile's own tap, rather than a pointer: at 3.1x a scrolled tile can
      // sit under the sheet's floating top row, which is a hit-test fact
      // about this viewport and not about which door the tile opens.
      void tapTile(Finder label) =>
          tester.widget<InkWell>(find.ancestor(of: label, matching: find.byType(InkWell)).first).onTap!();

      tapTile(_text('Lake weekend with the whole extended crew'));
      await tester.pump();
      expect(doors.calls, contains('memory:21'));

      tapTile(_text('Pottery afternoon'));
      await tester.pump();
      expect(doors.calls, contains('open:22'));
      // The funnel's flush timer.
      await tester.pump(const Duration(seconds: 11));
    });

    // YOUR OWN CARD (owner, Sep 27 2026): the ✕ takes a memory off your
    // profile at once, the card is read again, and Undo puts it back. The ✕
    // is on your own card only.
    testWidgets('your own card: ✕ takes a memory off, Undo puts it back · ${d.name}', (tester) async {
      final doors = _Doors();
      var off = <int>{};
      Map<String, dynamic> self() {
        final c = _card('self');
        c['memories'] = [
          for (final m in c['memories'] as List)
            if (!off.contains((m as Map)['id'])) m,
        ];
        return c;
      }

      final p = await _open(tester, d, read: (_) async => self(), doors: doors.build(), door: 'account');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(_text('This is you'), findsWidgets);
      expect(find.textContaining('Tap ✕ to take one off your profile'), findsOneWidget);

      final cross = find.byKey(const ValueKey('profile-memory-dismiss-22'));
      expect(cross, findsOneWidget);
      off = {22};
      tester.widget<IconButton>(cross).onPressed!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(doors.calls, contains('profile:22:false'));
      expect(_text('Pottery afternoon'), findsNothing, reason: 'the card was read again');
      expect(find.text('Off your profile.'), findsOneWidget);

      off = {};
      tester.widget<SnackBarAction>(find.byType(SnackBarAction)).onPressed();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(doors.calls, contains('profile:22:true'));
      expect(_text('Pottery afternoon'), findsOneWidget);
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets("somebody else's card has no ✕ · ${d.name}", (tester) async {
      final p = await _open(tester, d, read: (_) async => _card('community'), doors: _Doors().build(), door: 'account');
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(find.byKey(const ValueKey('profile-memory-dismiss-21')), findsNothing);
      expect(find.textContaining('Tap ✕'), findsNothing);
    });

    // PERSON-MUTE: quiet on the card, and once muted it says what that means.
    testWidgets('mute and unmute from the card · ${d.name}', (tester) async {
      final doors = _Doors();
      var muted = false;
      final p = await _open(
        tester,
        d,
        read: (_) async => _card('community', canMessage: true, muted: muted),
        doors: doors.build(),
      );
      expect(p, isEmpty);

      final mute = _text('Mute Ana');
      await tester.ensureVisible(mute);
      await tester.pump();
      muted = true;
      tester.widget<TextButton>(find.ancestor(of: mute, matching: find.byWidgetPredicate((w) => w is TextButton)).first).onPressed!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(doors.calls, contains('mute:42:true'));
      expect(_text('Unmute Ana'), findsOneWidget);
      expect(find.textContaining('reaches you silently', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a card on a link guest · ${d.name}', (tester) async {
      final p = await _open(
        tester,
        d,
        memberKey: 'guest-7f3c',
        doors: _Doors().build(),
        read: (_) async => {
          'member_key': 'guest-7f3c',
          'name': 'Sam',
          'avatar': '',
          'pronouns': '',
          'handle': '',
          'socials': <String, dynamic>{},
          'events': <Map<String, dynamic>>[],
          'relationship': 'unavailable',
          'request_id': null,
          'can_message': false,
          'mutual_count': 0,
          'mutual_events': <Map<String, dynamic>>[],
        },
      );
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(
        _text(
          "They joined by link, so there's no profile here – just the name they gave.",
        ),
        findsOneWidget,
      );
      expect(_text('Add to community'), findsNothing);
      expect(_text('Message'), findsNothing);
      await _look(tester, 'link_guest', d);
    });

    testWidgets('a link guest looking at an account · ${d.name}', (
      tester,
    ) async {
      // No account on the device, so no doors — whatever the card says.
      final p = await _open(
        tester,
        d,
        doors: null,
        read: (_) async => {
          ..._card('unavailable'),
          'handle': '',
          'mutual_count': 0,
          'mutual_events': [],
        },
      );
      expect(p, isEmpty, reason: '\n${p.join('\n')}');
      expect(
        _text(
          'Sign in to Mimi to see more of who they are and add them to your community.',
        ),
        findsOneWidget,
      );
      expect(_text('Add to community'), findsNothing);
      await _look(tester, 'signed_out', d);
    });
  }

  testWidgets(
    'Add to community reads the card again and draws the server\'s answer',
    (tester) async {
      final doors = _Doors();
      var reads = 0;
      final p = await _open(
        tester,
        _devices.first,
        doors: doors.build(),
        read: (_) async {
          reads++;
          return doors.calls.contains('add:42')
              ? _card('requested', requestId: 3)
              : _card('none');
        },
      );
      expect(p, isEmpty);
      expect(reads, 1);

      await tester.tap(_text('Add to community'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(doors.calls, contains('add:42'));
      expect(reads, 2, reason: 'the card was not read again after the act');
      expect(_text('Requested'), findsOneWidget);
      expect(_text('Add to community'), findsNothing);
      // The funnel batches on a 10 s timer; let it fire.
      await tester.pump(const Duration(seconds: 11));
    },
  );

  testWidgets('a tile in events together opens that event', (tester) async {
    final doors = _Doors();
    await _open(
      tester,
      _devices.first,
      doors: doors.build(),
      read: (_) async => _card('community', canMessage: true),
    );
    final tile = _text("Ana's 30th on the rooftop");
    await tester.ensureVisible(tile);
    await tester.pump();
    await tester.tap(tile);
    await tester.pump();
    expect(doors.calls, contains('open:11'));
    await tester.pump(const Duration(seconds: 11));
  });
}
