// THE PHOTO'S FRAME (owner, Sep 27 2026: "build both"). The point every crop of
// the host's photo keeps – found by Mimi or dragged by the host – is ONE
// alignment on every surface: the Look sheet's frame, the event's banner and
// the home's card.

import 'dart:io';

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/widgets/cover_framer.dart';
import 'package:autogenesis_frontend/widgets/event_artwork.dart';
import 'package:autogenesis_frontend/widgets/motif_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/transparent_images.dart';

void main() {
  setUpAll(() => HttpOverrides.global = TransparentImageHttpOverrides());

  test('a point becomes the same alignment everywhere', () {
    expect(coverAlignment({'x': 0.5, 'y': 0.5}), Alignment.center);
    expect(coverAlignment({'x': 0.0, 'y': 1.0}), Alignment.bottomLeft);
    expect(coverAlignment({'x': 0.75, 'y': 0.25}), const Alignment(0.5, -0.5));
    expect(coverAlignment({'x': 3, 'y': -1}), Alignment.topRight, reason: 'clamped to the picture');
    expect(coverAlignment(null), isNull);
    expect(coverAlignment({'x': 'a'}), isNull);
  });

  testWidgets('dragging the photo moves the frame and saves the point on letting go', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);

    final saved = <Offset>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CoverFramer(
          url: 'https://img.example/court.jpg',
          aspect: 2.0,
          by: 'auto',
          onSave: (x, y, _) async => saved.add(Offset(x, y)),
        ),
      ),
    ));
    // The picture resolves (a 1x1 test image: square, so it overflows a 2:1
    // frame top and bottom only).
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();

    expect(find.textContaining('Mimi framed it'), findsOneWidget);
    // Drag up by 50: the frame shows more of the bottom.
    await tester.drag(find.byKey(const ValueKey('cover-framer')), const Offset(0, -50));
    await tester.pumpAndSettle();

    expect(saved, hasLength(1));
    expect(saved.single.dx, closeTo(0.5, 0.001), reason: 'no overflow across, no move across');
    expect(saved.single.dy, greaterThan(0.6), reason: 'moved toward the bottom of the picture');
    final shown = tester.widget<Image>(find.descendant(of: find.byKey(const ValueKey('cover-framer')), matching: find.byType(Image)));
    expect((shown.alignment as Alignment).y, greaterThan(0.2));
  });

  testWidgets("the host's own framing can be handed back to Mimi", (tester) async {
    var handedBack = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CoverFramer(
          url: 'https://img.example/court.jpg',
          aspect: 2.0,
          focus: const {'x': 0.2, 'y': 0.9},
          by: 'host',
          onSave: (_, _, _) async {},
          onAuto: () async => handedBack++,
        ),
      ),
    ));
    await tester.pump();

    expect(find.textContaining('Your framing'), findsOneWidget);
    final shown = tester.widget<Image>(find.descendant(of: find.byKey(const ValueKey('cover-framer')), matching: find.byType(Image)));
    expect(shown.alignment, coverAlignment({'x': 0.2, 'y': 0.9}));

    await tester.tap(find.byKey(const ValueKey('cover-framer-auto')));
    expect(handedBack, 1);
  });

  testWidgets("the home's card keeps the point the event keeps", (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 200,
          child: EventArtwork(
            event: Build.fromJson({'id': 1, 'title': 'Pickup Basketball', 'status': 'ready'}),
            art: const {'photo': 'https://img.example/court.jpg', 'focus': {'x': 0.5, 'y': 0.85}, 'aspect': 2.0},
            labelled: false,
          ),
        ),
      ),
    ));
    await tester.pump();

    final shown = tester.widget<Image>(find.byType(Image).first);
    expect(shown.alignment, coverAlignment({'x': 0.5, 'y': 0.85}));
  });
}
