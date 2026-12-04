// THE FRONT DOOR (FRONT-DOOR, Sep 18 2026): the logged-out landing and the
// notification ask, drawn at a device size, a desktop size and the largest
// text sizes. A layout that overflows fails here; one that merely looks wrong
// only shows in the renders:
//
//   RENDER=1 flutter test test/landing_render_test.dart --update-goldens
//
// Fonts: the real Montserrat (bundled with the app) for the headlines, and the
// SDK's Roboto for everything else (the theme below names it, so text with no
// family of its own does not fall back to the test engine's block glyphs).

import 'dart:io';

import 'package:autogenesis_frontend/auth/auth_state.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/ui/auth_screen.dart';
import 'package:autogenesis_frontend/ui/blank_event_form.dart';
import 'package:autogenesis_frontend/ui/create_app_dialog.dart';
import 'package:autogenesis_frontend/ui/landing_pieces.dart';
import 'package:autogenesis_frontend/ui/landing_screen.dart';
import 'package:autogenesis_frontend/ui/push_primer_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _render = Platform.environment['RENDER'] == '1';

class _FakeGoogle extends Fake with MockPlatformInterfaceMixin implements GoogleSignInPlatform {
  @override
  Future<void> init(InitParameters params) async {}

  @override
  bool supportsAuthenticate() => true;

  @override
  Stream<AuthenticationEvent>? get authenticationEvents => null;
}

Future<void> _loadFonts() async {
  ByteData file(String path) => ByteData.sublistView(File(path).readAsBytesSync());
  final sdk = '${Platform.environment['FLUTTER_ROOT'] ?? ''}/bin/cache/artifacts/material_fonts';
  final roboto = FontLoader('Roboto');
  for (final f in ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf', 'roboto-black.ttf']) {
    roboto.addFont(Future.value(file('$sdk/$f')));
  }
  await roboto.load();
  final montserrat = FontLoader('Montserrat');
  for (final f in ['Bold', 'BoldItalic', 'Black', 'BlackItalic']) {
    montserrat.addFont(Future.value(file('assets/fonts/Montserrat-$f.ttf')));
  }
  await montserrat.load();
  await (FontLoader('MaterialIcons')..addFont(Future.value(file('$sdk/materialicons-regular.otf')))).load();
}

Widget _app(Widget home, {double scale = 1}) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto'),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: home,
    );

