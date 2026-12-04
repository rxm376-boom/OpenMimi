// UX-AUDIT-4 M6 – the AI's description of a picture (written by the same look
// that moderates it, owner Sep 19 2026) reaches every place a screen reader
// hears a picture: the page's Image and the photo surfaces. A host's own words
// and a person's caption still win.
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/services/accessibility.dart';

void main() {
  const key = 'prompt-uploads/42/7c9e6679-7425-40de-944b-e07fc1f90ae7-cake.jpg';

  setUp(() => MediaAlts.set({key: 'A chocolate cake with candles on a long table'}));
  tearDown(() => MediaAlts.set({}));

  test('a picture is matched by the needle anywhere in its URL', () {
    expect(MediaAlts.forUrl('https://mimi.example/files/$key'), 'A chocolate cake with candles on a long table');
    expect(MediaAlts.forUrl('https://mimi.example/files/other.jpg'), isNull);
    expect(MediaAlts.forUrl(null), isNull);
  });

  test('a photo with no caption says what it shows', () {
    final label = mediaSemanticLabel({'kind': 'image', 'url': '/files/$key'});
    expect(label, 'Photo. A chocolate cake with candles on a long table');
  });

  test("a person's caption wins, and the description is not added to it", () {
    final label = mediaSemanticLabel({'kind': 'image', 'url': '/files/$key', 'caption': "Ana's birthday cake"});
    expect(label, "Photo. Ana's birthday cake");
  });

  test('nothing described, nothing added', () {
    MediaAlts.set({});
    expect(mediaSemanticLabel({'kind': 'image', 'url': '/files/$key'}), 'Photo');
  });
}
