// THE OPTIONS A HOST TYPED SURVIVE "ADD AN OPTION", AND SAVE FOLLOWS THEM.
//
// A "Pick one" question's options were copied when the sheet last drew, and
// typing in a field changed the question without drawing again. So "Add an
// option" wrote back the two EMPTY options the fields started from plus a
// third – the typed words were dropped while their fields still showed them –
// and Save stayed greyed with nothing to say why. Walk, Journey 34 (Oct 3
// 2026): a trip host asking "Where do you want to sleep?" with "A real bed",
// "Couch or air mattress is fine" and "I'll bring a sleeping bag" could not
// save the question at all.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/asks_editor.dart';

void main() {
  testWidgets('typed options, then Add an option: all three are kept and Save works', (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    List<Map<String, dynamic>>? saved;
    final tok = DesignTokens.fallback(Brightness.light);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              saved = await showAsksEditor(context, tok, [
                {'key': 'sleep', 'label': 'Where do you want to sleep?', 'kind': 'choice', 'options': ['', '']},
              ]);
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    Finder optionField(int i) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == 'Option ${i + 1}');

    await tester.enterText(optionField(0), 'A real bed');
    await tester.enterText(optionField(1), 'Couch or air mattress is fine');
    await tester.pump();
    await tester.tap(find.text('Add an option'));
    await tester.pumpAndSettle();
    await tester.enterText(optionField(2), "I'll bring a sleeping bag");
    await tester.pump();

    final save = find.widgetWithText(FilledButton, 'Save');
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.single['options'], ['A real bed', 'Couch or air mattress is fine', "I'll bring a sleeping bag"]);
  });

  // The fields keep their own words once drawn. Keyed by position, removing
  // the middle option left "Couch" on screen while the saved list held "A real
  // bed" and the sleeping bag; moving a question up left each label where it
  // was, so the next keystroke went into the other question.
  Future<List<Map<String, dynamic>>? Function()> open(
      WidgetTester tester, List<Map<String, dynamic>> initial) async {
    tester.view.physicalSize = const Size(1280, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    List<Map<String, dynamic>>? saved;
    final tok = DesignTokens.fallback(Brightness.light);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => saved = await showAsksEditor(context, tok, initial),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return () => saved;
  }

  String fieldText(WidgetTester tester, Finder f) => tester.widget<TextField>(f).controller!.text;

  testWidgets('removing the middle option takes its words off the screen', (tester) async {
    final saved = await open(tester, [
      {'key': 'sleep', 'label': 'Where do you want to sleep?', 'kind': 'choice',
       'options': ['A real bed', 'Couch', 'Sleeping bag']},
    ]);
    await tester.tap(find.byTooltip('Remove option').at(1));
    await tester.pumpAndSettle();

    Finder optionField(int i) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == 'Option ${i + 1}');
    expect(fieldText(tester, optionField(0)), 'A real bed');
    expect(fieldText(tester, optionField(1)), 'Sleeping bag');
    expect(optionField(2), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(saved()!.single['options'], ['A real bed', 'Sleeping bag']);
  });

  testWidgets('a question moved up takes its words with it', (tester) async {
    final saved = await open(tester, [
      {'key': 'size', 'label': 'Shirt size', 'kind': 'text'},
      {'key': 'diet', 'label': 'Anything you cannot eat?', 'kind': 'text'},
    ]);
    await tester.tap(find.byTooltip('Move up').at(1));
    await tester.pumpAndSettle();

    final labels = find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == 'Question');
    expect(fieldText(tester, labels.at(0)), 'Anything you cannot eat?');
    expect(fieldText(tester, labels.at(1)), 'Shirt size');

    await tester.enterText(labels.at(0), 'Anything you can not eat?');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(saved()!.map((q) => q['label']), ['Anything you can not eat?', 'Shirt size']);
  });
}
