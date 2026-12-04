// ASSISTANT-BLUEPRINT (Sep 21 2026) – the desk as Needs you · Coming up ·
// Done. What these pin: the desk draws what the server decided and sends the
// host's choice back through the ONE door each thing has – a Needs-you row
// through its own verb (with its job, the door and whether the words were
// changed), a planned send through `mimi_intent` by its key, a job through
// `mimi_job_set`. Nothing here works a position or a time out for itself.

import 'dart:async';
import 'dart:io';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/services/funnel_client.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:autogenesis_frontend/widgets/mimi_decision.dart';
import 'package:autogenesis_frontend/widgets/mimi_star.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

class _Svc extends BuildChannelService {
  _Svc() : super(socketClient: SocketClient.guest('desk'), buildId: 1);

  final calls = <String>[];
  final acts = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> answerActions = const [];

  /// The owner's ideas (the real list is private to the service).
  List<Map<String, dynamic>> ideas = const [];

  @override
  List<Map<String, dynamic>> get additions => ideas;

  @override
  Future<Map<String, dynamic>?> hostDesk() async => desk;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => desk;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];

  @override
  Future<Map<String, dynamic>> managerActFull(
    String verb,
    Map<String, dynamic> args, {
    String? concern,
    String? family,
    String? door,
    bool edited = false,
    Map<String, String>? saveAnswer,
  }) async {
    acts.add({'verb': verb, 'args': args, 'concern': concern, 'family': family, 'door': door, 'edited': edited, 'save': saveAnswer});
    return {'summary': 'Sent.'};
  }

  @override
  Future<String?> mimiIntent(String op, String key, {String? words, bool always = false, String? door, DateTime? at}) async {
    calls.add('intent:$op:$key${words == null ? '' : ':$words'}${always ? ':always' : ''}');
    return null;
  }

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
    calls.add('shape:$nid:$prop:$value');
    return 'Hid the map.';
  }

  @override
  Future<String?> mimiJobSet(String id, String to) async {
    calls.add('job:$id:$to');
    return null;
  }

  @override
  Future<({String answer, List<Map<String, dynamic>> actions, bool plan})> askAssistant(
    String question, {
    List<Map<String, String>> history = const [],
    void Function(String text)? onDelta,
    String? picture,
  }) async {
    // The words arrive before the reply does.
    onDelta?.call('Moving it ');
    onDelta?.call('to Saturday.');
    calls.add('asked:${onDelta != null}');
    return (answer: 'Moving it to Saturday.', actions: answerActions, plan: answerActions.length > 1);
  }
}

String _in(Duration d) => DateTime.now().add(d).toUtc().toIso8601String();

