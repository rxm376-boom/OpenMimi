// A QUESTION THE HOST ANSWERS (owner, Sep 30 2026): a race number, a table.
// The guest sees their own on their answer line and is never asked it; the
// host's list says it is theirs to fill in and offers "Number everyone in
// order" on a number.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';

void main() {
  Future<List<(String, Map)>> pump(WidgetTester tester, Map<String, dynamic> rsvp, {bool host = false}) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1600);
    addTearDown(tester.view.reset);
    final sent = <(String, Map)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AstRenderer(
              ast: {
                'ui': {
                  'type': 'Page',
                  'children': [
                    {'type': 'Rsvp', 'title': 'Coming?', 'needs': false},
                  ],
                },
              },
              state: {
                r'$rsvp': rsvp,
                if (host) r'$context': {'is_host': true, 'is_owner': true},
              },
              tokens: DesignTokens.fromThemeBlock(null, Brightness.light),
              onAction: (id, payload) => sent.add((id, payload)),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return sent;
  }

  const bib = {'key': 'bib', 'label': 'Race number', 'kind': 'number', 'answered_by': 'host', 'max': 99999};

  Map<String, dynamic> rsvp({Map<String, dynamic> asks = const {}}) => {
        'open': true,
        'counts': {'going': 1, 'maybe': 0, 'no': 0, 'headcount': 1},
        'going': const [],
        'maybe': const [],
        'no': const [],
        'mine': {'status': 'going', 'plus_ones': 0},
        'asks': asks,
      };

  testWidgets('a guest sees the number the host gave them', (tester) async {
    await pump(
      tester,
      rsvp(asks: {
        'asked': false,
        'questions': [bib],
        'mine': {'bib': 142},
        'yours': [
          {'key': 'bib', 'label': 'Race number', 'value': '142'},
        ],
      }),
    );

    expect(find.textContaining('Race number · ', findRichText: true), findsOneWidget);
    expect(find.textContaining('142', findRichText: true), findsOneWidget);
  });

  // Walk, Journey 34 (Oct 3 2026): "Show the running count on the page" was
  // on and the page said nothing. The counts the host published are on the
  // RSVP card for everybody else – numbers, never names.
  const bed = {
    'key': 'bed',
    'label': 'Where do you want to sleep?',
    'kind': 'choice',
    'options': ['A real bed', 'Couch'],
    'show_tally': true,
  };

  testWidgets('a guest sees the counts the host published', (tester) async {
    await pump(
      tester,
      rsvp(asks: {
        'asked': true,
        'questions': [bed],
        'mine': {'bed': 'Couch'},
        'tally': {
          'bed': {
            'answered': 3,
            'of': 3,
            'breakdown': [
              {'value': 'A real bed', 'label': 'A real bed', 'count': 2},
              {'value': 'Couch', 'label': 'Couch', 'count': 1},
            ],
          },
        },
      }),
    );

    expect(find.textContaining('A real bed 2 · Couch 1', findRichText: true), findsOneWidget);
  });

  testWidgets('a question the host did not publish shows no counts', (tester) async {
    await pump(
      tester,
      rsvp(asks: {
        'asked': true,
        'questions': [
          {...bed, 'show_tally': false},
        ],
        'mine': {'bed': 'Couch'},
        'tally': {
          'bed': {'answered': 3, 'of': 3, 'breakdown': const []},
        },
      }),
    );

    expect(find.textContaining('A real bed 2', findRichText: true), findsNothing);
  });

  testWidgets('nothing shows before the host sets it', (tester) async {
    await pump(tester, rsvp(asks: {'asked': false, 'questions': [bib], 'mine': {}, 'yours': []}));
    expect(find.textContaining('Race number', findRichText: true), findsNothing);
  });

  testWidgets("the host's list offers Number everyone in order and sends it", (tester) async {
    final sent = await pump(
      tester,
      rsvp(asks: {
        'asked': false,
        'questions': [bib],
        'mine': {},
        'yours': [],
        'lines': {},
        'tally': {
          'bib': {'answered': 0, 'of': 2, 'total': 0},
        },
        'people': [
          {'key': 'a', 'name': 'Ana', 'answers': {}, 'raw': {}},
          {'key': 'b', 'name': 'Bo', 'answers': {}, 'raw': {}},
        ],
      }),
      host: true,
    );

    await tester.tap(find.text('Race number'));
    await tester.pump();

    expect(find.text('You fill this in – each guest sees their own'), findsOneWidget);
    expect(find.text('STILL TO FILL IN'), findsOneWidget);

    await tester.tap(find.text('Number everyone in order'));
    await tester.pump();

    expect(sent.any((s) => s.$1 == '__rsvp_number_in_order__' && s.$2['key'] == 'bib'), isTrue);
  });
}
