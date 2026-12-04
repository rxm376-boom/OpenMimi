// The twelfth follow-up walks (Oct 21 2026, Journeys 64–65): the app's half.
//
// F72 – a run card's "day · time" line said the day and never the time: the
// two piped values were read as one formatter chain.
// F77 (cards) – a called-off run's card kept "Going" open until the write
// refused it.
// F83 – a run card offered the EVENT's Close RSVPs and promised late yeses
// would wait for the host; session answers never obeyed that switch.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/state_resolver.dart';

final _tok = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<void> _pumpRuns(WidgetTester tester, {required bool host, Map<String, dynamic> closed = const {}}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 1600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AstRenderer(
          ast: {
            'initial_screen': 'home',
            'screens': {
              'home': {
                'type': 'Page',
                'children': [
                  {
                    'type': 'List',
                    'nid': 'l1',
                    'data_source': r'$state.runs',
                    'iterator': 'r',
                    'template': {
                      'type': 'Card',
                      'children': [
                        {'type': 'Text', 'content': r'$r.title'},
                        {'type': 'Rsvp', 'for': r'$r.id', 'title': 'Running this one?', 'options': ['going', 'no']},
                      ],
                    },
                  },
                ],
              },
            },
          },
          state: {
            r'$state': {
              'runs': [
                {'id': 'lantern', 'title': 'Lantern four'},
              ],
            },
            r'$local': {'__screen__': 'home'},
            r'$rsvp': {
              'open': true,
              'items': {
                'lantern': {
                  'counts': {'going': 1},
                  'going': [{'key': 'g:alex', 'name': 'Alex Kim'}],
                  'mine': {'status': 'going', 'plus_ones': 0},
                },
              },
              'items_closed': closed,
            },
            r'$context': {
              'caller_id': host ? 'host' : 'g:alex',
              'is_host': host,
              'is_owner': host,
              'event': {'phase': 'before', 'lifecycle': 'recurring'},
            },
          },
          tokens: _tok,
          onAction: (_, __) {},
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  test('F72 – two values with their own pipes each keep their format', () {
    final state = <String, dynamic>{
      r'$state': {
        'run': {'starts_at': '2026-10-21T18:30:00'},
      },
    };
    final line = StateResolver.resolveString(r'$state.run.starts_at | date:weekday_date · $state.run.starts_at | date:time', state);
    final at = DateTime(2026, 10, 21, 18, 30);
    expect(line, '${DateFormat.MMMEd().format(at)} · ${DateFormat.jm().format(at)}');
  });

  testWidgets('F77 – a called-off run says so, and takes no Going', (tester) async {
    await _pumpRuns(tester, host: false, closed: {'lantern': 'off'});
    expect(find.text('Lantern four'), findsOneWidget, reason: 'reached the card');
    expect(find.text('This one is called off.'), findsOneWidget);
    expect(find.text('Going'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('F77 – a run still on keeps its answer buttons', (tester) async {
    await _pumpRuns(tester, host: false);
    expect(find.text('This one is called off.'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('F83 – a run card never offers the event\'s Close RSVPs', (tester) async {
    await _pumpRuns(tester, host: true);
    expect(find.text('Lantern four'), findsOneWidget);
    expect(find.text('Close RSVPs'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });
}