Map<String, dynamic> _desk({bool needs = true}) => {
      'needs': needs
          ? [
              {
                'id': 'maybes:3',
                'family': 'maybes',
                'icon': 'users',
                'title': '4 maybes – ask them to decide?',
                'words': 'Can you let us know by tonight?',
                'to': 'the maybes',
                'who': {'names': ['Priya', 'Jon', 'Ama', 'Lee', 'Dev', 'Kit'], 'more': 0},
                'action': {'kind': 'blast', 'audience': 'maybe', 'draft': 'Can you let us know by tonight?', 'voice': 'host'},
              },
              {
                'id': 'questions:private:7',
                'family': 'questions',
                'icon': 'hand',
                'title': 'Sam left you a note',
                'words': 'Dogs are welcome in the garden.',
                'action': {
                  'kind': 'act',
                  'verb': 'reply_private',
                  'args': {'key': 'k7', 'name': 'Sam', 'question': 'Can I bring my dog?'},
                  'draft': 'Dogs are welcome in the garden.',
                },
              },
            ]
          : <Map<String, dynamic>>[],
      'handling': {'handle': 1, 'ask': 2, 'off': 0, 'all': false},
      'coming': {
        'dated': [
          {'key': 'arc:d1:x', 'job': 'arc', 'kind': 'scheduled', 'state': 'planned', 'title': 'Party is tomorrow', 'words': 'See you tomorrow.', 'audience': 'everyone coming', 'recipients': 9, 'at': _in(const Duration(hours: 5)), 'by': 'countdown', 'can': ['stop', 'edit'], 'always': true},
        ],
        'if': [
          {'job': 'waitlist', 'when': 'A seat opens', 'then': 'The next person waiting is let in', 'position': 'handle'},
        ],
      },
      'done': [
        {'id': 3, 'job': 'chase', 'state': 'sent', 'title': "Nudged 5 who hadn't answered", 'words': 'Are you in?', 'sent_at': _in(const Duration(hours: -3)), 'fixable': true, 'measured': '2 answered since'},
      ],
      'jobs': [
        {'id': 'watch:chase', 'title': "People who haven't answered", 'detail': 'Nudges them.', 'area': 'people', 'position': 'ask', 'positions': ['off', 'ask', 'handle']},
        {'id': 'arc', 'title': 'The countdown', 'detail': 'A week out.', 'area': 'day', 'position': 'on', 'positions': ['off', 'on']},
        {'id': 'watch:waitlist', 'title': 'The waitlist', 'detail': 'Lets the next person in.', 'area': 'people', 'position': 'handle', 'positions': ['off', 'ask', 'handle']},
      ],
      'areas': [
        {'id': 'people', 'title': "Who's coming"},
        {'id': 'day', 'title': 'The day'},
      ],
      'running': const [],
      'manager': const {'act': {'on': true}, 'shape': {'on': false}},
      'hints': const [],
      'watched': const [],
      'ran': const [],
    };

Future<_Svc> _pump(WidgetTester tester, {bool needs = true, String? tab}) async {
  tester.view.physicalSize = const Size(420, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final svc = _Svc()
    ..isOwner = true
    ..desk = _desk(needs: needs);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: HostDeskPanel(svc: svc, tokens: DesignTokens.fallback(Brightness.light), onIntent: (_) async {}, onWatch: (p, c) async => 'ok'),
    ),
  ));
  await tester.pumpAndSettle();
  FunnelClient.instance.detach();
  return svc;
}

