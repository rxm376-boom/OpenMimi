// TWO DOORS (Sep 17 2026): Ask Mimi's cards for the host controls that are not
// facts. The server writes each card's words (Autogenesis.HostCard); the desk
// draws them as they came – title, body, before → after, one button – and the
// tap is the static door's own call with door 'ask_mimi'. An owner-only card
// never draws for a co-host, and a page change reads as a change, not an
// addition.

import 'package:autogenesis_frontend/renderer/design_tokens.dart';
import 'package:autogenesis_frontend/services/build_channel_service.dart';
import 'package:autogenesis_frontend/transport/socket_client.dart';
import 'package:autogenesis_frontend/widgets/host_desk_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:autogenesis_frontend/models/user_profile.dart';

import 'support/fake_user_channel.dart';

// The owner's profile writes, recorded (the chip-in card's handle).
class _Profiles extends FakeUserChannel {
  final saved = <Map<String, dynamic>>[];

  @override
  Future<UserProfile> updateProfile(Map<String, dynamic> updates) async {
    saved.add(updates);
    return UserProfile(id: 1, email: 'owner@example.com');
  }
}

class _FakeSvc extends BuildChannelService {
  _FakeSvc(this.actions) : super(socketClient: SocketClient.guest('cards'), buildId: 1);

  final List<Map<String, dynamic>> actions;
  final calls = <String>[];

  @override
  Future<Map<String, dynamic>?> hostDesk() async => desk;

  @override
  Future<Map<String, dynamic>?> currentDesk() async => desk;

  @override
  Future<List<Map<String, String>>> loadAssistantHistory() async => const [];

  @override
  Future<Map<String, dynamic>> hostActivity() async => const {'entries': []};

  @override
  Future<({String answer, List<Map<String, dynamic>> actions, bool plan})> askAssistant(
    String question, {
    List<Map<String, String>> history = const [],
    void Function(String text)? onDelta,
    String? picture,
  }) async =>
      (answer: 'Sure.', actions: actions, plan: actions.length > 1);

  @override
  Future<String?> setEventDetails(Map<String, dynamic> details, {String? door, bool stage = false}) async {
    calls.add('set_event_details:${details.keys.join(',')}:$door');
    return null;
  }

  @override
  Future<String?> cancelEvent({String? reason, String? door}) async {
    calls.add('cancel_event:$reason:$door');
    return null;
  }

  @override
  Future<String?> setCohost(String userId, bool on, {String? door}) async {
    calls.add('set_cohost:$userId:$on:$door');
    return null;
  }

  @override
  Future<String?> setBrand({List<String>? colors, String? logo}) async {
    calls.add('set_brand:${(colors ?? const []).join(',')}:${logo ?? ''}');
    return null;
  }

  @override
  Future<String?> setScreenRules(String text) async {
    calls.add('set_screen_rules:$text');
    return null;
  }

  @override
  Future<String?> setScreenBlur(bool on) async {
    calls.add('set_screen_blur:$on');
    return null;
  }

  @override
  Future<String?> mimiJobSet(String id, String to) async {
    calls.add('job:$id:$to');
    return null;
  }

  @override
  Future<({Map<String, dynamic>? theme, bool staged, bool waiting, String? error})> applyLook(int lookId, {required String door}) async {
    calls.add('apply_look:$lookId:$door');
    return (theme: const <String, dynamic>{'accent': '#1E3A8A'}, staged: false, waiting: false, error: null);
  }
}

Map<String, dynamic> _desk() => {
      'phase': 'closing_in',
      'subtitle': 'Sat 20 Sep',
      'rows': const [],
      'concerns': const [],
      'hints': const [],
      'manager': const {'act': {'on': false}, 'shape': {'on': false}, 'log': []},
      'running': const [],
      'areas': const [],
      'watched': const [],
      'ran': const [],
    };

const _details = {
  'kind': 'details',
  'fields': {'guest_privacy': 'rsvp'},
  'confirm': {
    'title': 'Change who sees what?',
    'body': null,
    'ok': 'Change it',
    'lines': [
      {'key': 'guest_privacy', 'label': 'Who sees the address', 'from': 'Anyone who opens it', 'to': 'After they RSVP'},
    ],
  },
};

const _callOff = {
  'kind': 'call_off',
  'reason': 'Rain',
  'confirm': {
    'title': 'Call it off?',
    'body': 'Everyone on it is told straight away, with your words: “Rain”.',
    'ok': 'Call it off',
    'lines': [
      {'key': 'status', 'label': 'The event', 'from': 'On', 'to': 'Called off'},
    ],
  },
};

