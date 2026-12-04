// AN OLD HASH LINK BECOMES THE EVENT'S REAL ADDRESS (walk, Sep 22).
//
// `/#/e/<token>` links still arrive from before the switch to paths, and
// Flutter's hash routing wrote "/" over the fragment – refresh and back lost
// the event. The rewrite is pure, so every shape is pinned here; the web
// wrapper only hands it the address and writes the answer back.

import 'package:autogenesis_frontend/services/hash_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an old event link moves into the path', () {
    expect(hashLinkPath('/', '', '#/e/IfEYQWRWL854BMGBaM-ryA'), '/e/IfEYQWRWL854BMGBaM-ryA');
    expect(hashLinkPath('', '', '#/host/taco-night'), '/host/taco-night');
  });

  test("the fragment's query comes with it, beside any the path had", () {
    expect(hashLinkPath('/', '', '#/e/tok?invite=AB12&answer=going'), '/e/tok?invite=AB12&answer=going');
    expect(hashLinkPath('/', '?utm=chat', '#/e/tok?invite=AB12'), '/e/tok?utm=chat&invite=AB12');
  });

  test('a sign-in link keeps its code where AuthState reads it', () {
    expect(hashLinkPath('/', '', '#code=abc123'), isNull);
    expect(hashLinkPath('/', '', '#reason=expired'), isNull);
  });

  test("the app's own routing and a real path are left alone", () {
    expect(hashLinkPath('/', '', '#/'), isNull);
    expect(hashLinkPath('/', '', '#/home'), isNull);
    expect(hashLinkPath('/', '', ''), isNull);
    expect(hashLinkPath('/e/tok', '', '#/e/other'), isNull);
  });
}
