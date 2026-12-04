// LLM-CALLS-PLAN E – THEMED FONTS (owner, Sep 26 2026), the app's half.
//
//   * the page has TWO fonts – theme.heading_font and theme.body_font – each
//     overriding its half of theme.font, so the headings can take a themed
//     face and the body stay readable;
//   * big numbers never take the page's heading font (a model-picked display
//     face turns a countdown into blobs) – but a block's OWN font, set on
//     that block, they do;
//   * every block that shows text takes a font: on a block other than
//     Heading, Text and Overline it is the headline face, scoped over the
//     block, and the edit sheet offers it there;
//   * the theme sheet has HEADINGS and BODY TEXT rows;
//   * a typed font name must be a real Google font;
//   * the app's list of blocks that take no font is the server's.

import 'support/backend_source.dart';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/font_blocks.dart';
import 'package:autogenesis_frontend/widgets/font_picker.dart';
import 'package:autogenesis_frontend/widgets/theme_token_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

DesignTokens _tokens([Map<String, dynamic>? theme]) => DesignTokens.fromThemeBlock(theme, Brightness.light);

// The face a style asks the loader for, whatever variant suffix it carries.
String _family(TextStyle s) => '${s.fontFamily ?? ''}'.split('_').first;

String _textFamily(WidgetTester tester, String text) {
  final w = tester.widget<Text>(find.text(text).first);
  return _family(w.style ?? const TextStyle());
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts(extraFamilies: [
      'Rye',
      'Lora',
      'Pacifico',
      for (final (_, fams) in kFontShortlist) ...fams,
    ]);
  });

  group("the page's two fonts", () {
    test('each overrides its half of the page font', () {
      final tok = _tokens({'font': 'editorial', 'heading_font': 'Rye', 'body_font': 'Lora'});
      expect(tok.displayFamily, 'Rye');
      expect(tok.bodyFamily, 'Lora');

      // A half left unset keeps the pairing's.
      final heading = _tokens({'font': 'editorial', 'heading_font': 'Rye'});
      expect(heading.displayFamily, 'Rye');
      expect(heading.bodyFamily, 'IBMPlexSans');

      // "" is a cleared half – a look or the FONT row writes it.
      expect(_tokens({'font': 'editorial', 'heading_font': ''}).displayFamily, 'Fraunces');
    });

    test('a pairing token names that pairing\'s face for the half', () {
      final tok = _tokens({'font': 'geometric', 'heading_font': 'elegant', 'body_font': 'classic'});
      expect(tok.displayFamily, 'PlayfairDisplay');
      expect(tok.bodyFamily, 'Lato');
    });

    test('big numbers take the readable body face, never the page heading font', () {
      final tok = _tokens({'font': 'geometric', 'heading_font': 'Rye', 'body_font': 'Lora'});
      expect(tok.numberFamily, 'Lora');
    });

    // Walk, Journeys 13 and 16: a slab-serif page's countdown was a heavy sans.
    test('unless the heading face has figures made for display', () {
      final tok = _tokens({'font': 'geometric', 'heading_font': 'Arvo', 'body_font': 'Open Sans'});
      expect(tok.numberFamily, 'Arvo');
    });

    test("but a block's own font reaches its numbers", () {
      final tok = _tokens({'font': 'geometric', 'heading_font': 'Rye'}).withNodeFont('Pacifico');
      expect(tok.displayFamily, 'Pacifico');
      expect(tok.numberFamily, 'Pacifico');
      // The small print keeps the body face.
      expect(tok.bodyFamily, 'Inter');
    });

    test('with no page fonts, numbers keep the rules they had', () {
      // A decorative pairing's display face falls to its body face; a named
      // whole-page font is kept.
      expect(_tokens({'font': 'bold'}).numberFamily, 'Inter');
      expect(_tokens({'font': 'Pacifico'}).numberFamily, 'Pacifico');
      expect(_tokens({'font': 'geometric'}).numberFamily, 'Sora');
    });

    test('the page warms both fonts', () {
      final fams = DesignTokens.fontFamiliesFor({'font': 'geometric', 'heading_font': 'Rye', 'body_font': 'Lora'}, const {});
      expect(fams, containsAll(['Rye', 'Lora']));
    });
  });

  group("a block's own font", () {
    Future<void> pump(WidgetTester tester, List<Map<String, dynamic>> children) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 1400);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AstRenderer(
              ast: {
                'ui': {'type': 'Page', 'children': children},
              },
              state: const {},
              tokens: _tokens({'font': 'geometric'}),
            ),
          ),
        ),
      ));
      await tester.pump();
    }

    testWidgets('on a Section, the headings inside it take it; the body text does not', (tester) async {
      await pump(tester, [
        {
          'type': 'Section',
          'font': 'Pacifico',
          'children': [
            {'type': 'Heading', 'level': 2, 'content': 'Inside heading'},
            {'type': 'Text', 'content': 'Inside body'},
          ],
        },
        {'type': 'Heading', 'level': 2, 'content': 'Outside heading'},
      ]);
      expect(tester.takeException(), isNull);
      expect(_textFamily(tester, 'Inside heading'), 'Pacifico');
      expect(_textFamily(tester, 'Inside body'), 'Inter');
      expect(_textFamily(tester, 'Outside heading'), 'Sora');
    });

    testWidgets("a Heading's own font still beats the block around it", (tester) async {
      await pump(tester, [
        {
          'type': 'Section',
          'font': 'Pacifico',
          'children': [
            {'type': 'Heading', 'level': 2, 'content': 'Its own', 'font': 'Lora'},
          ],
        },
      ]);
      expect(_textFamily(tester, 'Its own'), 'Lora');
    });

    test('every block but the ones that show no text takes one', () {
      expect(isFontBlock('StatCard'), isTrue);
      expect(isFontBlock('Section'), isTrue);
      expect(isFontBlock('Divider'), isFalse);
      expect(isFontBlock('Image'), isFalse);
    });

    test("the app's list of blocks with no font is the server's, name for name", () {
      final src = File('$backendSourceRoot/lib/autogenesis/component_reference.ex').readAsStringSync();
      final m = RegExp(r'@no_font_blocks ~w\(([^)]*)\)', dotAll: true).firstMatch(src);
      expect(m, isNotNull, reason: 'the server list moved – this test reads it by name');
      final server = m!.group(1)!.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toSet();
      // The negative control: a parser that matched nothing passes nothing.
      expect(server.length, greaterThan(10));
      expect(kNoFontBlocks, server);
    });
  });

  group('the theme sheet', () {
    testWidgets('HEADINGS and BODY TEXT rows: choose, and clear', (tester) async {
      final changes = <Map<String, dynamic>>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ThemeTokenControls(
              theme: const {'font': 'geometric', 'body_font': 'Lora'},
              onChange: changes.add,
              rows: const ['heading_font', 'body_font'],
            ),
          ),
        ),
      ));
      expect(find.text('HEADINGS'), findsOneWidget);
      expect(find.text('BODY TEXT'), findsOneWidget);
      // The body font is set, so it shows in its own face; the heading is not.
      expect(find.text('Lora'), findsOneWidget);
      expect(find.text('Choose…'), findsOneWidget);
      expect(find.text('Change…'), findsOneWidget);

      await tester.tap(find.text('Choose…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sora'));
      await tester.pumpAndSettle();
      expect(changes.last, {'heading_font': 'Sora'});

      await tester.tap(find.text('Change…'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining("Use the page font's body text"));
      await tester.pumpAndSettle();
      expect(changes.last, {'body_font': ''});
    });
  });

  group('a typed font name', () {
    test('is the real font, in its own spelling, or nothing', () {
      expect(realFontFamily('rye'), 'Rye');
      expect(realFontFamily('playfair  display'), 'Playfair Display');
      expect(realFontFamily('Hogwarts Magic'), isNull);
      expect(realFontFamily(''), isNull);
    });

    testWidgets('the picker offers the real one, and says so when there is none', (tester) async {
      String? picked;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => picked = await showFontPicker(context),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'rye');
      await tester.pumpAndSettle();
      expect(find.text('Use this font'), findsOneWidget);
      await tester.tap(find.text('Use this font'));
      await tester.pumpAndSettle();
      expect(picked, 'Rye');

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Hogwarts Magic');
      await tester.pumpAndSettle();
      expect(find.text('No Google font called “Hogwarts Magic”.'), findsOneWidget);
      expect(find.text('Use this font'), findsNothing);
    });
  });
}
