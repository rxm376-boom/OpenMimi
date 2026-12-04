// The thirteenth follow-up walks (Oct 21 2026, Journeys 66–67): the app's half.
//
// F86 – the waiting card's "Let them in" answered Going for the person, and
// somebody going on other days stayed waiting for the full one.
// F88 – a trip's Memories timeline drew blank dots for {name, date, address}
// stops; any Timeline names its row fields now, else reads the usual ones.
// F14, the refusal – "Sat 24 is full" closed the Going step, and opening it
// again had lost the travel the guest picked.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<List<(String, dynamic)>> _pump(
  WidgetTester tester, {
  required List<Map<String, dynamic>> children,
  Map<String, dynamic> stateData = const {},
  Map<String, dynamic> rsvp = const {},
  bool host = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 2400);
  addTearDown(tester.view.reset);
  final sent = <(String, dynamic)>[];
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {'type': 'Page', 'children': children},
            },
          },
          state: {
            r'$state': stateData,
            r'$local': {'__screen__': 'home'},
            r'$rsvp': rsvp,
            r'$context': {
              'caller_id': host ? 'host' : 'g:blair',
              'is_host': host,
              'is_owner': host,
              'event': {'phase': 'before'},
            },
          },
          tokens: _tok,
          onAction: (id, payload) => sent.add((id, payload)),
        ),
      ),
    ),
  ));
  await tester.pump();
  return sent;
}

const _stops = [
  {'id': 'a', 'name': 'Welcome supper', 'date': '2026-10-23T18:30:00', 'address': 'Lodge dining room'},
  {'id': 'b', 'name': 'Choose-your-own morning', 'date': '2026-10-24T09:00:00', 'address': 'Main lodge'},
  {'id': 'c', 'name': 'Breakfast and the coach', 'date': '2026-10-25T09:00:00', 'address': 'Front drive'},
];

String _when(String iso) {
  final at = DateTime.parse(iso);
  return '${DateFormat.MMMEd().format(at)} · ${DateFormat.jm().format(at)}';
}

void main() {
  group('F88 – a Timeline reads the rows it is given', () {
    testWidgets('named fields: the trip\'s stops, each with its day and clock', (tester) async {
      await _pump(tester, stateData: {'stops': _stops}, children: [
        {'type': 'Timeline', 'nid': 't1', 'data_source': r'$state.stops', 'title': 'name', 'subtitle': 'address', 'time_field': 'date'},
      ]);
      for (final s in _stops) {
        expect(find.text(s['name']!), findsOneWidget);
        expect(find.text(s['address']!), findsOneWidget);
        expect(find.text(_when(s['date']!)), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('no names given: the usual fields are read, never a blank dot', (tester) async {
      await _pump(tester, stateData: {'stops': _stops}, children: [
        {'type': 'Timeline', 'nid': 't1', 'data_source': r'$state.stops'},
      ]);
      expect(find.text('Welcome supper'), findsOneWidget);
      expect(find.text('Lodge dining room'), findsOneWidget);
      expect(find.text(_when('2026-10-23T18:30:00')), findsOneWidget);
    });

    testWidgets('one day: the clock alone; a bare date: the day', (tester) async {
      await _pump(tester, stateData: {
        'legs': [
          {'title': 'Trailhead', 'at': '2026-10-23T07:00:00'},
          {'title': 'Summit', 'at': '2026-10-23T11:15:00'},
        ],
        'days': [
          {'title': 'Arrive', 'date': '2026-10-23'},
        ],
      }, children: [
        {'type': 'Timeline', 'nid': 't1', 'data_source': r'$state.legs'},
        {'type': 'Timeline', 'nid': 't2', 'data_source': r'$state.days'},
      ]);
      expect(find.text(DateFormat.jm().format(DateTime(2026, 10, 23, 7))), findsOneWidget);
      expect(find.text(DateFormat.MMMEd().format(DateTime(2026, 10, 23))), findsOneWidget);
    });

    testWidgets('a list of words is a row each', (tester) async {
      await _pump(tester, stateData: {
        'shelf': ['Open session', 'Pottery night'],
      }, children: [
        {'type': 'Timeline', 'nid': 't1', 'data_source': r'$state.shelf'},
      ]);
      expect(find.text('Open session'), findsOneWidget);
      expect(find.text('Pottery night'), findsOneWidget);
    });
  });

  testWidgets('F86 – the waiting card lets in the person on its row', (tester) async {
    final sent = await _pump(tester, host: true, rsvp: {
      'open': true,
      'counts': {'going': 2},
      'days': {
        'asked': true,
        'days': [
          {'n': 1, 'label': 'Fri 23', 'full': false},
          {'n': 2, 'label': 'Sat 24', 'full': false},
          {'n': 3, 'label': 'Sun 25', 'full': false},
        ],
      },
      'waitlist': {
        'collection': 'waitlist',
        'rows': [
          {'id': 'w1', 'key': 'g:blair', 'position': 1, 'name': 'Blair Reyes', 'days': [2], 'days_label': 'Sat 24'},
        ],
      },
    }, children: [
      {'type': 'Rsvp', 'nid': 'r1', 'days': true},
    ]);
    expect(find.textContaining('Blair Reyes'), findsOneWidget, reason: 'reached the waiting card');
    await tester.tap(find.text('Let them in'));
    await tester.pump();
    expect(sent.where((s) => s.$1 == '__rsvp_set_for__'), isEmpty);
    final admit = sent.where((s) => s.$1 == '__waitlist_admit__').toList();
    expect(admit, hasLength(1));
    expect((admit.single.$2 as Map)['member_key'], 'g:blair');
  });

  testWidgets('F14, the refusal – travel picked before a full day is still picked after', (tester) async {
    final rsvp = {
      'open': true,
      'counts': {'going': 1},
      'transport': {
        'asked': true,
        'vocabulary': [
          {'key': 'driving', 'label': 'Driving'},
          {'key': 'own', 'label': 'Making my own way'},
        ],
      },
    };
    final sent = await _pump(tester, rsvp: rsvp, children: [
      {'type': 'Rsvp', 'nid': 'r1', 'transport': true},
    ]);

    await tester.tap(find.text('Going'));
    await tester.pump();
    await tester.tap(find.text('Making my own way'));
    await tester.pump();
    await tester.tap(find.text("I'm in"));
    await tester.pump();
    expect(sent.where((s) => s.$1 == '__rsvp_set__'), hasLength(1));

    // The server refused (nothing of theirs came back). Going again:
    await tester.tap(find.text('Going'));
    await tester.pump();
    final chip = tester.widget<ChoiceChip>(find.ancestor(of: find.text('Making my own way'), matching: find.byType(ChoiceChip)));
    expect(chip.selected, isTrue);
  });
}
