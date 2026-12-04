// THE TEMPLATE ROUTE WITHOUT A FORM (owner, Sep 26 2026).
//
// "Use this template" makes the event and opens it in Make it yours; the long
// details form is gone from this route. This pins the two new pieces:
//
//   * the Name chip's editor hands back the new name (`FactEdit.name`), and
//     an unchanged or empty name is not a change;
//   * on a desktop-width window the preview keeps its event frame, and the
//     column beside the page says what happens next and holds the ONE button
//     – no second one under the page. On a device the button is under it.
//
// Drawn in real fonts, failing on any exception or overflow.

import 'dart:io';

import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/ui/preview_screen.dart';
import 'package:autogenesis_frontend/widgets/make_it_yours/past_event_facts.dart';
import 'package:autogenesis_frontend/widgets/setup_facts_block.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

const _nameFact = <String, dynamic>{
  'key': 'name',
  'name': 'Name',
  'kind': 'text',
  'value': 'Potluck',
  'label': 'Potluck',
  'prompt': 'Name it',
  'optional': true,
};

List<String> _drain(WidgetTester tester) {
  final out = <String>[];
  Object? ex;
  while ((ex = tester.takeException()) != null) {
    out.add('$ex'.split('\n').first);
  }
  return out;
}

/// Opens the Name editor from a button, types [typed], saves, and returns
/// what the editor handed back.
Future<FactEdit?> _editName(WidgetTester tester, String typed) async {
  FactEdit? got;
  var done = false;
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async {
            got = await openFactEditor(ctx, Map<String, dynamic>.from(_nameFact));
            done = true;
          },
          child: const Text('open'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  expect(find.text('Name'), findsOneWidget, reason: 'the sheet says what it edits');
  await tester.enterText(find.byType(TextField), typed);
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
  expect(done, isTrue);
  return got;
}

Future<List<String>> _preview(WidgetTester tester, Size size, {bool Function()? adopted, Map<String, dynamic>? event}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: PreviewScreen(
      ast: const {
        'initial_screen': 'home',
        'screens': {
          'home': {
            'type': 'Page',
            'children': [
              {
                'type': 'Band',
                'children': [{'type': 'Heading', 'content': 'Potluck'}],
              },
            ],
          },
        },
      },
      state: const {},
      title: 'Potluck',
      event: event,
      adoptLabel: 'Use this template',
      adoptNote: 'It opens as your event – name it, pick the day and change anything there.',
      onAdopt: () async {
        adopted?.call();
        return false;
      },
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return _drain(tester);
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });
  tearDown(() => FunnelClient.instance.detach());

  group('the Name chip', () {
    testWidgets('hands back the new name', (tester) async {
      final edit = await _editName(tester, "Rosa's potluck");
      expect(edit?.name, "Rosa's potluck");
      expect(edit?.details, isNull, reason: 'a name is not a detail');
    });

    testWidgets('the same name, or none, is not a change', (tester) async {
      expect(await _editName(tester, 'Potluck'), isNull);
      expect(await _editName(tester, '   '), isNull);
    });
  });

  group('the template preview', () {
    testWidgets('the opening banner draws the event illustration on desktop and phone', (tester) async {
      const figure = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4" fill="accent"/></svg>';
      const event = {
        'motif': {
          'hero': figure,
          'figures': [{'aspect': 1.0, 'svg': figure}],
        },
        'ground': {'kind': 'art', 'band': figure, 'svg': figure},
      };
      for (final size in [const Size(1440, 1000), const Size(390, 844)]) {
        final errors = await _preview(tester, size, event: event);
        expect(errors, isEmpty, reason: errors.join('\n'));
        expect(find.byType(MotifFigure), findsOneWidget);
        expect(tester.widget<MotifScope>(find.byType(MotifScope)).band, figure);
      }
    });

    testWidgets('on a desktop window: the page in its frame, the note and ONE button beside it', (tester) async {
      var taps = 0;
      final p = await _preview(tester, const Size(1440, 1000), adopted: () {
        taps++;
        return true;
      });
      expect(p, isEmpty, reason: p.join('\n'));

      expect(find.text('Make it yours'), findsOneWidget);
      expect(find.textContaining('It opens as your event'), findsOneWidget);
      expect(find.text('Use this template'), findsOneWidget, reason: 'one button, not one per column');

      // The button sits in the column to the right of the page.
      expect(tester.getCenter(find.text('Use this template')).dx, greaterThan(1440 / 2));

      await tester.tap(find.text('Use this template'));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('on a device: the button under the page, no side column', (tester) async {
      final p = await _preview(tester, const Size(390, 844));
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('Use this template'), findsOneWidget);
      expect(find.textContaining('It opens as your event'), findsNothing);
    });
  });

  // "Add past event" (owner, Sep 27 2026): no form – dated yesterday, named
  // after the record page, and the chips ask until the host says.
  group('a past event just added', () {
    final facts = <Map<String, dynamic>>[
      {'key': 'name', 'value': kRecordTitle, 'label': kRecordTitle, 'prompt': 'Name it'},
      {'key': 'when', 'value': '2026-09-26', 'label': 'Sat, Sep 26'},
      {'key': 'place', 'value': null, 'label': null},
    ];

    test('asks for the name and whether yesterday is right', () {
      final shown = askPastEventFacts(facts, '2026-09-26');
      expect(shown[0]['value'], isNull, reason: "the record page's name is not the event's");
      expect(shown[0]['prompt'], 'Name it');
      expect(shown[1]['label'], 'Yesterday – was it?');
      expect(shown[1]['value'], '2026-09-26', reason: 'the editor still opens on the day');
      expect(shown[2], facts[2]);
    });

    test('once the host has said, it states them', () {
      final said = [
        {...facts[0], 'value': "Ana's birthday", 'label': "Ana's birthday"},
        {...facts[1], 'value': '2026-09-19', 'label': 'Sat, Sep 19'},
      ];
      expect(askPastEventFacts(said, '2026-09-26'), said);
    });
  });
}