const _cohost = {
  'kind': 'cohost',
  'user_id': '42',
  'on': true,
  'name': 'Priya Shah',
  'confirm': {
    'title': 'Make Priya Shah a co-host?',
    'body': "They run the event with you. They're told.",
    'ok': 'Make them a co-host',
    'lines': [],
  },
};

const _edit = {'kind': 'edit', 'prompt': 'Reword the welcome to sound warmer'};

// SAVED LOOKS: one of the owner's own looks, by name.
const _look = {
  'kind': 'look',
  'look_id': 12,
  'name': 'Supper club brand',
  'confirm': {
    'title': 'Put on Supper club brand?',
    'body': 'Your saved look – colours, fonts and corners. Everyone sees it.',
    'ok': 'Put it on',
  },
};

// BRAND (Sep 22 2026): the owner's brand colours, onto their profile.
const _brand = {
  'kind': 'brand',
  'colors': ['#1F2A5A', '#C9A227'],
  'logo': null,
  'confirm': {
    'title': 'Save to your brand?',
    'body': 'Your brand is on your profile – every event you run can use it.',
    'ok': 'Save it',
    'lines': [
      {'key': 'colors', 'label': 'Brand colours', 'from': 'None', 'to': '#1F2A5A · #C9A227'},
    ],
  },
};

// MODERATION RULES (Sep 25 2026): the host's own rules, the second door beside
// the moderation job's rules box – any host. Checking is off, so the card
// turns it on too.
const _rules = {
  'kind': 'rules',
  'text': 'No red shirts in any photo',
  'turn_on': true,
  'confirm': {
    'title': 'Change what Mimi keeps out?',
    'body': 'Mimi starts checking photos, videos, messages and entries guests add.',
    'ok': 'Save them',
    'lines': [
      {'key': 'rules', 'label': 'Your rules', 'from': 'None', 'to': 'No red shirts in any photo'},
      {'key': 'screen', 'label': 'Checking what guests add', 'from': 'Off', 'to': 'On – Mimi asks you first'},
    ],
  },
};

// BLUR (Sep 27 2026): the same card turns blur on – and never touches the
// rules' words while it does.
const _blurCard = {
  'kind': 'rules',
  'blur': true,
  'turn_on': false,
  'confirm': {
    'title': 'Blur instead of keeping out?',
    'body': 'When a guest\'s picture breaks one of your rules, Mimi blurs that part.',
    'ok': 'Blur them',
    'lines': [
      {'key': 'blur', 'label': 'When a picture breaks a rule', 'from': 'Keep it out', 'to': 'Blur that part'},
    ],
  },
};

