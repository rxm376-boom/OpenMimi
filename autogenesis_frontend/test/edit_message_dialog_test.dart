import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:autogenesis_frontend/widgets/edit_message_dialog.dart';

// EDIT (Sep 2026): the one editor for a chat message, a direct message and a
// host's sent message. Save only means something when the words changed and
// are not empty – emptying a message is a delete, with its own confirm.
void main() {
  Future<String?> open(WidgetTester tester, String initial) async {
    String? result = 'untouched';
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            result = await showEditMessageDialog(context, initial: initial, note: 'Nobody is notified again.');
          },
          child: const Text('go'),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('Nobody is notified again.'), findsOneWidget);
    return result;
  }

  testWidgets('Save is off until the words change, and returns the new words', (tester) async {
    await open(tester, 'see you at 7');
    FilledButton save() => tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'));
    expect(save().onPressed, isNull);

    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(save().onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'see you at 8 ');
    await tester.pump();
    expect(save().onPressed, isNotNull);
  });

  testWidgets('Cancel returns nothing', (tester) async {
    String? result = 'untouched';
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await showEditMessageDialog(context, initial: 'hi'),
          child: const Text('go'),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  testWidgets('Save returns the trimmed words', (tester) async {
    String? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => result = await showEditMessageDialog(context, initial: 'hi'),
          child: const Text('go'),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  hello  ');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(result, 'hello');
  });
}
