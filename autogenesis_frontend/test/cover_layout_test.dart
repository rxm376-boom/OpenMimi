// THE OPENING BANNER'S COVER (COVER-PLAN §4, owner Sep 29 2026).
//
// Where the cover sits against the banner's words and how big it is are the
// host's: "cover_layout" (top | left | right | card | over | none) and "cover_size"
// (small | medium | large | full) on the banner, both absent = Auto. A photo
// keeps its shape at every size – a smaller one is narrower, never a new
// crop. Auto on a wide window is Medium (about half the screen's height), so
// the name and the answer are on the first screen; on a device it is Full,
// the whole width at the photo's shape, as before.

import 'support/backend_source.dart';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/part_looks.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _ast([Map<String, dynamic> band = const {}]) => {
      'initial_screen': 'home',
      'screens': {
        'home': {
          'type': 'Page',
          'children': [
            {
              'type': 'Band',
              'nid': 'b1',
              'background': 'accent',
              ...band,
              'children': [
                {'type': 'Heading', 'nid': 'h1', 'content': 'Taco Night'},
                {'type': 'Text', 'nid': 't1', 'content': 'Tacos, toppings and good company.'},
              ],
            },
          ],
        },
      },
      'state': <String, dynamic>{},
    };

const _hero = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
    '<circle cx="50" cy="50" r="30" fill="accent"/></svg>';

Future<void> _pump(
  WidgetTester tester,
  Size screen, {
  Map<String, dynamic> band = const {},
  double? aspect = 2.0,
  bool photo = true,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = screen;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: MotifScope(
        hero: photo ? null : _hero,
        motif: null,
        cover: photo ? 'https://img.example/court.jpg' : null,
        coverAspect: photo ? aspect : null,
        heroHeight: 240,
        child: SingleChildScrollView(
          child: AstRenderer(
            ast: _ast(band),
            state: const {},
            tokens: DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light),
          ),
        ),
      ),
    ),
  ));
  // Past the banner's entrance slide.
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 5));
  // The picture itself cannot load in a test; this is its box.
  while (tester.takeException() != null) {}
}

Rect _picture(WidgetTester tester) => tester.getRect(find.byType(Image).first);
Rect _title(WidgetTester tester) => tester.getRect(find.text('Taco Night'));

