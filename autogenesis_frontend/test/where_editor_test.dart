// THE WHERE EDITOR AND SAVED PLACES (owner, Sep 26 2026).
//
// It pins: a saved place goes by ID (the server fills it in); the name and the
// address are two fields, and the address searches – recent streets first,
// then real places – with a picked one bringing its pin and naming an unnamed
// place; a street taken back is cleared; "Save to my places" rides the write;
// Online shows no physical place and takes the event's off; The group picks
// is the vote; the Where chip's ONE suggestion is a single tap; and Profile
// settings' "Your places" adds, edits and switches "Start events with this
// address" one place at a time. Drawn in real fonts at 390 wide and at iOS's
// 3.1x, failing on any exception or overflow.

import 'dart:io';

import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/widgets/saved_places_card.dart';
import 'package:autogenesis_frontend/widgets/setup_facts_block.dart';
import 'package:autogenesis_frontend/widgets/where_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_user_channel.dart';
import 'support/real_fonts.dart';

Map<String, dynamic> _fact({
  String key = 'place',
  String channel = '',
  String name = '',
  String address = '',
  String link = '',
  bool vote = false,
  String? zoom,
}) =>
    {
      'key': key,
      'kind': 'where',
      'name': key == 'place' ? 'Where' : 'Link',
      'value': name.isEmpty ? null : name,
      'label': name.isEmpty ? null : name,
      'prompt': 'Add a place',
      'where': {'channel': channel, 'name': name, 'address': address, 'link': link, 'place_vote': vote},
      'zoom': ?zoom,
    };

FakeUserChannel _places() => FakeUserChannel()
  ..placeList = [
    {'id': 701, 'name': 'The Rail', 'address': '12 Main St', 'lat': 40.1, 'lon': -73.9, 'arrival_note': 'Back door', 'starts_events': false},
  ];

