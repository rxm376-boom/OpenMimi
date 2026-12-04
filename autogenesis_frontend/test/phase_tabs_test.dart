// COMPONENT-CONTRACT-PLAN §1 (Sep 24 2026) — THE PAGE TABS, AND EACH PAGE AS
// ITS OWN SCREEN.
//
// Two claims:
//
//   * the STRIP says the right things – the event's two pages, Plans and
//     Memories (no "your order" tab, no day page, no hidden counts – nothing
//     is hidden any more), and the Memories tab carries its own switch;
//
//   * the TAB IS THE PAGE: each page is its own screen – Plans is the
//     initial screen, Memories the screen "after" – and a tab (or, for a
//     guest, the event's own moment) picks which one is drawn. An inner
//     screen a button opened still wins; a navigate back to the initial
//     screen means "the page", whichever is showing.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/renderer/renderer_clock.dart';
import 'package:autogenesis_frontend/widgets/phase_tabs.dart';

Map<String, dynamic> _section(String nid, String title) => {
      'type': 'Section',
      'nid': nid,
      'title': title,
      'children': [
        {'type': 'Text', 'content': '$title body'},
      ],
    };

final _tokens = DesignTokens.fromThemeBlock(null, Brightness.light);

Future<void> _pumpStrip(
  WidgetTester tester, {
  required List<String> tabs,
  required String selected,
  void Function(String)? onSelect,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(600, 400);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PhaseTabs(
          tokens: _tokens,
          tabs: tabs,
          selected: selected,
          onSelect: onSelect ?? (_) {},
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Plans: Alpha and Bravo on "home". Memories: Charlie on "after". An inner
/// screen, "extra", holds Delta.
Map<String, dynamic> _twoPages({bool withMemories = true}) => {
      'initial_screen': 'home',
      'screens': {
        'home': {
          'type': 'Page',
          'children': [_section('a', 'Alpha'), _section('b', 'Bravo')],
        },
        if (withMemories)
          'after': {
            'type': 'Page',
            'children': [_section('c', 'Charlie')],
          },
        'extra': {
          'type': 'Page',
          'children': [_section('d', 'Delta')],
        },
      },
    };

Map<String, dynamic> _state({String page = 'before', String? screen}) => {
      r'$context': {
        'event': {'page': page, 'lifecycle': 'dated'},
      },
      if (screen != null) r'$local': {'__screen__': screen},
    };

Future<void> _pumpPage(
  WidgetTester tester, {
  required Map<String, dynamic> ast,
  required Map<String, dynamic> state,
  bool editing = false,
  String phaseTab = '',
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(420, 4000);
  addTearDown(tester.view.reset);

  // A fresh tree each time: the renderer cross-fades between screens, and a
  // test that swaps the page would otherwise read both halves of the fade.
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AstRenderer(
            ast: ast,
            state: state,
            editing: editing,
            phaseTab: phaseTab,
            tokens: _tokens,
            onAction: (_, _) {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

bool _shows(String text) => find.text(text).evaluate().isNotEmpty;

void main() {
  group('the strip', () {
    testWidgets('the two pages, and nothing else', (tester) async {
      await _pumpStrip(tester, tabs: const ['before', 'after'], selected: 'before');

      expect(find.text('Plans'), findsOneWidget);
      expect(find.text('Memories'), findsOneWidget);
      expect(find.text('Beforehand'), findsNothing);
      expect(find.text('Afterwards'), findsNothing);
      expect(find.text('Your order'), findsNothing);
      expect(find.text('On the day'), findsNothing);
      expect(find.textContaining('hidden'), findsNothing);
    });

    testWidgets('an older server that sends nothing still gets the two', (tester) async {
      await _pumpStrip(tester, tabs: const [], selected: 'before');
      expect(find.text('Memories'), findsOneWidget);
    });

    testWidgets('the hint names what the host is looking at', (tester) async {
      await _pumpStrip(tester, tabs: const ['before', 'after'], selected: 'after');
      expect(find.textContaining('once it is over'), findsOneWidget);
    });

    testWidgets('tapping a tab reports it', (tester) async {
      String? picked;
      await _pumpStrip(tester, tabs: const ['before', 'after'], selected: 'before', onSelect: (t) => picked = t);
      await tester.tap(find.text('Memories'));
      expect(picked, 'after');
    });

    // No switch (owner, Sep 25 2026): every event shows Memories once over.
    testWidgets('Memories carries no on/off switch', (tester) async {
      await _pumpStrip(tester, tabs: const ['before', 'after'], selected: 'after');
      expect(find.byType(Switch), findsNothing);
      expect(find.textContaining('Turned off'), findsNothing);
    });
  });

  group('each page is its own screen', () {
    testWidgets('the Plans tab draws the initial screen, in its own order', (tester) async {
      await _pumpPage(tester, ast: _twoPages(), state: stateOnPage(_state(page: 'after'), 'before'), editing: true, phaseTab: 'before');
      expect(_shows('Alpha') && _shows('Bravo'), isTrue);
      expect(_shows('Charlie'), isFalse);
      expect(tester.getTopLeft(find.text('Alpha').first).dy, lessThan(tester.getTopLeft(find.text('Bravo').first).dy));
    });

    testWidgets('the Memories tab draws the screen "after", and nothing of Plans', (tester) async {
      await _pumpPage(tester, ast: _twoPages(), state: stateOnPage(_state(), 'after'), editing: true, phaseTab: 'after');
      expect(_shows('Charlie'), isTrue);
      expect(_shows('Alpha'), isFalse);
    });

    testWidgets('a guest sees the page for the moment: Plans before, Memories after', (tester) async {
      await _pumpPage(tester, ast: _twoPages(), state: _state(page: 'before'));
      expect(_shows('Alpha'), isTrue);
      expect(_shows('Charlie'), isFalse);

      await _pumpPage(tester, ast: _twoPages(), state: _state(page: 'after'));
      expect(_shows('Charlie'), isTrue);
      expect(_shows('Alpha'), isFalse);
    });

    testWidgets('an event with no Memories page keeps showing Plans after it is over', (tester) async {
      await _pumpPage(tester, ast: _twoPages(withMemories: false), state: _state(page: 'after'));
      expect(_shows('Alpha'), isTrue);
    });

    testWidgets('but its Memories TAB is an empty page, not Plans', (tester) async {
      await _pumpPage(tester, ast: _twoPages(withMemories: false), state: stateOnPage(_state(), 'after'), editing: true, phaseTab: 'after');
      expect(_shows('Alpha'), isFalse);
      expect(_shows('Charlie'), isFalse);
    });

    testWidgets('an inner screen a button opened still wins', (tester) async {
      await _pumpPage(tester, ast: _twoPages(), state: _state(page: 'after', screen: 'extra'));
      expect(_shows('Delta'), isTrue);
      expect(_shows('Charlie'), isFalse);
    });

    testWidgets('a navigate back to the initial screen is "the page": Memories once it is over', (tester) async {
      await _pumpPage(tester, ast: _twoPages(), state: _state(page: 'after', screen: 'home'));
      expect(_shows('Charlie'), isTrue);
      expect(_shows('Alpha'), isFalse);

      // …and a navigate to "after" before the event is Plans – nobody reaches
      // the memory early.
      await _pumpPage(tester, ast: _twoPages(), state: _state(page: 'before', screen: 'after'));
      expect(_shows('Alpha'), isTrue);
      expect(_shows('Charlie'), isFalse);
    });
  });

  group('where an add at the end lands', () {
    test('on the page the state is on', () {
      expect(astRootInsertPath(_twoPages(), _state(page: 'before')), ['screens', 'home', 'children', 2]);
      expect(astRootInsertPath(_twoPages(), _state(page: 'after')), ['screens', 'after', 'children', 1]);
    });

    test('the first add on a missing Memories page starts it', () {
      expect(astRootInsertPath(_twoPages(withMemories: false), _state(page: 'after')), ['screens', 'after', 'children', 0]);
    });
  });

  // NOTHING ON THE PAGE BUT THE PAGE (owner, Sep 27 2026): the switch lives
  // in Make it yours now.
  group('the page switch in Make it yours', () {
    Future<void> pumpSwitch(WidgetTester tester, String selected, List<String> picked, {bool hint = true}) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 300);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PageSwitch(tokens: _tokens, tabs: const ['before', 'after'], selected: selected, onSelect: picked.add, hint: hint),
        ),
      ));
      await tester.pump();
    }

    testWidgets('the two pages, the one showing marked, the other one tap away', (tester) async {
      final picked = <String>[];
      await pumpSwitch(tester, 'before', picked);
      expect(find.text('Plans'), findsOneWidget);
      expect(find.text('Memories'), findsOneWidget);
      expect(find.text(phaseTabHint('before')), findsOneWidget, reason: 'says what the page is for');

      await tester.tap(find.text('Plans'));
      expect(picked, isEmpty, reason: 'the page showing is not a change');
      await tester.tap(find.text('Memories'));
      expect(picked, ['after']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('inside a page it is one line', (tester) async {
      await pumpSwitch(tester, 'after', [], hint: false);
      expect(find.text(phaseTabHint('after')), findsNothing);
    });
  });
}