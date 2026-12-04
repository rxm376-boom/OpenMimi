// SAVED LOOKS ON EVERY DEVICE (Sep 17 2026).
//
// The host's own looks, drawn where a host styles an event (Make it yours'
// Look page – ONE-PANEL-PLAN §2) and where they are managed (Profile
// settings), in real
// fonts at 390 wide at 1x and at iOS's 3.1x, and at a desktop width. Each test
// fails on any exception or overflow AND proves it reached its state by
// finding that state's own words.
//
// It pins the rules: the saved group comes FIRST in the strip with the
// new-events mark on the default, is absent (not an empty state) when there
// are none, a co-host sees their OWN (UX-AUDIT-12 – each host their own, as
// the Colors & fonts sheet this page absorbed had it), a tap applies through
// apply_look with the panel's door, Save sends the theme the event wears now,
// and the menu's three actions reach the account channel. The Ask Mimi card is
// in ask_mimi_cards_test.dart.
//
// RENDER-AND-LOOK: `RENDER=1 flutter test test/saved_looks_test.dart
// --update-goldens` draws test/goldens/saved_looks_*.png.

import 'support/backend_source.dart';
import 'dart:convert';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/mimi_panel_theme.dart';
import 'package:autogenesis_frontend/widgets/saved_looks.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/make_it_yours/panel_look.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_user_channel.dart';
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

final Map _themes =
    jsonDecode(File('test/support/template_themes.json').readAsStringSync())
        as Map;

Map<String, dynamic> _page() {
  final ast =
      ((jsonDecode(
                    File(
                      '$backendSourceRoot/priv/templates/potluck.json',
                    ).readAsStringSync(),
                  )
                  as Map)['ast']
              as Map)
          .cast<String, dynamic>();
  ast['theme'] = Map<String, dynamic>.from(
    (_themes['templates'] as Map)['potluck'] as Map,
  );
  return ast;
}

Map<String, dynamic> _vibe(String id) =>
    Map<String, dynamic>.from((_themes['vibes'] as Map)[id] as Map);

/// The build channel as the dock reads it: a real page, the presets, and an
/// apply_look that records its door.
class _DockSvc extends BuildChannelService {
  _DockSvc({required bool owner})
    : super(socketClient: SocketClient.guest('looks'), buildId: 7) {
    isOwner = owner;
  }

  final page = _page();
  final applied = <String>[];
  bool stage = false;

  @override
  Map<String, dynamic>? get ast => page;

  @override
  Map<String, dynamic> get state =>
      (page['state'] as Map?)?.cast<String, dynamic>() ?? const {};

  @override
  Map<String, dynamic>? get artwork => {
    'variant': 'ground',
    'cover_image': null,
  };

  @override
  Future<List<Map<String, dynamic>>> listVibes() async {
    final vibes = _themes['vibes'] as Map;
    vibesSuggested = vibes.keys.take(4).map((k) => '$k').toList();
    return [
      for (final e in vibes.entries.take(6))
        {'id': '${e.key}', 'theme': Map<String, dynamic>.from(e.value as Map)},
    ];
  }

  @override
  Future<({Map<String, dynamic>? theme, bool staged, bool waiting, String? error})> applyLook(
    int lookId, {
    required String door,
  }) async {
    applied.add('$lookId:$door');
    return (theme: null, staged: stage, waiting: false, error: null);
  }
}

List<Map<String, dynamic>> _twoLooks() => [
  {
    'id': 1,
    'name': 'Supper club brand',
    'theme': _vibe('bankers-classic'),
    'default': true,
  },
  {
    'id': 2,
    'name': 'Summer',
    'theme': _vibe('bubblegum-pop'),
    'default': false,
  },
];

Future<List<String>> _pump(WidgetTester tester, _Device d, Widget child) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = d.size;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      // The text size wraps the NAVIGATOR, so dialogs and menus get it too.
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(
          ctx,
        ).copyWith(textScaler: TextScaler.linear(d.textScale)),
        child: nav!,
      ),
      home: Scaffold(body: SafeArea(child: child)),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return _drain(tester);
}

List<String> _drain(WidgetTester tester) {
  final out = <String>[];
  Object? ex;
  while ((ex = tester.takeException()) != null) {
    out.add('$ex'.split('\n').first);
  }
  return out;
}

Future<void> _tapAndSettle(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// Past the snackbar's cap AND its closing animation: a snackbar still
/// sliding out sits over the dock and takes the next tap.
Future<void> _snackGone(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 6));
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

/// The name prompt's own field (the dock has others behind it).
final _promptField = find.descendant(
  of: find.byType(AlertDialog),
  matching: find.byType(TextField),
);

/// Where [f] sits along the strip's CONTENT, not the screen: the strip is
/// lazy and scrolls, so two tiles far apart are never on screen together at
/// a large text size.
double _alongStrip(WidgetTester tester, Finder f) {
  final scrollable = find
      .descendant(of: find.byType(LookStrip), matching: find.byType(Scrollable))
      .first;
  final pixels = tester.state<ScrollableState>(scrollable).position.pixels;
  return tester.getTopLeft(f).dx + pixels;
}