/// Opens the editor from a button; returns a getter for what it gave back.
Future<FactEdit? Function()> _open(
  WidgetTester tester,
  Map<String, dynamic> fact, {
  FakeUserChannel? places,
  Size size = const Size(390, 1400),
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  FactEdit? got;
  final p = places ?? _places();
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    builder: (ctx, nav) => MediaQuery(
      data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
      child: nav!,
    ),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => Center(
          child: TextButton(
            onPressed: () async => got = await showWhereEditor(ctx, fact, places: p, search: p.searchPlaces),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return () => got;
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f, warnIfMissed: false);
  await tester.pumpAndSettle();
}

List<String> _drain(WidgetTester tester) {
  final out = <String>[];
  Object? ex;
  while ((ex = tester.takeException()) != null) {
    out.add('$ex'.split('\n').first);
  }
  return out;
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    await loadRealFonts();
  });
  tearDown(() => FunnelClient.instance.detach());

  group('A place', () {
    testWidgets('a saved place is one tap, by id; an online event becomes one in person', (tester) async {
      final got = await _open(tester, _fact(channel: 'virtual'));
      // Online was the event's kind: the editor opens on it; switch to A place.
      await _tap(tester, find.text('A place'));
      expect(find.text('YOUR PLACES'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('saved-place-701')));

      final e = got()!;
      expect(e.placeId, 701);
      expect(e.placeHow, 'saved');
      expect(e.details, {'channel': 'in_person'});
    });

    testWidgets('the address searches; a pick brings its pin and names an unnamed place; Save to my places rides along', (tester) async {
      final places = _places()
        ..searchAnswer = [
          {'name': 'Driftwood Coffee', 'address': 'Brooklyn, NY', 'formatted': '9 Bay St, Brooklyn, NY', 'lat': 40.6, 'lon': -73.95},
        ];
      final got = await _open(tester, _fact(), places: places);

      await tester.enterText(find.descendant(of: find.byKey(const ValueKey('where-address')), matching: find.byType(TextField)), '9 bay');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(places.placeCalls, contains('place_search:9 bay'));

      await _tap(tester, find.text('Driftwood Coffee'));
      expect(find.text('9 Bay St, Brooklyn, NY'), findsOneWidget, reason: 'the full address went in the field');

      await _tap(tester, find.text('Save to my places'));
      await _tap(tester, find.text('Save'));

      final e = got()!;
      expect(e.details!['location'], {'name': 'Driftwood Coffee', 'address': '9 Bay St, Brooklyn, NY', 'lat': 40.6, 'lon': -73.95});
      expect(e.details!.containsKey('channel'), isFalse, reason: 'an unsaid channel already reads as in person');
      expect(e.placeHow, 'search');
      expect(e.savePlace, {'name': 'Driftwood Coffee', 'address': '9 Bay St, Brooklyn, NY', 'lat': 40.6, 'lon': -73.95});
      expect(_drain(tester), isEmpty);
    });

    testWidgets('recent streets come first; a name alone is a whole answer, and a street taken back is cleared', (tester) async {
      final places = _places()
        ..recentList = [
          {'name': 'Park', 'address': '1 Park Ave', 'lat': 40.7, 'lon': -73.9},
        ];
      var got = await _open(tester, _fact(), places: places);
      final address = find.descendant(of: find.byKey(const ValueKey('where-address')), matching: find.byType(TextField));
      await _tap(tester, address);
      expect(find.text('1 Park Ave'), findsOneWidget, reason: 'recent streets show on focus');
      await _tap(tester, find.text('Park'));
      await _tap(tester, find.text('Save'));
      expect(got()!.placeHow, 'recent');
      expect(got()!.details!['location'], {'name': 'Park', 'address': '1 Park Ave', 'lat': 40.7, 'lon': -73.9});

      got = await _open(tester, _fact(name: 'Hall', address: '5 Old Rd'), places: places);
      await tester.enterText(address, '');
      await tester.enterText(find.byKey(const ValueKey('where-name')), 'University Center');
      await _tap(tester, find.text('Save'));
      final e = got()!;
      expect(e.details!['location'], {'name': 'University Center'});
      expect(e.clear, ['address']);
      expect(e.placeHow, 'typed');
    });
  });

  group('Online and The group picks', () {
    testWidgets('online shows no physical place and takes the event\'s off', (tester) async {
      final got = await _open(tester, _fact(name: 'Hall', address: '5 Old Rd'));
      await _tap(tester, find.text('Online'));
      expect(find.byKey(const ValueKey('where-name')), findsNothing);
      expect(find.byKey(const ValueKey('where-address')), findsNothing);

      await tester.enterText(find.byKey(const ValueKey('where-link')), 'https://example.com/call');
      await _tap(tester, find.text('Save'));
      final e = got()!;
      expect(e.details, {'channel': 'virtual', 'join_url': 'https://example.com/call'});
      expect(e.clear, ['location']);
    });

    testWidgets('online offers the Zoom meeting when Zoom is connected', (tester) async {
      final got = await _open(tester, _fact(key: 'link', channel: 'virtual', zoom: 'create'));
      await _tap(tester, find.text('Create the Zoom meeting'));
      expect(got()!.createCall, isTrue);
      expect(got()!.details, {'channel': 'virtual'});
    });

    testWidgets('the group picks is the vote', (tester) async {
      final got = await _open(tester, _fact());
      await _tap(tester, find.text('The group picks'));
      await _tap(tester, find.text('Save'));
      expect(got()!.placeVote, isTrue);
    });
  });

  testWidgets("the Where chip's one suggestion is a single tap", (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final edits = <(String, FactEdit)>[];
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: Scaffold(
        body: SetupFactsBlock(
          facts: [
            {..._fact(), 'suggest': {'id': 702, 'name': 'Yoga Loft', 'address': '3 Loft Ln'}},
          ],
          onEdit: (key, e) async => edits.add((key, e)),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('Use Yoga Loft'), findsOneWidget);
    expect(find.byKey(const ValueKey('place-suggestion-702')), findsOneWidget);
    await _tap(tester, find.text('Use Yoga Loft'));
    expect(edits.single.$1, 'place');
    expect(edits.single.$2.placeId, 702);
    expect(edits.single.$2.placeHow, 'suggested');
  });

  group('Your places, in Profile settings', () {
    Future<void> pumpCard(WidgetTester tester, FakeUserChannel places, {double scale = 1}) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 1600);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        builder: (ctx, nav) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
          child: nav!,
        ),
        home: Scaffold(body: SingleChildScrollView(child: SavedPlacesCard(places: places))),
      ));
      await tester.pump();
    }

    testWidgets('add a place, and start events with one place at a time', (tester) async {
      final places = _places();
      await pumpCard(tester, places);
      expect(find.text('The Rail'), findsOneWidget);
      expect(find.text('Getting in: Back door'), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('add-place')));
      await tester.enterText(find.byKey(const ValueKey('place-form-name')), 'Studio B');
      await tester.enterText(find.byKey(const ValueKey('place-form-note')), 'Gate code 4411');
      await _tap(tester, find.text('Save'));
      expect(places.placeCalls, contains('save_place:Studio B'));
      expect(find.text('Studio B'), findsOneWidget);

      final switches = find.byType(Switch);
      await _tap(tester, switches.first);
      await _tap(tester, switches.last);
      expect(places.placeCalls.where((c) => c.startsWith('set_place_starts_events')), ['set_place_starts_events:701', 'set_place_starts_events:700']);
      expect([for (final p in places.placeList) p['starts_events']], [false, true], reason: 'one at a time');
      expect(_drain(tester), isEmpty);
    });

    testWidgets('a name is required', (tester) async {
      final places = _places();
      await pumpCard(tester, places);
      await _tap(tester, find.byKey(const ValueKey('add-place')));
      await _tap(tester, find.text('Save'));
      expect(find.textContaining('Give it a name'), findsOneWidget);
      expect(places.placeCalls.where((c) => c.startsWith('save_place')), isEmpty);
    });
  });

  for (final scale in [1.0, 3.1]) {
    testWidgets('draws clean · editor and card · ${scale}x', (tester) async {
      final places = _places()
        ..recentList = [
          {'name': 'Park', 'address': '1 Park Ave', 'lat': 40.7, 'lon': -73.9},
        ];
      await _open(tester, _fact(name: 'Hall', address: '5 Old Rd', zoom: 'create'), places: places, size: const Size(390, 3000), scale: scale);
      expect(_drain(tester), isEmpty);
      if (Platform.environment['RENDER'] == '1') {
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/where_editor_place_${scale}x.png'));
      }
      await _tap(tester, find.text('Online'));
      expect(_drain(tester), isEmpty);

      tester.view.physicalSize = const Size(390, 3000);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        builder: (ctx, nav) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
          child: nav!,
        ),
        home: Scaffold(body: SingleChildScrollView(child: SavedPlacesCard(places: places))),
      ));
      await tester.pump();
      expect(_drain(tester), isEmpty);
      if (Platform.environment['RENDER'] == '1') {
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/saved_places_card_${scale}x.png'));
      }
    });
  }
}
