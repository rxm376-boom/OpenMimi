// PER-TEXT FONTS, AND THE PAIRING TABLE THEY MADE ME REFACTOR (Sep 20 2026).
//
// A host customising fonts is one of the few levers that makes an event page
// feel like theirs, so the platform stopped capping it at ten. Two halves:
//
//   * THE THEME sets the page's default face. Ten curated PAIRINGS (a display
//     face plus a body face chosen to go together) stay, because a single
//     family name cannot express a pairing — and anything else is now taken as
//     a literal Google Fonts family instead of being rewritten to "geometric".
//   * A TEXT NODE may carry `font`, which overrides the theme for those words
//     alone. The model writes that prop when generating and the host writes it
//     in edit mode; it is ONE prop and one code path, which is what makes the
//     second door cheap.
//
// These tests are deliberately PURE — no pumping, no network, no font fetch.
// `_googleize` reaches for the real Google Fonts catalogue, so a widget test
// asserting on a resolved face would be asserting on the loader, not on us.
// What is ours is which family name we ASK for, and that is what is pinned.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

DesignTokens _tokens([Map<String, dynamic>? theme]) =>
    DesignTokens.fromThemeBlock(theme, Brightness.light);

void main() {
  // headingStyle/bodyStyle end in `_googleize`, which asks google_fonts for a
  // face — so even a test that never pumps a widget has to stop it reaching
  // for the network. Left to itself it throws ASYNCHRONOUSLY, which
  // `_googleize`'s try/catch cannot see, and the failure lands on whichever
  // test happened to call it. Same two lines as every other test here.
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts(extraFamilies: const ['Pacifico', 'Dancing Script']);
  });

  // THE TABLE REFACTOR'S SAFETY NET. displayFamily and bodyFamily were two
  // parallel switch statements and are now one table; a table that agrees with
  // itself but not with what shipped would be invisible without this. Every
  // pairing, both faces, written out rather than derived from the table under
  // test — a test that reads the same map it is checking proves nothing.
  group('the ten pairings still resolve to the faces they always did', () {
    const expected = {
      'editorial': ['Fraunces', 'IBMPlexSans'],
      'geometric': ['Sora', 'Inter'],
      'refined': ['Cormorant', 'Cormorant'],
      'technical': ['SpaceGrotesk', 'Inter'],
      'humanist': ['Nunito', 'Nunito'],
      'bold': ['Anton', 'Inter'],
      'elegant': ['PlayfairDisplay', 'Inter'],
      'playful': ['Fredoka', 'Nunito'],
      'classic': ['LibreBaskerville', 'Lato'],
      'mono': ['JetBrainsMono', 'Inter'],
    };

    expected.forEach((token, faces) {
      test('$token is ${faces[0]} over ${faces[1]}', () {
        final tok = _tokens({'font': token});
        expect(tok.displayFamily, faces[0]);
        expect(tok.bodyFamily, faces[1]);
      });
    });

    test('refined and humanist use one face for both, on purpose', () {
      // Pinned because the table makes it easy to "tidy" into two different
      // faces, and the two switches never said it was deliberate.
      expect(_tokens({'font': 'refined'}).displayFamily,
          _tokens({'font': 'refined'}).bodyFamily);
      expect(_tokens({'font': 'humanist'}).displayFamily,
          _tokens({'font': 'humanist'}).bodyFamily);
    });
  });

  group('a theme font that is not a pairing is a real family', () {
    test('Pacifico is asked for by name, on display AND body', () {
      final tok = _tokens({'font': 'Pacifico'});
      expect(tok.customFont, 'Pacifico');
      expect(tok.displayFamily, 'Pacifico');
      expect(tok.bodyFamily, 'Pacifico');
    });

    test('a pairing token is never mistaken for a family', () {
      expect(_tokens({'font': 'editorial'}).customFont, isNull);
      // Case is the model's business, not ours.
      expect(_tokens({'font': 'Editorial'}).customFont, isNull);
    });

    test('no font block at all still draws something', () {
      expect(_tokens().displayFamily, isNotEmpty);
      expect(_tokens({'font': ''}).customFont, isNull);
    });
  });

  group('a text node overrides the page default for its own words', () {
    final tok = _tokens({'font': 'editorial'});

    test('an exact family passes through untouched', () {
      expect(tok.resolveNodeFont('Pacifico', display: true), 'Pacifico');
      expect(tok.resolveNodeFont('  Dancing Script  ', display: false),
          'Dancing Script');
    });

    test('nothing means inherit, and inherit is null rather than a guess', () {
      expect(tok.resolveNodeFont(null, display: true), isNull);
      expect(tok.resolveNodeFont('', display: true), isNull);
      expect(tok.resolveNodeFont('   ', display: true), isNull);
      expect(tok.resolveNodeFont(42, display: true), isNull);
      expect(tok.resolveNodeFont(true, display: false), isNull);
    });

    // A model that writes "font": "editorial" on a heading means Fraunces.
    // Handing the loader the word "editorial" would fetch nothing and fall
    // back to the platform face — the silent-wrong failure, on the one prop
    // added to make pages look deliberate.
    test('a pairing token resolves to that pairing, not to a dead name', () {
      expect(tok.resolveNodeFont('editorial', display: true), 'Fraunces');
      expect(tok.resolveNodeFont('editorial', display: false), 'IBMPlexSans');
      expect(tok.resolveNodeFont('MONO', display: true), 'JetBrainsMono');
    });

    test("and it reads the NAMED pairing, not the page's", () {
      // The page is editorial; the node asked for playful.
      expect(tok.resolveNodeFont('playful', display: true), 'Fredoka');
    });

    test('the warm collects the theme faces AND every node font', () {
      // The preload exists because a face that arrives after first paint does
      // not just repaint, it REFLOWS — metrics differ, so a heading that fit
      // on one line can wrap once the real font lands.
      //
      // Node fonts are the ones that most need it: the ten pairings are shared
      // across every event a person opens, so they stay warm, while a custom
      // family on one event is a cold fetch met by each guest once. A warm that
      // only took the theme's two faces would warm what was already warm.
      //
      final families = DesignTokens.fontFamiliesFor({'font': 'editorial'}, {
        'screens': {
          'home': {
            'type': 'Page',
            'children': [
              {'type': 'Heading', 'content': 'Hi', 'font': 'Pacifico'},
              {'type': 'Text', 'content': 'there', 'font': 'Lobster'},
              {'type': 'Text', 'content': 'plain'},
            ],
          },
        },
      });

      // The theme's pairing, both faces…
      expect(families, containsAll(['Fraunces', 'IBMPlexSans']));
      // …and both custom families, found however deep they sit.
      expect(families, containsAll(['Pacifico', 'Lobster']));
    });

    test('a node naming a pairing warms that pairing, not a dead name', () {
      final families = DesignTokens.fontFamiliesFor({'font': 'geometric'}, {
        'children': [
          {'type': 'Heading', 'font': 'playful'},
        ],
      });

      expect(families, containsAll(['Sora', 'Inter']));
      // Both of the pairing's faces, because the warm cannot know whether a
      // token will be drawn as display or as body — one extra family at worst,
      // never a missing one.
      expect(families, containsAll(['Fredoka', 'Nunito']));
      expect(families, isNot(contains('playful')));
    });

    test('a malformed tree never takes the page down', () {
      // It runs on every join, on whatever the server sent. An optimisation
      // may never be the reason a page fails to open.
      for (final ast in [null, 'not a tree', 42, <dynamic>[], {'screens': null}]) {
        expect(() => DesignTokens.fontFamiliesFor(null, ast), returnsNormally);
      }
    });

    // WHERE THESE TESTS STOP, AND WHY. The last step is `_googleize`, which
    // hands the family to google_fonts — and with runtime fetching off (which
    // every test here needs, or the suite reaches for the network) the loader
    // throws for any face it does not already hold, ASYNCHRONOUSLY, past the
    // try/catch. Asserting through it would be asserting on the loader.
    //
    // What is ours is which family we ASK for, and that is what is pinned
    // above. That `_heading`/`_overline`/`_text` pass `node['font']` into it —
    // display: true for the two heading roles, false for body copy — is a
    // rendering fact, and belongs in a render test with the real page.
  });
}