// Sep 30 2026: chip-in with no Venmo, Cash App or PayPal saved – the card
// asks where chip-ins go instead of refusing, filled in with what was named.
const _chipIn = {
  'kind': 'details',
  'fields': {'payment': 'chip_in'},
  'needs_handle': true,
  'handles': {'venmo': 'maya-r'},
  'confirm': {
    'title': 'Turn on chip-in?',
    'body': 'Once they say Going, guests get a Chip in button to your Venmo.',
    'ok': 'Add it and turn on',
    'lines': [
      {'key': 'payment', 'label': 'Chip-in', 'from': 'Off', 'to': 'On'},
    ],
  },
};

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<_FakeSvc> ask(WidgetTester tester, List<Map<String, dynamic>> actions, {required bool owner, _Profiles? profiles}) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final svc = _FakeSvc(actions)
      ..isOwner = owner
      ..desk = _desk();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: HostDeskPanel(
          svc: svc,
          tokens: DesignTokens.fallback(Brightness.light),
          onIntent: (_) async {},
          onWatch: (p, c) async => 'ok',
          userSvc: profiles,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'only people who said yes should see the address');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();
    return svc;
  }

  testWidgets('a settings card shows before → after and applies through set_event_details', (tester) async {
    final svc = await ask(tester, [_details, _callOff], owner: false);

    expect(find.text('Change who sees what?'), findsOneWidget);
    expect(find.textContaining('Who sees the address: Anyone who opens it → After they RSVP'), findsOneWidget);
    expect(find.text('Call it off?'), findsOneWidget);
    expect(find.textContaining('Everyone on it is told'), findsOneWidget);

    await tester.tap(find.text('Change it'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['set_event_details:guest_privacy:ask_mimi']);

    await tester.tap(find.text('Call it off').last);
    await tester.pumpAndSettle();
    expect(svc.calls.last, 'cancel_event:Rain:ask_mimi');
  });

  testWidgets('chip-in with nowhere to send it asks where, saves it to the profile, then turns on', (tester) async {
    final profiles = _Profiles();
    final svc = await ask(tester, [_chipIn], owner: true, profiles: profiles);

    await tester.tap(find.text('Add it and turn on'));
    await tester.pumpAndSettle();
    expect(find.text('Where chip-ins go'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'maya-r'), findsOneWidget, reason: 'filled in with the handle the ask named');
    expect(svc.calls, isEmpty, reason: 'nothing turns on before somewhere to send it is saved');

    await tester.tap(find.text('Save and turn on chip-in'));
    await tester.pumpAndSettle();
    expect(profiles.saved.single['payments'], {'venmo': 'maya-r', 'cashapp': '', 'paypal': ''});
    expect(svc.calls, ['set_event_details:payment:ask_mimi']);
  });

  testWidgets('mirror: put away, nothing is saved and chip-in stays off', (tester) async {
    final profiles = _Profiles();
    final svc = await ask(tester, [_chipIn], owner: true, profiles: profiles);

    await tester.tap(find.text('Add it and turn on'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(profiles.saved, isEmpty);
    expect(svc.calls, isEmpty);
  });

  testWidgets("the owner's cards draw for the owner only, and a page change reads as one", (tester) async {
    final svc = await ask(tester, [_cohost, _edit], owner: true);

    expect(find.text('Make Priya Shah a co-host?'), findsOneWidget);
    expect(find.text('Change the event'), findsOneWidget);
    expect(find.text('Do it'), findsOneWidget);
    expect(find.text('Add this to the event'), findsNothing);

    await tester.tap(find.text('Make them a co-host'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['set_cohost:42:true:ask_mimi']);
  });

  testWidgets('a co-host is never drawn the owner cards', (tester) async {
    await ask(tester, [_cohost, _edit, _look, _brand], owner: false);

    expect(find.text('Make Priya Shah a co-host?'), findsNothing);
    expect(find.text('Change the event'), findsNothing);
    expect(find.text('Put on Supper club brand?'), findsNothing);
    expect(find.text('Save to your brand?'), findsNothing);
  });

  testWidgets('a brand card shows its colours as colours and saves through set_brand', (tester) async {
    final svc = await ask(tester, [_brand], owner: true);

    expect(find.text('Save to your brand?'), findsOneWidget);
    expect(find.textContaining('Brand colours: None → #1F2A5A · #C9A227'), findsOneWidget);
    // Swatches, not only hex codes.
    final swatches = find.byWidgetPredicate(
      (w) => w is Container && w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).shape == BoxShape.circle &&
          (w.decoration as BoxDecoration).color == const Color(0xFF1F2A5A),
    );
    expect(swatches, findsOneWidget);

    await tester.tap(find.text('Save it'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['set_brand:#1F2A5A,#C9A227:']);
    expect(find.text('Saved to your brand'), findsOneWidget);
  });

  testWidgets("a saved look card draws for the owner and applies through apply_look with door ask_mimi", (tester) async {
    final svc = await ask(tester, [_look], owner: true);

    expect(find.text('Put on Supper club brand?'), findsOneWidget);
    expect(find.textContaining('Your saved look'), findsOneWidget);

    await tester.tap(find.text('Put it on'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['apply_look:12:ask_mimi']);
    expect(find.text('Done'), findsOneWidget);
  });

  testWidgets('a rules card draws for a co-host too, saves the rules and switches checking on', (tester) async {
    final svc = await ask(tester, [_rules], owner: false);

    expect(find.text('Change what Mimi keeps out?'), findsOneWidget);
    expect(find.textContaining('Your rules: None → No red shirts in any photo'), findsOneWidget);
    expect(find.textContaining('Checking what guests add: Off → On'), findsOneWidget);

    await tester.tap(find.text('Save them'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['set_screen_rules:No red shirts in any photo', 'job:watch:screen:ask']);
    expect(find.text('Saved – Mimi checks what guests add now'), findsOneWidget);
  });

  testWidgets('a blur card turns blur on, and leaves the rules alone', (tester) async {
    final svc = await ask(tester, [_blurCard], owner: false);

    expect(find.text('Blur instead of keeping out?'), findsOneWidget);
    expect(find.textContaining('When a picture breaks a rule: Keep it out → Blur that part'), findsOneWidget);

    await tester.tap(find.text('Blur them'));
    await tester.pumpAndSettle();
    expect(svc.calls, ['set_screen_blur:true']);
    expect(find.text('Saved – Mimi blurs what breaks a rule'), findsOneWidget);
  });
}
