// MESSAGES-PLAN (owner, Sep 25 2026): Messages is conversations; a one-way
// message goes to an AUDIENCE from the one composer; only a guest starts a
// private line, and it lives in Messages. Each rule beside the case it must
// leave alone, so a fix that switched a whole surface off cannot pass.

import 'dart:io';

import 'package:autogenesis_frontend/models/notification_item.dart';
import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/ui/alerts_compose_screen.dart';
import 'package:autogenesis_frontend/widgets/community_chat_panel.dart';
import 'package:autogenesis_frontend/widgets/event_messages.dart';
import 'package:autogenesis_frontend/widgets/event_panel.dart';
import 'package:autogenesis_frontend/widgets/mimi_ui.dart' show MimiSwitch;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_user_channel.dart';

class _Svc extends BuildChannelService {
  _Svc({bool host = false, Map<String, dynamic>? rsvpPayload})
      : super(socketClient: SocketClient.guest('messages-plan'), buildId: 1) {
    isOwner = host;
    rsvp = rsvpPayload;
  }

  List<Map<String, dynamic>> threads = [];
  final sent = <String>[];
  final sentAudiences = <String>[];

  /// What `blast_reach` answers (EmailConsent).
  Map<String, dynamic>? reach;

  @override
  Future<Map<String, dynamic>?> blastReach(String audience) async => reach;

  @override
  String? get memberKey => '7';

  List<Map<String, dynamic>> messages = const [];

  @override
  List<Map<String, dynamic>> get chatMessages => messages;

  /// The guest list as `list_members` answers it.
  Map<String, dynamic> directory = const {'members': [], 'can_manage': false};

  @override
  Future<Map<String, dynamic>> membersDirectory() async => directory;

  @override
  Future<Map<String, dynamic>> loadMessages({int? beforeId, int limit = 30}) async => {'hasMore': false};

  @override
  Future<List<Map<String, dynamic>>?> hostThreads() async {
    guestLinesWaiting = threads.where((t) => t['waiting'] == true).length;
    return threads;
  }

  @override
  Future<List<Map<String, dynamic>>?> hostThread({String? memberKey}) async => const [];

  @override
  Future<Map<String, dynamic>> whatsComing() async => {'rows': const [], 'muted': false};

  @override
  Future<bool> broadcastAlert(
    String message, {
    List<String> channels = const [],
    String? subject,
    String audience = 'everyone',
    bool suggested = false,
    String? writtenBy,
  }) async {
    sent.add(message);
    sentAudiences.add(audience);
    return true;
  }
}

DesignTokens get _t => DesignTokens.fallback(Brightness.light);

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(900, 1200);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
  await tester.pumpAndSettle();
}

Widget _opener(void Function(BuildContext ctx) open) => Builder(
      builder: (ctx) => Center(child: TextButton(onPressed: () => open(ctx), child: const Text('open'))),
    );

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Map<String, dynamic> _counts(Map<String, dynamic> c) => {'counts': c};

