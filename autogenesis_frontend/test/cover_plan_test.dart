// COVER-PLAN (owner, Sep 28 2026) – one background behind the whole page,
// the background's own controls, and light or dark by the picture.

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';
import 'package:autogenesis_frontend/widgets/page_artwork.dart';
import 'package:autogenesis_frontend/widgets/theme_token_controls.dart';
import 'package:autogenesis_frontend/widgets/cover_framer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _page({String background = 'accent', String? fill}) => {
      'initial_screen': 'home',
      'screens': {
        'home': {
          'type': 'Page',
          'children': [
            {
              'type': 'Band',
              'nid': 'b1',
              'background': background,
              if (fill != null) 'fill': fill,
              'children': [
                {'type': 'Heading', 'nid': 'h1', 'content': 'Pickup Basketball'},
              ],
            },
          ],
        },
      },
      'state': <String, dynamic>{},
    };

const _hero = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
    '<rect width="100" height="100" fill="accent"/></svg>';

// A deep accent, so the fill's on-colour text (white) and the page's own text
// (dark) cannot be the same colour by accident.
final _tokens = DesignTokens.fromThemeBlock(const {'accent': '#2E1A47'}, Brightness.light);

Future<void> _pump(WidgetTester tester, Map<String, dynamic> ast) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(400, 1000);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: MotifScope(
        hero: _hero,
        motif: null,
        heroHeight: 200,
        child: SingleChildScrollView(
          child: AstRenderer(ast: ast, state: const {}, tokens: _tokens),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

// The painted fills in the tree: the accent band's gradient, when it is drawn.
int _gradients(WidgetTester tester) => tester
    .widgetList<DecoratedBox>(find.byType(DecoratedBox))
    .where((d) => d.decoration is BoxDecoration && (d.decoration as BoxDecoration).gradient != null)
    .length;

Color? _titleColour(WidgetTester tester) {
  final rich = tester.widgetList<RichText>(find.byType(RichText)).firstWhere(
        (r) => r.text.toPlainText().contains('Pickup Basketball'),
      );
  return rich.text.style?.color ?? (rich.text as TextSpan).children?.first.style?.color;
}

void main() {
  group('one background behind the whole page (§1)', () {
    testWidgets('under a cover the opening banner paints no fill and uses the page colours', (tester) async {
      await _pump(tester, _page());
      final onPage = _gradients(tester);
      final onPageInk = _titleColour(tester);

      await _pump(tester, _page(fill: 'own'));
      // "Banner colour" brings the template's fill back under the picture…
      expect(_gradients(tester), greaterThan(onPage));
      // …and with it the on-colour text the fill needs.
      expect(_titleColour(tester), isNot(onPageInk));
    });

    testWidgets('a banner with no fill still takes the cover – it no longer jumps into a strip above', (tester) async {
      await _pump(tester, _page(background: 'none'));
      expect(find.byType(MotifHero), findsNothing);
      final art = tester.getRect(find.byType(MotifBackground).first);
      final title = tester.getRect(find.text('Pickup Basketball'));
      expect(art.bottom, lessThanOrEqualTo(title.top));
    });
  });

  group('the background\'s strength and blur (§2)', () {
    test('without the sliders the page looks exactly as before', () {
      expect(PageGround.washFor(const {'treatment': 'tint'}, dark: false), 0.85);
      expect(PageGround.washFor(const {'treatment': 'vivid'}, dark: false), 0.55);
      expect(PageGround.washFor(const {'treatment': 'vivid'}, dark: true), 0.62);
      expect(PageGround.blurFor(const {'blur': true}), 26);
      expect(PageGround.blurFor(const {'blur': false}), 0);
    });

    test('Strength runs from a hint to the full picture, and never past the readable floor', () {
      expect(PageGround.washFor(const {'strength': 0}, dark: false), closeTo(0.9, 1e-9));
      expect(PageGround.washFor(const {'strength': 1}, dark: false), closeTo(0.45, 1e-9));
      expect(PageGround.washFor(const {'strength': 1}, dark: true), closeTo(0.52, 1e-9));
      // Out of range is clamped, not trusted.
      expect(PageGround.washFor(const {'strength': 7}, dark: false), closeTo(0.45, 1e-9));
    });

    test('Blur runs from sharp to very soft, and the host\'s value beats the ground\'s own', () {
      expect(PageGround.blurFor(const {'blur': true, 'blur_level': 0}), 0);
      expect(PageGround.blurFor(const {'blur': false, 'blur_level': 1}), 40);
    });
  });

  group('light or dark by the picture (§3)', () {
    Map<String, dynamic> build(String? tone) => {
          'artwork': {'cover_image': 'https://x/cover.jpg', 'cover_tone': tone},
        };

    testWidgets('the cover\'s tone beats the look\'s mode; the host\'s own mode beats both', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(Builder(builder: (c) {
        ctx = c;
        return const SizedBox();
      }));

      expect(eventBrightness(ctx, const {'mode': 'light'}, build('dark')), Brightness.dark);
      expect(eventBrightness(ctx, const {'mode': 'dark'}, build('light')), Brightness.light);
      expect(eventBrightness(ctx, const {'mode': 'light', 'mode_by': 'host'}, build('dark')), Brightness.light);
      // Not read yet, or no photo on top: the look's mode, as before.
      expect(eventBrightness(ctx, const {'mode': 'dark'}, build(null)), Brightness.dark);
      expect(eventBrightness(ctx, const {'mode': 'light'}, {'artwork': {'cover_tone': 'dark'}}), Brightness.light);
    });

    testWidgets('Mode offers "Match the cover"; a mode tapped is marked the host\'s', (tester) async {
      final sent = <Map<String, dynamic>>[];
      Future<void> pump(Map<String, dynamic> theme) => tester.pumpWidget(MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ThemeTokenControls(
                  theme: theme,
                  onChange: sent.add,
                  rows: const ['mode'],
                  coverTone: 'dark',
                ),
              ),
            ),
          ));

      await pump(const {'mode': 'light'});
      final match = find.widgetWithText(ChoiceChip, 'Match the cover (dark)');
      expect(tester.widget<ChoiceChip>(match).selected, isTrue);
      // The look's own "light" is not in force, so it is not lit.
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'light')).selected, isFalse);

      await tester.tap(find.widgetWithText(ChoiceChip, 'dark'));
      expect(sent.last, {'mode': 'dark', 'mode_by': 'host'});

      await pump(const {'mode': 'dark', 'mode_by': 'host'});
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'dark')).selected, isTrue);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Match the cover (dark)'));
      expect(sent.last, {'mode_by': ''});
    });
  });

  group('zoom, tint and a moving cover (§5)', () {
    test('the tint is the event\'s own colours – the same as the server\'s', () {
      // cover_tint_test.exs pins these same two colours for the same accents.
      expect(coverTintFor(const {'accent': '#D9620E', 'accent2': '#D6337A', 'cover_tint': 0.8}), {
        'strength': 0.8,
        'shadow': '#361804',
        'highlight': '#e47aa9',
      });
      expect(coverTintFor(const {'accent': '#D9620E', 'cover_tint': ''}), isNull);
      expect(coverTintFor(const {'accent': '#D9620E'}), isNull);
    });

    test('no strength is no filter; all the way, black goes to the shadow', () {
      expect(coverTintFilter(const {'strength': 0, 'shadow': '#000000', 'highlight': '#ffffff'}), isNull);
      expect(coverTintFilter(null), isNull);
      expect(coverTintFilter(const {'strength': 1, 'shadow': '#361804', 'highlight': '#e47aa9'}), isNotNull);
    });

    test('zoom is read off the point, 1 to 3', () {
      expect(coverZoom(null), 1);
      expect(coverZoom(const {'x': 0.5, 'y': 0.5}), 1);
      expect(coverZoom(const {'x': 0.5, 'y': 0.5, 'zoom': 2.5}), 2.5);
      expect(coverZoom(const {'zoom': 9}), 3);
    });

    testWidgets('the photo is tinted, zoomed about its point and, when asked, drifts', (tester) async {
      Future<void> pump(Widget w, {bool still = false}) => tester.pumpWidget(MediaQuery(
            data: MediaQueryData(disableAnimations: still),
            child: Directionality(textDirection: TextDirection.ltr, child: w),
          ));

      await pump(dressCover(const SizedBox(), zoom: 2, alignment: const Alignment(-0.5, 0.2)));
      final t = tester.widget<Transform>(find.byType(Transform).first);
      expect(t.alignment, const Alignment(-0.5, 0.2));
      expect(find.byType(ClipRect), findsOneWidget);

      await pump(dressCover(const SizedBox(), tint: const {'strength': 1, 'shadow': '#361804', 'highlight': '#e47aa9'}));
      expect(find.byType(ColorFiltered), findsOneWidget);

      await pump(dressCover(const SizedBox(), drift: true));
      expect(find.byType(CoverDrift), findsOneWidget);
      expect(find.byType(AnimatedBuilder), findsWidgets);

      // Reduce motion stops it where it stands.
      await pump(dressCover(const SizedBox(key: ValueKey('photo')), drift: true), still: true);
      expect(find.descendant(of: find.byType(CoverDrift), matching: find.byType(AnimatedBuilder)), findsNothing);

      // Nothing asked, nothing added.
      await pump(dressCover(const SizedBox(key: ValueKey('bare'))));
      expect(find.byType(Transform), findsNothing);
      expect(find.byType(ColorFiltered), findsNothing);
    });

    testWidgets('Frame shows the photo tinted, as the event does', (tester) async {
      Future<void> pump(Map? tint) => tester.pumpWidget(MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                child: CoverFramer(
                  url: 'https://example.test/photo.jpg',
                  aspect: 2,
                  tint: tint,
                  onSave: (_, _, _) async {},
                ),
              ),
            ),
          ));
      await pump(const {'strength': 0.8, 'shadow': '#361804', 'highlight': '#e47aa9'});
      expect(find.byType(ColorFiltered), findsOneWidget);
      await pump(null);
      expect(find.byType(ColorFiltered), findsNothing);
    });

    testWidgets('Frame\'s zoom slider saves the zoom with the point', (tester) async {
      final saved = <List<double>>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: CoverFramer(
              url: 'https://example.test/photo.jpg',
              aspect: 2,
              focus: const {'x': 0.5, 'y': 0.5},
              onSave: (x, y, zoom) async => saved.add([x, y, zoom]),
            ),
          ),
        ),
      ));
      await tester.drag(find.byKey(const ValueKey('cover-framer-zoom')), const Offset(200, 0));
      await tester.pump();
      expect(saved, isNotEmpty);
      expect(saved.last[0], 0.5);
      expect(saved.last[2], greaterThan(1));
    });
  });
}
