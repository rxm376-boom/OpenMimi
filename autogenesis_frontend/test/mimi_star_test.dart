// THE MIMI STAR (owner, Sep 24 2026): the assistant's face, and the rules it
// keeps for every placement – in its disc under 48px, motion only at 48px and
// up and never when the device asks for less, and on a toast only when the
// words are Mimi's.
import 'package:autogenesis_frontend/snackbar_ext.dart';
import 'package:autogenesis_frontend/widgets/handle_all_sheet.dart';
import 'package:autogenesis_frontend/widgets/mimi_explainer.dart';
import 'package:autogenesis_frontend/widgets/mimi_star.dart';
import 'package:autogenesis_frontend/widgets/page_chrome.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child, {bool reduceMotion = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Scaffold(body: Center(child: child)),
      ),
    );

void main() {
  group('the art', () {
    test('under 48px it is in its disc; under 40px the small cut; 48 and up free', () {
      for (final pose in MimiPose.values) {
        final free = MimiStar.artFor(pose, disc: false, size: 96);
        final disc = MimiStar.artFor(pose, disc: true, size: 44);
        final small = MimiStar.artFor(pose, disc: true, size: 20);
        expect(disc, contains('<circle'), reason: '$pose disc');
        expect(small, contains('<circle'), reason: '$pose small disc');
        expect(free, isNot(contains('<circle')), reason: '$pose free');
        expect({free, disc, small}, hasLength(3), reason: '$pose: three different cuts');
      }
    });

    test('every pose has its own face', () {
      final faces = {for (final p in MimiPose.values) MimiStar.artFor(p, disc: false, size: 96)};
      expect(faces, hasLength(MimiPose.values.length));
    });

    test('nothing the app cannot draw: no <pattern>, no text, no embedded images', () {
      for (final pose in MimiPose.values) {
        for (final (disc, size) in [(false, 96.0), (true, 44.0), (true, 20.0)]) {
          final art = MimiStar.artFor(pose, disc: disc, size: size);
          expect(art, isNot(contains('<pattern')));
          expect(art, isNot(contains('<text')));
          expect(art, isNot(contains('<image')));
        }
      }
    });
  });

  group('the widget', () {
    // The app's own SVG reader, not resvg: the server can render anything and
    // the client cannot (autogenesis/CLAUDE.md), so this is the proof.
    testWidgets("flutter_svg reads every cut as a whole 200-square picture", (tester) async {
      for (final pose in MimiPose.values) {
        for (final (disc, size) in [(false, 96.0), (true, 44.0), (true, 20.0)]) {
          final info = await tester.runAsync(
            () => vg.loadPicture(SvgStringLoader(MimiStar.artFor(pose, disc: disc, size: size)), null),
          );
          expect(info, isNotNull, reason: '$pose disc=$disc size=$size');
          expect(info!.size, const Size(200, 200));
          info.picture.dispose();
        }
      }
    });

    testWidgets('draws every pose at every cut without an error', (tester) async {
      await tester.pumpWidget(_app(Wrap(children: [
        for (final p in MimiPose.values)
          for (final s in [20.0, 36.0, 44.0, 72.0, 112.0]) MimiStar(pose: p, size: s),
      ])));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(SvgPicture), findsNWidgets(MimiPose.values.length * 5));
    });

    testWidgets('decorative unless it is given a name', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(const Column(children: [
        MimiStar(size: 28),
        MimiStar(size: 28, semanticLabel: 'Mimi'),
      ])));
      expect(find.bySemanticsLabel('Mimi'), findsOneWidget);
      handle.dispose();
    });

    group('motion', () {
      setUp(() => MimiStar.ambientMotion = true);
      tearDown(() => MimiStar.ambientMotion = false);

      testWidgets('a large calm star breathes and a large working star bobs', (tester) async {
        for (final pose in [MimiPose.calm, MimiPose.working]) {
          await tester.pumpWidget(_app(MimiStar(pose: pose, size: 72)));
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.binding.hasScheduledFrame, isTrue, reason: '$pose keeps moving');
        }
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('still when small, when in its disc, for other poses, and when the device asks for less', (tester) async {
        final cases = <(Widget, bool)>[
          (const MimiStar(pose: MimiPose.calm, size: 36), false),
          (const MimiStar(pose: MimiPose.calm, size: 72, disc: true), false),
          (const MimiStar(pose: MimiPose.headsUp, size: 72), false),
          (const MimiStar(pose: MimiPose.calm, size: 72, motion: false), false),
          (const MimiStar(pose: MimiPose.working, size: 72), true),
        ];
        for (final (star, reduce) in cases) {
          await tester.pumpWidget(_app(star, reduceMotion: reduce));
          await tester.pumpAndSettle();
          expect(tester.binding.hasScheduledFrame, isFalse, reason: '$star reduce=$reduce');
        }
      });
    });
  });

  group('placements', () {
    testWidgets("the desk's button wears the star and keeps its name", (tester) async {
      await tester.pumpWidget(_app(PageChromeButton(
        tokens: DesignTokens.fallback(Brightness.light),
        icon: Icons.assistant_outlined,
        tooltip: "Mimi's Desk",
        badge: 2,
        glyph: const MimiStar(pose: MimiPose.headsUp, size: 30),
        onPressed: () {},
      )));
      expect(find.byType(MimiStar), findsOneWidget);
      expect(find.byTooltip("Mimi's Desk"), findsOneWidget);
      expect(find.byIcon(Icons.assistant_outlined), findsNothing);
    });

    testWidgets('only a toast in Mimi\'s voice wears her face', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) {
        ctx = c;
        return const SizedBox();
      }))));

      ScaffoldMessenger.of(ctx).showSnackBarCapped(const SnackBar(content: Text('Your session expired')));
      await tester.pumpAndSettle();
      expect(find.text('Your session expired'), findsOneWidget);
      expect(find.byType(MimiStar), findsNothing);

      ScaffoldMessenger.of(ctx).hideCurrentSnackBar();
      await tester.pumpAndSettle();
      ScaffoldMessenger.of(ctx).showSnackBarCapped(
        const SnackBar(content: Text("Mimi's on it")),
        mimi: MimiPose.happy,
      );
      await tester.pumpAndSettle();
      expect(find.text("Mimi's on it"), findsOneWidget);
      expect(tester.widget<MimiStar>(find.byType(MimiStar)).pose, MimiPose.happy);
      // Let the capped toast's own close timer run out.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });

    testWidgets("the explainer's who-is-Mimi row is the calm star in its disc – guests open it", (tester) async {
      await tester.pumpWidget(_app(const MimiExplainerBody(hostName: 'Sam', eventTitle: 'Taco night')));
      final stars = tester.widgetList<MimiStar>(find.byType(MimiStar)).toList();
      expect(stars, hasLength(1));
      expect(stars.single.pose, MimiPose.calm);
      expect(stars.single.size, lessThan(kMimiStarDiscBelow));
    });

    testWidgets('handing Mimi everything is the wink', (tester) async {
      await tester.pumpWidget(_app(SingleChildScrollView(
        child: HandleAllBody(loadPreview: () async => const [], apply: () async => null),
      )));
      await tester.pumpAndSettle();
      expect(tester.widget<MimiStar>(find.byType(MimiStar)).pose, MimiPose.wink);
    });
  });
}