void main() {
  group('the chat is a conversation', () {
    testWidgets('a host types in the same box a guest does: no "To" picker', (tester) async {
      final host = _Svc(host: true, rsvpPayload: _counts({'going': 18, 'maybe': 2, 'not_responded': 6}));
      await _pump(tester, CommunityChatPanel(channel: host, tokens: _t, currentUserId: 1, onClose: () {}, chromeless: true));
      expect(find.text('To'), findsNothing);
      expect(find.text('Everyone'), findsNothing);
      expect(find.textContaining("Haven't answered"), findsNothing);
      // The pair: the box itself is there, the same one a guest gets.
      final guest = _Svc(rsvpPayload: _counts({'going': 18}));
      await _pump(tester, CommunityChatPanel(channel: guest, tokens: _t, currentUserId: 2, onClose: () {}, chromeless: true));
      expect(find.widgetWithText(TextField, 'Message…'), findsOneWidget);
    });
  });

  group('People', () {
    // THE PEOPLE PANEL (owner, Sep 28 2026): Guests on top – the link, the
    // hosts, the guest list – and Messages under it, one open at a time; the
    // guest list and Invite were the header's buttons and are the Guests half
    // now. The half itself is the event screen's; here it is a stand-in, so
    // these cases are about the halves, not the list.
    Future<void> openPanel(
      WidgetTester tester,
      _Svc svc, {
      PeopleSection? section,
      VoidCallback? onCopyLink,
    }) async {
      await _pump(
        tester,
        _opener((ctx) => showEventPeople(
              context: ctx,
              channel: svc,
              userChannelSvc: FakeUserChannel(),
              buildId: 1,
              tokens: _t,
              currentUserId: 1,
              guests: (_, directory, _) => Text('THE GUEST LIST · ${(directory?['members'] as List?)?.length ?? '-'}'),
              onCopyLink: onCopyLink,
              section: section,
            )),
      );
      await _open(tester);
    }

    Map<String, dynamic> dir(List<Map<String, dynamic>> guests) => {
          'members': [
            {'user_id': 1, 'signature_name': 'Priya', 'is_owner': true, 'rsvp': 'going'},
            ...guests,
          ],
          'can_manage': true,
        };

    double top(WidgetTester tester, Finder f) => tester.getTopLeft(f).dy;

    // ONLY THE CLOSED HALF HAS A ROW (owner, Sep 28 2026), pinned to its own
    // edge, the panel's whole width; the open half fills the rest.
    double panelBottom(WidgetTester tester) => tester.getBottomLeft(find.byType(EventPeoplePage)).dy;

    testWidgets('a host with nobody in and nothing said lands on Guests; Messages is the row at the foot', (tester) async {
      await openPanel(tester, _Svc(host: true)..directory = dir(const []));
      expect(find.text('THE GUEST LIST · 1'), findsOneWidget, reason: 'the list the panel read, handed to the half');
      expect(find.byKey(const ValueKey('people-bar-guests')), findsNothing, reason: 'the open half has no row');
      expect(find.byType(CommunityChatPanel), findsNothing, reason: 'the chat is not mounted until it is opened');
      expect(find.text('No messages yet'), findsOneWidget, reason: "the Messages row's line");
      final bar = find.byKey(const ValueKey('people-bar-messages'));
      expect(tester.getBottomLeft(bar).dy, closeTo(panelBottom(tester), 1), reason: 'pinned to the foot');
      expect(tester.getSize(bar).width, closeTo(tester.getSize(find.byType(EventPeoplePage)).width, 1), reason: 'the whole width');
      // No header buttons any more: the list and Invite are the half.
      expect(find.byTooltip('Guest list'), findsNothing);
      expect(find.byTooltip('Invite people'), findsNothing);
    });

    testWidgets('once somebody is in, a host lands on Messages – Guests stays the row on top (the pair)', (tester) async {
      final svc = _Svc(host: true)
        ..directory = dir([
          {'user_id': 5, 'signature_name': 'Ben', 'rsvp': 'going'},
          {'user_id': 6, 'signature_name': 'Cleo', 'rsvp': null},
        ]);
      await openPanel(tester, svc);
      expect(find.byType(CommunityChatPanel), findsOneWidget);
      expect(find.text('THE GUEST LIST · 3'), findsNothing, reason: 'the list waits behind its row');
      expect(find.text('2 guests · 1 going'), findsOneWidget);
      expect(find.byKey(const ValueKey('people-bar-messages')), findsNothing, reason: 'the open half has no row');
      expect(top(tester, find.text('Guests')) < top(tester, find.byType(CommunityChatPanel)), isTrue, reason: 'Guests is the row on top');
    });

    testWidgets('something said is enough: a host with nobody else in still lands on the chat', (tester) async {
      final svc = _Svc(host: true)
        ..directory = dir(const [])
        ..messages = [
          {'id': 1, 'body': 'Doors at 7!', 'user_id': 1, 'sender': {'signature_name': 'Priya'}},
        ];
      await openPanel(tester, svc);
      expect(find.byType(CommunityChatPanel), findsOneWidget);
    });

    testWidgets('tapping the closed row opens it and closes the other to a row, keeping what was typed', (tester) async {
      await openPanel(tester, _Svc(host: true)..directory = dir(const []));
      await tester.tap(find.text('Messages'));
      await tester.pumpAndSettle();
      expect(find.byType(CommunityChatPanel), findsOneWidget);
      expect(find.text('THE GUEST LIST · 1'), findsNothing);
      expect(find.byKey(const ValueKey('people-bar-guests')), findsOneWidget, reason: 'Guests closed to its row, on top');
      await tester.enterText(find.widgetWithText(TextField, 'Message…'), 'half a thought');
      await tester.tap(find.text('Guests'));
      await tester.pumpAndSettle();
      expect(find.text('THE GUEST LIST · 1'), findsOneWidget);
      await tester.tap(find.text('Messages'));
      await tester.pumpAndSettle();
      expect(find.text('half a thought'), findsOneWidget, reason: 'the chat stayed mounted behind its row');
    });

    // A GUEST'S HALVES ARE ALERTS AND THE CHAT (owner, Sep 28 2026): who's
    // coming and inviting are secondary to a guest – a page the header's
    // button opens, with back to the halves.
    testWidgets('a guest lands on the chat; Alerts is the row on top, and there is no Guests row', (tester) async {
      await openPanel(tester, _Svc()..directory = dir([{'user_id': 7, 'signature_name': 'Ana', 'rsvp': 'going'}]));
      expect(find.text('Alerts and chat'), findsOneWidget, reason: "the guest's panel names its halves");
      expect(find.byType(CommunityChatPanel), findsOneWidget);
      expect(find.text('Co-hosts'), findsNothing);
      expect(find.byKey(const ValueKey('people-bar-alerts')), findsOneWidget);
      expect(find.text('Nothing yet'), findsOneWidget, reason: "the Alerts row's line");
      expect(find.byKey(const ValueKey('people-bar-guests')), findsNothing);
      expect(top(tester, find.byKey(const ValueKey('people-bar-alerts'))) < top(tester, find.byType(CommunityChatPanel)), isTrue);
    });

    testWidgets("a guest's Alerts opens as a half, and the chat closes to the foot", (tester) async {
      await openPanel(tester, _Svc());
      await tester.tap(find.text('Alerts'));
      await tester.pumpAndSettle();
      expect(find.byType(JustYouPanel), findsOneWidget);
      expect(find.byType(CommunityChatPanel), findsNothing, reason: 'behind its row');
      final bar = find.byKey(const ValueKey('people-bar-messages'));
      expect(tester.getBottomLeft(bar).dy, closeTo(panelBottom(tester), 1), reason: 'the chat is the row at the foot');
    });

    testWidgets("a guest's Guests is a page over the halves, with back to them", (tester) async {
      await openPanel(tester, _Svc());
      expect(find.text('THE GUEST LIST · -'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('people-guests-page')));
      await tester.pumpAndSettle();
      expect(find.text('THE GUEST LIST · -'), findsOneWidget, reason: "a guest's list is read when its page opens");
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(CommunityChatPanel), findsOneWidget, reason: 'back on the halves');
    });

    testWidgets('asked for Guests, a guest gets its page; a host gets the half (the pair)', (tester) async {
      await openPanel(tester, _Svc(), section: PeopleSection.guests);
      expect(find.text('THE GUEST LIST · -'), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
    });

    testWidgets('asked for Guests, a host gets the Guests half', (tester) async {
      await openPanel(tester, _Svc(host: true)..directory = dir([{'user_id': 5, 'rsvp': 'going'}]), section: PeopleSection.guests);
      expect(find.text('THE GUEST LIST · 2'), findsOneWidget);
      expect(find.byTooltip('Back'), findsNothing);
    });

    testWidgets('with no co-host there is no Co-hosts switch: adding one is in Guests', (tester) async {
      await openPanel(tester, _Svc(host: true)..directory = dir([{'user_id': 5, 'rsvp': 'going'}]));
      expect(find.byType(CommunityChatPanel), findsOneWidget);
      expect(find.text('Co-hosts'), findsNothing);
    });

    testWidgets('Everyone · Co-hosts is a switch inside Messages once there is a co-host (the pair)', (tester) async {
      final team = _Svc(host: true)
        ..directory = dir([{'user_id': 5, 'rsvp': 'going'}])
        ..hostChat = {'open': true, 'unread': 2};
      await openPanel(tester, team);
      expect(find.byType(MimiSwitch<int>), findsOneWidget);
      expect(top(tester, find.text('Guests')) < top(tester, find.byType(MimiSwitch<int>)), isTrue, reason: 'inside Messages, under the Guests row');
      expect(top(tester, find.byType(MimiSwitch<int>)) < top(tester, find.byType(CommunityChatPanel)), isTrue, reason: 'over the conversation it picks');
      expect(find.text('Co-hosts'), findsOneWidget);
    });

    testWidgets("the Guests row's line counts who is waiting on an answer", (tester) async {
      final svc = _Svc(host: true)
        ..directory = dir([{'user_id': 5, 'signature_name': 'Ben', 'rsvp': 'going'}])
        ..threads = [
          {'member_key': '5', 'name': 'Ben', 'last': 'Shellfish?', 'from': 'guest', 'at': DateTime.now().toIso8601String(), 'waiting': true},
        ];
      await openPanel(tester, svc);
      expect(find.text('1 guest · 1 going · 1 wrote to you'), findsOneWidget);
    });

    testWidgets('Copy link works from the closed Guests row without opening it', (tester) async {
      var copied = 0;
      await openPanel(
        tester,
        _Svc(host: true)..directory = dir([{'user_id': 5, 'rsvp': 'going'}]),
        onCopyLink: () => copied++,
      );
      expect(find.byType(CommunityChatPanel), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('people-copy-link')));
      await tester.pumpAndSettle();
      expect(copied, 1);
      expect(find.byType(CommunityChatPanel), findsOneWidget, reason: 'Messages is still the open half');
    });

    testWidgets('the Messages row says the last thing said, and who said it', (tester) async {
      final svc = _Svc(host: true)
        ..directory = dir(const [])
        ..messages = [
          {'id': 1, 'body': 'Running 10 late', 'user_id': 3, 'sender': {'signature_name': 'Sam'}},
        ];
      await openPanel(tester, svc, section: PeopleSection.guests);
      expect(find.text('Sam: Running 10 late'), findsOneWidget);
    });

    testWidgets('a panel standing open turns to the half it is asked for', (tester) async {
      final ask = ValueNotifier<PeopleRequest?>(null);
      addTearDown(ask.dispose);
      final svc = _Svc(host: true)..directory = dir([{'user_id': 5, 'rsvp': 'going'}]);
      await _pump(
        tester,
        EventPanelEmbed(
          tokens: _t,
          close: ([_]) {},
          root: (_) => EventPeoplePage(
            channel: svc,
            userChannelSvc: FakeUserChannel(),
            buildId: 1,
            tokens: _t,
            currentUserId: 1,
            guests: (_, _, _) => const Text('THE GUEST LIST'),
            request: ask,
            closable: false,
          ),
        ),
      );
      expect(find.byType(CommunityChatPanel), findsOneWidget);
      expect(find.byTooltip('Close'), findsNothing, reason: 'a standing pane is not dismissed');
      ask.value = PeopleRequest(PeopleSection.guests);
      await tester.pumpAndSettle();
      expect(find.text('THE GUEST LIST'), findsOneWidget);
      expect(ask.value, isNull, reason: 'each ask is used once');
    });

    testWidgets('Guests lists who wrote, newest first, a dot on the waiting', (tester) async {
      final svc = _Svc(host: true)
        ..threads = [
          {'member_key': 'g:1', 'name': 'Priya', 'last': 'Is the paella shellfish-free?', 'from': 'guest', 'at': DateTime.now().toIso8601String(), 'waiting': true},
          {'member_key': 'g:2', 'name': 'Ben', 'last': 'Thanks!', 'from': 'host', 'at': DateTime.now().toIso8601String(), 'waiting': false},
        ];
      await _pump(tester, GuestLinesPanel(channel: svc, tokens: _t));
      expect(find.text('Priya'), findsOneWidget);
      expect(find.text('Is the paella shellfish-free?'), findsOneWidget);
      expect(find.text('You: Thanks!'), findsOneWidget);
      expect(tester.getTopLeft(find.text('Priya')).dy < tester.getTopLeft(find.text('Ben')).dy, isTrue);
      expect(svc.guestLinesWaiting, 1);
    });

    testWidgets('an empty Guests says only a guest starts one – no way to write to anybody', (tester) async {
      await _pump(tester, GuestLinesPanel(channel: _Svc(host: true), tokens: _t));
      expect(find.textContaining('No guest has written to you privately yet'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('a guest has a Host tab once they have written – "Hosts" when there are several (the pair)', (tester) async {
      expect(hostLineTabLabel(_Svc(rsvpPayload: const {'counts': {}})), isNull, reason: 'never wrote: no tab');
      expect(hostLineTabLabel(_Svc(rsvpPayload: const {'host_thread': {'count': 1, 'started': true, 'hosts': 1}})), 'Host');
      expect(hostLineTabLabel(_Svc(rsvpPayload: const {'host_thread': {'count': 2, 'started': true, 'hosts': 3}})), 'Hosts');
      // A host has Guests instead, never a Host tab.
      expect(hostLineTabLabel(_Svc(host: true, rsvpPayload: const {'host_thread': {'count': 1, 'started': true, 'hosts': 2}})), isNull);
    });
  });

  group('the one composer', () {
    Future<void> openComposer(WidgetTester tester, _Svc svc, {String? audience, String? message}) async {
      await _pump(tester, _opener((ctx) => showAlertsComposeDialog(ctx, svc, initialAudience: audience, initialMessage: message)));
      await _open(tester);
    }

    Future<void> openAudiences(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('compose-audience')));
      await tester.pumpAndSettle();
    }

    testWidgets('audiences only: Going, Maybe, Haven\'t answered always there, greyed at zero; no names, no Members/Guests', (tester) async {
      final svc = _Svc(host: true, rsvpPayload: _counts({'going': 4, 'maybe': 0, 'not_responded': 2, 'responded': 4, 'waiting': 0}));
      await openComposer(tester, svc);
      expect(find.text("What you've sent"), findsNothing);
      expect(find.textContaining('Not in the chat'), findsOneWidget);
      // One value row that opens the list (UX-AUDIT-13 X2).
      await openAudiences(tester);
      expect(find.byKey(const ValueKey('compose-audience:all')), findsOneWidget);
      expect(find.byKey(const ValueKey('compose-audience:going')), findsOneWidget);
      expect(find.byKey(const ValueKey('compose-audience:not_responded')), findsOneWidget);
      final maybe = tester.widget<EventPanelRow>(find.byKey(const ValueKey('compose-audience:maybe')));
      expect(maybe.onTap, isNull, reason: 'nobody in it: it cannot be picked');
      final going = tester.widget<EventPanelRow>(find.byKey(const ValueKey('compose-audience:going')));
      expect(going.onTap, isNotNull);
      for (final gone in ['Specific people', 'Members', 'Guests', "Can't make it", 'People who came', "Haven't paid", 'Waitlist', "Haven't voted"]) {
        expect(find.textContaining(gone), findsNothing, reason: '"$gone" is not the host\'s to pick');
      }
    });

    // EmailConsent (owner, Sep 29 2026): before sending, the host sees who
    // gets it in Mimi, who by email – only where Mimi may email – and text
    // messages, greyed, coming soon for the rest.
    testWidgets('how it reaches them: in Mimi, by email where Mimi may, text coming soon', (tester) async {
      final svc = _Svc(host: true, rsvpPayload: _counts({'going': 4, 'responded': 4, 'not_responded': 6}))
        ..reach = {'app': 3, 'email': 5, 'none': 2, 'domains': ['lincoln.edu']};
      await openComposer(tester, svc);
      expect(find.text('How it reaches them', skipOffstage: false), findsOneWidget);
      expect(find.text('3 · in their alerts, and a push where they have the app'), findsOneWidget);
      expect(find.text("5 · people who gave their own address, or are at lincoln.edu – a host's school or workplace"), findsOneWidget);
      final text = tester.widget<EventPanelRow>(find.byKey(const ValueKey('compose-reach-text')));
      expect(text.onTap, isNull, reason: 'text messages are not built – nothing to pick');
      expect(find.text('Coming soon'), findsOneWidget);
      expect(find.text("For the 2 Mimi can't email – on its way"), findsOneWidget);
      // Email goes to somebody, so the subject line is offered.
      expect(find.text('Email subject (optional)'), findsOneWidget);
    });

    // Walk, Journey 33 (Oct 3 2026): "4 people" over a Blast that reached six
    // – the guest list was counted, the co-hosts and signed-in guests the
    // send also reaches were not. Once the server says, Everyone is its count.
    testWidgets('Everyone counts everybody the send reaches, once the server says', (tester) async {
      final svc = _Svc(host: true, rsvpPayload: _counts({'going': 3, 'responded': 3, 'not_responded': 1}))
        ..reach = {'people': 6, 'app': 2, 'email': 6, 'none': 0, 'domains': []};
      await openComposer(tester, svc);
      expect(find.textContaining('6 people'), findsOneWidget);
      expect(find.textContaining('4 people'), findsNothing);
    });

    testWidgets('a host with nobody Mimi may email is told so, and gets no subject line', (tester) async {
      final svc = _Svc(host: true, rsvpPayload: _counts({'going': 4, 'responded': 4}))
        ..reach = {'app': 4, 'email': 0, 'none': 3, 'domains': []};
      await openComposer(tester, svc);
      expect(find.text('Nobody here – Mimi only emails people who gave Mimi their own address'), findsOneWidget);
      expect(find.text('Email subject (optional)'), findsNothing);
    });

    testWidgets('the situational ones: Waitlist while somebody waits, Haven\'t voted while a vote is open', (tester) async {
      final svc = _Svc(host: true, rsvpPayload: _counts({'going': 4, 'waiting': 3, 'not_voted': 5}));
      await openComposer(tester, svc);
      await openAudiences(tester);
      expect(find.byKey(const ValueKey('compose-audience:waitlist')), findsOneWidget);
      expect(find.byKey(const ValueKey('compose-audience:not_voted')), findsOneWidget);
      expect(find.text("Haven't voted · 5"), findsOneWidget);
    });

    testWidgets("a row or Mimi may open it on an audience the host's list does not offer – and it is sent there", (tester) async {
      final svc = _Svc(host: true, rsvpPayload: _counts({'going': 4}));
      await openComposer(tester, svc, audience: 'unpaid', message: 'A reminder to settle up for Saturday.');
      // The row names the audience it opened on.
      expect(find.descendant(of: find.byKey(const ValueKey('compose-audience')), matching: find.text("Haven't paid")), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('compose-send')));
      await tester.pumpAndSettle();
      expect(svc.sentAudiences, ['unpaid']);
      // The "Sent" note's own timer runs out.
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('an audience it cannot name opens with nothing picked – never everyone (the pair)', (tester) async {
      final svc = _Svc(host: true, rsvpPayload: _counts({'going': 4}));
      await openComposer(tester, svc, audience: 'selected', message: 'Hello');
      final send = tester.widget<FilledButton>(find.byKey(const ValueKey('compose-send')));
      expect(send.onPressed, isNull);
      expect(find.text('Pick who this goes to.'), findsOneWidget);
      await openAudiences(tester);
      await tester.tap(find.byKey(const ValueKey('compose-audience:going')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('compose-send')));
      await tester.pumpAndSettle();
      expect(svc.sentAudiences, ['going']);
      await tester.pump(const Duration(seconds: 6));
    });

    // The megaphone left every desk header (owner, Sep 25 2026, the same
    // night): a host schedules a message from inside the chat. The button's
    // class went Sep 26 2026; the composer stays for the desk's rows.
    test('no frame of the desk draws the megaphone: the panel, the whole desk, the pane', () {
      final desk = File('lib/widgets/host_desk_sheet.dart').readAsStringSync().replaceAll('\r\n', '\n');
      final screen = File('lib/ui/miniapp_screen.dart').readAsStringSync().replaceAll('\r\n', '\n');
      expect(RegExp(r'DeskMessagePeopleButton\(svc: svc').hasMatch(desk), isFalse, reason: 'the panel and the whole desk');
      final pane = screen.substring(screen.indexOf('Widget _deskPane('), screen.indexOf('Widget _deskPane(') + 900);
      expect(pane.contains('DeskMessagePeopleButton('), isFalse, reason: 'the pane');
    });
  });

  group('Alerts', () {
    NotificationItem sent(int id, {String? bid}) => NotificationItem(
          id: id,
          buildId: 1,
          message: 'Doors open at 7 – bring a chair.',
          insertedAt: DateTime.now(),
          data: {'broadcast_id': ?bid},
        );

    testWidgets("a guest can Reply to a one-way message; a host can't, and nor can a notice with no send behind it", (tester) async {
      final user = FakeUserChannel()..deliveries = [sent(1, bid: 'b-1'), sent(2)];
      await _pump(tester, JustYouPanel(userChannelSvc: user, channel: _Svc(), buildId: 1, tokens: _t));
      expect(find.byKey(const ValueKey('alert-reply:1')), findsOneWidget);
      expect(find.byKey(const ValueKey('alert-reply:2')), findsNothing);

      await _pump(tester, JustYouPanel(userChannelSvc: user, channel: _Svc(host: true), buildId: 1, tokens: _t));
      expect(find.byKey(const ValueKey('alert-reply:1')), findsNothing);
    });
  });
}
