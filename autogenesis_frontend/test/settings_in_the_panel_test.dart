// ONE-PANEL-PLAN §4 – SETTINGS INSIDE MAKE IT YOURS WAIT FOR SAVE.
//
// Settings is a row of Make it yours now (the gear went), and everything in
// the panel waits for Save. The server holds a settings save made from the
// panel's edit session; the page itself must stop behaving as if it wrote:
// its button is "Done", not a second "Save"; it goes back without "Saved";
// and it asks nobody to be told (Save runs that moment for all the host's
// changes at once). Outside the panel it is the page it always was. Every
// door to Settings from outside a panel lands in the panel
// (`EventSettingsDoor`).
//
// Run: `flutter test test/settings_in_the_panel_test.dart`

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/event_details_sheet.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'support/real_fonts.dart';

class _Svc extends BuildChannelService {
  _Svc({required this.inPanel, this.retro = false}) : super(socketClient: SocketClient.guest('settings-panel'), buildId: 1) {
    isOwner = true;
    rsvp = {'open': true, 'closed_by_host': false};
  }

  final bool inPanel;
  final bool retro;
  final saved = <Map<String, dynamic>>[];

  @override
  bool get editSession => inPanel;

  @override
  Map<String, dynamic>? get build => {
        'id': 1,
        'lifecycle': 'dated',
        'lifecycle_param': retro ? '2026-09-26' : '2026-11-21',
        'lifecycle_next': retro ? '2026-09-26' : '2026-11-21',
        'retro': retro,
      };

  @override
  Map<String, dynamic>? get ast => const <String, dynamic>{};

  @override
  Map<String, dynamic> get eventDetails => const {'start_time': '19:00', 'rsvp_closed': false};

  @override
  bool get isCancelled => false;

  @override
  String? get cancelledReason => null;

  @override
  String? get icsUrl => null;

  @override
  Future<Map<String, dynamic>?> shapeOptions() async => null;

  @override
  Future<String?> setEventDetails(Map<String, dynamic> details, {String? door, bool stage = false}) async {
    saved.add(details);
    // The server's answer from the panel: held for Save.
    lastSaveStaged = inPanel;
    return null;
  }
}

Future<void> _openSummary(WidgetTester tester, _Svc svc) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 2400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: Scaffold(
      body: EventPanelEmbed(
        tokens: DesignTokens.fallback(Brightness.light),
        close: ([_]) {},
        root: (_) => eventSettingsPage(svc),
      ),
    ),
  ));
  await tester.pump();
}