Future<void> _size(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Decode the photos and settle the stickers, so a render shows them.
Future<void> _warm(WidgetTester tester) async {
  await tester.runAsync(() async {
    final context = tester.element(find.byType(Scaffold).first);
    for (final g in kLandingMemoryGroups) {
      for (final m in g) {
        await precacheImage(AssetImage(m.asset), context);
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  await tester.pump(const Duration(milliseconds: 800));
}

/// Tear the screen down inside the test body: the landing's clock is a
/// repeating ticker and the funnel's flush timer is pending until detached.
Future<void> _done(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  FunnelClient.instance.detach();
}

void main() {
  setUpAll(_loadFonts);

  for (final (label, size) in [('device', const Size(390, 844)), ('small_device', const Size(360, 640))]) {
    for (final scale in [1.0, 2.0, 3.1]) {
      testWidgets('landing, $label at ${scale}x text holds', (tester) async {
        await _size(tester, size);
        await tester.pumpWidget(_app(const LandingScreen(), scale: scale));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(find.text('Get started'), findsOneWidget);
        expect(find.text('Sign in'), findsOneWidget);
        // One door on a device: no mid-screen Create button.
        expect(find.text('Create an event'), findsNothing);
        if (_render && scale != 2.0) {
          await _warm(tester);
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/landing_${label}_${scale}x.png'));
        }
        await _done(tester);
      });
    }
  }

  for (final (label, size) in [('desktop', const Size(1280, 800)), ('laptop', const Size(1024, 700)), ('wide', const Size(1680, 1000))]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('landing, $label at ${scale}x text holds', (tester) async {
        await _size(tester, size);
        await tester.pumpWidget(_app(const LandingScreen(), scale: scale));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        // CREATE-PLAN §16: two doors on a wide screen, where the words are –
        // "Plan an event" (the sentence, signed out) and "Sign in".
        expect(find.text('Create an event'), findsNothing);
        expect(find.text('Plan an event'), findsOneWidget);
        expect(find.text('Sign in'), findsOneWidget);
        expect(find.text('Get started'), findsNothing);
        if (_render && (scale == 1.0 || label == 'desktop')) {
          await _warm(tester);
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/landing_${label}_${scale}x.png'));
        }
        await _done(tester);
      });
    }
  }

  testWidgets('the wall is what Mimi really does – no badge, no payments, no countdown', (tester) async {
    await _size(tester, const Size(390, 844));
    await tester.pumpWidget(_app(Scaffold(body: ListView(children: landingWallCards()))));
    expect(find.text('Mimi'), findsNothing);
    expect(find.textContaining('paid you'), findsNothing);
    expect(find.textContaining('DAYS TO GO'), findsNothing);
    expect(find.text("BOOK CLUB · NEXT MONTH'S BOOK"), findsOneWidget);
    expect(find.text('BIRTHDAY DINNER · WHERE?'), findsOneWidget);
    await _done(tester);
  });

  testWidgets('the wall and the photo slots stop under reduce motion', (tester) async {
    await _size(tester, const Size(390, 844));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto'),
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
      home: const LandingScreen(),
    ));
    expect(tester.hasRunningAnimations, isFalse);
    await _done(tester);
  });

  // ---- sign-in ------------------------------------------------------------

  Widget signIn({double scale = 1, String? title}) => ChangeNotifierProvider<AuthState>.value(
        value: AuthState(),
        child: _app(AuthScreen(title: title), scale: scale),
      );

  setUp(() {
    // No plugins in a widget test: stand in for Google's SDK (a native one,
    // so its own button draws) and answer Apple's availability check.
    GoogleSignInPlatform.instance = _FakeGoogle();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.aboutyou.dart_packages.sign_in_with_apple'),
      (call) async => true,
    );
  });

  for (final (label, size, scales) in [
    ('device', const Size(390, 844), [1.0, 3.1]),
    ('desktop', const Size(1280, 800), [1.0, 2.0]),
  ]) {
    for (final scale in scales) {
      testWidgets('sign-in, $label at ${scale}x text holds', (tester) async {
        await _size(tester, size);
        await tester.pumpWidget(signIn(scale: scale));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(find.text('Welcome to Mimi'), findsOneWidget);
        expect(find.text('Continue with Apple'), findsOneWidget);
        // A device chooses email as a step; a wide screen takes it inline.
        expect(find.text('Continue with email'), findsOneWidget);
        expect(find.byType(TextField), label == 'desktop' ? findsOneWidget : findsNothing);
        if (_render && scale == 1.0) {
          await _warm(tester);
          await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/sign_in_${label}_${scale}x.png'));
        }
        await tester.ensureVisible(find.text('Use a password instead'));
        await tester.tap(find.text('Use a password instead'));
        await tester.pump();
        expect(find.text('Sign in with a password'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _done(tester);
      });
    }
  }

  testWidgets('wide sign-in alternates the two halves of the slogan, nine seconds each', (tester) async {
    double shown(String text) => tester
        .widget<AnimatedOpacity>(find.ancestor(of: find.textContaining(text), matching: find.byType(AnimatedOpacity)).first)
        .opacity;
    await _size(tester, const Size(1280, 800));
    await tester.pumpWidget(signIn());
    await tester.pump();
    expect(shown('Memories'), 1);
    expect(shown('Plans'), 0);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(seconds: 1));
    expect(shown('Memories'), 1, reason: 'still the evening at 7 seconds');
    await tester.pump(const Duration(milliseconds: 2100));
    await tester.pump(const Duration(seconds: 1));
    expect(shown('Plans'), 1);
    expect(shown('Memories'), 0);
    if (_render) {
      await _warm(tester);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/sign_in_desktop_plans.png'));
    }
    await tester.pump(const Duration(seconds: 9));
    expect(shown('Memories'), 1);
    await _done(tester);
  });

  // The evening is painted over the whole wide landing; a painter claims every
  // tap unless told not to, and it swallowed the button's (FRONT-DOOR). Tap
  // the real doors and land on sign-in.
  for (final (label, size, door, heading) in [
    ('wide', const Size(1280, 800), 'Sign in', 'Welcome back'),
    ('device', const Size(390, 844), 'Sign in', 'Welcome back'),
  ]) {
    testWidgets('the landing\'s "$door" on a $label screen opens sign-in', (tester) async {
      await _size(tester, size);
      await tester.pumpWidget(ChangeNotifierProvider<AuthState>.value(
        value: AuthState(),
        child: _app(const LandingScreen()),
      ));
      await tester.pump();
      await tester.tap(find.text(door));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(AuthScreen), findsOneWidget);
      expect(find.text(heading), findsOneWidget);
      await _done(tester);
    });
  }

  // CREATE-PLAN §16 — THE DOORS THAT START SOMETHING OPEN THE SENTENCE. Tapped
  // for real (the painter trap above applies to these too), and followed
  // through: Build keeps the sentence on the device and asks for sign-in;
  // backing out of sign-in forgets it.
  for (final (label, size, door) in [
    ('wide', const Size(1280, 800), 'Plan an event'),
    ('device', const Size(390, 844), 'Get started'),
  ]) {
    testWidgets('the landing’s "$door" on a $label screen opens the sentence, signed out', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await _size(tester, size);
      await tester.pumpWidget(ChangeNotifierProvider<AuthState>.value(
        value: AuthState(),
        child: _app(const LandingScreen()),
      ));
      await tester.pump();
      await tester.tap(find.text(door));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      // The create sheet, without what needs an account.
      expect(find.byType(CreateAppDialog), findsOneWidget);
      expect(find.byType(AuthScreen), findsNothing);
      expect(find.byTooltip('Attach a file'), findsNothing);
      expect(find.text('Browse'), findsNothing);
      expect(find.text('Browse occasions'), findsNothing);
      expect(find.textContaining('sign in next'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.enterText(find.byType(TextField).first, 'taco night with the cousins');
      await tester.pump();
      await tester.ensureVisible(find.text('Build it'));
      await tester.tap(find.text('Build it'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byType(AuthScreen), findsOneWidget);
      expect(find.text('Sign in to build it'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('create_draft'), contains('taco night with the cousins'));
      expect(prefs.getString('create_intent'), isNotNull);

      // Back out of sign-in: nothing is kept for a later, unrelated sign-in.
      Navigator.of(tester.element(find.byType(AuthScreen))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(prefs.getString('create_draft'), isNull);
      expect(prefs.getString('create_intent'), isNull);

      // …but the sentence is: back lands on the sheet with it still typed
      // (the walk, Sep 23 2026), and Cancel is the way out.
      expect(find.byType(CreateAppDialog), findsOneWidget);
      expect(find.text('taco night with the cousins'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(CreateAppDialog), findsNothing);
      await _done(tester);
    });
  }

  testWidgets('a signed-out manual creator gets their title back when leaving sign-in', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _size(tester, const Size(390, 844));
    await tester.pumpWidget(ChangeNotifierProvider<AuthState>.value(
      value: AuthState(),
      child: _app(const LandingScreen()),
    ));
    await tester.pump();
    await tester.tap(find.text('Get started'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final blank = find.text('Start a blank event');
    await tester.ensureVisible(blank);
    await tester.tap(blank);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.enterText(find.byType(TextField), 'Saturday supper');
    await tester.pump();
    await tester.tap(find.text('Create event'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Sign in to create your event'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('create_draft'), contains('"blank":true'));
    Navigator.of(tester.element(find.byType(AuthScreen))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(BlankEventForm), findsOneWidget);
    expect(find.text('Saturday supper'), findsOneWidget);
    expect(prefs.getString('create_draft'), isNull);
    expect(prefs.getString('create_intent'), isNull);
    await _done(tester);
  });

  testWidgets('"I have an account" on the signed-out sheet goes to sign-in', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _size(tester, const Size(390, 844));
    await tester.pumpWidget(ChangeNotifierProvider<AuthState>.value(
      value: AuthState(),
      child: _app(const LandingScreen()),
    ));
    await tester.pump();
    await tester.tap(find.text('Get started'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.ensureVisible(find.text('I have an account – sign in'));
    await tester.tap(find.text('I have an account – sign in'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(AuthScreen), findsOneWidget);
    expect(find.text('Welcome back'), findsOneWidget);
    await _done(tester);
  });

  testWidgets('sign-in says why when the door does', (tester) async {
    await _size(tester, const Size(390, 844));
    await tester.pumpWidget(signIn(title: "Let's make your first event"));
    await tester.pump();
    expect(find.text("Let's make your first event"), findsOneWidget);
    expect(find.text('Welcome to Mimi'), findsNothing);
    await _done(tester);
  });

  testWidgets('the landing on a device keeps the evening to about a third', (tester) async {
    await _size(tester, const Size(390, 844));
    await tester.pumpWidget(_app(const LandingScreen()));
    await tester.pump();
    // The seam sits where the evening's block starts: under a line of lights
    // above "Memories", which is below two thirds of the screen at most.
    final memories = tester.getTopLeft(find.byType(LandingMemoryPair)).dy;
    expect(memories, greaterThan(844 * 0.6));
    final signIn = tester.getTopRight(find.text('Sign in')).dx;
    expect(signIn, greaterThan(390 - 60), reason: '"Sign in" sits at the right edge');
    await _done(tester);
  });

  for (final scale in [1.0, 3.1]) {
    testWidgets('the notification ask at ${scale}x text holds', (tester) async {
      await _size(tester, const Size(390, 844));
      bool? answer;
      await tester.pumpWidget(_app(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  answer = await showModalBottomSheet<bool>(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (_) => const PushPrimerSheet(),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
        scale: scale,
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Turn on notifications'), findsWidgets);
      if (_render) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
        await tester.pump();
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/push_primer_${scale}x.png'));
      }
      await tester.ensureVisible(find.text('Not now'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(answer, isFalse);
      await _done(tester);
    });
  }
}
