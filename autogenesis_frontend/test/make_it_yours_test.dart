// MAKE IT YOURS – ONE PANEL (ONE-PANEL-PLAN, owner Sep 26 2026; two sides,
// Sep 29 2026).
//
// Make it yours, edit mode and Settings are one panel. This pins its frame
// and the pieces it carries:
//
//   * the first screen is two sides behind one switch: DETAILS ("What Mimi
//     read" on a new event's first open, then the event's settings) and
//     DESIGN (Theme – the looks, then one row for the rest – Components,
//     Decorate, and the fixes last while there are any), with Plans ▾ in the
//     title row and the Ask box at the foot, above Save;
//   * pages of its own open in the panel's stack, with back and the way out;
//     Decorate's three tiles open it at their own part;
//   * Save is enabled only while something waits, and undo · redo · edit
//     history are one button;
//   * the device bar says what is waiting (Save on it then), opens the panel
//     and folds it back;
//   * a fix waits for Save (`manager_shape` with `stage`, door
//     `make_it_yours`) and can be undone; "Leave it" is the desk's Not now;
//     the map asks WHERE before it offers to hide;
//   * Mimi's ideas are the desk's now; the panel's widget for them is kept,
//     plumbed, and pinned here;
//   * the Ask box sends what was typed, and a handed-in request fills it,
//     never sending it; at the foot its suggestions show once the host is in
//     it;
//   * while the panel is up the desk leaves it the fixes and the missing
//     details.
//
// Drawn in real fonts at 390 wide, at iOS's 3.1x and in a desktop column,
// failing on any exception or overflow.

import 'support/backend_source.dart';
import 'dart:convert';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/services/user_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:autogenesis_frontend/widgets/make_it_yours/ask_box.dart';
import 'package:autogenesis_frontend/widgets/make_it_yours/make_it_yours_panel.dart';
import 'package:autogenesis_frontend/widgets/make_it_yours/panel_fixes.dart';
import 'package:autogenesis_frontend/widgets/make_it_yours/panel_ideas.dart';
import 'package:autogenesis_frontend/widgets/phase_tabs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_fonts.dart';
import 'support/transparent_images.dart';

final Map _themes =
    jsonDecode(File('test/support/template_themes.json').readAsStringSync()) as Map;

Map<String, dynamic> _page() {
  final ast = ((jsonDecode(File('$backendSourceRoot/priv/templates/potluck.json').readAsStringSync())
              as Map)['ast'] as Map)
      .cast<String, dynamic>();
  ast['theme'] = Map<String, dynamic>.from((_themes['templates'] as Map)['potluck'] as Map);
  return ast;
}

/// The desk as the server sends it for a new Halloween party: the two page
/// fixes the walk saw, the missing-details row and the share row.
Map<String, dynamic> _desk() => {
      'needs': [
        {
          'id': 'shape:tidy:n7:needs',
          'icon': 'eye-off',
          'title': 'Stop asking about food and access at RSVP?',
          'detail': 'No food and no venue address – the RSVP asks guests about diet and access for nothing.',
          'action': {'kind': 'tidy', 'nid': 'n7', 'prop': 'needs', 'value': false},
          'label': 'Do it',
          'family': 'shape',
          'severity': 'info',
        },
        {
          'id': 'shape:tidy:n9:hidden',
          'icon': 'eye-off',
          'title': 'Hide the map?',
          'detail': "There's no street address yet, so the map has nothing to show.",
          'action': {'kind': 'tidy', 'nid': 'n9', 'prop': 'hidden', 'value': true, 'asks': 'address'},
          'label': 'Hide it',
          'family': 'shape',
          'severity': 'info',
        },
        {
          'id': 'details',
          'icon': 'pin',
          'title': 'No place yet',
          'detail': 'Guests will ask.',
          'action': {'kind': 'details'},
          'label': 'Add',
        },
        {
          'id': 'share',
          'icon': 'link',
          'title': "Nobody's been invited yet",
          'detail': 'Send the link',
          'action': {'kind': 'share'},
          'label': 'Share',
        },
      ],
    };