void main() {
  const wide = Size(1400, 900);
  const device = Size(400, 800);

  group('Auto', () {
    testWidgets('on a wide window the cover is about half the screen tall, at its shape', (tester) async {
      await _pump(tester, wide);
      final p = _picture(tester);
      expect(p.height, closeTo(900 * 0.45, 0.5));
      expect(p.width, closeTo(900 * 0.45 * 2, 0.5), reason: 'narrower, never re-cropped');
      expect(p.center.dx, closeTo(700, 0.5), reason: 'centred');
      expect(p.top, 0);
      expect(_title(tester).top, greaterThanOrEqualTo(p.bottom), reason: 'the words start below it');
      expect(_title(tester).bottom, lessThan(900), reason: 'the name is on the first screen');
    });

    testWidgets('on a device it is the whole width at its shape, as before', (tester) async {
      await _pump(tester, device);
      final p = _picture(tester);
      expect(p.width, closeTo(400, 0.5));
      expect(p.height, closeTo(200, 0.5));
    });

    testWidgets('a square photo on a wide window sits beside the words', (tester) async {
      await _pump(tester, wide, aspect: 1.0);
      final p = _picture(tester);
      expect(p.left, 0);
      expect(p.width, closeTo(p.height, 0.5));
      expect(_title(tester).left, greaterThanOrEqualTo(p.right));
    });
  });

  group('the host\'s size', () {
    for (final (size, share) in [('small', 0.3), ('medium', 0.45), ('large', 0.6)]) {
      testWidgets('$size is its share of the screen, at the photo\'s shape', (tester) async {
        await _pump(tester, wide, band: {'cover_size': size});
        final p = _picture(tester);
        expect(p.height, closeTo(900 * share, 0.5));
        expect(p.width, closeTo(900 * share * 2, 0.5));
      });
    }

    testWidgets('full is the whole width', (tester) async {
      await _pump(tester, wide, band: {'cover_size': 'full'});
      final p = _picture(tester);
      expect(p.width, closeTo(1400, 0.5));
      expect(p.height, closeTo(700, 0.5));
    });

    testWidgets('a size never makes a photo wider than the room', (tester) async {
      await _pump(tester, device, band: {'cover_size': 'large'});
      final p = _picture(tester);
      expect(p.width, closeTo(400, 0.5));
      expect(p.height, closeTo(200, 0.5));
    });

    testWidgets('a drawing\'s size is its height', (tester) async {
      await _pump(tester, const Size(400, 1000), photo: false, band: {'cover_size': 'large'});
      final art = tester.getRect(find.byType(MotifBackground).first);
      expect(art.height, closeTo(600, 0.5));
      expect(art.width, closeTo(400, 0.5));
    });
  });

  group('the host\'s layout', () {
    testWidgets('on the left', (tester) async {
      await _pump(tester, wide, band: {'cover_layout': 'left'});
      final p = _picture(tester);
      expect(p.left, 0);
      expect(_title(tester).left, greaterThanOrEqualTo(p.right));
    });

    testWidgets('on the right', (tester) async {
      await _pump(tester, wide, band: {'cover_layout': 'right'});
      final p = _picture(tester);
      expect(p.right, closeTo(1400, 0.5));
      expect(_title(tester).right, lessThanOrEqualTo(p.left));
    });

    testWidgets('beside goes on top on a device', (tester) async {
      await _pump(tester, device, band: {'cover_layout': 'right'});
      final p = _picture(tester);
      expect(p.width, closeTo(400, 0.5));
      expect(_title(tester).top, greaterThanOrEqualTo(p.bottom));
    });

    testWidgets('as a card: inside the page, off the top edge, rounded', (tester) async {
      await _pump(tester, device, band: {'cover_layout': 'card'});
      final p = _picture(tester);
      expect(p.left, greaterThanOrEqualTo(24));
      expect(p.right, lessThanOrEqualTo(400 - 24));
      expect(p.top, greaterThanOrEqualTo(24));
      expect(find.ancestor(of: find.byType(Image).first, matching: find.byType(ClipRRect)), findsWidgets);
      expect(_title(tester).top, greaterThanOrEqualTo(p.bottom));
    });

    // WORDS ON IT (Journey 17): with Frame in, the cover layout still missing.
    testWidgets("words on it: the banner's words sit on the picture's lower half", (tester) async {
      for (final screen in [wide, device]) {
        await _pump(tester, screen, band: {'cover_layout': 'over'});
        final p = _picture(tester);
        final t = _title(tester);
        expect(p.width, closeTo(screen.width, 0.5), reason: 'the picture is the banner');
        expect(t.top, greaterThan(p.center.dy), reason: 'on its lower half');
        expect(t.bottom, lessThanOrEqualTo(p.bottom));
        expect(p.height, greaterThanOrEqualTo(320));
      }
    });

    testWidgets('not in the banner: the words alone at the top', (tester) async {
      await _pump(tester, wide, band: {'cover_layout': 'none'});
      expect(find.byType(Image), findsNothing);
      expect(_title(tester).top, lessThan(200));
    });
  });

  group('Look → Artwork finds the opening banner', () {
    test('the first block, when it is a banner with no picture of its own', () {
      final found = astOpeningBanner(_ast(), const {});
      expect(found, isNotNull);
      expect(found!.path, ['screens', 'home', 'children', 0]);
      expect(found.node['nid'], 'b1');
    });

    test('nothing when the banner has its own picture, or the page opens on something else', () {
      expect(astOpeningBanner(_ast({'background_image': 'https://img.example/x.jpg'}), const {}), isNull);
      final heading = <String, dynamic>{
        'screens': {
          'home': {
            'type': 'Page',
            'children': [
              {'type': 'Heading', 'content': 'Hi'},
            ],
          },
        },
      };
      expect(astOpeningBanner(heading, const {}), isNull);
    });
  });

  test("the app's words are the server's values, name for name", () {
    final src = File('$backendSourceRoot/lib/autogenesis/component_reference.ex').readAsStringSync();
    List<String> values(String prop) {
      final m = RegExp('"$prop" => ~w\\(([^)]*)\\)').firstMatch(src);
      expect(m, isNotNull, reason: 'the server declares $prop on the banner');
      return m!.group(1)!.trim().split(RegExp(r'\s+'));
    }

    expect([for (final (v, _) in kCoverLayouts) if (v.isNotEmpty) v], values('cover_layout'));
    expect([for (final (v, _) in kCoverSizes) if (v.isNotEmpty) v], values('cover_size'));
  });
}
