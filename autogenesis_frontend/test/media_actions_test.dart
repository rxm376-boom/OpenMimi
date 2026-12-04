// THE EVENT'S PHOTOS, FINISHED (Sep 16 2026): videos in the drop, and the
// heart, the cover and save wherever a picture opens. These pin what each
// person is shown and what each control sends — on the drop's tiles and in the
// full-screen viewer every surface now shares. Real fonts, so a footer that
// overflows at a device's width fails here.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/widgets/media_actions.dart';
import 'package:autogenesis_frontend/widgets/memory_drop.dart';
import 'package:autogenesis_frontend/widgets/photo_pager.dart';

import 'support/real_fonts.dart';

Map<String, dynamic> _drop({bool host = false}) => {
      'on': true,
      'can_add': true,
      'can_like': true,
      'can_moderate': host,
      'can_pin': host,
      'pin': 'p1',
      'gated': false,
      'items': [
        {'id': 'p1', 'url': 'https://x/p1.jpg', 'kind': 'image', 'likes': 0, 'liked': false},
        {
          'id': 'v1',
          'url': 'https://iframe.videodelivery.net/abc',
          'kind': 'video',
          'poster': 'https://videodelivery.net/abc/thumbnails/thumbnail.jpg',
          'likes': 2,
          'liked': false,
        },
      ],
    };

Future<List<String>> _pumpDrop(WidgetTester tester, Map<String, dynamic> data) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 900);
  addTearDown(tester.view.reset);

  final sent = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MemoryDrop(
          data: data,
          tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
          onAdd: () => sent.add('add'),
          onRemove: (id) => sent.add('remove:$id'),
          onOpen: (i) => sent.add('open:$i'),
          onSaveAll: () => sent.add('save_all'),
        ),
      ),
    ),
  );
  await tester.pump();
  return sent;
}

void main() {
  setUpAll(loadRealFonts);

  group('the drop', () {
    testWidgets('a clip is a tile with a play mark, and opens at its place', (tester) async {
      final sent = await _pumpDrop(tester, _drop());

      expect(find.byIcon(Icons.play_circle_fill_rounded), findsOneWidget);
      expect(find.text('Add'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.play_circle_fill_rounded));
      await tester.pump();
      expect(sent, ['open:1']);
    });

    testWidgets('save all sits beside Add, and the cover is marked for a host only', (tester) async {
      var sent = await _pumpDrop(tester, _drop(host: true));
      expect(find.byIcon(Icons.push_pin), findsOneWidget);

      await tester.tap(find.byTooltip('Save all'));
      await tester.pump();
      expect(sent, ['save_all']);

      sent = await _pumpDrop(tester, _drop());
      expect(find.byIcon(Icons.push_pin), findsNothing, reason: 'a guest was shown which photo is the cover');
    });

    testWidgets('an empty drop invites photos and videos, and offers no save', (tester) async {
      await _pumpDrop(tester, {..._drop(), 'items': <dynamic>[]});
      expect(find.text('Add photos or videos'), findsOneWidget);
      expect(find.byTooltip('Save all'), findsNothing);
    });
  });

  group('the viewer', () {
    Future<(List<(String, bool)>, List<String>)> pumpViewer(
      WidgetTester tester, {
      required bool canPin,
      int start = 0,
    }) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);

      final likes = <(String, bool)>[];
      final pins = <String>[];
      final items = (_drop()['items'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showMediaSet(
                  context,
                  items: items,
                  initialIndex: start,
                  canPin: canPin,
                  pin: 'p1',
                  hooks: MediaHooks(
                    onLike: (item, liked) async {
                      likes.add((mediaRef(item), liked));
                      return {'likes': liked ? 3 : 2, 'liked': liked};
                    },
                    onPin: (item, ref) async {
                      pins.add(ref);
                      return ref;
                    },
                    album: 'Housewarming',
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return (likes, pins);
    }

    testWidgets('a clip shows its still and plays on a tap, not on arrival', (tester) async {
      await pumpViewer(tester, canPin: false, start: 1);
      expect(find.bySemanticsLabel('Play video'), findsOneWidget);
      expect(find.text('2 of 2'), findsOneWidget);
    });

    testWidgets('the heart takes the server count', (tester) async {
      final (likes, _) = await pumpViewer(tester, canPin: false, start: 1);

      expect(find.text('2'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.favorite_border));
      await tester.pumpAndSettle();

      expect(likes, [('v1', true)]);
      expect(find.byIcon(Icons.favorite), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('Make cover'), findsNothing, reason: 'a guest was offered the cover');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a host sees which one is the cover, and can move it', (tester) async {
      final (_, pins) = await pumpViewer(tester, canPin: true);

      expect(find.text('Cover'), findsOneWidget);
      await tester.drag(find.byType(PhotoPager), const Offset(-400, 0));
      await tester.pumpAndSettle();

      expect(find.text('Make cover'), findsOneWidget);
      await tester.tap(find.text('Make cover'));
      await tester.pumpAndSettle();
      expect(pins, ['v1']);
      expect(find.text('Cover'), findsOneWidget);
    });

    testWidgets('save offers this one or all of them', (tester) async {
      await pumpViewer(tester, canPin: false);
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Save this one'), findsOneWidget);
      expect(find.text('Save all 2'), findsOneWidget);
    });
  });
}
