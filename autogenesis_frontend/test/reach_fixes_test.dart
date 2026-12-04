// UX-AUDIT-4 M2 and M4 in People: the row for an address that bounced, and
// "Add someone manually". Real fonts, at 320 wide and at 3.1x text – a row
// that cannot hold its words, its field and its button fails here – and each
// control is held to what it sends, so a form that looks right and sends the
// wrong party size cannot pass.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/widgets/reach_fixes.dart';

import 'support/real_fonts.dart';

Future<void> _pump(WidgetTester tester, Widget child, {double scale = 1.0, double width = 320}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      // Scaled in the builder, so anything the widget opens scales too.
      builder: (context, app) => MediaQuery.withClampedTextScaling(
        minScaleFactor: scale,
        maxScaleFactor: scale,
        child: app!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadRealFonts);

  group('a bounced address in People (M2)', () {
    for (final scale in [1.0, 3.1]) {
      testWidgets('says so, holds the address in a field, and sends the corrected one – ${scale}x at 320', (tester) async {
        final sent = <String>[];
        await _pump(
          tester,
          BouncedAddressRow(
            name: 'Ana Castellanos-Whitfield',
            email: 'ana@gmial.com',
            onResend: (e) async {
              sent.add(e);
              return null;
            },
          ),
          scale: scale,
        );

        expect(tester.takeException(), isNull);
        expect(find.text('Email bounced – check the address'), findsOneWidget);
        expect(find.text('Ana Castellanos-Whitfield'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'ana@gmial.com'), findsOneWidget);

        await tester.enterText(find.byType(TextField), 'ana@gmail.com');
        await tester.ensureVisible(find.text('Send again'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Send again'));
        await tester.pumpAndSettle();

        expect(sent, ['ana@gmail.com']);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets("the server's refusal shows under the field; a guest's own address says Save and resend", (tester) async {
      await _pump(
        tester,
        BouncedAddressRow(
          email: 'bo@example.com',
          stage: 'joined',
          onResend: (_) async => "That's the address that bounced – check the spelling.",
        ),
      );

      // No name: the address is the row's title as well as the field's value.
      expect(find.text('bo@example.com'), findsNWidgets(2));
      await tester.tap(find.text('Save and resend'));
      await tester.pumpAndSettle();
      expect(find.text("That's the address that bounced – check the spelling."), findsOneWidget);
    });
  });

  group('add someone by name (M4)', () {
    for (final scale in [1.0, 3.1]) {
      testWidgets('name, how many, the answer and an optional contact – ${scale}x at 320', (tester) async {
        final got = <AddByNameRequest>[];
        await _pump(
          tester,
          AddByNameForm(
            onSubmit: (r) async {
              got.add(r);
              return null;
            },
          ),
          scale: scale,
        );

        expect(tester.takeException(), isNull);
        expect(find.text('1 person'), findsOneWidget);

        await tester.enterText(find.byKey(const ValueKey('add-by-name-name')), 'The Jones party');
        for (var i = 0; i < 3; i++) {
          await tester.ensureVisible(find.byTooltip('One more'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('One more'));
          await tester.pump();
        }
        expect(find.text('4 people'), findsOneWidget);

        await tester.ensureVisible(find.text('Maybe'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Maybe'));
        await tester.pump();

        await tester.ensureVisible(find.byKey(const ValueKey('add-by-name-submit')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('add-by-name-submit')));
        await tester.pumpAndSettle();

        expect(got, hasLength(1));
        expect(got.single.name, 'The Jones party');
        expect(got.single.party, 4);
        expect(got.single.answer, 'maybe');
        expect(got.single.contact, '');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Going is the default, a contact rides along, and a name is required first', (tester) async {
      final got = <AddByNameRequest>[];
      await _pump(
        tester,
        AddByNameForm(
          onSubmit: (r) async {
            got.add(r);
            return 'Only 2 spots left for a party of 1 – raise the limit in the event\'s details, or add them as Maybe.';
          },
        ),
        width: 390,
      );

      await tester.tap(find.byKey(const ValueKey('add-by-name-submit')));
      await tester.pumpAndSettle();
      expect(got, isEmpty);
      expect(find.text('Add their name.'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('add-by-name-name')), 'Maria');
      // The email field is closed behind its "Add …" row until wanted.
      await tester.tap(find.byKey(const ValueKey('add-by-name-add-contact')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('add-by-name-contact')), ' maria@example.com ');
      await tester.ensureVisible(find.byKey(const ValueKey('add-by-name-submit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('add-by-name-submit')));
      await tester.pumpAndSettle();

      expect(got.single.answer, 'going');
      expect(got.single.party, 1);
      expect(got.single.contact, 'maria@example.com');
      // The server's words, as they are.
      expect(find.textContaining('Only 2 spots left'), findsOneWidget);
    });

    testWidgets('the party stops at 1 and at 11', (tester) async {
      await _pump(tester, AddByNameForm(onSubmit: (_) async => null), width: 390);

      final fewer = tester.widget<IconButton>(find.ancestor(of: find.byTooltip('One fewer'), matching: find.byType(IconButton)));
      expect(fewer.onPressed, isNull);

      for (var i = 0; i < 12; i++) {
        await tester.tap(find.byTooltip('One more'));
        await tester.pump();
      }
      expect(find.text('$kAddByNameMaxParty people'), findsOneWidget);
    });
  });
}