const _facts = [
  {'key': 'when', 'kind': 'when', 'name': 'When', 'label': 'Sat, Oct 31', 'value': '2026-10-31', 'prompt': 'Add a day'},
  {'key': 'place', 'kind': 'text', 'name': 'Where', 'label': null, 'value': null, 'prompt': 'Add a place'},
];

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('make-it-yours'), buildId: 11) {
    isOwner = true;
    desk = _desk();
  }

  final page = _page();
  List<Map<String, dynamic>> offered = const [];
  List<Map<String, dynamic>> pending = const [];
  final shaped = <Map<String, dynamic>>[];
  final dismissed = <String>[];
  final accepted = <String>[];
  final declined = <String>[];
  final steps = <String>[];
  bool waiting = false;
  bool undoable = false;

  @override
  Map<String, dynamic>? get ast => page;

  @override
  Map<String, dynamic> get state => (page['state'] as Map?)?.cast<String, dynamic>() ?? const {};

  @override
  Map<String, dynamic>? get artwork => {'variant': 'ground', 'cover_image': null};

  @override
  List<Map<String, dynamic>> get additions => List.unmodifiable(offered);

  @override
  List<Map<String, dynamic>> get pendingAdds => List.unmodifiable(pending);

  @override
  bool get draftHasChanges => waiting;

  @override
  bool get draftCanUndo => undoable;

  @override
  Future<bool> draftUndo() async {
    steps.add('undo');
    return true;
  }

  @override
  Future<List<Map<String, dynamic>>> listVibes() async => const [];

  @override
  Future<String> managerShape({
    required String nid,
    required String prop,
    dynamic value,
    dynamic was,
    bool undo = false,
    bool stage = false,
    String door = 'desk',
  }) async {
    shaped.add({'nid': nid, 'prop': prop, 'value': value, 'was': was, 'undo': undo, 'stage': stage, 'door': door});
    lastTidyWas = undo ? value : 'both';
    return undo ? 'The RSVP asks about needs again' : 'Stopped asking about food and access at RSVP';
  }

  /// The desk re-reads: each one is also what the home's count and the bell
  /// are written from, server side.
  int deskReads = 0;

  @override
  Future<Map<String, dynamic>?> hostDesk() async {
    deskReads++;
    return desk;
  }

  @override
  Future<String?> dismissConcern(String id, {String severity = 'attention'}) async {
    dismissed.add('$id:$severity');
    desk = {
      'needs': [for (final r in desk!['needs'] as List) if ((r as Map)['id'] != id) r],
    };
    notifyListeners();
    return null;
  }

  @override
  Future<Map<String, dynamic>?> acceptAddition(String cardId, {String door = 'idea'}) async {
    accepted.add('$cardId:$door');
    offered = offered.where((a) => a['card'] != cardId).toList();
    notifyListeners();
    return {'id': 'p1', 'card': cardId};
  }

  @override
  Future<void> declineIdea(String cardId) async {
    declined.add(cardId);
    offered = offered.where((a) => a['card'] != cardId).toList();
    notifyListeners();
  }
}

List<Map<String, dynamic>> _five() => [
      {'card': 'bring_list', 'icon': '🥧', 'title': 'A bring list for the courses', 'blurb': 'Guests claim a dish so the table balances out.', 'phase': 'before'},
      {'card': 'date_poll', 'icon': '🗓️', 'title': 'Let the group pick the day', 'blurb': 'Everyone votes and you lock one in.', 'phase': 'before'},
      {'card': 'carpool', 'icon': '🚗', 'title': 'A carpool board', 'blurb': 'Who is driving, and who needs a seat.', 'phase': null},
      {'card': 'playlist', 'icon': '🎵', 'title': 'A shared playlist', 'blurb': 'Everyone adds a song.', 'phase': 'during'},
      {'card': 'guestbook', 'icon': '📝', 'title': 'A guestbook', 'blurb': 'A line from everyone who came.', 'phase': 'after'},
    ];

DesignTokens _tokens(_Svc svc) => DesignTokens.fromThemeBlock(svc.page['theme'] as Map<String, dynamic>, Brightness.light);

class _Harness {
  final saves = <int>[];
  final discards = <int>[];
  final closes = <int>[];
  final folds = <bool>[];
  final opened = <PanelPage>[];
  final parts = <String?>[];
  final memory = PanelFixesMemory();
  final side = ValueNotifier<PanelSide>(PanelSide.details);
}

