// HOUSE-PALETTE-PLAN (owner, Sep 28 2026): the platform's own screens are
// neutral – white cards on a grey page – with dark mode as the ACCOUNT's
// switch; and everything inside an event keeps the event's theme, so the
// house's dark look must never reach into one.
//
// Each test holds one input still and flips the other: the account's switch
// on and off with the place fixed, and the place (a house route, an event, a
// route opened from an event, a sheet) with the switch fixed on – so a
// palette that is simply always dark, or never, cannot pass.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:autogenesis_frontend/adaptive_modal.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/theme/theme_provider.dart';
import 'package:autogenesis_frontend/widgets/mimi_ui.dart';

/// Records the palette a spot in the tree reads.
class _Probe extends StatelessWidget {
  const _Probe(this.tag);

  final String tag;

  static final seen = <String, HousePalette>{};

  @override
  Widget build(BuildContext context) {
    seen[tag] = context.house;
    return Text(tag);
  }
}

Widget _app(ThemeProvider theme, Widget home) => ChangeNotifierProvider<ThemeProvider>.value(
      value: theme,
      child: MaterialApp(
        navigatorObservers: [HouseRouteLedger.instance],
        home: home,
      ),
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _Probe.seen.clear();
  });

  test('the two looks are the drafts the owner chose', () {
    const l = HousePalette.light;
    expect(l.ground, const Color(0xFFF3F4F6));
    expect(l.card, const Color(0xFFFFFFFF));
    expect(l.hairline, const Color(0xFFE5E7EA));
    expect(l.text, const Color(0xFF14171B));
    expect(l.muted, const Color(0xFF666D74));
    expect(l.ink, const Color(0xFF2E7FA6));
    expect(l.dark, isFalse);
    const d = HousePalette.darkLook;
    expect(d.ground, const Color(0xFF0C0D0F));
    expect(d.card, const Color(0xFF17181B));
    expect(d.text, const Color(0xFFF5F6F7));
    expect(d.muted, const Color(0xFF9EA3AA));
    expect(d.ink, const Color(0xFF87CEEB));
    expect(d.cardShadow, isEmpty, reason: 'dark cards lift by their step off the page, not a shadow');
    expect(d.dark, isTrue);
    // The main button keeps its sky fill in both looks.
    expect(l.sky, MimiBrand.skyBlue);
    expect(d.sky, MimiBrand.skyBlue);
  });

  test('the kit constants are the light look (code with no context reads them)', () {
    expect(kMimiText, HousePalette.light.text);
    expect(kMimiMuted, HousePalette.light.muted);
    expect(kMimiFaint, HousePalette.light.faint);
    expect(kMimiHairline, HousePalette.light.hairline);
    expect(kMimiField, HousePalette.light.field);
    expect(kChromeButtonGround, HousePalette.light.circle);
  });

  testWidgets("a house screen follows the account's switch, and only it", (tester) async {
    final theme = ThemeProvider(darkMode: false);
    await tester.pumpWidget(_app(theme, const HouseScope(child: _Probe('home'))));
    expect(_Probe.seen['home']!.dark, isFalse, reason: 'an account that never set it is light');

    theme.setDarkMode(true);
    await tester.pump();
    expect(_Probe.seen['home']!.dark, isTrue);

    theme.setDarkMode(false);
    await tester.pump();
    expect(_Probe.seen['home']!.dark, isFalse);
  });

  testWidgets('with no account (no provider – a signed-out page) it is light', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: HouseScope(child: _Probe('signed-out'))));
    expect(_Probe.seen['signed-out']!.dark, isFalse);
  });

  testWidgets('the account being dark never reaches inside an event', (tester) async {
    final theme = ThemeProvider(darkMode: true);
    await tester.pumpWidget(_app(
      theme,
      const Column(children: [
        HouseScope(child: _Probe('house')),
        EventWallScope(child: HouseScope(child: _Probe('in-event'))),
      ]),
    ));
    expect(_Probe.seen['house']!.dark, isTrue);
    expect(_Probe.seen['in-event']!.dark, isFalse);
  });

  testWidgets('a route opened from inside an event is inside the event; one from the house is not', (tester) async {
    final theme = ThemeProvider(darkMode: true);
    late BuildContext houseCtx;
    await tester.pumpWidget(_app(
      theme,
      HouseScope(child: Builder(builder: (c) {
        houseCtx = c;
        return const _Probe('home');
      })),
    ));

    // From the house: a platform screen, dark.
    Navigator.of(houseCtx).push(MaterialPageRoute(builder: (_) => const HouseScope(child: _Probe('from-house'))));
    await tester.pumpAndSettle();
    expect(_Probe.seen['from-house']!.dark, isTrue);
    Navigator.of(houseCtx).pop();
    await tester.pumpAndSettle();

    // An event, and the You screen opened from its profile door.
    late BuildContext eventCtx;
    Navigator.of(houseCtx).push(MaterialPageRoute(
      builder: (_) => EventWallScope(child: Builder(builder: (c) {
        eventCtx = c;
        return const Text('event');
      })),
    ));
    await tester.pumpAndSettle();
    Navigator.of(eventCtx).push(MaterialPageRoute(builder: (_) => const HouseScope(child: _Probe('from-event'))));
    await tester.pumpAndSettle();
    expect(_Probe.seen['from-event']!.dark, isFalse, reason: 'opened from inside an event');

    // Leaving the event, the same kind of route from the house is dark again.
    Navigator.of(eventCtx).pop();
    await tester.pumpAndSettle();
    Navigator.of(houseCtx).pop();
    await tester.pumpAndSettle();
    Navigator.of(houseCtx).push(MaterialPageRoute(builder: (_) => const HouseScope(child: _Probe('again'))));
    await tester.pumpAndSettle();
    expect(_Probe.seen['again']!.dark, isTrue);
  });

  for (final wide in [false, true]) {
    testWidgets('a sheet opened from a dark house screen keeps the look (${wide ? 'side panel' : 'bottom sheet'})', (tester) async {
      tester.view.physicalSize = wide ? const Size(1400, 900) : const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final theme = ThemeProvider(darkMode: true);
      late BuildContext houseCtx;
      await tester.pumpWidget(_app(
        theme,
        Scaffold(
          body: HouseScope(child: Builder(builder: (c) {
            houseCtx = c;
            return const SizedBox.expand();
          })),
        ),
      ));
      showAdaptiveSheet<void>(
        context: houseCtx,
        wideMode: AdaptiveWideMode.sidePanel,
        builder: (_) => const _Probe('sheet'),
      );
      await tester.pumpAndSettle();
      expect(_Probe.seen['sheet']!.dark, isTrue);
    });
  }

  testWidgets('a platform piece opened inside an event wears the event, not the house', (tester) async {
    final t = DesignTokens.fallback(Brightness.dark);
    final theme = ThemeProvider(darkMode: false);
    await tester.pumpWidget(_app(
      theme,
      EventWallScope(
        child: HouseColors(
          palette: HousePalette.fromEvent(t),
          // A house scope inside (MimiPanelTheme, a MimiScreen) keeps it.
          child: const HouseScope(child: _Probe('dm')),
        ),
      ),
    ));
    final p = _Probe.seen['dm']!;
    expect(p.ground, t.surface);
    expect(p.text, t.textStrong);
    expect(p.sky, t.accent, reason: "the main button wears the event's accent");
    expect(p.dark, isTrue, reason: 'this event is dark, whatever the account says');
  });

  testWidgets('a round button on the page is the white pill; on a card, the grey circle', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          MimiCircleButton(key: const ValueKey('page'), icon: Icons.add, tooltip: 'page', onPressed: () {}),
          MimiCircleButton(key: const ValueKey('card'), icon: Icons.add, tooltip: 'card', onCard: true, onPressed: () {}),
        ]),
      ),
    ));
    Color ground(String k) {
      final b = tester.widget<IconButton>(find.descendant(of: find.byKey(ValueKey(k)), matching: find.byType(IconButton)));
      return b.style!.backgroundColor!.resolve({})!;
    }

    expect(ground('page'), HousePalette.light.pill);
    expect(ground('card'), HousePalette.light.circle);
    // The fault the drafts showed: the grey circle all but vanishes on the page.
    expect(HousePalette.light.circle, isNot(HousePalette.light.pill));
  });

  // THE SCOPE COMES FROM ABOVE (owner's screenshots, Sep 28 2026): New
  // event's describe box stayed white in dark mode, and the home's avatar
  // light, because each screen read its colours – and opened its dialogs –
  // from a spot above its own house scope. A platform screen is opened
  // already inside one: the route wraps it, and the home is wrapped in main.
  test('every platform screen is opened inside the house scope', () {
    const screens = [
      'CreateAppDialog', 'MemoriesScreen', 'YouScreen', 'AlbumScreen', 'SeriesRoundsScreen',
      'MemoryScreen', 'PublicPageCustomizeScreen', 'MimiScreen', 'HomeScreen',
    ];
    // A route's builder building one of them, scoped or not.
    final opened = RegExp(r'builder: \(\w*\) =>\s*(HouseScope\(child:\s*)?(?:home\.)?(' + screens.join('|') + r')\(');
    final bare = <String>[];
    var seen = 0;
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final s = f.readAsStringSync();
      for (final m in opened.allMatches(s)) {
        seen++;
        if (m.group(1) == null) bare.add('${f.path}: ${m.group(0)}');
      }
    }
    expect(seen, greaterThan(5), reason: 'the scan found the screens');
    expect(bare, isEmpty, reason: 'open it as HouseScope(child: Screen(...)) so its own reads and dialogs take the look');
  });

  testWidgets('a platform screen draws on the ground of its look', (tester) async {
    for (final dark in [false, true]) {
      await tester.pumpWidget(_app(
        ThemeProvider(darkMode: dark),
        const MimiScreen(title: 'Memories', body: SizedBox()),
      ));
      await tester.pump();
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, dark ? HousePalette.darkLook.ground : HousePalette.light.ground);
    }
  });
}
