// HIDE FROM MY MEMORIES (owner, Sep 25 2026): one person takes one past event
// out of their own memories gallery. Holding a tile (a right-click with a
// mouse) offers it; Undo takes it back. What is hidden is listed on its own
// page, behind an icon-only button in Photos & files (owner, Sep 27 2026 – it
// was a card in profile settings); the wall itself still has no "Hidden" door.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/ui/memories_screen.dart';
import 'package:autogenesis_frontend/widgets/hidden_memories_card.dart';

import 'support/fake_user_channel.dart';

Build _event(int id, String title) => Build.fromJson({
      'id': id,
      'title': title,
      'lifecycle': 'dated',
      'lifecycle_param': '2026-08-01',
      'lifecycle_next': '2026-08-01',
      'role': 'owner',
      'status': 'ready',
    });

/// The hiding the real service does over the channel, held in a set.
class _HidingChannel extends FakeUserChannel {
  final Set<int> hidden = {};
  final List<String> calls = [];

  final Set<int> removed = {};

  @override
  bool isMemoryHidden(Build b) => hidden.contains(b.id);

  @override
  bool isMemoryRemoved(Build b) => removed.contains(b.id);

  @override
  Future<String?> removeMemoryForGood(int buildId) async {
    calls.add('$buildId:removed');
    removed.add(buildId);
    notifyListeners();
    return null;
  }

  @override
  Future<String?> setMemoryHidden(int buildId, bool h) async {
    calls.add('$buildId:$h');
    h ? hidden.add(buildId) : hidden.remove(buildId);
    notifyListeners();
    return null;
  }
}

void main() {
  testWidgets('hold a tile, hide it; Undo brings it back; the gallery has no Hidden door', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(900, 1400);
    addTearDown(tester.view.reset);

    final rosa = _event(1, "Dinner at Rosa's");
    final quiz = _event(2, 'Quiz night');
    final hidden = <int>{};
    final calls = <String>[];
    final refresh = ValueNotifier<int>(0);

    List<Build> shown() => [for (final b in [rosa, quiz]) if (!hidden.contains(b.id)) b];

    Future<String?> setHidden(Build b, bool h) async {
      calls.add('${b.id}:$h');
      h ? hidden.add(b.id) : hidden.remove(b.id);
      refresh.value++;
      return null;
    }

    await tester.pumpWidget(MaterialApp(
      home: MemoriesScreen(
        events: shown(),
        eventsOf: shown,
        artFor: (_) => null,
        onNeedArt: (_) {},
        onOpen: (_) {},
        refresh: refresh,
        onSetHidden: setHidden,
      ),
    ));
    await tester.pumpAndSettle();

    await tester.longPress(find.text("Dinner at Rosa's"));
    await tester.pumpAndSettle();
    // The sheet says where the way back is.
    expect(find.textContaining('Hidden memories, in Photos & files'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('memory-hide')));
    await tester.pumpAndSettle();
    expect(calls, ['1:true']);
    expect(find.text("Dinner at Rosa's"), findsNothing);
    // No door to a hidden copy of the gallery.
    expect(find.textContaining('Hidden ('), findsNothing);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(calls, ['1:true', '1:false']);
    expect(find.text("Dinner at Rosa's"), findsOneWidget);
  });

  testWidgets('Photos & files has the eye; it opens Hidden memories, and Show puts one back', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(900, 1400);
    addTearDown(tester.view.reset);

    final svc = _HidingChannel()
      ..buildList = [_event(1, "Dinner at Rosa's"), _event(2, 'Quiz night')];

    await tester.pumpWidget(MaterialApp(
      home: MemoriesScreen(
        events: [_event(2, 'Quiz night')],
        artFor: (_) => null,
        onNeedArt: (_) {},
        onOpen: (_) {},
        loadAlbum: (_, _) async => {'items': const [], 'events': const {}, 'total': 0, 'more': false},
        onOpenHidden: (c) => openHiddenMemories(c, svc),
      ),
    ));
    await tester.pumpAndSettle();
    // Not on the wall – behind Photos & files, as one icon.
    expect(find.byTooltip('Hidden memories'), findsNothing);
    await tester.tap(find.text('Photos & files'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Hidden memories'));
    await tester.pumpAndSettle();
    expect(find.text('Hidden memories'), findsOneWidget, reason: 'the page title');
    expect(find.textContaining('Nothing hidden'), findsOneWidget);

    // Hidden from the gallery – it shows up here, and only it.
    await svc.setMemoryHidden(1, true);
    await tester.pumpAndSettle();
    expect(find.text("Dinner at Rosa's"), findsOneWidget);
    expect(find.text('Quiz night'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('hidden-memory-show-1')));
    await tester.pumpAndSettle();
    expect(svc.calls.last, '1:false');
    expect(find.text("Dinner at Rosa's"), findsNothing);
    expect(find.textContaining('Nothing hidden'), findsOneWidget);
    expect(find.text('Back in your memories.'), findsOneWidget);
    // Let the snackbar's own timer run out before the test ends.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  // REMOVE FOR GOOD (owner, Sep 27 2026): on the Hidden memories page only,
  // behind a confirm; the memory leaves the page and does not come back.
  testWidgets('Hidden memories: remove one for good, after a confirm', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final svc = _HidingChannel()
      ..buildList = [_event(1, "Dinner at Rosa's"), _event(2, 'Quiz night')];
    svc.hidden.addAll({1, 2});

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: TextButton(onPressed: () => openHiddenMemories(c, svc), child: const Text('open')),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text("Dinner at Rosa's"), findsOneWidget);

    // Keep it hidden: nothing sent.
    await tester.tap(find.byKey(const ValueKey('hidden-memory-remove-1')));
    await tester.pumpAndSettle();
    expect(find.text('Remove for good?'), findsOneWidget);
    await tester.tap(find.text('Keep it hidden'));
    await tester.pumpAndSettle();
    expect(svc.calls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('hidden-memory-remove-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('hidden-memory-remove-confirm')));
    await tester.pumpAndSettle();
    expect(svc.calls, ['1:removed']);
    expect(find.text("Dinner at Rosa's"), findsNothing);
    expect(find.text('Quiz night'), findsOneWidget);
    expect(find.text('Removed for good.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('the gallery hold sheet has Hide, and never Remove for good', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(900, 1400);
    addTearDown(tester.view.reset);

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
    await tester.longPress(find.text("Dinner at Rosa's"));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('memory-hide')), findsOneWidget);
    expect(find.textContaining('Remove for good'), findsNothing);
  });

  test('a row that has not happened is never listed as a hidden memory', () {
    final svc = _HidingChannel()
      ..buildList = [
        Build.fromJson({
          'id': 3,
          'title': 'Next month',
          'lifecycle': 'dated',
          'lifecycle_param': '2099-01-01',
          'lifecycle_next': '2099-01-01',
          'role': 'owner',
      'status': 'ready',
        }),
      ];
    svc.hidden.add(3);
    expect(svc.hiddenMemories(), isEmpty);
  });
}