Future<List<String>> _pump(
  WidgetTester tester,
  _Svc svc,
  _Harness h, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool docked = false,
  bool folded = false,
  bool first = true,
  int pending = 0,
  Widget? ask,
  String readTitle = 'What Mimi read',
  Widget? pageMenu,
  PanelSide side = PanelSide.details,
  String? replyLine,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final t = _tokens(svc);
  h.side.value = side;

  Widget page(BuildContext ctx, PanelPage p, String? part) {
    h.opened.add(p);
    h.parts.add(part);
    return EventPanelPage(title: p.name, child: Text('the ${p.name} page${part == null ? '' : ' at $part'}'));
  }

  final panel = MakeItYoursPanel(
    svc: svc,
    tokens: t,
    first: first,
    docked: docked,
    folded: folded,
    onFold: h.folds.add,
    busy: () => false,
    pendingCount: pending,
    onClose: () => h.closes.add(1),
    onSave: () async => h.saves.add(1),
    onDiscard: () async => h.discards.add(1),
    onHistory: () => svc.steps.add('history'),
    replyLine: () => replyLine,
    onPreview: () {},
    ask: ask ?? const Text('ask box'),
    side: h.side,
    details: const Text('the details'),
    theme: const Text('the looks'),
    components: const Text('the components'),
    fixes: PanelFixes(svc: svc, tokens: t, memory: h.memory, facts: [for (final f in _facts) Map<String, dynamic>.from(f)]),
    whatMimiRead: first ? const Text('the chips') : null,
    whatMimiReadTitle: readTitle,
    pageMenu: pageMenu,
    rowInfo: (p) => switch (p) {
      PanelPage.details => const PanelRowInfo(summary: 'Sat, Oct 31 · add a place', attention: true, count: 1),
      PanelPage.fixes => PanelRowInfo(
          summary: '2 to look at',
          shown: deskPageFixes(svc.desk).isNotEmpty || h.memory.state.isNotEmpty,
          count: h.memory.open(svc.desk),
        ),
      PanelPage.theme => const PanelRowInfo(summary: 'The artwork, colours, fonts, background and effect'),
      _ => const PanelRowInfo(summary: 'about it'),
    },
    buildPage: page,
  );

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      builder: (ctx, nav) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: nav!,
      ),
      home: Scaffold(
        body: SafeArea(
          child: docked
              // The desk's column beside a wide event: its width, the
              // window's height.
              ? Align(alignment: Alignment.centerRight, child: SizedBox(width: 400, child: panel))
              : Align(alignment: Alignment.bottomCenter, child: panel),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return _drain(tester);
}

List<String> _drain(WidgetTester tester) {
  final out = <String>[];
  Object? ex;
  while ((ex = tester.takeException()) != null) {
    out.add('$ex'.split('\n').first);
  }
  return out;
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

double _top(WidgetTester tester, String text) => tester.getTopLeft(find.text(text)).dy;

Future<void> _design(WidgetTester tester) => _tap(tester, find.byKey(const ValueKey('panel-side-design')));

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    HttpOverrides.global = TransparentImageHttpOverrides();
    await loadRealFonts();
  });
  tearDown(() => FunnelClient.instance.detach());

  group('the first screen', () {
    testWidgets('Details: what Mimi read on a first open, then the event\'s settings; Ask at the foot, above Save', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final p = await _pump(tester, svc, h, size: const Size(390, 1600));
      expect(p, isEmpty, reason: p.join('\n'));

      expect(find.text('Make it yours'), findsOneWidget);
      final order = ['Details', 'What Mimi read', 'the chips', 'The event', 'the details', 'ask box', 'Save'];
      for (final t in order) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      for (var i = 1; i < order.length; i++) {
        expect(_top(tester, order[i - 1]) < _top(tester, order[i]), isTrue, reason: '${order[i - 1]} above ${order[i]}');
      }
      // Nothing of Design's on Details.
      expect(find.text('the looks'), findsNothing);
      expect(find.text('Components'), findsNothing);
    });

    testWidgets('Design: Theme first, Components second, then Decorate, and Fixes last – no add rows, no row per page', (tester) async {
      final svc = _Svc()..offered = _five();
      final h = _Harness();
      final p = await _pump(tester, svc, h, size: const Size(390, 2400), side: PanelSide.design);
      expect(p, isEmpty, reason: p.join('\n'));
      final order = ['Theme', 'the looks', 'Colours, fonts and artwork', 'Components', 'the components', 'Decorate', 'Stickers', 'Fixes · 2'];
      for (final t in order) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      for (var i = 1; i < order.length; i++) {
        expect(_top(tester, order[i - 1]) < _top(tester, order[i]), isTrue, reason: '${order[i - 1]} above ${order[i]}');
      }
      // The fixes themselves, on the side – not a row that opens them.
      expect(find.text('Stop asking about food and access at RSVP?'), findsOneWidget);
      // Mimi's ideas are the desk's: no add rows here.
      expect(find.text('Ideas from Mimi'), findsNothing);
      expect(find.text('A bring list for the courses'), findsNothing);
      // The old rows are gone.
      for (final old in ['Change it yourself', 'Look', 'Add to it', 'Settings']) {
        expect(find.text(old), findsNothing, reason: old);
      }
    });

    testWidgets('the switch turns the side, and says what waits on each', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 1600));
      expect(find.text('the details'), findsOneWidget);
      await _design(tester);
      expect(h.side.value, PanelSide.design);
      expect(find.text('the details'), findsNothing);
      expect(find.text('the looks'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('panel-side-details')));
      expect(h.side.value, PanelSide.details);
      expect(find.text('the details'), findsOneWidget);
      // A door from outside turns it too.
      h.side.value = PanelSide.design;
      await tester.pump();
      expect(find.text('the looks'), findsOneWidget);
      // The missing detail and the two fixes, as counts on their sides.
      expect(find.descendant(of: find.byKey(const ValueKey('panel-side-details')), matching: find.text('1')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('panel-side-design')), matching: find.text('2')), findsOneWidget);
      expect(_drain(tester), isEmpty);
    });

    testWidgets('Plans ▾ sits in the title row', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final p = await _pump(tester, svc, h, size: const Size(390, 1600), pageMenu: const Text('the menu'));
      expect(p, isEmpty, reason: p.join('\n'));
      final title = tester.getCenter(find.text('Make it yours')).dy;
      expect((tester.getCenter(find.text('the menu')).dy - title).abs() < 12, isTrue, reason: 'beside the title, not a row under it');
      expect(_top(tester, 'the menu') < _top(tester, 'Details'), isTrue);
    });

    // IN THE COLUMN the toolbar's pencil puts it away and brings it back
    // (owner, Sep 28 2026), so the panel itself carries neither a put-away
    // nor a close – on any of its pages.
    testWidgets('in the column: no put-away and no close on the panel', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final p = await _pump(tester, svc, h, size: const Size(1400, 900), docked: true, side: PanelSide.design);
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('Make it yours'), findsOneWidget);
      expect(find.byTooltip('Put it away to see your event'), findsNothing);
      expect(find.byTooltip('Close'), findsNothing);
      await _tap(tester, find.text('Colours, fonts and artwork'));
      expect(find.text('the theme page'), findsOneWidget);
      expect(find.byTooltip('Close'), findsNothing, reason: 'a page pushed in the column has back, not close');
      expect(find.byTooltip('Back'), findsOneWidget);
    });

    testWidgets('a template copy asks for the details – nothing was read from a sentence', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final p = await _pump(tester, svc, h, size: const Size(390, 1600), readTitle: 'Add the details');
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('Add the details'), findsOneWidget);
      expect(find.text('What Mimi read'), findsNothing);
      expect(find.text('the chips'), findsOneWidget);
    });

    testWidgets('after the first open: no "What Mimi read", and no Fixes when there are none', (tester) async {
      final svc = _Svc()..desk = {'needs': const []};
      final h = _Harness();
      final p = await _pump(tester, svc, h, size: const Size(390, 1600), first: false);
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('Make it yours'), findsOneWidget, reason: 'the same name every time');
      expect(find.text('What Mimi read'), findsNothing);
      expect(find.text('The event'), findsNothing, reason: 'one group needs no title of its own under the switch');
      expect(find.text('the details'), findsOneWidget);
      await _design(tester);
      expect(find.textContaining('Fixes'), findsNothing);
    });

    testWidgets("a page opens in the panel's own stack; back returns; × is the way out", (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 1600), side: PanelSide.design);

      await _tap(tester, find.text('Colours, fonts and artwork'));
      expect(h.opened.toSet(), {PanelPage.theme}, reason: 'only the row tapped (a page may build more than once)');
      expect(find.text('the theme page'), findsOneWidget);
      await _tap(tester, find.byTooltip('Back'));
      expect(find.text('Components'), findsOneWidget);

      await _tap(tester, find.byTooltip('Close'));
      expect(h.closes, [1]);
      expect(_drain(tester), isEmpty);
    });

    testWidgets("Decorate's tiles each open the page at their own part", (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 2000), side: PanelSide.design);
      for (final part in ['stickers', 'words', 'pictures']) {
        await _tap(tester, find.byKey(ValueKey('decorate-tile-$part')));
        expect(find.text('the decorate page at $part'), findsOneWidget);
        await _tap(tester, find.byTooltip('Back'));
      }
      // (A page may build more than once.)
      expect(h.parts.toSet().toList(), ['stickers', 'words', 'pictures']);
      expect(_drain(tester), isEmpty);
    });

    // DISCARD BESIDE SAVE (owner, Sep 28 2026): with the panel's close gone,
    // throwing changes away was only in the leaving question.
    testWidgets('Discard sits beside Save only while something waits (the pair)', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 1600));
      expect(find.byKey(const ValueKey('panel-discard')), findsNothing, reason: 'nothing to throw away');
      svc
        ..waiting = true
        ..notifyListeners();
      await tester.pump();
      final discard = find.byKey(const ValueKey('panel-discard'));
      expect(discard, findsOneWidget);
      expect(tester.getTopLeft(discard).dx < tester.getTopLeft(find.byKey(const ValueKey('panel-save'))).dx, isTrue, reason: 'left of Save');
      await _tap(tester, discard);
      expect(h.discards, [1]);
      expect(h.saves, isEmpty);
    });

    testWidgets('Save waits for something to save; undo · redo · history are one button', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 1600));

      final save = find.byKey(const ValueKey('panel-save'));
      expect(tester.widget<FilledButton>(save).onPressed, isNull, reason: 'nothing waiting');
      svc
        ..waiting = true
        ..undoable = true
        ..notifyListeners();
      await tester.pump();
      await _tap(tester, save);
      expect(h.saves, [1]);

      await _tap(tester, find.byKey(const ValueKey('panel-history')));
      expect(find.text('Undo'), findsOneWidget);
      expect(find.text('Redo'), findsOneWidget);
      expect(find.text('Edit history'), findsOneWidget);
      await _tap(tester, find.text('Undo'));
      expect(svc.steps, ['undo']);
      await _tap(tester, find.byKey(const ValueKey('panel-history')));
      await _tap(tester, find.text('Edit history'));
      expect(svc.steps, ['undo', 'history']);
      expect(_drain(tester), isEmpty);
    });
  });

  group('Plans ▾', () {
    testWidgets('the menu says what each page is for, and picks one', (tester) async {
      final svc = _Svc();
      final picked = <String>[];
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: PageMenuChip(tokens: _tokens(svc), tabs: const ['before', 'after'], selected: 'before', onSelect: picked.add),
          ),
        ),
      ));
      // On a device the page's name gives way to its icon (Journey 21: the
      // title read "Make it …"); the menu's own rows still say it.
      expect(find.text('Plans'), findsNothing);
      expect(find.byIcon(Icons.event_note_outlined), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('page-menu')));
      expect(find.text('Plans'), findsOneWidget);
      expect(find.text('What guests see until it is over, the day itself included.'), findsOneWidget);
      expect(find.textContaining('What guests see once it is over'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('page-switch-after')));
      expect(picked, ['after']);
      expect(_drain(tester), isEmpty);
    });
  });

  group('on a device', () {
    testWidgets('the bar says what is waiting and opens the panel', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final p = await _pump(tester, svc, h, folded: true, pending: 3);
      expect(p, isEmpty, reason: p.join('\n'));

      expect(find.text('Make it yours'), findsOneWidget);
      expect(find.text('the details'), findsNothing, reason: 'folded: the event is showing');
      expect(find.text('3 things to look at – tap to open'), findsOneWidget);
      await _tap(tester, find.text('Open'));
      expect(h.folds, [false]);
    });

    // THE NOTE (owner, Sep 30 2026): folded is all a device shows at first,
    // so the bar carries the first line of what Mimi said.
    testWidgets("the bar carries the first line of Mimi's note", (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final p = await _pump(tester, svc, h, folded: true, pending: 3, replyLine: 'Set it up around the pace groups.');
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('Set it up around the pace groups.'), findsOneWidget);
      expect(find.text('3 things to look at – tap to open'), findsNothing);
    });

    testWidgets('changes waiting outrank the note on the bar', (tester) async {
      final svc = _Svc()..waiting = true;
      final h = _Harness();
      await _pump(tester, svc, h, folded: true, replyLine: 'Set it up around the pace groups.');
      expect(find.text('Changes waiting – guests see them once you save'), findsOneWidget);
      expect(find.text('Set it up around the pace groups.'), findsNothing);
    });

    testWidgets('with changes waiting the bar saves', (tester) async {
      final svc = _Svc()..waiting = true;
      final h = _Harness();
      await _pump(tester, svc, h, folded: true);
      expect(find.text('Changes waiting – guests see them once you save'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('panel-bar-save')));
      expect(h.saves, [1]);
    });

    testWidgets('the open panel folds back to its bar', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final p = await _pump(tester, svc, h);
      expect(p, isEmpty, reason: p.join('\n'));
      await _tap(tester, find.byTooltip('Fold it away to look at your event'));
      expect(h.folds, [true]);
    });

    // JOURNEYS 17 AND 21: at a third, Design showed ~40 points of controls
    // and could not be made taller.
    testWidgets('Design at a third: the Ask line folds into the foot\'s star, and opens from it', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final p = await _pump(tester, svc, h, side: PanelSide.design);
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('ask box'), findsNothing, reason: 'folded into the foot');
      expect(find.byKey(const ValueKey('panel-ask-open')), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('panel-ask-open')));
      expect(find.text('ask box'), findsOneWidget);
      // Details keeps it on show.
      await _tap(tester, find.byKey(const ValueKey('panel-side-details')));
      expect(find.text('ask box'), findsOneWidget);
      expect(find.byKey(const ValueKey('panel-ask-open')), findsNothing);
    });

    testWidgets('the handle takes the panel taller – a tap steps, a drag lets go on the nearest', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, side: PanelSide.design);
      final handle = find.byKey(const ValueKey('panel-handle'));
      final third = tester.getTopLeft(handle).dy;

      await _tap(tester, handle);
      final half = tester.getTopLeft(handle).dy;
      expect(half, lessThan(third - 100), reason: 'a tap goes to half');
      expect(find.text('ask box'), findsOneWidget, reason: 'room for the Ask line at half');

      await tester.drag(handle, const Offset(0, -300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final most = tester.getTopLeft(handle).dy;
      expect(most, lessThan(half - 100), reason: 'dragged up to most');

      // The side keeps its height; the other side has its own.
      await _tap(tester, find.byKey(const ValueKey('panel-side-details')));
      await _tap(tester, find.byKey(const ValueKey('panel-side-design')));
      expect(tester.getTopLeft(handle).dy, most);
    });

    testWidgets('the docked panel has no handle', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, docked: true, size: const Size(1280, 900), side: PanelSide.design);
      expect(find.byKey(const ValueKey('panel-handle')), findsNothing);
      expect(find.text('ask box'), findsOneWidget);
    });
  });

  group('the fixes, at the foot of Design', () {
    testWidgets('a fix waits for Save, says so, and its Undo puts back what it replaced', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 2000), side: PanelSide.design);

      expect(find.text('Stop asking about food and access at RSVP?'), findsOneWidget);
      await _tap(tester, find.text('Do it'));
      expect(svc.shaped.single, {'nid': 'n7', 'prop': 'needs', 'value': false, 'was': null, 'undo': false, 'stage': true, 'door': 'make_it_yours'});
      expect(find.textContaining('guests see it once you save'), findsOneWidget);

      await _tap(tester, find.text('Undo'));
      expect(svc.shaped.last, {'nid': 'n7', 'prop': 'needs', 'value': false, 'was': 'both', 'undo': true, 'stage': true, 'door': 'make_it_yours'});
      expect(find.text('Do it'), findsOneWidget, reason: 'asked again');
      expect(_drain(tester), isEmpty);
    });

    testWidgets('an answer outlives the side: to Details and back, it still says what became of it', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 2000), side: PanelSide.design);
      await _tap(tester, find.text('Do it'));
      await _tap(tester, find.byKey(const ValueKey('panel-side-details')));
      await _design(tester);
      expect(find.text('Undo'), findsOneWidget);
    });

    testWidgets('"Leave it" (the row\'s ✕) is the desk\'s Not now; the map asks where before it offers to hide', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 2000), side: PanelSide.design);

      // The map: the question, not the symptom.
      expect(find.text('Where is it?'), findsOneWidget);
      expect(find.text('Hide the map?'), findsNothing);
      expect(find.text('Add the address'), findsOneWidget);

      // Both fixes wear the ✕ now, as on the desk; this is the RSVP one's.
      expect(find.byTooltip('Leave it'), findsNWidgets(2));
      await _tap(tester, find.byKey(const ValueKey('fix-leave-shape:tidy:n7:needs')));
      expect(svc.dismissed, ['shape:tidy:n7:needs:info']);
      expect(find.text('Left as it is.'), findsOneWidget, reason: 'the panel says what became of it');
      expect(svc.deskReads, 1, reason: "the desk is read again, which rewrites the home's count and the bell");

      await _tap(tester, find.text('Hide the map'));
      expect(svc.shaped.single['prop'], 'hidden');
      expect(svc.shaped.single['stage'], isTrue);
      expect(_drain(tester), isEmpty);
    });
  });

  // MIMI'S IDEAS are the desk's alone since Sep 29 2026 (owner: no add rows
  // in Make it yours). The widget that offered them in the panel is kept,
  // plumbed; these pin it for the day it is used again.
  group("Mimi's ideas (the panel's widget, plumbed)", () {
    Future<void> ideas(WidgetTester tester, _Svc svc, {String? page}) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: PanelIdeas(svc: svc, tokens: _tokens(svc), page: page))),
      ));
      await tester.pump();
    }

    testWidgets('one page\'s ideas: Add goes through the dock door, "Not for this event" (the ✕) is the desk\'s', (tester) async {
      final svc = _Svc()..offered = _five();
      await ideas(tester, svc, page: 'plans');

      expect(find.text('Ideas from Mimi'), findsOneWidget);
      // The top two for Plans; Memories' own is on its tab.
      expect(find.text('A bring list for the courses'), findsOneWidget);
      expect(find.text('Let the group pick the day'), findsOneWidget);
      expect(find.text('A guestbook'), findsNothing, reason: 'the Memories tab has that one');

      await _tap(tester, find.text('Add').first);
      expect(svc.accepted, ['bring_list:dock']);
      expect(find.text('A carpool board'), findsOneWidget, reason: 'the next Plans idea takes its place');
      await _tap(tester, find.byTooltip('Not for this event').first);
      expect(svc.declined, ['date_poll']);
      expect(_drain(tester), isEmpty);
    });

    testWidgets('both pages, each under its own name, when no page is chosen', (tester) async {
      final svc = _Svc()..offered = _five();
      await ideas(tester, svc);
      expect(find.text('Add to Plans'), findsOneWidget);
      expect(find.text('Add to Memories'), findsOneWidget);
      expect(PanelIdeas.countFor(svc), 3);
      expect(PanelIdeas.countFor(svc, page: 'memories'), 1);
    });

    testWidgets('an added idea shows as on its way, or points at the desk when it failed', (tester) async {
      final svc = _Svc()
        ..pending = [
          {'id': 'p1', 'card': 'bring_list', 'label': 'A bring list for the courses', 'status': 'building'},
          {'id': 'p2', 'card': 'carpool', 'label': 'A carpool board', 'status': 'failed'},
        ];
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 1600));
      // The first screen says what is still coming, on either side …
      expect(find.textContaining('Adding a bring list for the courses'), findsOneWidget);
      await _design(tester);
      expect(find.textContaining('Adding a bring list for the courses'), findsOneWidget);
      // … and the ideas widget lists it.
      await ideas(tester, svc, page: 'plans');
      expect(find.text('Being added'), findsOneWidget);
      expect(find.text('Mimi is adding this to your event.'), findsOneWidget);
      expect(find.textContaining("try it again from Mimi's Desk"), findsOneWidget);
    });
  });

  group('the Ask box', () {
    testWidgets('sends what was typed; a handed-in request fills it and is never sent', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final sent = <String>[];
      final consumed = <int>[];
      final user = UserChannelService(socketClient: SocketClient.guest('ask'), userId: 1);
      Widget box(String? prefill) => AskBox(
            userChannelSvc: user,
            buildId: 11,
            tokens: _tokens(svc),
            onSend: (text, _) async => sent.add(text),
            onAttach: () {},
            suggestions: const ['Add a playlist'],
            prefill: prefill,
            onPrefillConsumed: () => consumed.add(1),
          );
      await _pump(tester, svc, h, size: const Size(390, 1600), ask: box(null));

      await tester.enterText(find.byType(TextField), 'Make the title bigger');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(sent, ['Make the title bigger']);

      // A try chip fills the box; it does not send.
      await _tap(tester, find.text('Add a playlist'));
      expect(sent, ['Make the title bigger']);
      expect(find.widgetWithText(TextField, 'Add a playlist'), findsOneWidget);

      await _pump(tester, svc, h, size: const Size(390, 1600), ask: box('Add a bracket for the tournament'));
      expect(find.widgetWithText(TextField, 'Add a bracket for the tournament'), findsOneWidget);
      expect(sent, ['Make the title bigger'], reason: 'handed in, never sent');
      expect(consumed, [1]);
      expect(_drain(tester), isEmpty);
    });

    testWidgets('at the foot: one line, its hint names the side, and the suggestions show above it once the host is in it', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final user = UserChannelService(socketClient: SocketClient.guest('ask'), userId: 1);
      final p = await _pump(
        tester,
        svc,
        h,
        size: const Size(390, 1600),
        ask: AskBox(
          userChannelSvc: user,
          buildId: 11,
          tokens: _tokens(svc),
          onSend: (text, _) async {},
          onAttach: () {},
          suggestions: const ['Add a playlist'],
          atFoot: true,
          lead: 'Ask Mimi about the details…',
        ),
      );
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('Ask Mimi about the details…'), findsOneWidget);
      expect(find.text('Add a playlist'), findsNothing, reason: 'not until the host is in it');
      await tester.showKeyboard(find.byType(TextField));
      await tester.pump();
      expect(find.text('Add a playlist'), findsOneWidget);
      expect(_top(tester, 'Add a playlist') < tester.getTopLeft(find.byType(TextField)).dy, isTrue, reason: 'above the field');
      // Tapping one keeps the host in the field and fills it.
      await _tap(tester, find.text('Add a playlist'));
      expect(find.widgetWithText(TextField, 'Add a playlist'), findsOneWidget);
      expect(_drain(tester), isEmpty);
    });

    // AI-DOOR audit (owner, Sep 29 2026): the three things the box never showed.
    Widget replyBox(
      UserChannelService user,
      _Svc svc, {
      String? pin,
      Map<String, dynamic>? reply,
      List<String> waiting = const [],
      List<String>? log,
      Future<void> Function(String, String?)? onSend,
    }) =>
        AskBox(
          userChannelSvc: user,
          buildId: 11,
          tokens: _tokens(svc),
          onSend: onSend ?? (text, _) async => log?.add('send:$text'),
          onAttach: () {},
          atFoot: true,
          pin: pin,
          onUnpin: () => log?.add('unpin'),
          reply: reply,
          onUndo: () => log?.add('undo'),
          onDesk: (w) => log?.add('desk:$w'),
          onDismissReply: () => log?.add('close'),
          waiting: waiting,
          onDropWaiting: (i) => log?.add('drop:$i'),
        );

    testWidgets('the block an ask is about is a chip over the field, with its ×', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final log = <String>[];
      final user = UserChannelService(socketClient: SocketClient.guest('ask'), userId: 1);
      final p = await _pump(tester, svc, h, size: const Size(390, 1600), ask: replyBox(user, svc, pin: '\u201cWhere\u201d', log: log));
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('About \u201cWhere\u201d'), findsOneWidget);
      await _tap(tester, find.byTooltip('Not about this block'));
      expect(log, ['unpin']);
    });

    testWidgets('the reply says what happened, what waits for Save, and offers Undo and the desk', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final log = <String>[];
      final user = UserChannelService(socketClient: SocketClient.guest('ask'), userId: 1);
      final reply = {
        'ask': 't1',
        'status': 'done',
        'lines': ['Added to After the event'],
        'undo': true,
        'desk': 'invite my sister',
      };
      final p = await _pump(tester, svc, h, size: const Size(390, 1600), ask: replyBox(user, svc, reply: reply, log: log));
      expect(p, isEmpty, reason: p.join('\n'));
      expect(find.text('Added to After the event'), findsOneWidget);
      expect(find.text('It waits in your edits until you save.'), findsOneWidget);
      expect(find.text('\u201cinvite my sister\u201d is one for the desk.'), findsOneWidget);
      // Above the field, like the suggestions.
      expect(_top(tester, 'Added to After the event') < tester.getTopLeft(find.byType(TextField)).dy, isTrue);
      Finder inReply(Finder f) => find.descendant(of: find.byKey(const ValueKey('ask-reply')), matching: f);
      await _tap(tester, inReply(find.text('Undo')));
      await _tap(tester, inReply(find.text('Ask on the desk')));
      await _tap(tester, inReply(find.byTooltip('Close')));
      expect(log, ['undo', 'desk:invite my sister', 'close']);
    });

    testWidgets('a reply that could not do it says why, with no Undo and nothing waiting', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final user = UserChannelService(socketClient: SocketClient.guest('ask'), userId: 1);
      final reply = {'ask': 't2', 'status': 'declined', 'lines': ['The event changed while Mimi was working on it – ask again.']};
      await _pump(tester, svc, h, size: const Size(390, 1600), ask: replyBox(user, svc, reply: reply));
      expect(find.text('The event changed while Mimi was working on it – ask again.'), findsOneWidget);
      expect(find.text('Undo'), findsNothing);
      expect(find.text('It waits in your edits until you save.'), findsNothing);
    });

    testWidgets('while Mimi works the box stays open: the next ask waits its turn, listed with its ×', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final log = <String>[];
      final user = UserChannelService(socketClient: SocketClient.guest('ask'), userId: 1);
      user.markEvolving(11);
      await _pump(
        tester,
        svc,
        h,
        size: const Size(390, 1600),
        ask: replyBox(user, svc, waiting: const ['Add a photo wall'], log: log),
      );
      expect(find.text('Mimi is on it – ask for the next thing…'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isNot(false), reason: 'the field no longer locks while Mimi works');
      expect(find.text('Next: Add a photo wall'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Make it darker');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      await _tap(tester, find.byTooltip("Don't ask this"));
      expect(log, ['send:Make it darker', 'drop:0']);
      user.clearEvolving(11);
      await tester.pump();
    });

    // Owner, Sep 29 2026: "for a full generation, lets just lock manual edits".
    testWidgets('while a whole-page rewrite runs, the Design side\'s hand tools wait', (tester) async {
      final svc = _Svc()..draftRewriting = true;
      final h = _Harness();
      await _pump(tester, svc, h, size: const Size(390, 2400), side: PanelSide.design);
      await tester.tap(find.text('Colours, fonts and artwork'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(h.opened, isNot(contains(PanelPage.theme)), reason: 'the colour editor writes the page');

      svc.draftRewriting = false;
      svc.notifyListeners();
      await tester.pump();
      await _tap(tester, find.text('Colours, fonts and artwork'));
      expect(h.opened, contains(PanelPage.theme), reason: 'open again once it lands');
    });

    testWidgets('the reply, the pin and a waiting ask draw clean at the largest text', (tester) async {
      final svc = _Svc();
      final h = _Harness();
      final user = UserChannelService(socketClient: SocketClient.guest('ask'), userId: 1);
      final reply = {
        'ask': 't3',
        'status': 'done',
        'lines': ['Added to After the event', 'Date: Sat, Nov 30 → Thu, Dec 12'],
        'undo': true,
        'desk': 'invite my sister and tell everyone about parking',
      };
      final p = await _pump(
        tester,
        svc,
        h,
        size: const Size(390, 844),
        scale: 3.1,
        ask: replyBox(user, svc, pin: '\u201cWhere we meet\u201d', reply: reply, waiting: const ['Add a photo wall for after the party']),
      );
      expect(p, isEmpty, reason: p.join('\n'));
    });
  });

  for (final (name, size, scale, docked, folded) in [
    ('device', const Size(390, 844), 1.0, false, false),
    ('device-bar', const Size(390, 844), 1.0, false, true),
    ('device-bar-a11y-largest', const Size(390, 844), 3.1, false, true),
    ('device-a11y-largest', const Size(390, 844), 3.1, false, false),
    ('narrow-320', const Size(320, 640), 1.0, false, false),
    ('column', const Size(1280, 900), 1.0, true, false),
    ('column-a11y-largest', const Size(1280, 900), 3.1, true, false),
  ]) {
    testWidgets('draws clean · $name', (tester) async {
      final svc = _Svc()
        ..offered = _five()
        ..waiting = true;
      final h = _Harness();
      final p = await _pump(tester, svc, h, size: size, scale: scale, docked: docked, folded: folded, pending: 3, pageMenu: const Text('Plans'));
      expect(p, isEmpty, reason: p.join('\n'));
      if (docked) {
        // Its column's height, with Save pinned at the foot.
        final save = find.byKey(const ValueKey('panel-save'));
        expect(save, findsOneWidget);
        expect(tester.getBottomLeft(save).dy, greaterThan(size.height * 0.8));
      }
      if (!folded) {
        // Both sides, and the pages Design opens, draw clean too.
        await _design(tester);
        expect(_drain(tester), isEmpty, reason: 'Design');
        for (final door in [find.text('Colours, fonts and artwork'), find.byKey(const ValueKey('decorate-tile-words'))]) {
          await _tap(tester, door);
          expect(_drain(tester), isEmpty, reason: '$door');
          await _tap(tester, find.byTooltip('Back'));
        }
      }
      expect(_drain(tester), isEmpty);
    });
  }

  group('the desk leaves Make it yours its rows', () {
    test('held: the fixes and the missing details, never the share row', () {
      final rows = (_desk()['needs'] as List).cast<Map>();
      expect([for (final r in rows) if (deskRowHeldBySetup(r)) r['id']], ['shape:tidy:n7:needs', 'shape:tidy:n9:hidden', 'details']);
      expect(deskPageFixes(_desk()).map((r) => r['id']), ['shape:tidy:n7:needs', 'shape:tidy:n9:hidden']);
    });

    test('the badge counts only what the desk still asks while the panel is up', () {
      expect(deskNeedsCount(_desk()), 4);
      expect(deskNeedsCount(_desk(), holding: true), 1);
    });

    test('the Fixes count is what nobody has answered', () {
      final memory = PanelFixesMemory();
      expect(memory.open(_desk()), 2);
      memory.state['shape:tidy:n7:needs'] = 'staged';
      expect(memory.open(_desk()), 1);
    });
  });

  test('add names read inside a sentence', () {
    expect(addNamesInSentence(['A day-of schedule', 'A photo wall for after']), 'a day-of schedule and a photo wall for after');
  });
}
