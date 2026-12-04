// MEMORY TILES AND THE PHOTO SHEET UNDER A MOUSE (owner, Sep 29 2026).
//
//   * every memory tile – the gallery's and the home shelf's – says how many
//     photos and files it holds, bottom right, with a media mark (drawn and
//     said); a payload that did not measure it draws nothing;
//   * on the web each gallery tile carries its menu as a corner button, shown
//     only under the mouse: the hold sheet's two settings (on my profile,
//     hide) as a menu under it;
//   * THE PREVIEW: under a mouse, after a short rest, the tile swipes through
//     the memory's files in place ("2 / 3"); a long press opens them in a
//     sheet with Open and the memory's settings under them;
//   * a photo in an event's Photos section answers a mouse: the picture eases
//     in inside its frame and the frame takes the event's accent.
//
// Run: `flutter test test/memory_tiles_test.dart`
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/ui/album_screen.dart';
import 'package:autogenesis_frontend/ui/memories_grid.dart';
import 'package:autogenesis_frontend/ui/memories_screen.dart';
import 'package:autogenesis_frontend/widgets/memory_drop.dart';

Build _event(int id, String title, {int? count}) => Build.fromJson({
      'id': id,
      'title': title,
      'lifecycle': 'dated',
      'lifecycle_param': '2026-08-01',
      'lifecycle_next': '2026-08-01',
      'role': 'owner',
      'status': 'ready',
      'memories_count': ?count,
    });

const _files = [
  {'id': 'a', 'url': 'https://x/files/1/a.pdf', 'kind': 'file', 'caption': 'Menu.pdf'},
  {'id': 'b', 'url': 'https://x/files/1/b.pdf', 'kind': 'file', 'caption': 'Receipts.pdf'},
  {'id': 'c', 'url': 'https://x/files/1/c.pdf', 'kind': 'file', 'caption': 'Seating.pdf'},
];

/// A mouse resting on [f].
Future<TestGesture> _hover(WidgetTester tester, Finder f) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  await mouse.moveTo(tester.getCenter(f));
  await tester.pump();
  return mouse;
}

