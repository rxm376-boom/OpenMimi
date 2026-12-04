// The backdrop photo's WASH, and the one answer to it (Sep 17 2026).
//
// `Autogenesis.Ground.for_build/1` is the server's single answer to what the
// page ground is, and it reads an absent `background_treatment` as "vivid"
// (`treatment || "vivid"`); `SavedLooks.complete/1` bakes that same "vivid"
// into every look it writes. The app held a second answer — DesignTokens
// defaulted to 'tint' — so ONE event with a backdrop photo and no declared
// treatment drew two different pages: the authed page through PageGround (the
// server's ground, vivid) and the guest page and the preview through
// `tokens.backdrop` (tint). Saving a look and applying it back, which changes
// nothing a host chose, moved it.
//
// These lock the agreement from both ends: the wash the token computes, and
// the wash PageGround paints for the payload the server actually sends.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';

const _photo = 'https://x.test/a.jpg';

DesignTokens _tokens(Map<String, dynamic> theme, {Brightness b = Brightness.light}) =>
    DesignTokens.fromThemeBlock(theme, b);

/// The opacity `tokens.backdrop` washes the photo with, read off the decoration
/// rather than recomputed — a recomputation here would pass for the wrong
/// reason.
double _backdropWash(DesignTokens t) {
  final d = t.backdrop;
  final f = d.image!.colorFilter!;
  // ColorFilter.mode has value equality, so the wash is identified by matching
  // against a filter built from a known opacity.
  for (final w in const [0.55, 0.62, 0.85, 0.88]) {
    if (f ==
        ColorFilter.mode(t.bg.withOpacity(w), BlendMode.srcATop)) {
      return w;
    }
  }
  fail('backdrop wash is none of the four declared values: $f');
}

/// The opacity PageGround paints over the picture, read off the rendered
/// ColoredBox that sits on top of it.
double _groundWash(WidgetTester tester, DesignTokens t) {
  final washes = tester
      .widgetList<ColoredBox>(find.byType(ColoredBox))
      .map((b) => b.color)
      .where((c) => c.a > 0.0 && c.a < 1.0)
      .toList();
  expect(washes, hasLength(1),
      reason: 'PageGround should paint exactly one translucent wash');
  return double.parse(washes.single.a.toStringAsFixed(2));
}

Future<void> _pumpGround(
  WidgetTester tester,
  DesignTokens tokens,
  Map<String, dynamic> ground,
) async {
  await tester.pumpWidget(MaterialApp(
    home: PageGround(tokens: tokens, ground: ground, child: const SizedBox()),
  ));
}

void main() {
  group('an absent background_treatment is vivid, the same as the server', () {
    test('fromThemeBlock defaults to vivid, not tint', () {
      final t = _tokens({'background_image': _photo});
      expect(t.backgroundTreatment, 'vivid');
      expect(_backdropWash(t), 0.55);
    });

    test('a declared tint is still honoured', () {
      final t = _tokens({'background_image': _photo, 'background_treatment': 'tint'});
      expect(t.backgroundTreatment, 'tint');
      expect(_backdropWash(t), 0.85);
    });

    test('a declared vivid is honoured', () {
      final t = _tokens({'background_image': _photo, 'background_treatment': 'vivid'});
      expect(t.backgroundTreatment, 'vivid');
      expect(_backdropWash(t), 0.55);
    });

    test('a value neither engine knows falls back to vivid, not tint', () {
      final t = _tokens({'background_image': _photo, 'background_treatment': 'poster'});
      expect(t.backgroundTreatment, 'vivid');
      expect(_backdropWash(t), 0.55);
    });

    test('none keeps the page flat and the photo off', () {
      final t = _tokens({'background_image': _photo, 'background_treatment': 'none'});
      expect(t.backgroundTreatment, 'none');
      expect(t.backdrop.image, isNull);
    });

    test('dark washes harder, and absence is still the vivid one', () {
      final t = _tokens({'background_image': _photo}, b: Brightness.dark);
      expect(_backdropWash(t), 0.62);
    });
  });

  group('the two surfaces agree for one event', () {
    // Ground.for_build/1 never sends an absent treatment — it resolves it —
    // so what PageGround receives for an undeclared photo is "vivid".
    testWidgets('PageGround paints the same wash tokens.backdrop does',
        (tester) async {
      final t = _tokens({'background_image': _photo});
      await _pumpGround(tester, t, {
        'kind': 'image',
        'url': _photo,
        'treatment': 'vivid',
        'blur': false,
      });
      expect(_groundWash(tester, t), _backdropWash(t));
    });

    testWidgets('and for a declared tint', (tester) async {
      final t = _tokens({'background_image': _photo, 'background_treatment': 'tint'});
      await _pumpGround(tester, t, {
        'kind': 'image',
        'url': _photo,
        'treatment': 'tint',
        'blur': false,
      });
      expect(_groundWash(tester, t), _backdropWash(t));
    });

    testWidgets('a ground that lost its treatment still reads vivid',
        (tester) async {
      // Defensive: PageGround's own fallback is "anything not tint is vivid",
      // which is the same answer the server gives. Pinned so the two cannot
      // drift apart the way they had.
      final t = _tokens({'background_image': _photo});
      await _pumpGround(tester, t, {
        'kind': 'image',
        'url': _photo,
        'blur': false,
      });
      expect(_groundWash(tester, t), 0.55);
    });
  });
}