Future<void> _openWhere(WidgetTester tester, _Svc svc) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 2400);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
    home: Scaffold(
      body: EventPanelEmbed(
        tokens: DesignTokens.fallback(Brightness.light),
        close: ([_]) {},
        root: (_) => eventSettingsPage(svc),
      ),
    ),
  ));
  await tester.pump();
  await tester.tap(find.text('Where'));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadRealFonts();
  });

  testWidgets('in the panel: "Done", held, back without "Saved"', (tester) async {
    final svc = _Svc(inPanel: true);
    await _openWhere(tester, svc);
    expect(find.widgetWithText(FilledButton, 'Done'), findsOneWidget, reason: "the panel's Save is the one that saves");
    expect(find.widgetWithText(FilledButton, 'Save'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Done'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(svc.saved, isNotEmpty, reason: 'the page still hands its change to the server');
    expect(find.text('Saved'), findsNothing);
    expect(find.byKey(const ValueKey('settings-bigger-changes')), findsOneWidget, reason: 'back on the Settings summary');
    expect(tester.takeException(), isNull);
  });

  testWidgets('outside the panel it is the page it always was', (tester) async {
    final svc = _Svc(inPanel: false);
    await _openWhere(tester, svc);
    expect(find.widgetWithText(FilledButton, 'Save'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Done'), findsNothing);
  });

  // PAST-PLAN (owner, Sep 27 2026): an event added after it happened keeps
  // to what a night that already happened has.
  testWidgets('a past event: the day, the place, who sees who was there, photos – nothing about coming', (tester) async {
    final svc = _Svc(inPanel: true, retro: true);
    await _openSummary(tester, svc);
    // One card, and the bigger changes' quiet line – which on a past event
    // is only the handover.
    for (final shown in ['When', 'Where', 'Who', 'Memories']) {
      expect(find.text(shown), findsOneWidget, reason: shown);
    }
    expect(find.textContaining('who was there'), findsOneWidget, reason: "Who says who sees who was there");
    expect(find.text('Hand it over'), findsOneWidget);
    for (final gone in ['Run it again or start over', 'Call it off']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }

    await tester.tap(find.text('When'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('Start time'), findsNothing, reason: 'no clock on a night that happened');
    expect(find.textContaining('your memories are filed under it'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an ordinary event keeps all of it', (tester) async {
    final svc = _Svc(inPanel: true);
    await _openSummary(tester, svc);
    expect(find.text('Run it again or start over, hand it over, call it off'), findsOneWidget);
    for (final shown in ['When', 'Where', 'Who', 'Memories']) {
      expect(find.text(shown), findsOneWidget, reason: shown);
    }
    expect(find.text('Messages'), findsNothing, reason: "at Who's foot now");
    expect(find.textContaining('who was there'), findsNothing);

    // The quiet line opens the page it always did.
    await tester.tap(find.byKey(const ValueKey('settings-bigger-changes')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('Bigger changes'), findsOneWidget);
    expect(find.text('Call it off'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // MAKE IT YOURS' DETAILS SIDE (owner, Sep 29 2026): the summary drawn on
  // the panel's first screen – no page of its own, the name first.
  testWidgets("embedded on Details: no page title, the leading rows first, the same doors", (tester) async {
    final svc = _Svc(inPanel: true);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
      home: Scaffold(
        body: EventPanelEmbed(
          tokens: DesignTokens.fallback(Brightness.light),
          close: ([_]) {},
          root: (_) => EventPanelPage(
            title: 'Make it yours',
            child: eventSettingsSummary(svc, leading: [EventPanelRow(title: 'Name', subtitle: 'Pickup basketball')]),
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('Event settings'), findsNothing);
    expect(tester.getTopLeft(find.text('Name')).dy < tester.getTopLeft(find.text('When')).dy, isTrue, reason: 'the name first');
    for (final shown in ['When', 'Where', 'Who', 'Memories']) {
      expect(find.text(shown), findsOneWidget, reason: shown);
    }
    await tester.tap(find.text('Where'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.widgetWithText(FilledButton, 'Done'), findsOneWidget, reason: "Where's own page, pushed in the panel");
    expect(tester.takeException(), isNull);
  });

  // WHO'S FOOT (owner, Sep 29 2026): Messages moved in, and the co-hosts'
  // second door, buried last.
  testWidgets("Who: Messages at the foot, writing at once, then Hosts last", (tester) async {
    final svc = _Svc(inPanel: true);
    var peopleAsked = 0;
    EventSettingsDoor.hosts = (ctx) => EventPanelCard(children: [
          EventPanelRow(title: 'Co-hosts', subtitle: 'Add or change them in People', onTap: () => peopleAsked++),
        ]);
    addTearDown(() => EventSettingsDoor.hosts = null);
    await _openSummary(tester, svc);
    await tester.tap(find.text('Who'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    final order = ["Where it's shown", 'Group chat', 'Turn off replies', 'Hosts', 'Co-hosts'];
    for (final t in order) {
      await tester.dragUntilVisible(find.text(t), find.byType(Scrollable).last, const Offset(0, -200));
      expect(find.text(t), findsOneWidget, reason: t);
    }
    double top(String t) => tester.getTopLeft(find.text(t)).dy;
    for (var i = 1; i < order.length; i++) {
      expect(top(order[i - 1]) < top(order[i]), isTrue, reason: '${order[i - 1]} above ${order[i]}');
    }

    // Replies off writes at once, as the Messages page did – only its column.
    await tester.tap(find.text('Turn off replies'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(svc.saved.last, {'chat_closed': true});

    await tester.tap(find.text('Co-hosts'));
    await tester.pump();
    expect(peopleAsked, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('every door to Settings from outside a panel lands in Make it yours', (tester) async {
    final svc = _Svc(inPanel: false);
    final asked = <EventSettingsSection?>[];
    EventSettingsDoor.open = (section) async => asked.add(section);
    addTearDown(() => EventSettingsDoor.open = null);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Column(children: [
            TextButton(onPressed: () => showEventDetailsSheet(ctx, svc), child: const Text('the desk')),
            TextButton(onPressed: () => showEventSettingsSection(ctx, svc, EventSettingsSection.when), child: const Text('a snackbar')),
          ]),
        ),
      ),
    ));
    await tester.tap(find.text('the desk'));
    await tester.tap(find.text('a snackbar'));
    await tester.pump();
    expect(asked, [null, EventSettingsSection.when]);
    expect(find.byKey(const ValueKey('settings-bigger-changes')), findsNothing, reason: 'no sheet of its own');
  });
}
