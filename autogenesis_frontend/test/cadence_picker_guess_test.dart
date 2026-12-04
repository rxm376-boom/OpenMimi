// WALK (Sep 22 2026) – "pickup basketball, thursdays at 7pm" plus a tap on
// Weekly built a TUESDAY event: the picker lit today's weekday, the create
// sheet sent it as the host's declaration, and a declaration beats the
// sentence. On the create sheet the picker no longer guesses.
//
// UX-AUDIT-13 X2 (Sep 27 2026): the picker is value rows now – "Repeats",
// "Day", "Day of the month" – each opening its list, and an answer can be
// changed but never un-picked back to nothing.

import 'package:autogenesis_frontend/widgets/cadence_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Each step is (the row to open, the answer to pick in its list).
Future<List<String?>> _pick(
  WidgetTester tester, {
  required bool guessDay,
  required List<(String, String)> steps,
  String? start,
}) async {
  final seen = <String?>[];
  String? value = start;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: StatefulBuilder(
        builder: (context, setState) => CadencePicker(
          value: value,
          compact: true,
          guessDay: guessDay,
          onChanged: (v) => setState(() {
            value = v;
            seen.add(v);
          }),
        ),
      ),
    ),
  ));
  for (final (row, answer) in steps) {
    await tester.tap(find.byKey(ValueKey(row)));
    await tester.pumpAndSettle();
    // The month's list is thirty lines long.
    await tester.ensureVisible(find.byKey(ValueKey(answer)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(answer)));
    await tester.pumpAndSettle();
  }
  return seen;
}

const _dows = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

void main() {
  testWidgets('on the create sheet, Weekly is a bare kind – nothing to send until a day is picked', (tester) async {
    final seen = await _pick(tester, guessDay: false, steps: [('cadence-kind', 'cadence-kind-weekly')]);
    expect(seen.last, 'weekly');
    expect(CadencePicker.complete(seen.last), isFalse);
    // No day is picked: the Day row asks for one.
    expect(find.text('Pick a day'), findsOneWidget);
  });

  testWidgets('picking the day makes it a cadence', (tester) async {
    final seen = await _pick(tester, guessDay: false, steps: [
      ('cadence-kind', 'cadence-kind-weekly'),
      ('cadence-weekday', 'cadence-day-thu'),
    ]);
    expect(seen.last, 'weekly:thu');
    expect(CadencePicker.complete(seen.last), isTrue);
    expect(find.text('Thursday'), findsOneWidget);
  });

  testWidgets('Monthly, unguessed, is bare too', (tester) async {
    final seen = await _pick(tester, guessDay: false, steps: [('cadence-kind', 'cadence-kind-monthly')]);
    expect(seen.last, 'monthly');
    expect(find.text('Pick a day'), findsOneWidget);
  });

  testWidgets('a month whose day changes, and the last day', (tester) async {
    final seen = await _pick(tester, guessDay: false, steps: [
      ('cadence-kind', 'cadence-kind-monthly'),
      ('cadence-month-day', 'cadence-month-any'),
      ('cadence-month-day', 'cadence-month-last'),
    ]);
    expect(seen, ['monthly', 'monthly:any', 'monthly:last']);
  });

  testWidgets('elsewhere (event details) the picker still starts on today', (tester) async {
    final seen = await _pick(tester, guessDay: true, steps: [('cadence-kind', 'cadence-kind-weekly')]);
    expect(seen.last, 'weekly:${_dows[(DateTime.now().weekday - 1) % 7]}');
  });

  testWidgets('picking the kind in force again changes nothing – no hidden "not set"', (tester) async {
    final seen = await _pick(tester, guessDay: false, start: 'weekly:thu', steps: [('cadence-kind', 'cadence-kind-weekly')]);
    expect(seen, isEmpty);
    expect(find.text('Thursday'), findsOneWidget);
  });

  test('complete: daily and anything with a day are cadences; a bare kind is not', () {
    expect(CadencePicker.complete('daily'), isTrue);
    expect(CadencePicker.complete('weekly:any'), isTrue);
    expect(CadencePicker.complete('monthly:last'), isTrue);
    expect(CadencePicker.complete('biweekly'), isFalse);
    expect(CadencePicker.complete(null), isFalse);
  });
}
