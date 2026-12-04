// THE WAY INTO AN EVENT (owner, Sep 25 2026: "when going into an event, i
// just want that specific events artwork"). The screen shown while an event
// opens wears the event – its drawing, its name, its colours – instead of
// Mimi's own loading screen.

import 'dart:ui' as ui;

import 'package:autogenesis_frontend/models/build.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/widgets/event_artwork.dart';
import 'package:autogenesis_frontend/widgets/house_palette.dart';
import 'package:autogenesis_frontend/widgets/event_opening.dart';
import 'package:autogenesis_frontend/widgets/mimi_loading.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

const _svg = '<svg xmlns="http://www.w3.org/2000/svg" width="320" height="240">'
    '<rect width="320" height="240" fill="#FF7A59"/></svg>';

const _art = {'card': _svg, 'accent': '#2E1A47', 'ink': '#FFFFFF', 'surface': '#FDE7D8'};

Future<FakeUserChannel> _pump(WidgetTester tester,
    {Map<String, dynamic>? art, double scale = 1, String? title = 'Pool Party', Build? event, Size size = const Size(320, 640)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final svc = FakeUserChannel();
  if (art != null) svc.art[7] = Map<String, dynamic>.from(art);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    builder: (ctx, nav) => MediaQuery(data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)), child: nav!),
    home: EventOpening(svc: svc, buildId: 7, title: title, icon: '🏊', event: event),
  ));
  await tester.pump(const Duration(milliseconds: 300));
  return svc;
}

