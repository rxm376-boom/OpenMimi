// "SAVE AS AN ANSWER" SAYS WHAT WILL HAPPEN.
//
// The walk of Sep 23 (journey 3): the host answered a guest's PRIVATE
// question from the desk under "Save as an answer – Mimi answers this herself
// next time". A private reply is always the host's to send, and the questions
// job was on Ask me – so neither half was true.

import 'package:autogenesis_frontend/widgets/mimi_decision.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _desk(String position) => {
      'jobs': [
        {'id': 'watch:questions', 'position': position},
      ],
    };

void main() {
  test('a private question is never answered by Mimi, whatever the job says', () {
    for (final p in ['ask', 'handle']) {
      expect(saveAnswerPromise(_desk(p), where: 'private'), "next time someone asks, it's ready for you to send");
    }
  });

  test('on Handle it, a question asked in the open is answered by Mimi', () {
    expect(saveAnswerPromise(_desk('handle'), where: 'page'), 'Mimi answers this herself next time');
    expect(saveAnswerPromise(_desk('handle'), where: 'chat'), 'Mimi answers this herself next time');
  });

  test('on Ask me, nothing claims Mimi will answer by herself', () {
    for (final where in ['page', 'chat']) {
      expect(saveAnswerPromise(_desk('ask'), where: where), isNot(contains('herself')));
    }
    // No desk read yet (the chat panel can be first): the careful answer.
    expect(saveAnswerPromise(null, where: 'page'), isNot(contains('herself')));
  });
}
