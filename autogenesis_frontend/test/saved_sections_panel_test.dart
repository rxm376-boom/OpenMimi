import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/saved_sections_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'a host can add a private section at phone width and chooses whether it sends reminders',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final installs = <Map>{};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showEventPanel<void>(
                  context: context,
                  builder: (_) => SavedSectionsPanel(
                    load: () async => [
                      {
                        'id': 27,
                        'name': 'League deposits',
                        'delivery': true,
                        'settings': [
                          {
                            'key': 'amount',
                            'label': 'Deposit amount',
                            'type': 'number',
                            'default': 10,
                          },
                        ],
                      },
                    ],
                    install: (id, settings, delivery) async {
                      installs.add({
                        'id': id,
                        'amount': settings['amount'],
                        'delivery': delivery,
                      });
                    },
                  ),
                ),
                child: const Text('Library'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Library'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('League deposits'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'abc');
      await tester.tap(find.text('Add to event'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a number.'), findsOneWidget);
      expect(installs, isEmpty);
      await tester.enterText(find.byType(TextFormField), '25');
      await tester.tap(find.text('Add to event'));
      await tester.pumpAndSettle();
      expect(installs.single, {'id': 27, 'amount': 25, 'delivery': false});
      expect(find.text('Library'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a failed save leaves the name and server feedback on the form', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SaveSectionPanel(
            save: (name) async {
              expect(name, 'Deposit');
              throw Exception('The selected block has changed.');
            },
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), ' Deposit ');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save section'));
    await tester.pumpAndSettle();
    expect(find.text('The selected block has changed.'), findsOneWidget);
    expect(find.text(' Deposit '), findsOneWidget);
  });
}