// The colour the screen is painted (an AnimatedContainer's `color` is its
// decoration's).
Color? _ground(WidgetTester tester) =>
    (tester.widget<AnimatedContainer>(find.byType(AnimatedContainer)).decoration as BoxDecoration?)?.color;

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets("it wears the event it opens: the home's own drawing, its name and its colours", (tester) async {
    final svc = await _pump(tester, art: _art);
    expect(find.text('Pool Party'), findsOneWidget);
    expect(find.byType(EventArtwork), findsOneWidget);
    expect(_ground(tester), const Color(0xFF2E1A47));
    // Mimi's own loading screen is not what is shown.
    expect(find.byType(MimiLoading), findsNothing);
    expect(find.text('Opening...'), findsNothing);
    // The home already held it, so nothing is asked for.
    expect(svc.artAsks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('from a link or a notification it asks for the drawing once, and puts it on when it comes', (tester) async {
    final svc = await _pump(tester);
    expect(svc.artAsks, [
      [7]
    ]);
    // Until it comes: the event's name on Mimi's colours – never blank.
    expect(find.text('Pool Party'), findsOneWidget);
    expect(_ground(tester), MimiLoading.brand);

    svc.artArrived(7, _art);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(EventArtwork), findsOneWidget);
    expect(_ground(tester), const Color(0xFF2E1A47));
  });

  testWidgets('counts as a loading screen, so the web page keeps its own up until the event is there', (tester) async {
    final before = MimiLoading.showing.value;
    await _pump(tester, art: _art);
    expect(MimiLoading.showing.value, before + 1);
    await tester.pumpWidget(const SizedBox());
    expect(MimiLoading.showing.value, before);
  });

  testWidgets("at iOS's largest text on a 320 device nothing overflows", (tester) async {
    await _pump(tester, art: _art, scale: 3.1, title: 'The Raghunathan-Whitfield family reunion weekend by the lake');
    expect(tester.takeException(), isNull);
  });

  // THE HOME'S CARD, SAID WHILE IT LOADS (owner, Sep 28 2026): the details
  // were the point of the screen, and it only ever said the name.
  final guestCard = Build(
    id: 7,
    title: 'Pool Party',
    role: 'collaborator',
    lifecycle: 'dated',
    lifecycleNext: '2031-10-04',
    startTime: '19:00',
    placeLine: 'Riverside Courts',
    authorSignatureName: 'Sam',
    going: 12,
    myRsvp: const {'status': 'going'},
  );

  testWidgets("it says what the event is, from the home's card, in the card's words", (tester) async {
    await _pump(tester, art: _art, event: guestCard);
    expect(find.text('Riverside Courts'), findsOneWidget);
    expect(find.text('Hosted by Sam'), findsOneWidget);
    expect(find.text('12 going'), findsOneWidget);
    expect(find.text("You're going"), findsOneWidget);
    expect(find.textContaining('7:00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a host is not told who hosts it or asked their answer, and an unset fact is left off', (tester) async {
    final mine = Build(
      id: 7,
      title: 'Pool Party',
      lifecycle: 'dated',
      lifecycleNext: '2031-10-04',
      placeLine: 'Place not set',
      authorSignatureName: 'Me',
      myRsvp: const {'status': 'going'},
    );
    await _pump(tester, art: _art, event: mine);
    expect(find.textContaining('Hosted by'), findsNothing);
    expect(find.text("You're going"), findsNothing);
    expect(find.text('Place not set'), findsNothing);
  });

  testWidgets('opened from a link there is no card, and it says the name alone', (tester) async {
    await _pump(tester, art: _art);
    expect(find.text('Pool Party'), findsOneWidget);
    expect(find.byIcon(Icons.schedule), findsNothing);
  });

  Color? titleColour(WidgetTester tester) => tester.widget<Text>(find.text('Pool Party')).style?.color;

  testWidgets('a light drawing is washed pale under dark words, a dark one dimmed under white', (tester) async {
    await _pump(tester, art: {..._art, 'surface': '#FDE7D8'});
    expect(titleColour(tester), kHouseOnSky);

    await _pump(tester, art: {..._art, 'surface': '#1B120A'});
    expect(titleColour(tester), Colors.white);
  });

  testWidgets('wide, the picture sits beside the details; on a device, above them', (tester) async {
    await _pump(tester, art: _art, event: guestCard, size: const Size(1400, 800));
    final pic = tester.getRect(find.byType(EventArtwork));
    final name = tester.getRect(find.text('Pool Party'));
    expect(pic.right, lessThan(name.left));
    expect(name.center.dy, inInclusiveRange(pic.top, pic.bottom));
    // Whole, at its own shape (the drawing's 4:3), never stretched.
    expect(pic.width / pic.height, closeTo(4 / 3, 0.02));

    await _pump(tester, art: _art, event: guestCard, size: const Size(390, 844));
    final pic2 = tester.getRect(find.byType(EventArtwork));
    final name2 = tester.getRect(find.text('Pool Party'));
    expect(pic2.bottom, lessThan(name2.top));
    expect(pic2.width / pic2.height, closeTo(4 / 3, 0.02));
  });

  testWidgets("at iOS's largest text with every detail, nothing overflows", (tester) async {
    await _pump(tester, art: _art, event: guestCard, scale: 3.1, title: 'The Raghunathan-Whitfield family reunion weekend by the lake');
    expect(tester.takeException(), isNull);
  });

  test("a picture's lightness is read off a shrink of it: white is light, black is dark", () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Future<ui.Image> plain(Color c) {
      final r = ui.PictureRecorder();
      Canvas(r).drawRect(const Rect.fromLTWH(0, 0, 40, 30), Paint()..color = c);
      return r.endRecording().toImage(40, 30);
    }

    expect(await EventOpening.lightnessOf(await plain(const Color(0xFFFFFFFF))), closeTo(1, 0.01));
    expect(await EventOpening.lightnessOf(await plain(const Color(0xFF000000))), closeTo(0, 0.01));
    expect(await EventOpening.lightnessOf(await plain(const Color(0xFFEDF2F7))), greaterThan(EventOpening.lightFrom));
    expect(await EventOpening.lightnessOf(await plain(const Color(0xFF3A2A1C))), lessThan(EventOpening.lightFrom));
  });

  // COVER-PLAN §3: a photo whose tone a host's app already read is drawn
  // light or dark at once – the picture is not read again here.
  testWidgets('a photo whose tone is known is drawn by it at once', (tester) async {
    const photo = {'photo': 'https://example.test/snow.jpg', 'aspect': 1.5, 'accent': '#2E1A47', 'ink': '#FFFFFF', 'tone': 'light'};
    await _pump(tester, art: photo);
    expect(titleColour(tester), kHouseOnSky);

    await _pump(tester, art: {...photo, 'tone': 'dark'});
    expect(titleColour(tester), Colors.white);
  });

  testWidgets('it leaves a telemetry row: how long it was up and what it showed', (tester) async {
    await _pump(tester, art: _art, event: guestCard);
    await tester.pumpWidget(const SizedBox());
    final sent = <Map<String, dynamic>>[];
    FunnelClient.instance.attach(sent.addAll);
    FunnelClient.instance.detach();
    final row = sent.lastWhere((e) => e['event'] == 'event_opening_shown');
    expect(row['build_id'], 7);
    expect(row['props'], containsPair('picture', 'drawing'));
    expect(row['props'], containsPair('details', true));
    expect(row['props'], containsPair('tone', 'light'));
    expect(row['props']['ms'], isA<int>());
  });
}
