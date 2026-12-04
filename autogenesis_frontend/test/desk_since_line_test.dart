// WALK-LOG journey 7: the desk's "waiting in your edits" row said "From 4
// minutes ago" for as long as the desk stayed open. It counts on the device
// now, off the row's `since`.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';

void main() {
  test('the words match the server\'s', () {
    final t = DateTime.utc(2026, 9, 24, 12);
    expect(sinceWords(t, t.add(const Duration(seconds: 50))), 'just now');
    expect(sinceWords(t, t.add(const Duration(minutes: 4))), '4 minutes ago');
    expect(sinceWords(t, t.add(const Duration(minutes: 61))), '1 hour ago');
    expect(sinceWords(t, t.add(const Duration(hours: 5))), '5 hours ago');
    expect(sinceWords(t, t.add(const Duration(days: 2))), '2 days ago');
  });

  testWidgets('the line keeps time while it stays on screen', (tester) async {
    final since = DateTime.utc(2026, 9, 24, 12);
    var now = since.add(const Duration(minutes: 4));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SinceLine(since: since, rest: 'guests still see the page as it was.', clock: () => now)),
    ));
    expect(find.text('From 4 minutes ago – guests still see the page as it was.'), findsOneWidget);

    // A minute passes with nothing rebuilt from outside: the line's own tick
    // is what moves it.
    now = now.add(const Duration(minutes: 1));
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('From 5 minutes ago – guests still see the page as it was.'), findsOneWidget);
  });
}
