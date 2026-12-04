// BRAND AND SIZE (owner, Sep 22 2026).
//
//   * COLOURS OUT OF A PICTURE — exact ones, the backdrop set aside, and a
//     light mark on a see-through background recognised as made for dark
//     pages. A one-colour pick always carries a second colour, because a blank
//     second colour is dropped by the theme validator and the old one stays.
//   * THE RENDERER — a picture takes a share of the column; the host's logo
//     binding draws the version for the page's background, sets the wrong one
//     on a plate, shows nothing to a guest when there is no logo, and offers
//     the owner "Add your logo" — its own upload, not the generic owner-fact
//     chip that sends the host to their profile.
//   * THE DOORS — "Your brand" and "From a picture…" in the colour controls,
//     the Brand card in Profile settings on every device, and the style
//     sheet's new SIZE row writing through set_style.
//
// Each rule is paired with its mirror.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:autogenesis_frontend/models/user_profile.dart';
import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/widgets/brand_kit.dart';
import 'package:autogenesis_frontend/widgets/photo_colour.dart' show hexOf;
import 'package:autogenesis_frontend/widgets/theme_token_controls.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

// ── pixels ────────────────────────────────────────────────────────────────────

const _navy = [0x1E, 0x3A, 0x8A];
const _orange = [0xF5, 0x9E, 0x0B];

/// A [w]×[h] picture filled with [ground] (null = see-through), with a navy
/// block covering most of the middle and a smaller orange one.
List<int> _logo(int w, int h, {List<int>? ground, List<int> ink = _navy}) {
  final px = <int>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final inNavy = x >= w * 0.2 && x < w * 0.6 && y >= h * 0.25 && y < h * 0.75;
      final inOrange = x >= w * 0.7 && x < w * 0.85 && y >= h * 0.4 && y < h * 0.6;
      if (inNavy) {
        px.addAll([...ink, 255]);
      } else if (inOrange) {
        px.addAll([..._orange, 255]);
      } else if (ground != null) {
        px.addAll([...ground, 255]);
      } else {
        px.addAll([0, 0, 0, 0]);
      }
    }
  }
  return px;
}

String _hex(List<int> c) => hexOf(Color.fromARGB(255, c[0], c[1], c[2]));

// ── renderer ──────────────────────────────────────────────────────────────────

Map<String, dynamic> _page(Map<String, dynamic> node) => {
  'initial_screen': 'home',
  'state': <String, dynamic>{},
  'actions': <String, dynamic>{},
  'screens': {
    'home': {
      'type': 'Page',
      // Inside a Section, as every real event page is: a Section's children
      // are the blocks that get edit chrome.
      'children': [
        {
          'nid': 's1',
          'type': 'Section',
          'title': 'Pictures',
          'children': [
            {'nid': 'n1', ...node},
          ],
        },
      ],
    },
  },
};