/// Let the snackbar a send shows run out, so no timer outlives the test.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 12));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  group('reading a row and a time', () {
    test('a row with its words is sent in one tap; a question is answered in the host\'s words', () {
      final d = _desk();
      final say = (d['needs'] as List)[0] as Map<String, dynamic>;
      final ask = (d['needs'] as List)[1] as Map<String, dynamic>;
      expect(deskRowSendable(say), isTrue);
      expect(deskRowQuestion(say), isFalse);
      expect(deskRowQuestion(ask), isTrue);
      expect(deskRowQuestionText(ask), 'Can I bring my dog?');
      expect(deskRowAsker(ask), 'Sam');
      // A row with no words is not one tap – it keeps its old button.
      expect(deskRowSendable({'action': {'kind': 'blast'}}), isFalse);
    });

    // WALK-LOG journey 6: the desk button said 1 beside the tab's 2.
    test('the button, the tab and the bell count the same rows', () {
      final d = {
        'badge': 1,
        'needs': [
          {'id': 'a', 'action': {'kind': 'draft'}},
          {'id': 'b', 'action': {'kind': 'act'}},
          {'id': 'c'},
        ],
      };
      expect(deskNeedsCount(d), 2);
      // An older reply with no needs list falls back to its badge.
      expect(deskNeedsCount({'badge': 3}), 3);
      expect(deskNeedsCount(null), 0);
    });

    test('times read as a host says them', () {
      expect(deskClock(DateTime(2026, 10, 3, 12)), 'Noon');
      expect(deskClock(DateTime(2026, 10, 3, 17, 5)), '5:05 PM');
      expect(deskClock(DateTime(2026, 10, 3, 9)), '9:00 AM');
      final now = DateTime(2026, 10, 3, 10);
      expect(deskDayLabel(DateTime(2026, 10, 3, 20), now: now), 'Today');
      expect(deskDayLabel(DateTime(2026, 10, 4, 9), now: now), 'Tomorrow');
      expect(deskDayLabel(DateTime(2026, 10, 7, 9), now: now), 'Wednesday');
      expect(deskDayLabel(DateTime(2026, 10, 19, 9), now: now), 'Mon, Oct 19');
    });
  });

  testWidgets('it opens on Needs you, and Send goes through the row\'s own verb, with its job and door', (tester) async {
    final svc = await _pump(tester);
    expect(find.text('“Can you let us know by tonight?”'), findsOneWidget);
    expect(find.text('To the maybes'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Send').first);
    await tester.pumpAndSettle();
    expect(svc.acts.single, {
      'verb': 'send_blast',
      'args': {'text': 'Can you let us know by tonight?', 'audience': 'maybe'},
      'concern': 'maybes:3',
      'family': 'maybes',
      'door': 'desk',
      'edited': false,
      'save': null,
    });
    await _settle(tester);
  });

  // WALK-LOG journey 6: the tab said 2 over three rows – a fired alert with
  // nothing to do sat among the rows that ask for a tap. It went under a
  // "Good to know" title, and then (owner, Sep 25 2026: "it doesn't seem
  // useful") off the desk altogether.
  testWidgets('a row with nothing to do is not on the desk, and there is no Good to know', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final d = _desk();
    final svc = _Svc()
      ..isOwner = true
      ..desk = {
        ...d,
        'needs': [
          ...(d['needs'] as List),
          {'id': 'yours:9:x', 'family': 'yours', 'icon': 'bell', 'title': 'When 5 people are going', 'detail': 'You asked Mimi to watch this'},
        ],
      };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostDeskPanel(svc: svc, tokens: DesignTokens.fallback(Brightness.light), onIntent: (_) async {}, onWatch: (p, c) async => 'ok'),
      ),
    ));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();

    expect(find.text('Good to know'), findsNothing);
    expect(find.text('When 5 people are going'), findsNothing);
    expect(find.text('“Can you let us know by tonight?”'), findsOneWidget);
    // The tab's number is the two rows that ask for something.
    expect(find.descendant(of: find.ancestor(of: find.text('Needs you'), matching: find.byType(Row)).first, matching: find.text('2')), findsOneWidget);
  });

  testWidgets('a column holding only a row with nothing to do is an empty column – the big star', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final svc = _Svc()
      ..isOwner = true
      ..desk = {
        ..._desk(needs: false),
        'needs': [
          {'id': 'yours:9:x', 'family': 'yours', 'icon': 'bell', 'title': 'When 5 people are going', 'detail': 'You asked Mimi to watch this'},
        ],
      };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HostDeskPanel(svc: svc, tokens: DesignTokens.fallback(Brightness.light), onIntent: (_) async {}, onWatch: (p, c) async => 'ok')),
    ));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();
    await tester.tap(find.text('Needs you'));
    await tester.pumpAndSettle();

    expect(find.text('Good to know'), findsNothing);
    expect(find.text('When 5 people are going'), findsNothing);
    expect(find.text('Nothing needs you right now'), findsOneWidget);
    expect(find.byType(MimiStar), findsOneWidget);
  });

  testWidgets('Edit rewrites the words in place, and the send says they were changed', (tester) async {
    final svc = await _pump(tester);
    // The words are their own Edit since Sep 27 2026 (pattern 6).
    await tester.tap(find.byWidgetPredicate((w) => w.key is ValueKey && '${(w.key as ValueKey).value}'.startsWith('desk-say-edit-')).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Tonight please!');
    await tester.tap(find.widgetWithText(FilledButton, 'Send').first);
    await tester.pumpAndSettle();
    expect(svc.acts.single['args'], {'text': 'Tonight please!', 'audience': 'maybe'});
    expect(svc.acts.single['edited'], isTrue);
    await _settle(tester);
  });

  testWidgets('a private question opens its answer, ready with the saved words, and keeps the answer', (tester) async {
    final svc = await _pump(tester);
    await tester.tap(find.text('Answer Sam'));
    await tester.pumpAndSettle();
    // A switch on its row now: the setting, and what it promises under it.
    expect(find.text('Save as an answer'), findsOneWidget);
    expect(find.text("next time someone asks, it's ready for you to send"), findsOneWidget);

    // The words came from a saved answer, so they are not saved twice – the
    // host can still tick it.
    await tester.tap(find.byKey(const ValueKey('answer-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Answer Sam'));
    await tester.pumpAndSettle();
    final a = svc.acts.single;
    expect(a['verb'], 'reply_private');
    expect(a['args'], {'key': 'k7', 'name': 'Sam', 'question': 'Can I bring my dog?', 'text': 'Dogs are welcome in the garden.'});
    expect(a['save'], {'q': 'Can I bring my dog?', 'a': 'Dogs are welcome in the garden.'});
    // Back on the desk.
    expect(find.text('Needs you'), findsOneWidget);
    await _settle(tester);
  });

  testWidgets('with nothing waiting it opens on Coming up; a line opens in the desk and stops by its key', (tester) async {
    final svc = await _pump(tester, needs: false);
    expect(find.text('Party is tomorrow'), findsOneWidget);
    expect(find.text('A seat opens'), findsOneWidget);

    await tester.tap(find.text('Party is tomorrow'));
    await tester.pumpAndSettle();
    // Five hours from now is today or tomorrow, depending on the clock.
    expect(find.textContaining(RegExp(r'^Goes (today|tomorrow) at ')), findsOneWidget);
    await tester.tap(find.text('Stop this once'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['intent:stop:arc:d1:x']);
    await _settle(tester);
  });

  testWidgets('"always say it this way" rides with the rewrite', (tester) async {
    final svc = await _pump(tester, needs: false);
    await tester.tap(find.text('Party is tomorrow'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Tomorrow! Bring a chair.');
    await tester.tap(find.text('Always say it this way'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['intent:edit:arc:d1:x:Tomorrow! Bring a chair.:always']);
    await _settle(tester);
  });

  testWidgets('a job moves by the server\'s positions, called Ask me, in one call', (tester) async {
    final svc = await _pump(tester);
    await tester.tap(find.byTooltip('Autopilot'));
    await tester.pumpAndSettle();
    expect(find.text('Tell me'), findsNothing);
    expect(find.text('Ask me'), findsWidgets);

    await tester.tap(find.text('Handle it').first);
    await tester.pumpAndSettle();
    expect(svc.calls, ['job:watch:chase:handle']);
  });

  testWidgets('an "if it happens" line opens its job, where the host changes what Mimi does', (tester) async {
    final svc = await _pump(tester, needs: false);
    // A group of Coming up's one card (draft A, Sep 28 2026), its name a
    // small-caps label.
    expect(find.text('Party is tomorrow'), findsOneWidget);
    expect(find.text('IF IT HAPPENS'), findsOneWidget);

    await tester.tap(find.text('A seat opens'));
    await tester.pumpAndSettle();
    expect(find.text('If a seat opens'), findsOneWidget);
    expect(find.text('The waitlist'), findsOneWidget);
    await tester.tap(find.text('Ask me'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['job:watch:waitlist:ask']);
  });

  // Owner, Sep 25 2026: on this (narrow) desk every button is its icon, the
  // Jobs button too – its word is the tooltip and the screen reader's.
  testWidgets("the Jobs button sits with the tabs as its icon, and turns to Auto while every job is Mimi's", (tester) async {
    final svc = await _pump(tester);
    expect(find.byTooltip('Autopilot'), findsOneWidget);
    expect(find.text('Autopilot'), findsNothing);
    expect(find.byTooltip('Autopilot is handling everything – tap to change'), findsNothing);
    // Handle it all is inside the jobs screen, not on the desk.
    expect(find.text('Handle it all'), findsNothing);

    svc.desk = {...svc.desk!, 'handling': {'handle': 3, 'ask': 0, 'off': 0, 'all': true}};
    svc.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Autopilot is handling everything – tap to change'), findsOneWidget);

    await tester.tap(find.byTooltip('Autopilot is handling everything – tap to change'));
    await tester.pumpAndSettle();
    expect(find.text('Let Mimi handle it all'), findsOneWidget);
    expect(find.text("Mimi's handling every job she can"), findsOneWidget);
  });

  testWidgets('See who names the people a row reaches, a tap away', (tester) async {
    await _pump(tester);
    expect(find.text('See who (6)'), findsOneWidget);
    expect(find.textContaining('Priya, Jon'), findsNothing);
    await tester.tap(find.text('See who (6)'));
    await tester.pumpAndSettle();
    expect(find.text('Priya, Jon, Ama, Lee, Dev, Kit'), findsOneWidget);
  });

  testWidgets('a Done line opens what Mimi said, and Fix is inside it', (tester) async {
    await _pump(tester);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Nudged 5 who hadn't answered"));
    await tester.pumpAndSettle();
    expect(find.text('What she said'), findsOneWidget);
    expect(find.text('“Are you in?”'), findsOneWidget);
    expect(find.text('Fix the wording'), findsOneWidget);
  });

  // AUTOMATIONS (owner, Sep 25 2026): what the host set up – alerts and
  // automations, one list – is a titled group under Coming up, not a link at
  // the foot; the page's own built-in automations stay in Mimi's jobs.
  testWidgets("the host's alerts and automations are one group under Coming up, and the old link is gone", (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final svc = _Svc()
      ..isOwner = true
      ..desk = {
        ..._desk(needs: false),
        'running': [
          {'id': 'alert:4', 'kind': 'alert', 'author': 'you', 'area': 'yours', 'title': 'When 20 people are going, close RSVPs', 'enabled': true},
          {'id': 'auto:scheduled:s1', 'kind': 'automation', 'author': 'you', 'area': 'yours', 'title': 'Header back to Potluck', 'cadence': 'Mondays at 9:00 AM', 'enabled': true},
          {'id': 'auto:scheduled:b1', 'kind': 'automation', 'author': 'mimi', 'area': 'built', 'title': 'Built with the page', 'enabled': true},
        ],
      };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HostDeskPanel(svc: svc, tokens: DesignTokens.fallback(Brightness.light), onIntent: (_) async {}, onWatch: (p, c) async => 'ok')),
    ));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();

    expect(find.text('YOUR ALERTS AND AUTOMATIONS'), findsOneWidget);
    // First in the card (owner, Sep 29 2026).
    expect(tester.getRect(find.text('YOUR ALERTS AND AUTOMATIONS')).top, lessThan(tester.getRect(find.text('IF IT HAPPENS')).top));
    expect(find.text('When 20 people are going, close RSVPs'), findsOneWidget);
    expect(find.text('Header back to Potluck'), findsOneWidget);
    expect(find.text('Mondays at 9:00 AM'), findsOneWidget);
    expect(find.text('Built with the page'), findsNothing);
    // The old link at the foot is gone – only the group's label says it.
    expect(find.textContaining('Your alerts'), findsNothing);
    expect(find.textContaining('YOUR ALERTS'), findsOneWidget);
  });

  testWidgets('with nothing set up the group still leads, and Add on its title starts one in the box', (tester) async {
    await _pump(tester, needs: false);
    expect(find.text('YOUR ALERTS AND AUTOMATIONS'), findsOneWidget);
    expect(find.text('Nothing set up yet'), findsOneWidget);
    // The host's own lead (owner, Sep 29 2026); then what goes out, then
    // what Mimi does if.
    expect(tester.getRect(find.text('YOUR ALERTS AND AUTOMATIONS')).top, lessThan(tester.getRect(find.text('Party is tomorrow')).top));
    // The days lead, with no "Going out" over them while something is dated.
    expect(tester.getRect(find.text('IF IT HAPPENS')).top, greaterThan(tester.getRect(find.text('Party is tomorrow')).top));
    expect(find.text('GOING OUT'), findsNothing);

    // The add is the title's, level with it – not a row of the list.
    final add = find.byKey(const ValueKey('desk-add-automation'));
    expect((tester.getCenter(add).dy - tester.getCenter(find.text('YOUR ALERTS AND AUTOMATIONS')).dy).abs(), lessThan(12));
    await tester.tap(find.text('Nothing set up yet'));
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'When '), findsNothing);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'When '), findsOneWidget);
  });

  testWidgets('an empty section moves below the filled ones in Coming up', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final d = _desk(needs: false);
    final svc = _Svc()
      ..isOwner = true
      ..desk = {
        ...d,
        'coming': {'dated': const [], 'if': (d['coming'] as Map)['if']},
        'running': [
          {'id': 'alert:4', 'kind': 'alert', 'author': 'you', 'area': 'yours', 'title': 'When 20 people are going, close RSVPs', 'enabled': true},
        ],
      };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HostDeskPanel(svc: svc, tokens: DesignTokens.fallback(Brightness.light), onIntent: (_) async {}, onWatch: (p, c) async => 'ok')),
    ));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();

    expect(find.text('Nothing scheduled yet'), findsOneWidget);
    // The host's own first; then the filled If it happens over the empty days.
    expect(tester.getRect(find.text('YOUR ALERTS AND AUTOMATIONS')).top, lessThan(tester.getRect(find.text('IF IT HAPPENS')).top));
    expect(tester.getRect(find.text('GOING OUT')).top, greaterThan(tester.getRect(find.text('IF IT HAPPENS')).top));
  });

  testWidgets('a series\' rounds line is Coming up\'s, under the event\'s own word', (tester) async {
    final svc = await _pump(tester, needs: false);
    svc.desk = {
      ...svc.desk!,
      'rounds': {'id': 'rounds', 'icon': 'restart', 'title': 'Meeting 3', 'detail': 'Archives and resets itself the morning after each meeting', 'action': {'kind': 'details'}, 'label': 'Change', 'urgent': false, 'group': 'Meetings'},
    };
    svc.notifyListeners();
    svc.deskFocus.value = 'coming';
    await tester.pumpAndSettle();
    expect(find.text('MEETINGS'), findsOneWidget);
    expect(find.text('Meeting 3'), findsOneWidget);
    expect(find.text('Change'), findsOneWidget);
  });

  testWidgets('how it went leads Done, and the desk opens there when nothing needs you', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final svc = _Svc()
      ..isOwner = true
      ..desk = {
        ..._desk(needs: false),
        'wrap': [
          {'id': 'closing', 'family': 'hello', 'severity': 'attention', 'icon': 'calendar', 'title': 'How Looking Back went', 'detail': 'Run it again and the event, its lists and its questions come across – the answers don\'t.', 'action': {'kind': 'act', 'verb': 'reuse_fork', 'owner_only': true}, 'label': 'Run it again', 'urgent': false},
        ],
      };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HostDeskPanel(svc: svc, tokens: DesignTokens.fallback(Brightness.light), onIntent: (_) async {}, onWatch: (p, c) async => 'ok')),
    ));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();
    expect(find.text('How Looking Back went'), findsOneWidget);
    expect(find.text('Run it again'), findsOneWidget);
    // Done's own list follows it.
    expect(tester.getRect(find.text('2 answered since')).top, greaterThan(tester.getRect(find.text('How Looking Back went')).top));
  });

  testWidgets('a notification about one row turns the desk to it, tinted', (tester) async {
    final svc = await _pump(tester);
    svc.deskFocus.value = 'coming';
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('desk-focus-maybes:3')), findsNothing);
    svc.deskFocus.value = 'needs#maybes:3';
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('desk-focus-maybes:3')), findsOneWidget);
    expect(svc.deskFocus.value, isNull);
  });

  // The set-up button left the header (owner, Sep 25 2026); the empty "Your
  // alerts and automations" row teaches the box. "Message people" left the
  // header too – a host schedules a message from the chat now. Both classes
  // went on Sep 26 2026 (UX-AUDIT-12).
  test('every frame of the desk draws Preview – named only on the whole desk – and no megaphone', () {
    final desk = File('lib/widgets/host_desk_sheet.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final screen = File('lib/ui/miniapp_screen.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final icon = RegExp(r'DeskPreviewButton\(svc: svc, tokens: tokens\),');
    expect(icon.hasMatch(desk), isTrue, reason: 'the panel');
    expect(icon.hasMatch(screen), isTrue, reason: 'the pane');
    expect(RegExp(r'DeskPreviewButton\(svc: svc, tokens: t, labelled: true\)').hasMatch(desk), isTrue, reason: 'the whole desk');
    expect(RegExp(r'DeskSetUpButton\(svc: svc').hasMatch(desk + screen), isFalse, reason: 'no frame draws the set-up button');
    expect(RegExp(r'DeskMessagePeopleButton\(svc: svc').hasMatch(desk + screen), isFalse, reason: 'no frame draws the megaphone');
  });

  // Owner, Sep 25 2026: the header's buttons are one look per frame – named
  // on the wide desk, the icon everywhere else.
  testWidgets('a named header button shows its word; the round one keeps it in the tooltip', (tester) async {
    final svc = _Svc();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          DeskPreviewButton(svc: svc, labelled: true),
          DeskPreviewButton(svc: svc, key: const ValueKey('round')),
        ]),
      ),
    ));
    expect(find.text('Preview'), findsOneWidget);
    expect(find.byTooltip('Preview – everything that goes out, with the page beside it'), findsOneWidget);
  });

  testWidgets('Preview is a header button now: it plays it through, and Coming up has no Preview row', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final intents = <String>[];
    final svc = _Svc()
      ..isOwner = true
      ..desk = _desk(needs: false);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostDeskPanel(svc: svc, tokens: DesignTokens.fallback(Brightness.light), onIntent: (i) async => intents.add(i.kind), onWatch: (p, c) async => 'ok'),
      ),
    ));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();

    expect(find.text('Everything below, with the page beside it'), findsNothing);
    svc.deskFocus.value = 'preview';
    await tester.pumpAndSettle();
    expect(intents, ['play_run']);
    expect(svc.deskFocus.value, isNull);
  });

  testWidgets('ideas sit in Needs you under their own group names, not behind a link', (tester) async {
    final svc = await _pump(tester);
    svc.ideas = [
      {'card': 'guestbook', 'title': 'A guestbook', 'blurb': 'Let people leave a note.', 'phase': 'after', 'icon': '📖'},
    ];
    svc.notifyListeners();
    await tester.pumpAndSettle();
    // A group label of the Needs you card (draft A, Sep 28 2026).
    expect(find.text('ADD TO MEMORIES'), findsOneWidget);
    expect(find.text('A guestbook'), findsOneWidget);
    expect(find.textContaining('Ideas ('), findsNothing);
  });

  testWidgets('a notification about the desk turns the standing desk to its tab', (tester) async {
    final svc = await _pump(tester);
    expect(find.text('2 answered since'), findsNothing);
    svc.deskFocus.value = 'done';
    await tester.pumpAndSettle();
    expect(find.text('2 answered since'), findsOneWidget);
    expect(svc.deskFocus.value, isNull);
  });

  testWidgets('Ask Mimi streams her words, and a plan with a job card offers Do all', (tester) async {
    final svc = await _pump(tester);
    svc.answerActions = [
      {'kind': 'job', 'id': 'watch:chase', 'to': 'handle', 'from': 'ask', 'title': "People who haven't answered"},
      {'kind': 'chat', 'message': 'Moved to Saturday!'},
    ];
    await tester.enterText(find.byType(TextField).last, 'move it to Saturday and handle the chase');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();

    expect(svc.calls, contains('asked:true'));
    expect(find.text('Do all'), findsOneWidget);
    expect(find.text('Hand it to Mimi'), findsOneWidget);

    await tester.tap(find.text('Hand it to Mimi'));
    await tester.pumpAndSettle();
    expect(svc.calls, contains('job:watch:chase:handle'));
    expect(find.text('Done – Mimi handles it now'), findsOneWidget);
  });

  testWidgets("the strip's quick popup does a one-tap row right there", (tester) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final svc = _Svc()
      ..isOwner = true
      ..desk = {
        ..._desk(),
        'needs': [
          {
            'id': 'shape:hide:map',
            'family': 'shape',
            'icon': 'eye-off',
            'title': 'Hide the map?',
            'detail': "There's no street address yet, so the map has nothing to show.",
            'label': 'Hide it',
            'action': {'kind': 'tidy', 'nid': 'map1', 'prop': 'hidden', 'value': true},
          },
        ],
      };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => unawaited(showMimiDecision(ctx, svc, concern: 'shape:hide:map')),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();
    expect(find.text('Hide the map?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Hide it'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['shape:map1:hidden:true']);
    expect(find.text('Hid the map.'), findsOneWidget);
    await _settle(tester);
  });

  testWidgets('the popup a notification opens is the row, sendable from there', (tester) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final svc = _Svc()
      ..isOwner = true
      ..desk = _desk();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => unawaited(showMimiDecision(ctx, svc, concern: 'maybes:3')),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();
    expect(find.text('“Can you let us know by tonight?”'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pumpAndSettle();
    expect(svc.acts.single['door'], 'decision');
    expect(svc.acts.single['concern'], 'maybes:3');
    // Dealt with: it closes and says so.
    expect(find.text('Sent.'), findsOneWidget);
    await _settle(tester);
  });

  // Sep 29 2026: a row only the desk can draw had "Open the desk" as its
  // button AND as the popup's foot link – the same words twice.
  testWidgets('a row only the desk draws says Open the desk once; how it went still opens', (tester) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final svc = _Svc()
      ..isOwner = true
      ..desk = {
        ..._desk(),
        'needs': [
          {'id': 'rounds', 'icon': 'restart', 'title': 'Meeting 3', 'detail': 'Archives and resets itself', 'action': {'kind': 'details'}, 'label': 'Change'},
        ],
        'wrap': [
          {'id': 'closing', 'family': 'hello', 'icon': 'calendar', 'title': 'How Looking Back went', 'detail': 'It happened.', 'action': {'kind': 'act', 'verb': 'reuse_fork', 'owner_only': true, 'confirm': {'title': 'Run it again?'}}, 'label': 'Run it again'},
        ],
      };
    String concern = 'rounds';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () => unawaited(showMimiDecision(ctx, svc, concern: concern)),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    FunnelClient.instance.detach();
    expect(find.text('Meeting 3'), findsOneWidget);
    expect(find.text('Open the desk'), findsOneWidget);
    await tester.tap(find.text('Open the desk'));
    await tester.pumpAndSettle();

    concern = 'closing';
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('How Looking Back went'), findsOneWidget);
    expect(find.text("That's already been dealt with."), findsNothing);
    expect(find.text('Open the desk'), findsOneWidget);
  });
}