Future<void> _size(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

void main() {
  group('the count', () {
    testWidgets('the gallery tile: bottom right, drawn and said', (tester) async {
      await _size(tester, const Size(900, 1200));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MemoriesGrid(
              events: [_event(1, "Dinner at Rosa's", count: 7), _event(2, 'Quiz night', count: 0), _event(3, 'Unmeasured')],
              artFor: (_) => null,
              whenLine: (_) => '1 Aug',
              dateOf: (b) => b.pastDay,
              onOpen: (_) {},
              gallery: true,
            ),
          ),
        ),
      ));
      await tester.pump();

      expect(find.byKey(const ValueKey('memory-count')), findsNWidgets(2), reason: 'measured ones only – 0 included');
      expect(find.text('7'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('7 photos and files')), findsOneWidget);
      // Bottom right: right of the day line, on its row.
      final count = tester.getRect(find.text('7'));
      final day = tester.getRect(find.text('1 Aug').first);
      expect(count.left, greaterThan(day.right));
      expect((count.center.dy - day.center.dy).abs(), lessThan(4));
    });

    testWidgets('the home shelf tile has it too', (tester) async {
      await _size(tester, const Size(500, 900));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 160,
            child: MemoryTile(event: _event(1, 'Book club', count: 1), art: null, whenLine: '23 Sep', onTap: () {}),
          ),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const ValueKey('memory-count')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('1 photo or file')), findsOneWidget);
    });
  });

  group('the menu button (web)', () {
    tearDown(() => MemoriesScreen.menuButtons = false);

    testWidgets('only where the screen asks for it', (tester) async {
      await _size(tester, const Size(900, 1200));
      MemoriesScreen.menuButtons = false;
      await tester.pumpWidget(MaterialApp(
        home: MemoriesScreen(
          events: [_event(1, "Dinner at Rosa's")],
          artFor: (_) => null,
          onNeedArt: (_) {},
          onOpen: (_) {},
          onSetHidden: (_, _) async => null,
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('memory-menu-1')), findsNothing, reason: 'a device holds the tile');
    });

    testWidgets("the corner opens the two settings; Hide hides, with its Undo", (tester) async {
      await _size(tester, const Size(900, 1200));
      MemoriesScreen.menuButtons = true;
      final calls = <String>[];
      final profile = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: MemoriesScreen(
          events: [_event(1, "Dinner at Rosa's")],
          artFor: (_) => null,
          onNeedArt: (_) {},
          onOpen: (_) {},
          onSetHidden: (b, h) async {
            calls.add('${b.id}:$h');
            return null;
          },
          profileMemories: () async => [
            {'id': 1, 'public': true, 'hosting': true, 'shown': false},
          ],
          onSetOnProfile: (b, shown) async {
            profile.add('${b.id}:$shown');
            return [
              {'id': 1, 'public': true, 'hosting': true, 'shown': shown},
            ];
          },
        ),
      ));
      await tester.pumpAndSettle();

      // Only under the mouse.
      expect(find.byKey(const ValueKey('memory-menu-1')), findsNothing);
      final mouse = await _hover(tester, find.text("Dinner at Rosa's"));
      expect(find.byKey(const ValueKey('memory-menu-1')), findsOneWidget);
      await mouse.moveTo(const Offset(890, 1190));
      await tester.pump();
      expect(find.byKey(const ValueKey('memory-menu-1')), findsNothing, reason: 'gone with the mouse');
      await mouse.moveTo(tester.getCenter(find.text("Dinner at Rosa's")));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('memory-menu-1')));
      await tester.pumpAndSettle();
      expect(find.text('On my profile'), findsOneWidget);
      expect(find.text('Only the people who went see it.'), findsOneWidget, reason: "the sheet's own line");
      expect(find.text('Hide from my memories'), findsOneWidget);

      await tester.tap(find.text('On my profile'));
      await tester.pumpAndSettle();
      expect(profile, ['1:true']);
      expect(find.text('On your profile.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('memory-menu-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide from my memories'));
      await tester.pumpAndSettle();
      expect(calls, ['1:true']);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(calls, ['1:true', '1:false']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a private memory: the profile item says why, and cannot be picked', (tester) async {
      await _size(tester, const Size(900, 1200));
      MemoriesScreen.menuButtons = true;
      final profile = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: MemoriesScreen(
          events: [_event(1, "Dinner at Rosa's")],
          artFor: (_) => null,
          onNeedArt: (_) {},
          onOpen: (_) {},
          onSetHidden: (_, _) async => null,
          profileMemories: () async => [
            {'id': 1, 'public': false, 'hosting': false, 'shown': false},
          ],
          onSetOnProfile: (b, shown) async {
            profile.add('${b.id}:$shown');
            return const [];
          },
        ),
      ));
      await tester.pumpAndSettle();
      await _hover(tester, find.text("Dinner at Rosa's"));
      await tester.tap(find.byKey(const ValueKey('memory-menu-1')));
      await tester.pumpAndSettle();
      expect(find.text('The host keeps this one private.'), findsOneWidget);
      await tester.tap(find.text('On my profile'));
      await tester.pumpAndSettle();
      expect(profile, isEmpty);
    });
  });

  group('the preview', () {
    testWidgets('under a mouse the tile swipes through its files in place, and a tap opens the memory', (tester) async {
      await _size(tester, const Size(900, 1200));
      final asked = <int>[];
      final opened = <int>[];
      await tester.pumpWidget(MaterialApp(
        home: MemoriesScreen(
          events: [_event(1, "Dinner at Rosa's", count: 3)],
          artFor: (_) => null,
          onNeedArt: (_) {},
          onOpen: (b) => opened.add(b.id),
          loadFiles: (b) async {
            asked.add(b.id);
            return [for (final f in _files) Map<String, dynamic>.from(f)];
          },
        ),
      ));
      await tester.pumpAndSettle();

      final mouse = await _hover(tester, find.text("Dinner at Rosa's"));
      expect(find.byKey(const ValueKey('memory-files-pager')), findsNothing, reason: 'not the moment the mouse crosses it');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('memory-files-pager')), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('Menu.pdf'), findsOneWidget);

      await tester.drag(find.byKey(const ValueKey('memory-files-pager')), const Offset(-400, 0));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(find.text("Dinner at Rosa's"), findsOneWidget, reason: 'its name stays on it');

      await tester.tap(find.text('Receipts.pdf'));
      await tester.pumpAndSettle();
      expect(opened, [1]);

      await mouse.moveTo(const Offset(890, 1190));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('memory-files-pager')), findsNothing, reason: 'the cover is back');
      expect(asked, [1], reason: 'asked once');
    });

    testWidgets('a long press opens the files, Open, and the settings under them', (tester) async {
      await _size(tester, const Size(390, 900));
      final calls = <String>[];
      final opened = <int>[];
      await tester.pumpWidget(MaterialApp(
        home: MemoriesScreen(
          events: [_event(1, "Dinner at Rosa's", count: 3)],
          artFor: (_) => null,
          onNeedArt: (_) {},
          onOpen: (b) => opened.add(b.id),
          onSetHidden: (b, h) async {
            calls.add('${b.id}:$h');
            return null;
          },
          loadFiles: (b) async => [for (final f in _files) Map<String, dynamic>.from(f)],
        ),
      ));
      await tester.pumpAndSettle();

      await tester.longPress(find.text("Dinner at Rosa's"), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.byKey(const ValueKey('memory-open')), findsOneWidget);
      expect(find.byKey(const ValueKey('memory-hide')), findsOneWidget, reason: "the settings didn't go anywhere");

      await tester.drag(find.byKey(const ValueKey('memory-files-pager')), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('memory-hide')));
      await tester.tap(find.byKey(const ValueKey('memory-hide')));
      await tester.pumpAndSettle();
      expect(calls, ['1:true']);

      // Open goes in.
      await tester.longPress(find.text("Dinner at Rosa's"), warnIfMissed: false);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('memory-open')));
      await tester.pumpAndSettle();
      expect(opened, [1]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a right-click still opens the settings alone', (tester) async {
      await _size(tester, const Size(900, 1200));
      await tester.pumpWidget(MaterialApp(
        home: MemoriesScreen(
          events: [_event(1, "Dinner at Rosa's")],
          artFor: (_) => null,
          onNeedArt: (_) {},
          onOpen: (_) {},
          onSetHidden: (_, _) async => null,
          loadFiles: (b) async => [for (final f in _files) Map<String, dynamic>.from(f)],
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Dinner at Rosa's"), buttons: kSecondaryButton, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('memory-hide')), findsOneWidget);
      expect(find.byKey(const ValueKey('memory-files-pager')), findsNothing);
      expect(find.byKey(const ValueKey('memory-open')), findsNothing);
    });
  });

  testWidgets('Photos & files answers a mouse the same way', (tester) async {
    await _size(tester, const Size(900, 900));
    await tester.pumpWidget(MaterialApp(
      home: AlbumScreen(
        load: (offset, limit) async => {
          'items': [
            {'id': 'v1', 'url': 'https://x/v1.mp4', 'kind': 'video', 'build_id': 1, 'on': '2026-09-20T18:00:00Z'},
          ],
          'events': {
            '1': {'title': "Dinner at Rosa's"},
          },
          'total': 1,
          'more': false,
        },
        onOpenEvent: (_) {},
      ),
    ));
    await tester.pumpAndSettle();
    final tile = find.byIcon(Icons.play_circle_outline);
    expect(tile, findsOneWidget);
    AnimatedScale scale() => tester.widget<AnimatedScale>(find.ancestor(of: tile, matching: find.byType(AnimatedScale)));
    expect(scale().scale, 1);
    final mouse = await _hover(tester, tile);
    await tester.pumpAndSettle();
    expect(scale().scale, greaterThan(1));
    await mouse.moveTo(const Offset(890, 890));
    await tester.pumpAndSettle();
    expect(scale().scale, 1);
  });

  testWidgets('a photo answers a mouse: it eases in and its frame takes the accent', (tester) async {
    await _size(tester, const Size(500, 900));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MemoryDrop(
          data: const {
            'on': true,
            'files': true,
            'items': [
              {'id': 'f1', 'url': 'https://x/files/prompt-uploads/1/receipts.pdf', 'kind': 'file', 'caption': 'Receipts.pdf'},
            ],
          },
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          onAdd: () {},
          onRemove: (_) {},
        ),
      ),
    ));
    await tester.pump();
    AnimatedScale scale() => tester.widget<AnimatedScale>(find.ancestor(of: find.text('Receipts.pdf'), matching: find.byType(AnimatedScale)));
    expect(scale().scale, 1);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Receipts.pdf')));
    await tester.pumpAndSettle();
    expect(scale().scale, greaterThan(1));

    await mouse.moveTo(const Offset(490, 890));
    await tester.pumpAndSettle();
    expect(scale().scale, 1);
  });
}
