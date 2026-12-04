// WALK-LOG journey 7: "Adding A day-of schedule, A photo wall for after" –
// capitals mid-sentence and no "and".

import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/ui/miniapp_screen.dart' show addNamesInSentence;

void main() {
  test('names read inside a sentence', () {
    expect(addNamesInSentence(['A day-of schedule', 'A photo wall for after']),
        'a day-of schedule and a photo wall for after');
    expect(addNamesInSentence(['A guestbook']), 'a guestbook');
    expect(addNamesInSentence(['An RSVP', 'The menu', 'Movie Snaps']), 'an RSVP, the menu and Movie Snaps');
    // A name keeps its capital; "Another…" is not an article.
    expect(addNamesInSentence(['Another round']), 'Another round');
    expect(addNamesInSentence(const []), '');
  });
}
