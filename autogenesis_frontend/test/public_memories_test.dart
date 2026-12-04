// MEMORIES ON PROFILES, THE APP HALF (PUBLIC-MEMORIES-PLAN, Sep 18 2026).
//
// Drawn in real fonts at 390 wide at 1x and at iOS's 3.1x. Each test fails on
// any exception or overflow and proves it reached its state by finding that
// state's own words.
//
//   * "On my profile" in a held memory's sheet (Sep 27 2026 – it was a card in
//     profile settings): the host's switch comes first (a private memory's
//     switch is off and cannot be turned on), and there is no photos switch
//     for anybody (owner: a guest would not have added photos they did not
//     want seen).
//   * The memory door: the calm line when the host kept it private.
//   * A public memory in the memory screen: read-only – no saving – and it
//     says why it is fewer pictures than the people who went can see.

import 'dart:io';

import 'package:autogenesis_frontend/ui/memory_screen.dart';
import 'package:autogenesis_frontend/widgets/event_artwork.dart';
import 'package:autogenesis_frontend/widgets/media_actions.dart';
import 'package:autogenesis_frontend/widgets/memory_door.dart';
import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/ui/memories_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

const _scales = [1.0, 3.1];

Future<List<String>> _pump(WidgetTester tester, Widget home, double scale) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: nav!,
      ),
      home: home,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));

  final out = <String>[];
  Object? ex;
  while ((ex = tester.takeException()) != null) {
    out.add('$ex'.split('\n').first);
  }
  return out;
}

Map<String, dynamic> _row(int id, String title, {required bool public, required bool hosting, required bool shown}) => {
      'id': id,
      'title': title,
      'icon': '🛶',
      'date': '2026-08-02',
      'cover': '',
      'public': public,
      'hosting': hosting,
      'shown': shown,
    };

Build _memory(int id, String title) => Build.fromJson({
      'id': id,
      'title': title,
      'lifecycle': 'dated',
      'lifecycle_param': '2026-08-02',
      'lifecycle_next': '2026-08-02',
      'role': 'member',
      'status': 'ready',
    });

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });

  for (final scale in _scales) {
    testWidgets("a held memory's sheet: on my profile · ${scale}x", (tester) async {
      final svc = FakeUserChannel()
        ..profileMemoryRows = [
          _row(2, 'Pottery afternoon', public: true, hosting: false, shown: true),
          _row(3, 'Private dinner', public: false, hosting: false, shown: false),
        ];
      var hid = 0;
      Widget sheet(int id, String title) => Scaffold(
            body: MemoryHoldSheet(
              key: ValueKey(id),
              memory: _memory(id, title),
              profileMemories: svc.profileMemories,
              onSetOnProfile: (shown) => svc.setProfileMemory(id, shown: shown, door: 'gallery'),
              onHide: () => hid++,
            ),
          );

      var p = await _pump(tester, sheet(2, 'Pottery afternoon'), scale);
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('On my profile'), findsOneWidget);
      expect(find.text('Hide from my memories'), findsOneWidget);
      expect(find.textContaining('Include the photos'), findsNothing);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

      tester.widget<Switch>(find.byType(Switch)).onChanged!(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(svc.memoryCalls, ['set_profile_memory:2:shown=false:door=gallery']);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(find.text('Only the people who went see it.'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('memory-hide')));
      await tester.tap(find.byKey(const ValueKey('memory-hide')));
      expect(hid, 1);

      // The host keeps this one private: off, and it cannot be turned on.
      p = await _pump(tester, sheet(3, 'Private dinner'), scale);
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('The host keeps this one private.'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    });

    testWidgets('the memory door, kept private · ${scale}x', (tester) async {
      final p = await _pump(tester, const MemoryDoorScreen(shareToken: 'tok', available: false), scale);
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('This event has happened'), findsOneWidget);
      expect(find.text('Its memory is kept for the people who went.'), findsOneWidget);
    });

    testWidgets('somebody who went asks the host from the door · ${scale}x', (tester) async {
      var asked = 0;
      final p = await _pump(
        tester,
        MemoryDoorScreen(shareToken: 'tok', available: false, askToJoin: () async => asked++),
        scale,
      );
      expect(p, isEmpty, reason: p.join('\n'));
      await tester.tap(find.text('I went – ask the host to let me in'));
      await tester.pump();
      expect(asked, 1);
      expect(find.text('Asked – the host will see your name'), findsOneWidget);
    });

    testWidgets('a guest at the door is asked to sign in first · ${scale}x', (tester) async {
      var signIn = 0;
      final p = await _pump(
        tester,
        MemoryDoorScreen(shareToken: 'tok', available: false, onSignIn: () => signIn++),
        scale,
      );
      expect(p, isEmpty, reason: p.join('\n'));
      // One way back – the screen's own button (WALK-LOG journey 6: two).
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.text('Back'), findsNothing);
      await tester.tap(find.text('I went – sign in to ask the host'));
      await tester.pump();
      expect(signIn, 1);
    });

    testWidgets('a public memory is read-only · ${scale}x', (tester) async {
      final memory = <String, dynamic>{
        'id': 5,
        'title': 'Lake weekend',
        'icon': '🛶',
        'when': '2026-08-02',
        'art': {'accent': '#3366FF'},
        'media': [
          {'url': 'https://x/h1.jpg', 'kind': 'image', 'id': 'h1', 'likes': 0, 'liked': false},
        ],
        'came': {'count': 12, 'names': null},
        'can_open': false,
        'can_pin': false,
        'public': true,
      };

      final p = await _pump(tester, MemoryScreen(memory: memory, onOpenEvent: () {}), scale);
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('Shared by the people who went'), findsOneWidget);
      expect(find.byType(MediaSaveMenu), findsNothing);
      expect(find.text('Open the event'), findsNothing);
      expect(find.byIcon(Icons.favorite_border), findsNothing);

      // WALK-LOG journey 6: somebody signed out who went is offered the ask
      // here too, as the private door does.
      var signIn = 0;
      await _pump(tester, MemoryScreen(memory: memory, onOpenEvent: () {}, onSignIn: () => signIn++), scale);
      await tester.tap(find.text('I went – sign in to ask the host'));
      expect(signIn, 1);
    });

    // WALK-LOG journey 6, note 12: a public memory with no photos was a black
    // screen. It now wears its own face – the Memories tile's artwork – with
    // the line over it.
    testWidgets('a memory with no pictures shows its own face · ${scale}x', (tester) async {
      final memory = <String, dynamic>{
        'id': 6,
        'title': 'Book Club',
        'icon': '📚',
        'when': '2026-08-02',
        'art': {'accent': '#3366FF', 'surface': '#FBE9D0'},
        'media': <Object>[],
        'came': {'count': 4, 'names': null},
        'can_open': false,
        'can_pin': false,
        'public': true,
      };

      final p = await _pump(tester, MemoryScreen(memory: memory, onOpenEvent: () {}), scale);
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('No pictures from this one.'), findsOneWidget);
      expect(find.byType(EventArtwork), findsOneWidget);
      expect(find.text('📚'), findsOneWidget);
    });
  }
}
