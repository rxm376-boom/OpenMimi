// Sep 29 2026: the channels throw `Exception(<the server's sentence>)` and
// some fifteen toasts showed `'$e'`, so hosts read "Exception: Only a host
// can…" – and a timeout came through as a Dart class name. Every toast goes
// through `mimiVoice`, which keeps the sentence and drops the rest.

import 'dart:async';

import 'package:autogenesis_frontend/snackbar_ext.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("the server's sentence is kept, without the Exception prefix", () {
    expect(plainError(Exception('Only a host can change the event.')), 'Only a host can change the event.');
    expect(plainError('Exception: Exception: That spot is taken.'), 'That spot is taken.');
    expect(plainError('Error saving is not a class name'), 'Error saving is not a class name');
  });

  test("a runtime's own text becomes one plain line", () {
    const plain = "That didn't work – try again.";
    expect(plainError(TimeoutException('Build channel join timed out after 10s')), plain);
    expect(plainError("type 'Null' is not a subtype of type 'String'"), plain);
    expect(plainError('Instance of \'_Foo\''), plain);
    expect(plainError(Exception()), plain);
    expect(plainError(null), plain);
  });

  testWidgets('every toast is cleaned on its way out', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => ScaffoldMessenger.of(ctx).showSnackBarCapped(SnackBar(content: Text('${Exception('The event has changed since.')}'))),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('The event has changed since.'), findsOneWidget);
    expect(find.textContaining('Exception'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  });
}