Future<void> _look(WidgetTester tester, String name, _Device d) async {
  if (Platform.environment['RENDER'] != '1') return;
  await expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/saved_looks_${name}_${d.name}.png'),
  );
}

/// Make it yours' Look page, as the panel draws it: a page of the panel's own
/// stack, in the event's palette.
Widget _dock(_DockSvc svc, FakeUserChannel user) {
  final t = DesignTokens.fromThemeBlock(
    svc.page['theme'] as Map<String, dynamic>,
    Brightness.light,
  );
  return EventPanelEmbed(
    tokens: t,
    close: ([_]) {},
    root: (_) => EventPanelPage(
      title: 'Look',
      child: PanelLook(
        svc: svc,
        looks: user,
        mergedState: svc.state,
        onPickPhoto: () async => null,
      ),
    ),
  );
}

/// The dock's look strip in view. The STRIP, not only the Save door under it:
/// at 3.1x the strip is taller than the room above Save, and bringing Save in
/// left the strip's middle under the dock's header – where a drag meant for
/// the strip lands on the header instead (Make it yours' order, Sep 26 2026,
/// put the look near the top of the panel).
Future<void> _toStrip(WidgetTester tester) async {
  final save = find.text('Save this look');
  expect(save, findsOneWidget, reason: 'the look section drew its Save door');
  await tester.ensureVisible(find.byType(LookStrip).first);
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });
  tearDown(() => FunnelClient.instance.detach());

  for (final d in _devices) {
    testWidgets(
      'look page · your looks first, default marked, tap applies · ${d.name}',
      (tester) async {
        final svc = _DockSvc(owner: true);
        final user = FakeUserChannel()..lookList = _twoLooks();
        final p = await _pump(tester, d, _dock(svc, user));
        await _toStrip(tester);

        expect(find.text('Your looks'), findsOneWidget);
        expect(find.text('Supper club brand'), findsOneWidget);
        expect(
          find.text(kLookDefaultMark),
          findsOneWidget,
          reason: 'only the default carries the mark',
        );
        expect(user.lookCalls, contains('list_looks'));
        expect(p, isEmpty, reason: p.join('\n'));
        await _look(tester, 'dock', d);

        // FIRST: both saved tiles sit before the presets group, in the
        // server's order.
        final one = _alongStrip(
          tester,
          find.byKey(const ValueKey('saved-look-1')),
        );
        final two = _alongStrip(
          tester,
          find.byKey(const ValueKey('saved-look-2')),
        );
        expect(one, lessThan(two), reason: "the server's order");
        final strip = find
            .descendant(
              of: find.byType(LookStrip),
              matching: find.byType(Scrollable),
            )
            .first;
        for (
          var i = 0;
          i < 20 && find.text('More looks').evaluate().isEmpty;
          i++
        ) {
          await tester.drag(strip, const Offset(-150, 0), warnIfMissed: false);
          await tester.pump();
        }
        expect(two, lessThan(_alongStrip(tester, find.text('More looks'))));
        await tester.fling(
          strip,
          const Offset(3000, 0),
          3000,
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();

        await _tapAndSettle(tester, find.text('Summer'));
        expect(svc.applied, ['2:make_it_yours']);
        expect(_drain(tester), isEmpty);
      },
    );

    testWidgets(
      'look page · no saved looks: no group, Save is the door · ${d.name}',
      (tester) async {
        final svc = _DockSvc(owner: true);
        final user = FakeUserChannel();
        final p = await _pump(tester, d, _dock(svc, user));
        await _toStrip(tester);

        expect(find.text('Your looks'), findsNothing);
        expect(find.text('More looks'), findsNothing);
        expect(find.byKey(const ValueKey('saved-look-1')), findsNothing);
        expect(p, isEmpty, reason: p.join('\n'));
        await _look(tester, 'dock_empty', d);
      },
    );

    testWidgets(
      'look page · save sends the theme the event wears now · ${d.name}',
      (tester) async {
        final svc = _DockSvc(owner: true);
        final user = FakeUserChannel()..lookList = _twoLooks();
        await _pump(tester, d, _dock(svc, user));
        await _toStrip(tester);

        await _tapAndSettle(tester, find.text('Save this look'));
        expect(
          find.text('My look'),
          findsOneWidget,
          reason: 'the prompt is prefilled',
        );
        await _look(tester, 'save_prompt', d);
        await _tapAndSettle(tester, find.widgetWithText(FilledButton, 'Save'));

        expect(user.lookCalls, contains('save_look:My look:make_it_yours'));
        expect(user.lastSavedTheme, svc.page['theme']);
        expect(find.text(kLookSavedMessage), findsOneWidget);
        // The new look is FIRST.
        expect(
          tester.getTopLeft(find.byKey(const ValueKey('saved-look-900'))).dx,
          lessThan(
            tester.getTopLeft(find.byKey(const ValueKey('saved-look-1'))).dx,
          ),
        );
        expect(_drain(tester), isEmpty);
        await _snackGone(tester);
        FunnelClient.instance.detach();
      },
    );

    testWidgets(
      'look page · the menu renames, sets the default and deletes · ${d.name}',
      (tester) async {
        final svc = _DockSvc(owner: true);
        final user = FakeUserChannel()..lookList = _twoLooks();
        await _pump(tester, d, _dock(svc, user));
        await _toStrip(tester);

        // "…" for a mouse, a keyboard, a screen reader.
        await _tapAndSettle(tester, find.byTooltip('Options for Summer'));
        expect(find.text('Rename'), findsOneWidget);
        expect(find.text('Use on new events'), findsOneWidget);
        expect(find.text('Delete'), findsOneWidget);
        await _look(tester, 'menu', d);
        await _tapAndSettle(tester, find.text('Rename'));
        await tester.enterText(_promptField, 'Summer 2027');
        await _tapAndSettle(
          tester,
          find.widgetWithText(FilledButton, 'Rename'),
        );
        expect(user.lookCalls.last, 'rename_look:2:Summer 2027');
        expect(find.text('Summer 2027'), findsOneWidget);

        await _tapAndSettle(tester, find.byTooltip('Options for Summer 2027'));
        await _tapAndSettle(tester, find.text('Use on new events'));
        expect(user.lookCalls.last, 'set_default_look:2');
        await _snackGone(tester);

        // Long-press opens the same menu; the default now says so.
        await tester.ensureVisible(find.byKey(const ValueKey('saved-look-2')));
        await tester.pump();
        await tester.longPress(find.text('Summer 2027'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Stop using on new events'), findsOneWidget);
        await _tapAndSettle(tester, find.text('Stop using on new events'));
        expect(user.lookCalls.last, 'set_default_look:null');
        await _snackGone(tester);

        await _tapAndSettle(
          tester,
          find.byTooltip('Options for Supper club brand'),
        );
        await _tapAndSettle(tester, find.text('Delete'));
        expect(find.text('Delete “Supper club brand”?'), findsOneWidget);
        await _look(tester, 'delete_confirm', d);
        await _tapAndSettle(
          tester,
          find.widgetWithText(FilledButton, 'Delete'),
        );
        expect(user.lookCalls.last, 'delete_look:1');
        expect(find.byKey(const ValueKey('saved-look-1')), findsNothing);
        expect(_drain(tester), isEmpty);
        await _snackGone(tester);
        FunnelClient.instance.detach();
      },
    );

    testWidgets(
      'look page · a co-host has their own saved looks and Save · ${d.name}',
      (tester) async {
        final svc = _DockSvc(owner: false);
        final user = FakeUserChannel()..lookList = _twoLooks();
        final p = await _pump(tester, d, _dock(svc, user));
        await _toStrip(tester);

        expect(find.text('Looks'), findsOneWidget, reason: 'the look section drew');
        expect(find.text('Save this look'), findsOneWidget);
        expect(find.text('Your looks'), findsOneWidget, reason: "the co-host's own, from their account");
        expect(user.lookCalls, contains('list_looks'));
        expect(p, isEmpty, reason: p.join('\n'));
      },
    );

    testWidgets('profile settings · your looks rows · ${d.name}', (
      tester,
    ) async {
      final user = FakeUserChannel()..lookList = _twoLooks();
      final p = await _pump(
        tester,
        d,
        MimiPanelTheme(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SavedLooksCard(looks: user),
          ),
        ),
      );
      expect(find.text('Your looks'), findsOneWidget);
      expect(find.text('Supper club brand'), findsOneWidget);
      expect(
        find.text('Libre Baskerville'),
        findsOneWidget,
        reason: "the look's font, by name",
      );
      expect(find.text('Use on new events'), findsNWidgets(2));
      expect(p, isEmpty, reason: p.join('\n'));
      await _look(tester, 'profile', d);

      // The switch on the second row makes it the (only) default.
      await _tapAndSettle(tester, find.byType(Switch).last);
      expect(user.lookCalls.last, 'set_default_look:2');
      expect([for (final l in user.lookList) l['default']], [false, true]);
      await _snackGone(tester);

      await _tapAndSettle(tester, find.byTooltip('Rename Supper club brand'));
      await tester.enterText(_promptField, 'House style');
      await _tapAndSettle(tester, find.widgetWithText(FilledButton, 'Rename'));
      expect(user.lookCalls.last, 'rename_look:1:House style');

      await _tapAndSettle(tester, find.byTooltip('Delete Summer'));
      await _tapAndSettle(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(user.lookCalls.last, 'delete_look:2');
      expect(find.text('Summer'), findsNothing);
      expect(_drain(tester), isEmpty);
    });

    testWidgets('profile settings · empty says where to save one · ${d.name}', (
      tester,
    ) async {
      final user = FakeUserChannel();
      final p = await _pump(
        tester,
        d,
        MimiPanelTheme(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SavedLooksCard(looks: user),
          ),
        ),
      );
      expect(find.text('Style an event, then Save this look.'), findsOneWidget);
      expect(p, isEmpty, reason: p.join('\n'));
      await _look(tester, 'profile_empty', d);
    });
  }
}
