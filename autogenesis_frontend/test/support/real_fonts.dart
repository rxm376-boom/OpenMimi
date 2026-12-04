// REAL GLYPH WIDTHS FOR DEVICE TESTS (RENDER-PLAN).
//
// A widget test with no fonts loaded draws every glyph as a full-width block,
// about twice as wide as real text — so a row that fits on a real device
// "overflows" in the test, and a suite built on that cries wolf until nobody
// reads it. render_robustness_test reported 60 failing templates that way;
// with real fonts, 13 were real.
//
// Two traps this handles:
//   * google_fonts names each face "<Family>_<variant>" ("Sora_regular",
//     "Sora_700", "Sora_700italic") and the test engine does NOT fall back to
//     the plain family, so registering "Sora" alone changes nothing.
//   * The page's own fonts cannot be fetched in a test. Roboto (the Material
//     fonts the Flutter SDK ships) stands in, weight-matched. Wider faces run
//     a little wider on a device and narrow ones narrower — see RENDER-PLAN.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
// The one way in: google_fonts reads its bundled-font list from this global.
// ignore: implementation_imports
import 'package:google_fonts/src/google_fonts_base.dart' as google_fonts_base;

bool _loaded = false;

String get _materialFonts =>
    '${Platform.environment['FLUTTER_ROOT'] ?? 'C:/Users/laptop/flutter'}/bin/cache/artifacts/material_fonts';

/// Every family the design tokens can ask for (DesignTokens._curatedFamilies)
/// plus the platform's own. A template naming any other family renders in the
/// test font for that text — `familiesIn` below finds them.
const kTokenFamilies = [
  'Roboto', 'Fraunces', 'Sora', 'Cormorant', 'Space Grotesk', 'Nunito',
  'IBM Plex Sans', 'Inter', 'Anton', 'Playfair Display', 'Fredoka',
  'Libre Baskerville', 'Lato', 'JetBrains Mono', 'Montserrat',
];

/// Load once per test process. Safe to call from every `setUpAll`.
Future<void> loadRealFonts({List<String> extraFamilies = const []}) async {
  if (_loaded) return;
  _loaded = true;

  ByteData read(String f) => ByteData.sublistView(File('$_materialFonts/$f').readAsBytesSync());
  final regular = read('roboto-regular.ttf');
  final medium = read('roboto-medium.ttf');
  final bold = read('roboto-bold.ttf');
  final black = read('roboto-black.ttf');
  ByteData pick(int w) => w <= 400 ? regular : w <= 600 ? medium : w <= 800 ? bold : black;

  for (final fam in {...kTokenFamilies, ...extraFamilies}) {
    final plain = FontLoader(fam);
    for (final b in [regular, medium, bold, black]) {
      plain.addFont(Future.value(b));
    }
    await plain.load();

    for (final w in const [100, 200, 300, 400, 500, 600, 700, 800, 900]) {
      for (final italic in const [false, true]) {
        final variant = w == 400 ? (italic ? 'italic' : 'regular') : '$w${italic ? 'italic' : ''}';
        await (FontLoader('${fam}_$variant')..addFont(Future.value(pick(w)))).load();
      }
    }
  }

  await (FontLoader('MaterialIcons')..addFont(Future.value(read('materialicons-regular.otf')))).load();

  // NOT COVERED: a style that names NO family (panel buttons style their label
  // with size and weight only) draws in the device's system face — and in the
  // test engine's built-in block font, which a FontLoader('FlutterTest') does
  // not replace (tried, rendered, still blocks; RENDER-PLAN part 2). Those
  // labels measure WIDER here than on a device, so the tests can over-report
  // an overflow on them but never hide one.
}

// EVERY GOOGLE FONT, STOOD IN BY ROBOTO (contract test, Oct 1 2026).
//
// A real event's theme names its own faces (Shrikhand, Fredoka, …), and
// `DesignTokens.warmFontsFor` asks google_fonts for them the moment a join
// reply lands. A test cannot fetch them, and with fetching off google_fonts
// THROWS where nothing can catch it (an unawaited load inside getFont), so
// every test fed a real join reply died on its fonts. Older tests dodged it
// by leaving fonts out of their themes, which a reply from the real server
// cannot do.
//
// google_fonts looks for a BUNDLED copy before it fetches. This lists one for
// every family and weight it knows, and answers each with Roboto at the
// nearest weight – the same stand-in [loadRealFonts] uses. Call it after
// `TestWidgetsFlutterBinding.ensureInitialized()` (testWidgets does that; a
// file of plain tests calls it in setUpAll).

const _standInDir = 'google_fonts_stand_in/';

const _weightParts = {
  'Thin': 100, 'ExtraLight': 200, 'Light': 300, 'Regular': 400, 'Medium': 500,
  'SemiBold': 600, 'Bold': 700, 'ExtraBold': 800, 'Black': 900,
};

class _StandInManifest implements AssetManifest {
  _StandInManifest(this._assets);
  final List<String> _assets;

  @override
  List<String> listAssets() => _assets;

  @override
  List<AssetMetadata>? getAssetVariants(String key) => null;
}

void standInGoogleFonts() {
  final assets = <String>[
    // Filed without the spaces: Barlow Condensed is BarlowCondensed-Bold.ttf.
    for (final family in GoogleFonts.asMap().keys.map((f) => f.replaceAll(' ', '')))
      for (final w in _weightParts.keys) ...[
        '$_standInDir$family-$w.ttf',
        '$_standInDir$family-${w == 'Regular' ? '' : w}Italic.ttf',
      ],
  ];
  google_fonts_base.assetManifest = _StandInManifest(assets);

  ByteData read(String f) => ByteData.sublistView(File('$_materialFonts/$f').readAsBytesSync());
  final byWeight = {
    400: read('roboto-regular.ttf'),
    500: read('roboto-medium.ttf'),
    700: read('roboto-bold.ttf'),
    900: read('roboto-black.ttf'),
  };
  ByteData pick(int w) => byWeight[w <= 400 ? 400 : w <= 600 ? 500 : w <= 800 ? 700 : 900]!;

  // flutter_test's own asset handler (`mockFlutterAssets`) for everything
  // else, verbatim in effect: a file under UNIT_TEST_ASSETS, or nothing.
  final assetDir = Platform.environment['UNIT_TEST_ASSETS'];
  final appPrefix = 'packages/${Platform.environment['APP_NAME']}/';
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler('flutter/assets', (message) {
    var key = utf8.decode(message!.buffer.asUint8List());
    if (key.startsWith(_standInDir)) {
      final part = key.substring(key.lastIndexOf('-') + 1, key.length - 4).replaceAll('Italic', '');
      return SynchronousFuture<ByteData?>(pick(_weightParts[part.isEmpty ? 'Regular' : part] ?? 400));
    }
    if (assetDir == null) return null;
    var asset = File('$assetDir/$key');
    if (!asset.existsSync() && key.startsWith(appPrefix)) {
      key = key.replaceFirst(appPrefix, '');
      asset = File('$assetDir/$key');
    }
    if (!asset.existsSync()) return null;
    return SynchronousFuture<ByteData?>(Uint8List.fromList(asset.readAsBytesSync()).buffer.asByteData());
  });
}
