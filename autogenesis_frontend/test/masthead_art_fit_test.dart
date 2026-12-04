// THE MASTHEAD'S ART FITS THE BARE PICTURE ABOVE THE WORDS.
//
// The masthead stretched its artwork over the whole banner – words included –
// and then ramped the band's colour in from a third of the way down. A
// figure centred in that box sat behind the title with only its tip showing:
// the walk of Sep 22 read it as a dark triangle over "YOU'RE INVITED". The
// art now fits the picture area (everything below it is under the ramp's
// solid fill anyway), so the figure is seen whole.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

const _ast = <String, dynamic>{
  'initial_screen': 'home',
  'screens': {
    'home': {
      'type': 'Page',
      'children': [
        {
          'type': 'Band',
          'nid': 'b1',
          'background': 'accent',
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
    '<path d="M50 16 l4.6 13.4 13.4 4.6 -13.4 4.6 -4.6 13.4 -4.6 -13.4 -13.4 -4.6 13.4 -4.6 z" fill="accent"/>'
    '</svg>';

void main() {
  testWidgets('the drawing sits above the words, the height the event asked for', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 1200);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MotifScope(
          hero: _hero,
          motif: null,
          heroHeight: 240,
          child: SingleChildScrollView(
            child: AstRenderer(
              ast: _ast,
              state: const {},
              tokens: DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final art = tester.getRect(find.byType(MotifBackground).first);
    final title = tester.getRect(find.text('Taco Night'));

    expect(art.height, closeTo(240, 0.5), reason: 'the art should fill the picture area, not the banner');
    expect(art.bottom, lessThanOrEqualTo(title.top), reason: 'the art runs behind the words');
  });

  // Sep 27 2026 (owner): the drawing repeated itself at two scales and a wide
  // banner kept a thin slice of it. With the figure sent on its own, the
  // banner draws THAT, whole – the wide one in a wide banner, the square one
  // in a squarer one – and not the composed hero with its tile.
  const wide = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 400">'
      '<rect width="1200" height="400" fill="accent"/></svg>';
  const square = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 1200">'
      '<circle cx="600" cy="600" r="500" fill="accent"/></svg>';
  final figures = <Map>[
    {'svg': wide, 'aspect': 3.0},
    {'svg': square, 'aspect': 1.0},
  ];

  // Sep 27 2026 (owner: "why is it not consistent"): the host's photo is
  // drawn at ITS one shape at every width – the words start at the band's
  // width over the shape, not at a fixed height that flattens it on a desktop.
  for (final (width, aspect) in [(400.0, 2.0), (1400.0, 2.0), (1400.0, 1.5)]) {
    testWidgets('a photo banner ${width.toInt()} wide keeps its ${aspect}:1 shape', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = Size(width, 2400);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MotifScope(
            hero: null,
            motif: null,
            cover: 'https://img.example/court.jpg',
            coverAspect: aspect,
            heroHeight: 300,
            child: SingleChildScrollView(
              child: AstRenderer(
                ast: _ast,
                state: const {},
                tokens: DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light),
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      // The picture itself cannot load in a test; this is its box.
      while (tester.takeException() != null) {}

      final picture = tester.getRect(find.byType(Image).first);
      expect(picture.width, closeTo(width, 0.5));
      expect(picture.height, closeTo(width / aspect, 0.5), reason: 'the picture is the band width over its shape');
      expect(tester.getRect(find.text('Taco Night')).top, greaterThanOrEqualTo(picture.bottom), reason: 'the words start below it');
    });
  }

  // Sep 27 2026: the banner keeps the photo's point, like every other surface.
  testWidgets('a photo banner is aligned to the photo\'s point', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 1200);
    addTearDown(tester.view.reset);
    const focus = Alignment(0, 0.64);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MotifScope(
          hero: null,
          motif: null,
          cover: 'https://img.example/court.jpg',
          coverAspect: 2.0,
          coverFocus: focus,
          child: SingleChildScrollView(
            child: AstRenderer(
              ast: _ast,
              state: const {},
              tokens: DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    while (tester.takeException() != null) {}

    expect(tester.widget<Image>(find.byType(Image).first).alignment, focus);
  });

  test('the figure closest to the banner\'s shape is the one drawn', () {
    expect(MotifFigure.pick(figures, 6.0)!['svg'], wide);
    expect(MotifFigure.pick(figures, 1.3)!['svg'], square);
    expect(MotifFigure.pick(const [], 2.0), isNull);
    expect(MotifFigure.any(figures), isTrue);
    expect(MotifFigure.any(const []), isFalse);
  });

  for (final (label, size, expected) in [
    ('a desktop banner', const Size(1400, 1200), wide),
    ('a device banner', const Size(390, 1200), square),
  ]) {
    testWidgets('$label draws the figure whole, not the composed hero', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MotifScope(
            hero: _hero,
            motif: null,
            heroHeight: 240,
            figures: figures,
            child: SingleChildScrollView(
              child: AstRenderer(
                ast: _ast,
                state: const {},
                tokens: DesignTokens.fromThemeBlock(const {'accent': '#DC2626'}, Brightness.light),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(MotifFigure), findsOneWidget);
      expect(find.byType(MotifBackground), findsNothing, reason: 'not the composed hero with its tile');
      final drawn = tester.widget<SvgPicture>(find.descendant(of: find.byType(MotifFigure), matching: find.byType(SvgPicture)));
      expect(drawn.fit, BoxFit.contain, reason: 'whole, never cropped');
      final box = tester.getRect(find.byType(MotifFigure));
      expect(box.height, closeTo(240, 0.5));
      // The one whose shape fits this banner.
      expect(MotifFigure.pick(figures, box.width / box.height)!['svg'], expected);
    });
  }
}
