// CREATE-PLAN §16 — the sentence typed before signing in is kept on the
// device for half an hour, read once, and never outlives a backed-out sign-in.

import 'package:autogenesis_frontend/services/return_to.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the sentence and the When chip come back once', () async {
    await CreateDraft.save('  taco night with the cousins  ', timeShape: {'lifecycle': 'recurring', 'param': 'weekly:fri'});
    final d = await CreateDraft.take();
    expect(d, isNotNull);
    expect(d!.prompt, 'taco night with the cousins');
    expect(d.blank, isFalse);
    expect(d.timeShape, {'lifecycle': 'recurring', 'param': 'weekly:fri'});
    expect(await CreateDraft.take(), isNull, reason: 'a draft builds once');
  });

  test('a manual title resumes blank creation after sign-in', () async {
    await CreateDraft.save('Dinner with friends', blank: true);
    final draft = await CreateDraft.take();
    expect(draft!.prompt, 'Dinner with friends');
    expect(draft.blank, isTrue);
    expect(await CreateDraft.take(), isNull);
  });

  test('no chip is no time shape', () async {
    await CreateDraft.save('book club');
    expect((await CreateDraft.take())!.timeShape, isNull);
  });

  test('older than half an hour is gone', () async {
    await CreateDraft.save('book club');
    final later = DateTime.now().add(CreateDraft.ttl + const Duration(minutes: 1));
    expect(await CreateDraft.take(now: later), isNull);
  });

  test('an empty sentence is never kept', () async {
    await CreateDraft.save('   ');
    expect(await CreateDraft.take(), isNull);
  });

  test('clear forgets it', () async {
    await CreateDraft.save('book club');
    await CreateDraft.clear();
    expect(await CreateDraft.take(), isNull);
  });
}