Future<void> _render(
  WidgetTester tester,
  Map<String, dynamic> node, {
  bool owner = false,
  bool editing = false,
  Brightness brightness = Brightness.light,
  Map<String, dynamic> logo = const {},
  void Function(String, dynamic)? onAction,
  void Function(String op, List<Object> path, String type, [Map<String, dynamic>? props])? onNodeOp,
  Size size = const Size(390, 844),
  List<String> brandColours = const [],
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: _page(node),
            state: {
              r'$state': <String, dynamic>{},
              r'$local': {'__screen__': 'home'},
              r'$context': {'caller_id': 'tester', 'is_owner': owner, 'is_host': owner},
              r'$profile': {'owner': logo},
            },
            tokens: DesignTokens.fromThemeBlock(null, brightness),
            editing: editing,
            onAction: onAction ?? (_, _) {},
            onNodeOp: onNodeOp,
            brandColours: brandColours,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

const _logoNode = {
  'type': 'Image',
  'src': r'$profile.owner.logo',
  'src_dark': r'$profile.owner.logo_dark',
  'fit': 'contain',
  'width': 'small',
  'align': 'center',
};

String? _drawnUrl(WidgetTester tester) {
  final f = find.byType(CachedNetworkImage);
  if (f.evaluate().isEmpty) return null;
  return tester.widget<CachedNetworkImage>(f.first).imageUrl;
}

bool _onPlate(WidgetTester tester, Color plate) => find
    .byWidgetPredicate(
      (w) => w is DecoratedBox && w.decoration is BoxDecoration && (w.decoration as BoxDecoration).color == plate,
    )
    .evaluate()
    .isNotEmpty;

// ── devices ───────────────────────────────────────────────────────────────────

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

List<String> _drain(WidgetTester tester) {
  final out = <String>[];
  Object? ex;
  while ((ex = tester.takeException()) != null) {
    out.add('$ex'.split('\n').first);
  }
  return out;
}

Future<List<String>> _pumpOn(WidgetTester tester, _Device d, Widget child) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = d.size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(d.textScale)),
        child: nav!,
      ),
      home: Scaffold(body: SafeArea(child: SingleChildScrollView(child: child))),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return _drain(tester);
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });
  tearDown(() => FunnelClient.instance.detach());

  group('colours out of a picture', () {
    test('a logo on white: its own exact colours, the white backdrop set aside', () {
      final found = brandPaletteFromPixels(_logo(80, 40, ground: const [255, 255, 255]), 80, 40);
      expect(found.map(hexOf).toList(), [_hex(_navy), _hex(_orange)]);
    });

    test('a logo on a see-through background reads the same', () {
      final found = brandPaletteFromPixels(_logo(80, 40), 80, 40);
      expect(found.map(hexOf).toList(), [_hex(_navy), _hex(_orange)]);
    });

    // WALK-LOG journey 7 (owner, Sep 24 2026): a coloured ground is part of
    // the brand – offered, and the host removes it in one tap if not. Only
    // white/light-grey paper is set aside.
    test('a coloured backdrop is OFFERED, with the mark', () {
      final found = brandPaletteFromPixels(_logo(80, 40, ground: const [0x10, 0x80, 0x40]), 80, 40);
      expect(found.map(hexOf), contains(_hex(const [0x10, 0x80, 0x40])));
      expect(found.map(hexOf), contains(_hex(_navy)));
    });

    test('a navy badge with gold letters is navy and gold – not the shades between them', () {
      const gold = [0xF5, 0xB7, 0x00];
      // Navy everywhere; a gold block with a two-pixel soft edge of blends.
      const w = 120, h = 60;
      final px = <int>[];
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final dx = x < 40 ? 40 - x : (x >= 80 ? x - 79 : 0);
          final dy = y < 20 ? 20 - y : (y >= 40 ? y - 39 : 0);
          final d = math.max(dx, dy);
          final t = d == 0 ? 1.0 : (d == 1 ? 0.66 : (d == 2 ? 0.33 : 0.0));
          px.addAll([
            for (var k = 0; k < 3; k++) (_navy[k] + (gold[k] - _navy[k]) * t).round(),
            255,
          ]);
        }
      }
      final found = brandPaletteFromPixels(px, w, h).map(hexOf).toList();
      expect(found.take(2).toSet(), {_hex(_navy), _hex(gold)});
      expect(found.length, 2, reason: 'no in-between shades: $found');
    });

    test('white paper is still set aside', () {
      final found = brandPaletteFromPixels(_logo(80, 40, ground: const [0xF4, 0xF4, 0xF4]), 80, 40);
      expect(found.map(hexOf), isNot(contains(_hex(const [0xF4, 0xF4, 0xF4]))));
    });

    test('nothing to read is nothing, never a guess', () {
      expect(brandPaletteFromPixels(List.filled(40 * 20 * 4, 0), 40, 20), isEmpty);
      expect(brandPaletteFromPixels(const [], 0, 0), isEmpty);
    });

    test('a light mark on a see-through background is made for dark pages', () {
      expect(isLightMark(_logo(80, 40, ink: const [250, 250, 250])), isTrue);
      // Mirrors: a dark mark, and a light mark with its own background.
      expect(isLightMark(_logo(80, 40)), isFalse);
      expect(isLightMark(_logo(80, 40, ground: const [0, 0, 0], ink: const [250, 250, 250])), isFalse);
    });

    test('one colour always carries a second, so an old second colour cannot stay', () {
      final one = brandThemePartial(const ['#1E3A8A']);
      expect(one['accent'], '#1E3A8A');
      expect(one['accent2'], matches(RegExp(r'^#[0-9A-F]{6}$')));
      expect(one['accent2'], isNot('#1E3A8A'));
      expect(brandThemePartial(const ['#1E3A8A', '#F59E0B']), {'accent': '#1E3A8A', 'accent2': '#F59E0B'});
    });
  });

  group('the colour-pair picker', () {
    testWidgets('it suggests the picture\'s colours and fills a second one when left empty', (tester) async {
      List<String>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async => result = await showColourPairPicker(
                ctx,
                found: [Color.fromARGB(255, _navy[0], _navy[1], _navy[2])],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Main'), findsOneWidget);
      expect(find.text('Matched for you'), findsOneWidget);
      await tester.tap(find.text('Use these'));
      await tester.pumpAndSettle();
      expect(result, hasLength(2));
      expect(result!.first, _hex(_navy));
      expect(result![1], isNot(_hex(_navy)));
    });
  });

  group('the renderer', () {
    testWidgets('a small picture is a third of the column, centred', (tester) async {
      await _render(tester, {'type': 'Image', 'src': 'https://x.test/a.png', 'width': 'small', 'align': 'center'});
      final box = tester.widget<FractionallySizedBox>(find.byType(FractionallySizedBox).first);
      expect(box.widthFactor, closeTo(1 / 3, 0.001));
      final align = tester.widget<Align>(
        find.ancestor(of: find.byType(FractionallySizedBox).first, matching: find.byType(Align)).first,
      );
      expect(align.alignment, Alignment.center);
    });

    testWidgets('mirror: a picture with no size fills the column as it always did', (tester) async {
      await _render(tester, {'type': 'Image', 'src': 'https://x.test/a.png'});
      expect(find.byType(FractionallySizedBox), findsNothing);
    });

    testWidgets('the logo draws the version made for the page', (tester) async {
      const both = {'logo': 'https://x.test/light.png', 'logo_dark': 'https://x.test/dark.png'};
      await _render(tester, _logoNode, logo: both);
      expect(_drawnUrl(tester), contains('light.png'));
      await _render(tester, _logoNode, logo: both, brightness: Brightness.dark);
      expect(_drawnUrl(tester), contains('dark.png'));
      expect(_onPlate(tester, const Color(0xFFFFFFFF)), isFalse);
    });

    testWidgets('only the light version on a dark page: it goes on a light plate', (tester) async {
      await _render(
        tester,
        _logoNode,
        logo: const {'logo': 'https://x.test/light.png', 'logo_dark': ''},
        brightness: Brightness.dark,
      );
      expect(_drawnUrl(tester), contains('light.png'));
      expect(_onPlate(tester, const Color(0xFFFFFFFF)), isTrue);
    });

    testWidgets('no logo: a guest sees nothing at all', (tester) async {
      await _render(tester, _logoNode, logo: const {'logo': '', 'logo_dark': ''});
      expect(find.text('Add your logo'), findsNothing);
      expect(find.byType(CachedNetworkImage), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no logo: the owner editing gets "Add your logo", which asks the event', (tester) async {
      final actions = <String>[];
      await _render(
        tester,
        _logoNode,
        owner: true,
        editing: true,
        logo: const {'logo': '', 'logo_dark': ''},
        onAction: (id, _) => actions.add(id),
        onNodeOp: (_, _, _, [_]) {},
      );
      expect(find.text('Add your logo'), findsOneWidget);
      await tester.tap(find.text('Add your logo'), warnIfMissed: false);
      await tester.pump();
      // The tile may first select the block (touch edit mode); a second tap
      // reaches the tile itself.
      if (actions.isEmpty) {
        await tester.tap(find.text('Add your logo'), warnIfMissed: false);
        await tester.pump();
      }
      expect(actions, contains('__brand_logo__'));
      // Mirror: never the generic owner-fact chip, which leaves the event.
      expect(actions, isNot(contains('__open_profile_settings__')));
    });

    testWidgets('no logo: the owner viewing the event sees the tile too', (tester) async {
      await _render(tester, _logoNode, owner: true, logo: const {'logo': '', 'logo_dark': ''});
      expect(find.text('Add your logo'), findsOneWidget);
    });
  });

  group('the style sheet', () {
    testWidgets('a picture\'s SIZE row writes width through set_style', (tester) async {
      final ops = <(String, Map<String, dynamic>?)>[];
      await _render(
        tester,
        {'type': 'Image', 'src': 'https://x.test/a.png', 'aspect': 'wide'},
        owner: true,
        editing: true,
        onNodeOp: (op, _, _, [props]) => ops.add((op, props)),
      );
      // Touch edit mode: select the block, then its Style op.
      await tester.tap(find.byType(CachedNetworkImage).first, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final style = find.byTooltip('Style picture');
      expect(style, findsWidgets, reason: 'the docked toolbar offered Style');
      await tester.tap(style.first, warnIfMissed: false);
      await tester.pumpAndSettle();

      for (final row in ['SIZE', 'FIT', 'CORNERS']) {
        expect(find.text(row), findsOneWidget, reason: '$row row drawn');
      }
      // PLACEMENT only once the picture is narrower than the column.
      expect(find.text('PLACEMENT'), findsNothing);

      await tester.ensureVisible(find.text('Small'));
      await tester.tap(find.text('Small'));
      await tester.pumpAndSettle();
      expect(ops.any((o) => o.$1 == 'set_style' && o.$2?['width'] == 'small'), isTrue);
      expect(find.text('PLACEMENT'), findsOneWidget);
      expect(_drain(tester), isEmpty);
    });
  });

  group('an SVG logo', () {
    testWidgets('is drawn into a PNG on the device, and its colours read like any logo', (tester) async {
      const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="120" height="60">'
          '<rect x="10" y="10" width="70" height="40" fill="#1E3A8A"/>'
          '<circle cx="100" cy="30" r="12" fill="#F59E0B"/></svg>';
      final png = await tester.runAsync(() => svgToPng(utf8.encode(svg)));
      expect(png, isNotNull);
      // A PNG, the only kind of picture the platform stores for a logo.
      expect(png!.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
      final found = await tester.runAsync(() => paletteFromBytes(png));
      expect(found!.map(hexOf), contains('#1E3A8A'));
      expect(found.map(hexOf), contains('#F59E0B'));
    });

    testWidgets('mirror: a file that is not an SVG it can draw is nothing, not a crash', (tester) async {
      final png = await tester.runAsync(() => svgToPng(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"></svg>')));
      expect(png, isNull);
      final junk = await tester.runAsync(() => svgToPng(utf8.encode('not a picture at all')));
      expect(junk, isNull);
    });
  });

  group('a block\'s own colours', () {
    testWidgets('the owner\'s brand colours lead the swatches, and a tap colours the block', (tester) async {
      final ops = <Map<String, dynamic>?>[];
      await _render(
        tester,
        {'type': 'Heading', 'content': 'Welcome in', 'level': 2},
        owner: true,
        editing: true,
        brandColours: const ['#112233', '#445566'],
        onNodeOp: (op, _, _, [props]) {
          if (op == 'set_style') ops.add(props);
        },
      );
      await tester.tap(find.text('Welcome in'), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip('Style heading').first, warnIfMissed: false);
      await tester.pumpAndSettle();

      final brand = find.byTooltip('Your brand');
      expect(brand, findsNWidgets(2));
      await tester.tap(brand.first);
      await tester.pumpAndSettle();
      expect(ops.last?['accent'], '#112233');
    });

    testWidgets('mirror: no brand, no brand swatches', (tester) async {
      await _render(
        tester,
        {'type': 'Heading', 'content': 'Welcome in', 'level': 2},
        owner: true,
        editing: true,
        onNodeOp: (_, _, _, [_]) {},
      );
      await tester.tap(find.text('Welcome in'), warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byTooltip('Style heading').first, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('ACCENT COLOR'), findsOneWidget);
      expect(find.byTooltip('Your brand'), findsNothing);
    });
  });

  group('the colour controls', () {
    testWidgets('"Your brand" puts both colours on in one tap; mirror: no brand, no chip', (tester) async {
      final changes = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ThemeTokenControls(
                theme: const {'accent': '#4F46E5'},
                onChange: changes.add,
                rows: const ['accent'],
                brandColours: const ['#112233', '#445566'],
              ),
            ),
          ),
        ),
      );
      expect(find.text('From a picture…'), findsOneWidget);
      await tester.tap(find.text('Your brand'));
      await tester.pump();
      expect(changes.single, {'accent': '#112233', 'accent2': '#445566'});

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ThemeTokenControls(theme: const {}, onChange: (_) {}, rows: const ['accent']),
          ),
        ),
      );
      expect(find.text('Your brand'), findsNothing);
      expect(find.text('From a picture…'), findsOneWidget);
    });
  });

  group('the Brand card', () {
    for (final d in _devices) {
      testWidgets('empty, then set up · ${d.name}', (tester) async {
        final svc = FakeUserChannel()..profile = UserProfile(id: 1, email: 'host@example.com');
        var problems = await _pumpOn(tester, d, BrandCard(svc: svc));
        expect(problems, isEmpty, reason: problems.join('\n'));
        expect(find.text('Your brand'), findsOneWidget);
        expect(find.text('Add your logo'), findsOneWidget);
        expect(find.text('Choose colours'), findsOneWidget);
        expect(find.text('Start new events in these colours'), findsNothing);

        svc.profile = UserProfile(
          id: 1,
          email: 'host@example.com',
          brand: const {
            'logo': 'https://x.test/logo.png',
            'colors': ['#1E3A8A', '#F59E0B'],
            'new_events': true,
          },
        );
        svc.notifyListeners();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        problems = _drain(tester);
        expect(problems, isEmpty, reason: problems.join('\n'));
        // The swatches are the colours; no codes beside them (walk, Sep 28
        // 2026). A screen reader hears how many.
        expect(find.text('#1E3A8A · #F59E0B'), findsNothing);
        expect(find.bySemanticsLabel('2 brand colours'), findsOneWidget);
        expect(find.text('Start new events in these colours'), findsOneWidget);
        expect(find.text('Remove'), findsOneWidget);
      });
    }
  });
}
