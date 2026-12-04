// MEDIA-AUDIT (Sep 28 2026) – the app halves with no older test to live in:
// the viewing size (S1), the effect choice (U5) and the HEIC door (U7).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/image_shrink.dart';
import 'package:autogenesis_frontend/services/photo_urls.dart';

void main() {
  group('the viewing size (S1)', () {
    const upload = 'https://api.mimi.example/files/prompt-uploads/1/abc-cake.jpg';

    test('a viewer asks for 1280, a grid for 640, anything else is left alone', () {
      expect(viewUrl(upload), '$upload?w=1280');
      expect(thumbnailUrl(upload), '$upload?w=640');
      expect(viewUrl('https://upload.wikimedia.org/x.jpg'), 'https://upload.wikimedia.org/x.jpg');
    });

    test('the drawn size picks the smallest picture that is crisp there', () {
      expect(photoUrlFor(upload, 150, 3), '$upload?w=640'); // 450 device px
      expect(photoUrlFor(upload, 300, 3), '$upload?w=1280'); // 900 device px
      expect(photoUrlFor(upload, 400, 3), upload); // 1200: the original
    });
  });

  group('the effect (U5)', () {
    DesignTokens tokens(Map<String, dynamic> theme) => DesignTokens.fromThemeBlock(theme, Brightness.light);

    test('a known effect is read, anything else follows the drawing', () {
      expect(tokens({'effect': 'confetti'}).effect, 'confetti');
      expect(tokens({'effect': 'none'}).effect, 'none');
      expect(tokens({'effect': 'fireworks'}).effect, isNull);
      expect(tokens({}).effect, isNull);
    });

    test('one emoji, the first of whatever came', () {
      expect(tokens({'effect': 'emoji', 'effect_emoji': '🎉🎂'}).effectEmoji, '🎉');
      expect(tokens({'effect': 'emoji', 'effect_emoji': '  '}).effectEmoji, isNull);
    });

    test('a re-branded or re-fonted copy keeps the effect', () {
      final t = tokens({'effect': 'snow'});
      expect(t.withBrand(Colors.red).effect, 'snow');
      expect(t.withNodeFont('Sora').effect, 'snow');
    });
  });

  test('an iPhone photo is known by its extension (U7)', () {
    expect(isHeicExt('HEIC'), isTrue);
    expect(isHeicExt('heif'), isTrue);
    expect(isHeicExt('jpg'), isFalse);
  });
}
